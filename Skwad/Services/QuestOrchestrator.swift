import Foundation
import Observation
import os

/// The agent operations a quest needs, so the orchestrator can be tested without terminals.
@MainActor
protocol QuestAgentHost: AnyObject {
    func addQuestAgent(folder: String, name: String, agentType: String, initialPrompt: String, additionalDirectories: [String]) -> UUID?
    func injectText(_ text: String, for agentId: UUID)
    func focusAgent(_ agentId: UUID)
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
    let worktrees: [QuestWorktree]
    let reviewSummary: String
}

enum QuestToolError: LocalizedError, Equatable {
    case notInQuest
    case notLead
    case wrongStage(expected: QuestStage, actual: QuestStage)

    var errorDescription: String? {
        switch self {
        case .notInQuest: return "This agent is not part of a quest."
        case .notLead: return "Only the quest lead can do this."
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
        quests.first { $0.leadAgentId == agentId || $0.runs.contains { $0.agentId == agentId } }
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
        }
        commit(quest)
    }

    func requestChanges(_ questId: UUID, feedback: String) {
        let feedback = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !feedback.isEmpty, var quest = quests.first(where: { $0.id == questId }), let leadId = quest.leadAgentId else { return }
        if let index = quest.runs.lastIndex(where: { $0.stage == quest.stage && $0.agentId == leadId }) {
            quest.runs[index].status = .running
            quest.runs[index].updatedAt = now()
        }
        host?.injectText(QuestPrompts.changesRequested(quest.stage, feedback: feedback), for: leadId)
        commit(quest)
    }

    func delete(_ questId: UUID) {
        quests.removeAll { $0.id == questId }
        try? store.delete(questId)
        if activeQuestId == questId { activeQuestId = nil }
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
            instructions: QuestPrompts.stageInstructions(quest.stage),
            requirements: quest.requirements,
            tickets: quest.tickets,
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
        commit(quest)
    }

    // MARK: - Helpers

    /// One worktree per repository that has tickets. Progress is saved as it goes, so a retry only creates what is missing.
    private func provisionWorktrees(_ quest: inout Quest) throws {
        let repositories = quest.tickets.map(\.repositoryPath).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let branch = quest.worktrees.first?.branch ?? QuestNaming.branch(for: quest.title)
        for repository in repositories where !quest.worktrees.contains(where: { $0.repositoryPath == repository }) {
            let path = GitWorktreeManager.shared.suggestedWorktreePath(repoPath: repository, branchName: branch)
            do {
                let base = try git.createWorktree(repoPath: repository, branch: branch, path: path)
                quest.worktrees.append(QuestWorktree(repositoryPath: repository, path: path, branch: branch, baseSha: base))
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
