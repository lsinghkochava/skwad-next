import Foundation
import Observation
import os

/// The agent operations a quest needs, so the orchestrator can be tested without terminals.
@MainActor
protocol QuestAgentHost: AnyObject {
    func addQuestAgent(folder: String, name: String, agentType: String, initialPrompt: String, additionalDirectories: [String]) -> UUID?
    func injectText(_ text: String, for agentId: UUID)
    func focusAgent(_ agentId: UUID)
    func closeAgent(_ agentId: UUID)
    func hasAgent(_ agentId: UUID) -> Bool
    func notify(title: String, body: String, agentId: UUID)
}

/// What get-quest-context returns to an agent.
struct QuestContext: Codable, Equatable {
    let questId: UUID
    let title: String
    let stage: QuestStage
    let role: String
    let repositories: [String]
    let instructions: String
    let requirements: String
    let tickets: [QuestTicket]
    let assignedTicket: QuestTicket?
    let worktrees: [QuestWorktree]
    let reviewSummary: String
}

enum QuestToolError: LocalizedError, Equatable {
    case notInQuest
    case notLead
    case notAssigned(String)
    case noNewCommits
    case unknownFinding(String)
    case wrongStage(expected: QuestStage, actual: QuestStage)

    var errorDescription: String? {
        switch self {
        case .notInQuest: return "This agent is not part of a quest."
        case .notLead: return "Only the quest lead can do this."
        case .notAssigned(let ticketId): return "Ticket \(ticketId) is not assigned to you right now."
        case .noNewCommits: return "No new commits since this work started. Commit your changes locally, then try again."
        case .unknownFinding(let id): return "Finding \(id) is not assigned to you right now."
        case .wrongStage(let expected, let actual): return "This is only allowed during \(expected.title); the quest is in \(actual.title)."
        }
    }
}

@Observable
@MainActor
final class QuestOrchestrator {
    @ObservationIgnored private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.kochava.skwad", category: "Quests")

    private(set) var quests: [Quest]
    var activeQuestId: UUID?
    /// Quests whose approved tickets are still getting worktrees; the workbench already shows Implementation.
    private(set) var preparingWorktrees: Set<UUID> = []
    /// Agents restored after a relaunch that still owe work; they get a resume prompt once they register.
    @ObservationIgnored private var awaitingResume: Set<UUID> = []

    private let store: QuestStore
    private weak var host: QuestAgentHost?
    @ObservationIgnored private let git: QuestGit
    private let now: () -> Date

    init(store: QuestStore = QuestStore(), host: QuestAgentHost?, git: QuestGit = LiveQuestGit(), now: @escaping () -> Date = Date.init) {
        self.store = store
        self.host = host
        self.git = git
        self.now = now
        self.quests = store.loadAll()
    }

    func attach(host: QuestAgentHost) {
        self.host = host
    }

    var activeQuest: Quest? {
        activeQuestId.flatMap { id in quests.first { $0.id == id } }
    }

    func quests(inWorkspace workspaceId: UUID) -> [Quest] {
        quests.filter { $0.workspaceId == workspaceId }
    }

    func quest(forAgent agentId: UUID) -> Quest? {
        quests.first { $0.leadAgentId == agentId || $0.runs.contains { $0.agentId == agentId } || $0.findings.contains { $0.assignedAgentId == agentId } }
    }

    // MARK: - User actions

    /// The first line of a description, short enough for the sidebar.
    static func title(fromDescription description: String) -> String {
        let firstLine = description.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? ""
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 60 ? String(trimmed.prefix(59)).trimmingCharacters(in: .whitespaces) + "…" : trimmed
    }

    @discardableResult
    func createQuest(description: String, workspaceId: UUID, repositoryPaths: [String], agentType: String) -> Quest? {
        let description = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = Self.title(fromDescription: description)
        guard !title.isEmpty, let leadFolder = repositoryPaths.first else { return nil }
        var quest = Quest(workspaceId: workspaceId, title: title, repositoryPaths: repositoryPaths, now: now())
        quest.details = description
        quest.agentType = agentType
        guard let leadId = host?.addQuestAgent(folder: leadFolder, name: "Quest lead · \(title)", agentType: agentType, initialPrompt: QuestPrompts.leadKickoff(quest), additionalDirectories: Array(repositoryPaths.dropFirst())) else { return nil }
        quest.leadAgentId = leadId
        quest.runs.append(newRun(stage: .requirements, agentId: leadId))
        commit(quest)
        activeQuestId = quest.id
        return quest
    }

    func approve(_ questId: UUID) throws {
        guard var quest = quests.first(where: { $0.id == questId }) else { return }
        let finished = quest.stage
        guard quest.isReady(finished) else { throw QuestError.stageNotReady(finished) }
        if finished == .tickets {
            try provisionWorktrees(&quest)
        }
        try quest.advance(now: now())
        finishRuns(in: &quest, stage: finished, status: .completed)
        if let leadId = quest.leadAgentId, [.tickets, .review].contains(quest.stage) {
            quest.runs.append(newRun(stage: quest.stage, agentId: leadId))
            host?.injectText(QuestPrompts.stageStarted(quest.stage, quest: quest), for: leadId)
        } else if let leadId = quest.leadAgentId, quest.stage == .implementation {
            host?.injectText(QuestPrompts.stageStarted(.implementation, quest: quest), for: leadId)
            dispatch(&quest)
        }
        commit(quest)
    }

    /// Approving tickets fetches and adds git worktrees, which can take seconds, so that part runs off the main thread.
    func approveAndContinue(_ questId: UUID) async throws {
        guard let quest = quests.first(where: { $0.id == questId }) else { return }
        if quest.stage == .tickets, quest.isReady(.tickets) {
            preparingWorktrees.insert(questId)
            defer { preparingWorktrees.remove(questId) }
            try await provisionWorktreesInBackground(questId)
        }
        try approve(questId)
    }

    func requestChanges(_ questId: UUID, feedback: String) {
        guard var quest = quests.first(where: { $0.id == questId }), let leadId = quest.leadAgentId else { return }
        let ticketNotes = quest.stage == .tickets ? quest.tickets.enumerated().compactMap { index, ticket in
            ticket.note.map { "- #\(index + 1) \(ticket.title) (ticketId \(ticket.id)): \($0)" }
        } : []
        let feedback = ([feedback.trimmingCharacters(in: .whitespacesAndNewlines)] + (ticketNotes.isEmpty ? [] : ["Comments on tickets:\n" + ticketNotes.joined(separator: "\n")]))
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        guard !feedback.isEmpty else { return }
        if !ticketNotes.isEmpty {
            for index in quest.tickets.indices { quest.tickets[index].note = nil }
        }
        if let index = quest.runs.lastIndex(where: { $0.stage == quest.stage && $0.agentId == leadId }) {
            quest.runs[index].status = .running
            quest.runs[index].updatedAt = now()
        }
        host?.injectText(QuestPrompts.changesRequested(quest.stage, feedback: feedback), for: leadId)
        commit(quest)
    }

    func delete(_ questId: UUID) {
        if let quest = quests.first(where: { $0.id == questId }) {
            let agentIds = Set([quest.leadAgentId].compactMap { $0 } + quest.runs.map(\.agentId) + quest.findings.compactMap(\.assignedAgentId))
            for agentId in agentIds where host?.hasAgent(agentId) == true { host?.closeAgent(agentId) }
        }
        quests.removeAll { $0.id == questId }
        try? store.delete(questId)
        if activeQuestId == questId { activeQuestId = nil }
    }

    func openAgent(_ agentId: UUID) {
        activeQuestId = nil
        host?.focusAgent(agentId)
    }

    func openLead(of questId: UUID) {
        guard let leadId = quests.first(where: { $0.id == questId })?.leadAgentId else { return }
        activeQuestId = nil
        host?.focusAgent(leadId)
    }

    // MARK: - Agent tools

    func context(forAgent agentId: UUID) throws -> QuestContext {
        guard let quest = quest(forAgent: agentId) else { throw QuestToolError.notInQuest }
        return QuestContext(
            questId: quest.id,
            title: quest.title,
            stage: quest.stage,
            role: quest.leadAgentId == agentId ? "lead" : "worker",
            repositories: quest.repositoryPaths,
            instructions: quest.leadAgentId == agentId ? QuestPrompts.stageInstructions(quest.stage) : "Implement your assigned ticket, commit locally, then call complete-quest-ticket.",
            requirements: quest.requirements,
            tickets: quest.tickets,
            assignedTicket: quest.runs.last { $0.agentId == agentId && $0.status.isActive }?.ticketId.flatMap { id in quest.tickets.first { $0.id == id } },
            worktrees: quest.worktrees,
            reviewSummary: quest.reviewSummary
        )
    }

    func writeArtifact(agentId: UUID, stage: QuestStage, content: String) throws {
        var quest = try leadQuest(agentId)
        guard quest.stage == stage, stage == .requirements || stage == .review else {
            throw QuestToolError.wrongStage(expected: stage, actual: quest.stage)
        }
        if stage == .requirements { quest.requirements = content } else { quest.reviewSummary = content }
        quest.updatedAt = now()
        commit(quest)
    }

    @discardableResult
    func upsertTicket(agentId: UUID, ticketId: String?, title: String, body: String, repositoryPath: String, dependsOn: [String]) throws -> QuestTicket {
        var quest = try leadQuest(agentId)
        guard quest.stage == .tickets else { throw QuestToolError.wrongStage(expected: .tickets, actual: quest.stage) }
        let ticket = try quest.upsertTicket(id: ticketId, title: title, body: body, repositoryPath: repositoryPath, dependsOn: dependsOn, now: now())
        commit(quest)
        return ticket
    }

    func submitStage(agentId: UUID, summary: String) throws {
        var quest = try leadQuest(agentId)
        guard quest.isReady(quest.stage) else { throw QuestError.stageNotReady(quest.stage) }
        if let index = quest.runs.lastIndex(where: { $0.stage == quest.stage && $0.agentId == agentId }) {
            quest.runs[index].status = .awaitingApproval
            quest.runs[index].summary = summary
            quest.runs[index].updatedAt = now()
        }
        host?.notify(title: "Quest: \(quest.title)", body: "\(quest.stage.title) is ready for your approval.", agentId: agentId)
        commit(quest)
    }

    // MARK: - Review

    @discardableResult
    func reportFinding(agentId: UUID, priority: FindingPriority, title: String, body: String, repositoryPath: String, file: String?, line: Int?) throws -> QuestFinding {
        var quest = try leadQuest(agentId)
        guard quest.stage == .review else { throw QuestToolError.wrongStage(expected: .review, actual: quest.stage) }
        guard quest.repositoryPaths.contains(repositoryPath) else { throw QuestError.unknownRepository(repositoryPath) }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw QuestError.emptyField("title") }
        let finding = QuestFinding(id: "finding-\(quest.findings.count + 1)-\(UUID().uuidString.prefix(4).lowercased())", priority: priority, title: String(title.prefix(120)),
                                   body: body, repositoryPath: repositoryPath, file: file, line: line, selected: true, state: .open, evidence: nil)
        quest.findings.append(finding)
        quest.updatedAt = now()
        commit(quest)
        return finding
    }

    /// A fixing worker marks its findings fixed; like tickets, a fix only counts with new commits.
    func markFindingFixed(agentId: UUID, findingId: String, evidence: String) throws {
        guard var quest = quest(forAgent: agentId),
              let index = quest.findings.firstIndex(where: { $0.id == findingId && $0.state == .fixing && $0.assignedAgentId == agentId }) else {
            throw QuestToolError.unknownFinding(findingId)
        }
        if let worktree = quest.worktrees.first(where: { $0.repositoryPath == quest.findings[index].repositoryPath }),
           git.commits(in: worktree.path, since: quest.findings[index].fixStartSha ?? worktree.baseSha).isEmpty {
            throw QuestToolError.noNewCommits
        }
        quest.findings[index].state = .fixed
        quest.findings[index].evidence = evidence
        quest.updatedAt = now()
        commit(quest)
    }

    func setFindingSelected(_ questId: UUID, findingId: String, selected: Bool) {
        guard var quest = quests.first(where: { $0.id == questId }),
              let index = quest.findings.firstIndex(where: { $0.id == findingId && $0.state == .open }) else { return }
        quest.findings[index].selected = selected
        commit(quest)
    }

    func setTicketNote(_ questId: UUID, ticketId: String, note: String) {
        guard var quest = quests.first(where: { $0.id == questId }),
              let index = quest.tickets.firstIndex(where: { $0.id == ticketId }) else { return }
        quest.tickets[index].note = Self.normalizedNote(note)
        commit(quest)
    }

    func setFindingNote(_ questId: UUID, findingId: String, note: String) {
        guard var quest = quests.first(where: { $0.id == questId }),
              let index = quest.findings.firstIndex(where: { $0.id == findingId }) else { return }
        quest.findings[index].note = Self.normalizedNote(note)
        commit(quest)
    }

    private static func normalizedNote(_ note: String) -> String? {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Selected open findings go to their repository's worker; unselected open ones are skipped for this round.
    func fixSelectedFindings(_ questId: UUID) {
        guard var quest = quests.first(where: { $0.id == questId }), quest.stage == .review else { return }
        let selected = quest.findings.filter { $0.state == .open && $0.selected }
        guard !selected.isEmpty else { return }
        for index in quest.findings.indices where quest.findings[index].state == .open && !quest.findings[index].selected {
            quest.findings[index].state = .skipped
        }
        for repository in selected.map(\.repositoryPath).reduce(into: [String](), { if !$0.contains($1) { $0.append($1) } }) {
            guard let worktree = quest.worktrees.first(where: { $0.repositoryPath == repository }) else { continue }
            let batch = selected.filter { $0.repositoryPath == repository }
            let prompt = QuestPrompts.fixFindings(batch, quest: quest, worktree: worktree)
            let agentId: UUID
            if let existing = worker(for: repository, in: quest) {
                agentId = existing
                host?.injectText(prompt, for: existing)
            } else {
                let name = "\(URL(fileURLWithPath: repository).lastPathComponent) · \(quest.title)"
                guard let created = host?.addQuestAgent(folder: worktree.path, name: name, agentType: quest.agentType ?? "claude", initialPrompt: prompt, additionalDirectories: []) else { continue }
                agentId = created
            }
            let head = git.head(in: worktree.path) ?? worktree.baseSha
            for finding in batch {
                guard let index = quest.findings.firstIndex(where: { $0.id == finding.id }) else { continue }
                quest.findings[index].state = .fixing
                quest.findings[index].assignedAgentId = agentId
                quest.findings[index].fixStartSha = head
            }
        }
        commit(quest)
    }

    func rerunReview(_ questId: UUID) {
        guard var quest = quests.first(where: { $0.id == questId }), quest.stage == .review,
              !quest.findings.contains(where: { $0.state == .fixing }), let leadId = quest.leadAgentId else { return }
        finishRuns(in: &quest, stage: .review, status: .completed)
        quest.reviewSummary = ""
        quest.runs.append(newRun(stage: .review, agentId: leadId))
        host?.injectText(QuestPrompts.rereview(skipped: quest.findings.filter { $0.state == .skipped && $0.note != nil }), for: leadId)
        commit(quest)
    }

    // MARK: - Ship

    func deliveryDetails(_ quest: Quest, repositoryPath: String) -> (base: String?, commits: Int) {
        guard let worktree = quest.worktrees.first(where: { $0.repositoryPath == repositoryPath }) else { return (nil, 0) }
        return (worktree.baseBranch ?? git.currentBranch(in: repositoryPath), git.commits(in: worktree.path, since: worktree.baseSha).count)
    }

    func codeChanges(_ quest: Quest, repositoryPath: String) async -> [FileDiff] {
        guard let worktree = quest.worktrees.first(where: { $0.repositoryPath == repositoryPath }) else { return [] }
        let git = self.git
        return await Task.detached { git.diff(in: worktree.path, since: worktree.baseSha) }.value
    }

    func openPullRequest(_ questId: UUID, repositoryPath: String) async throws {
        guard let quest = quests.first(where: { $0.id == questId }), quest.stage == .ship,
              quest.deliveries.contains(where: { $0.repositoryPath == repositoryPath && $0.outcome == nil }),
              let worktree = quest.worktrees.first(where: { $0.repositoryPath == repositoryPath }),
              let base = worktree.baseBranch ?? git.currentBranch(in: repositoryPath) else { return }
        let git = self.git
        let title = quest.title
        let body = QuestPrompts.pullRequestBody(quest, repositoryPath: repositoryPath)
        let url = try await Task.detached {
            try git.pushAndOpenPullRequest(in: worktree.path, branch: worktree.branch, base: base, title: title, body: body)
        }.value
        recordDelivery(questId, repositoryPath: repositoryPath, outcome: .pullRequest, url: url)
    }

    func leaveAsIs(_ questId: UUID, repositoryPath: String) {
        recordDelivery(questId, repositoryPath: repositoryPath, outcome: .leftAsIs, url: nil)
    }

    private func recordDelivery(_ questId: UUID, repositoryPath: String, outcome: DeliveryOutcome, url: String?) {
        guard var quest = quests.first(where: { $0.id == questId }),
              let index = quest.deliveries.firstIndex(where: { $0.repositoryPath == repositoryPath && $0.outcome == nil }) else { return }
        quest.deliveries[index].outcome = outcome
        quest.deliveries[index].pullRequestURL = url
        quest.deliveries[index].shippedAt = now()
        quest.completed = quest.isShipped
        quest.updatedAt = now()
        commit(quest)
    }

    // MARK: - Implementation

    /// Workers report completion; Skwad only accepts it once the worktree has commits made after the ticket started.
    @discardableResult
    func completeTicket(agentId: UUID, ticketId: String, summary: String, changes: String, tests: String) throws -> TicketEvidence {
        guard var quest = quest(forAgent: agentId) else { throw QuestToolError.notInQuest }
        // A run that failed while its worker was still finishing is accepted late, as long as the commits are there.
        guard let ticketIndex = quest.tickets.firstIndex(where: { $0.id == ticketId }),
              let runIndex = quest.runs.lastIndex(where: { $0.agentId == agentId && $0.ticketId == ticketId && $0.status == .running })
                ?? quest.runs.lastIndex(where: { $0.agentId == agentId && $0.ticketId == ticketId && $0.status == .failed
                    && $0.ticketRevision == quest.tickets[ticketIndex].revision && quest.activeRun(forTicket: ticketId) == nil
                    && !quest.runs.contains { $0.agentId == agentId && $0.status.isActive } }),
              let worktree = quest.worktrees.first(where: { $0.repositoryPath == quest.tickets[ticketIndex].repositoryPath }) else {
            throw QuestToolError.notAssigned(ticketId)
        }
        let commits = git.commits(in: worktree.path, since: quest.runs[runIndex].startSha ?? worktree.baseSha)
        guard !commits.isEmpty else { throw QuestToolError.noNewCommits }

        let evidence = TicketEvidence(changes: changes, tests: tests, commits: commits)
        quest.runs[runIndex].status = .completed
        quest.runs[runIndex].error = nil
        quest.runs[runIndex].blockedAt = nil
        quest.runs[runIndex].summary = summary
        quest.runs[runIndex].evidence = evidence
        quest.runs[runIndex].updatedAt = now()
        if quest.runs[runIndex].ticketRevision == quest.tickets[ticketIndex].revision {
            quest.tickets[ticketIndex].done = true
        }
        if let leadId = quest.leadAgentId {
            host?.injectText(QuestPrompts.ticketCompleted(number: ticketIndex + 1, ticket: quest.tickets[ticketIndex], summary: summary), for: leadId)
        }
        dispatch(&quest)
        commit(quest)
        return evidence
    }

    func reportBlocker(agentId: UUID, message: String) throws {
        guard var quest = quest(forAgent: agentId) else { throw QuestToolError.notInQuest }
        guard let leadId = quest.leadAgentId, leadId != agentId else { return }
        if let index = quest.runs.lastIndex(where: { $0.agentId == agentId && $0.status == .running }) {
            quest.runs[index].blockedAt = now()
            quest.runs[index].updatedAt = now()
            commit(quest)
        }
        let ticketId = quest.runs.last { $0.agentId == agentId && $0.status.isActive }?.ticketId
        let number = ticketId.flatMap { id in quest.tickets.firstIndex { $0.id == id } }.map { $0 + 1 }
        host?.injectText(QuestPrompts.blocker(from: workerName(agentId, in: quest), number: number, message: message), for: leadId)
    }

    /// The lead answering a blocked worker un-blocks it, so stall detection applies again from a clean slate.
    func noteMessage(from sender: UUID, to recipient: UUID) {
        guard var quest = quest(forAgent: recipient), quest.leadAgentId == sender,
              let index = quest.runs.lastIndex(where: { $0.agentId == recipient && $0.status == .running && $0.blockedAt != nil }) else { return }
        quest.runs[index].blockedAt = nil
        quest.runs[index].nudged = false
        quest.runs[index].updatedAt = now()
        commit(quest)
    }

    /// Called when an agent goes idle: a worker that stops without completing gets one reminder, then its ticket fails.
    func agentWentIdle(_ agentId: UUID) {
        if var quest = quest(forAgent: agentId), quest.findings.contains(where: { $0.state == .fixing && $0.assignedAgentId == agentId }) {
            for index in quest.findings.indices where quest.findings[index].state == .fixing && quest.findings[index].assignedAgentId == agentId {
                quest.findings[index].state = .open
                quest.findings[index].assignedAgentId = nil
            }
            commit(quest)
            return
        }
        guard var quest = quest(forAgent: agentId),
              let index = quest.runs.lastIndex(where: { $0.agentId == agentId && $0.stage == .implementation && $0.status == .running }),
              quest.runs[index].blockedAt == nil else { return }
        if quest.runs[index].nudged {
            quest.runs[index].status = .failed
            quest.runs[index].error = "The worker stopped without completing the ticket."
            quest.runs[index].updatedAt = now()
            host?.notify(title: "Quest: \(quest.title)", body: "A ticket failed and needs a retry.", agentId: agentId)
            host?.injectText(QuestPrompts.workerRunFailed, for: agentId)
            if let leadId = quest.leadAgentId, let ticketIndex = quest.tickets.firstIndex(where: { $0.id == quest.runs[index].ticketId }) {
                host?.injectText(QuestPrompts.leadRunFailed(number: ticketIndex + 1, ticket: quest.tickets[ticketIndex], worker: workerName(agentId, in: quest)), for: leadId)
            }
            dispatch(&quest)
        } else {
            quest.runs[index].nudged = true
            host?.injectText(QuestPrompts.workerReminder, for: agentId)
        }
        quest.runs[index].updatedAt = now()
        commit(quest)
    }

    func stopTicket(_ questId: UUID, ticketId: String) {
        guard var quest = quests.first(where: { $0.id == questId }),
              let index = quest.runs.lastIndex(where: { $0.ticketId == ticketId && $0.status.isActive }) else { return }
        quest.runs[index].status = .cancelled
        quest.runs[index].updatedAt = now()
        host?.injectText("Skwad: the user stopped this ticket. Stop working on it and wait.", for: quest.runs[index].agentId)
        dispatch(&quest)
        commit(quest)
    }

    /// One agent per worktree: a retry waits until the repository's current ticket finishes.
    func canRetry(_ quest: Quest, ticketId: String) -> Bool {
        guard quest.stage == .implementation, let ticket = quest.tickets.first(where: { $0.id == ticketId }),
              !ticket.done, quest.isParked(ticket) else { return false }
        return !quest.runs.contains { run in
            run.stage == .implementation && run.status.isActive && quest.tickets.first { $0.id == run.ticketId }?.repositoryPath == ticket.repositoryPath
        }
    }

    func retryTicket(_ questId: UUID, ticketId: String) {
        guard var quest = quests.first(where: { $0.id == questId }), canRetry(quest, ticketId: ticketId),
              let ticket = quest.tickets.first(where: { $0.id == ticketId }) else { return }
        let previousBaseline = quest.runs.last { $0.ticketId == ticketId && $0.ticketRevision == ticket.revision }?.startSha
        start(ticket, in: &quest, startSha: previousBaseline)
        commit(quest)
    }

    private func dispatch(_ quest: inout Quest) {
        guard quest.stage == .implementation else { return }
        for ticket in quest.dispatchableTickets {
            start(ticket, in: &quest)
        }
    }

    /// `startSha` is where this ticket's commits are counted from; a retry keeps the original so earlier commits still count.
    private func start(_ ticket: QuestTicket, in quest: inout Quest, startSha: String? = nil) {
        guard let worktree = quest.worktrees.first(where: { $0.repositoryPath == ticket.repositoryPath }),
              let number = quest.tickets.firstIndex(where: { $0.id == ticket.id }).map({ $0 + 1 }) else { return }
        let prompt = QuestPrompts.workerTicket(ticket, number: number, quest: quest, worktree: worktree)
        let agentId: UUID
        if let existing = worker(for: ticket.repositoryPath, in: quest) {
            agentId = existing
            host?.injectText(prompt, for: existing)
        } else {
            let name = "\(URL(fileURLWithPath: ticket.repositoryPath).lastPathComponent) · \(quest.title)"
            guard let created = host?.addQuestAgent(folder: worktree.path, name: name, agentType: quest.agentType ?? "claude", initialPrompt: prompt, additionalDirectories: []) else { return }
            agentId = created
        }
        var run = newRun(stage: .implementation, agentId: agentId, ticket: ticket)
        run.startSha = startSha ?? git.head(in: worktree.path) ?? worktree.baseSha
        quest.runs.append(run)
    }

    /// The repository's existing worker, if it is idle and still open.
    private func worker(for repository: String, in quest: Quest) -> UUID? {
        let ticketIds = Set(quest.tickets.filter { $0.repositoryPath == repository }.map(\.id))
        guard let agentId = quest.runs.last(where: { $0.stage == .implementation && $0.ticketId.map(ticketIds.contains) == true })?.agentId,
              host?.hasAgent(agentId) == true,
              !quest.runs.contains(where: { $0.agentId == agentId && $0.status.isActive }) else { return nil }
        return agentId
    }

    private func workerName(_ agentId: UUID, in quest: Quest) -> String {
        guard let ticketId = quest.runs.last(where: { $0.agentId == agentId })?.ticketId,
              let repository = quest.tickets.first(where: { $0.id == ticketId })?.repositoryPath else { return "A worker" }
        return "The \(URL(fileURLWithPath: repository).lastPathComponent) worker"
    }

    // MARK: - Relaunch

    /// After agents are restored: runs whose agent is gone fail; the rest resume once their agent registers.
    func recoverAfterLaunch() {
        awaitingResume = []
        for var quest in quests where !quest.completed {
            var changed = false
            for index in quest.runs.indices where quest.runs[index].status == .running {
                if host?.hasAgent(quest.runs[index].agentId) == true {
                    awaitingResume.insert(quest.runs[index].agentId)
                } else {
                    quest.runs[index].status = .failed
                    quest.runs[index].error = "Its agent was closed."
                    quest.runs[index].updatedAt = now()
                    changed = true
                }
            }
            if changed { commit(quest) }
        }
    }

    func agentRegistered(_ agentId: UUID) {
        guard awaitingResume.remove(agentId) != nil, let quest = quest(forAgent: agentId),
              let run = quest.runs.last(where: { $0.agentId == agentId && $0.status == .running }) else { return }
        let restarted = "Skwad restarted and your previous session ended. Continue where you left off.\n\n"
        if let ticketId = run.ticketId, let index = quest.tickets.firstIndex(where: { $0.id == ticketId }),
           let worktree = quest.worktrees.first(where: { $0.repositoryPath == quest.tickets[index].repositoryPath }) {
            host?.injectText(restarted + QuestPrompts.workerTicket(quest.tickets[index], number: index + 1, quest: quest, worktree: worktree), for: agentId)
        } else {
            host?.injectText(restarted + QuestPrompts.stageStarted(run.stage, quest: quest), for: agentId)
        }
    }

    // MARK: - Helpers

    /// One worktree per repository that has tickets. Progress is saved as it goes, so a retry only creates what is missing.
    private func missingWorktrees(_ quest: Quest) -> (branch: String, repositories: [String]) {
        let repositories = quest.tickets.map(\.repositoryPath).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let branch = quest.worktrees.first?.branch ?? QuestNaming.branch(for: quest.title)
        return (branch, repositories.filter { repository in !quest.worktrees.contains { $0.repositoryPath == repository } })
    }

    private func provisionWorktreesInBackground(_ questId: UUID) async throws {
        guard let quest = quests.first(where: { $0.id == questId }) else { return }
        let (branch, repositories) = missingWorktrees(quest)
        let git = self.git
        for repository in repositories {
            let path = GitWorktreeManager.shared.suggestedWorktreePath(repoPath: repository, branchName: branch)
            let base: WorktreeBase
            do {
                base = try await Task.detached { try git.createWorktree(repoPath: repository, branch: branch, path: path) }.value
            } catch {
                throw QuestError.worktreeFailed(repository: repository, reason: error.localizedDescription)
            }
            guard var latest = quests.first(where: { $0.id == questId }) else { return }
            latest.worktrees.append(QuestWorktree(repositoryPath: repository, path: path, branch: branch, baseSha: base.sha, baseBranch: base.branch))
            commit(latest)
        }
    }

    private func provisionWorktrees(_ quest: inout Quest) throws {
        let (branch, repositories) = missingWorktrees(quest)
        for repository in repositories {
            let path = GitWorktreeManager.shared.suggestedWorktreePath(repoPath: repository, branchName: branch)
            do {
                let base = try git.createWorktree(repoPath: repository, branch: branch, path: path)
                quest.worktrees.append(QuestWorktree(repositoryPath: repository, path: path, branch: branch, baseSha: base.sha, baseBranch: base.branch))
                commit(quest)
            } catch {
                throw QuestError.worktreeFailed(repository: repository, reason: error.localizedDescription)
            }
        }
    }

    private func leadQuest(_ agentId: UUID) throws -> Quest {
        guard let quest = quest(forAgent: agentId) else { throw QuestToolError.notInQuest }
        guard quest.leadAgentId == agentId else { throw QuestToolError.notLead }
        return quest
    }

    private func newRun(stage: QuestStage, agentId: UUID, ticket: QuestTicket? = nil) -> QuestRun {
        QuestRun(id: "run-\(UUID().uuidString.prefix(8).lowercased())", stage: stage, agentId: agentId, ticketId: ticket?.id, ticketRevision: ticket?.revision,
                   status: .running, summary: nil, error: nil, evidence: nil, nudged: false, startedAt: now(), updatedAt: now())
    }

    private func finishRuns(in quest: inout Quest, stage: QuestStage, status: QuestRunStatus) {
        for index in quest.runs.indices where quest.runs[index].stage == stage && quest.runs[index].status.isActive {
            quest.runs[index].status = status
            quest.runs[index].updatedAt = now()
        }
    }

    private func commit(_ quest: Quest) {
        if let index = quests.firstIndex(where: { $0.id == quest.id }) {
            quests[index] = quest
        } else {
            quests.append(quest)
        }
        do {
            try store.save(quest)
        } catch {
            Self.logger.error("Failed to save quest \(quest.id): \(error.localizedDescription)")
        }
    }
}
