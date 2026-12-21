import Foundation

enum QuestStage: String, Codable, CaseIterable {
    case requirements, tickets, implementation, review, ship

    var title: String {
        switch self {
        case .requirements: return "Requirements"
        case .tickets: return "Tickets"
        case .implementation: return "Implementation"
        case .review: return "Review"
        case .ship: return "Ship"
        }
    }

    var next: QuestStage? {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self), index + 1 < all.count else { return nil }
        return all[index + 1]
    }
}

struct QuestTicket: Codable, Identifiable, Equatable {
    let id: String
    /// Bumped whenever the content changes; a revised ticket must be implemented again.
    var revision: Int
    var title: String
    var body: String
    var repositoryPath: String
    var dependsOn: [String]
    var done: Bool
    /// Consumed by Request changes (cleared after); otherwise carried into the worker prompt on approval.
    var note: String? = nil
}

struct TicketEvidence: Codable, Equatable {
    var changes: String
    var tests: String
    var commits: [String]
}

enum QuestRunStatus: String, Codable {
    case running, awaitingApproval, completed, failed, cancelled

    var isActive: Bool { self == .running || self == .awaitingApproval }
}

struct QuestRun: Codable, Identifiable, Equatable {
    let id: String
    let stage: QuestStage
    let agentId: UUID
    var ticketId: String?
    var ticketRevision: Int?
    var status: QuestRunStatus
    var summary: String?
    var error: String?
    var evidence: TicketEvidence?
    /// A stalled worker gets one reminder before its run fails.
    var nudged: Bool
    /// Worktree HEAD when the ticket started; completion requires commits after it.
    var startSha: String?
    /// Set while the worker waits on the lead after report-quest-blocker; a waiting worker is not stalled.
    var blockedAt: Date?
    let startedAt: Date
    var updatedAt: Date
}

enum TicketStatus: Equatable {
    case done
    case working(agentId: UUID)
    case failed(String)
    case stopped
    case waitingOnDependencies([String])
    case waitingForRepository
    case notStarted
}

enum FindingPriority: String, Codable, CaseIterable { case p0, p1, p2, p3 }
enum FindingState: String, Codable { case open, skipped, fixing, fixed }

struct QuestFinding: Codable, Identifiable, Equatable {
    let id: String
    var priority: FindingPriority
    var title: String
    var body: String
    var repositoryPath: String
    var file: String?
    var line: Int?
    var selected: Bool
    var state: FindingState
    var evidence: String?
    /// The worker fixing it, and its worktree HEAD when the fix started; a fix needs commits after it.
    var assignedAgentId: UUID?
    var fixStartSha: String?
    var note: String? = nil
}

struct QuestWorktree: Codable, Equatable {
    let repositoryPath: String
    let path: String
    let branch: String
    /// Commit the worktree branched from; ticket commits are verified against it.
    let baseSha: String
    /// Branch the worktree was cut from and its pull request targets; optional so earlier quest files still load.
    var baseBranch: String?
}

enum DeliveryOutcome: String, Codable { case pullRequest, leftAsIs }

struct QuestDelivery: Codable, Equatable {
    let repositoryPath: String
    var outcome: DeliveryOutcome? = nil
    var pullRequestURL: String? = nil
    var shippedAt: Date? = nil
}

enum QuestError: LocalizedError, Equatable {
    case stageNotReady(QuestStage)
    case unknownRepository(String)
    case unknownTicket(String)
    case dependencyCycle
    case emptyField(String)
    case worktreeFailed(repository: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .stageNotReady(let stage): return "\(stage.title) is not ready to approve yet."
        case .unknownRepository(let path): return "\(path) is not one of this quest's repositories."
        case .unknownTicket(let id): return "Unknown ticket \(id)."
        case .dependencyCycle: return "These dependencies would create a cycle."
        case .emptyField(let name): return "\(name) cannot be empty."
        case .worktreeFailed(let repository, let reason): return "Could not create a worktree for \(repository): \(reason)"
        }
    }
}

struct Quest: Codable, Identifiable, Equatable {
    let id: UUID
    let workspaceId: UUID
    var title: String
    /// What the user asked for when starting the quest; optional so earlier quest files still load.
    var details: String?
    var stage: QuestStage
    var completed: Bool
    var repositoryPaths: [String]
    var leadAgentId: UUID?
    /// Engine for the lead and workers; optional so earlier quest files still load.
    var agentType: String?
    var requirements: String
    var reviewSummary: String
    var tickets: [QuestTicket]
    var runs: [QuestRun]
    var findings: [QuestFinding]
    var worktrees: [QuestWorktree]
    var deliveries: [QuestDelivery]
    let createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), workspaceId: UUID, title: String, repositoryPaths: [String], now: Date = Date()) {
        self.id = id
        self.workspaceId = workspaceId
        self.title = title
        self.stage = .requirements
        self.completed = false
        self.repositoryPaths = repositoryPaths
        self.leadAgentId = nil
        self.requirements = ""
        self.reviewSummary = ""
        self.tickets = []
        self.runs = []
        self.findings = []
        self.worktrees = []
        self.deliveries = []
        self.createdAt = now
        self.updatedAt = now
    }

    // MARK: - Stage rules

    func isReady(_ stage: QuestStage) -> Bool {
        switch stage {
        case .requirements:
            return !requirements.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .tickets:
            return !tickets.isEmpty && tickets.allSatisfy { !$0.title.isEmpty && repositoryPaths.contains($0.repositoryPath) }
        case .implementation:
            return !tickets.isEmpty && tickets.allSatisfy(\.done) && !runs.contains { $0.stage == .implementation && $0.status.isActive }
        case .review:
            return !reviewSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !findings.contains { $0.state == .fixing }
        case .ship:
            return false
        }
    }

    mutating func advance(now: Date = Date()) throws {
        guard isReady(stage), let next = stage.next else { throw QuestError.stageNotReady(stage) }
        stage = next
        if next == .ship {
            deliveries = worktrees.map { QuestDelivery(repositoryPath: $0.repositoryPath) }
        }
        updatedAt = now
    }

    var isShipped: Bool {
        !deliveries.isEmpty && deliveries.allSatisfy { $0.outcome != nil }
    }

    // MARK: - Tickets

    func activeRun(forTicket id: String) -> QuestRun? {
        runs.first { $0.ticketId == id && $0.status.isActive }
    }

    /// The latest attempt at a ticket's current revision failed or was stopped; only the user restarts it.
    func isParked(_ ticket: QuestTicket) -> Bool {
        guard let last = runs.last(where: { $0.ticketId == ticket.id && $0.ticketRevision == ticket.revision }) else { return false }
        return last.status == .failed || last.status == .cancelled
    }

    func status(of ticket: QuestTicket) -> TicketStatus {
        if ticket.done { return .done }
        if let run = activeRun(forTicket: ticket.id) { return .working(agentId: run.agentId) }
        if let last = runs.last(where: { $0.ticketId == ticket.id && $0.ticketRevision == ticket.revision }) {
            if last.status == .failed { return .failed(last.error ?? "Failed") }
            if last.status == .cancelled { return .stopped }
        }
        let pending = ticket.dependsOn.filter { id in tickets.first { $0.id == id }?.done != true }
        if !pending.isEmpty { return .waitingOnDependencies(pending) }
        if stage == .implementation { return .waitingForRepository }
        return .notStarted
    }

    /// Not done, every dependency done, not parked, and nobody working on it.
    var readyTickets: [QuestTicket] {
        let doneIds = Set(tickets.filter(\.done).map(\.id))
        return tickets.filter { !$0.done && Set($0.dependsOn).isSubset(of: doneIds) && activeRun(forTicket: $0.id) == nil && !isParked($0) }
    }

    /// Ready tickets to start now: tickets in one repository run one at a time, repositories run in parallel.
    var dispatchableTickets: [QuestTicket] {
        var busy = Set(runs.filter { $0.stage == .implementation && $0.status.isActive }.compactMap { run in
            run.ticketId.flatMap { id in tickets.first { $0.id == id }?.repositoryPath }
        })
        var picked: [QuestTicket] = []
        for ticket in readyTickets where !busy.contains(ticket.repositoryPath) {
            picked.append(ticket)
            busy.insert(ticket.repositoryPath)
        }
        return picked
    }

    @discardableResult
    mutating func upsertTicket(id: String?, title: String, body: String, repositoryPath: String, dependsOn: [String], now: Date = Date()) throws -> QuestTicket {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw QuestError.emptyField("title") }
        guard repositoryPaths.contains(repositoryPath) else { throw QuestError.unknownRepository(repositoryPath) }
        let ticketId = id ?? "ticket-\(tickets.count + 1)-\(UUID().uuidString.prefix(6).lowercased())"
        for dependency in dependsOn where dependency == ticketId || !tickets.contains(where: { $0.id == dependency }) {
            throw dependency == ticketId ? QuestError.dependencyCycle : QuestError.unknownTicket(dependency)
        }

        var updated = tickets
        if let index = updated.firstIndex(where: { $0.id == ticketId }) {
            var ticket = updated[index]
            let changed = ticket.title != title || ticket.body != body || ticket.repositoryPath != repositoryPath || ticket.dependsOn != dependsOn
            ticket.title = title
            ticket.body = body
            ticket.repositoryPath = repositoryPath
            ticket.dependsOn = dependsOn
            if changed {
                ticket.revision += 1
                ticket.done = false
            }
            updated[index] = ticket
        } else {
            guard id == nil else { throw QuestError.unknownTicket(ticketId) }
            updated.append(QuestTicket(id: ticketId, revision: 0, title: title, body: body, repositoryPath: repositoryPath, dependsOn: dependsOn, done: false))
        }
        guard !Self.hasCycle(updated) else { throw QuestError.dependencyCycle }
        tickets = updated
        updatedAt = now
        return updated.first { $0.id == ticketId }!
    }

    static func hasCycle(_ tickets: [QuestTicket]) -> Bool {
        let edges = Dictionary(uniqueKeysWithValues: tickets.map { ($0.id, $0.dependsOn) })
        var visiting = Set<String>()
        var visited = Set<String>()
        func visit(_ id: String) -> Bool {
            if visiting.contains(id) { return true }
            if visited.contains(id) { return false }
            visiting.insert(id)
            defer { visiting.remove(id); visited.insert(id) }
            return (edges[id] ?? []).contains(where: visit)
        }
        return tickets.contains { visit($0.id) }
    }
}
