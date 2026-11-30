import Foundation

enum MissionStage: String, Codable, CaseIterable {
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

    var next: MissionStage? {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self), index + 1 < all.count else { return nil }
        return all[index + 1]
    }
}

struct MissionTicket: Codable, Identifiable, Equatable {
    let id: String
    /// Bumped whenever the content changes; a revised ticket must be implemented again.
    var revision: Int
    var title: String
    var body: String
    var repositoryPath: String
    var dependsOn: [String]
    var done: Bool
}

struct TicketEvidence: Codable, Equatable {
    var changes: String
    var tests: String
    var commits: [String]
}

enum MissionRunStatus: String, Codable {
    case running, awaitingApproval, completed, failed, cancelled

    var isActive: Bool { self == .running || self == .awaitingApproval }
}

struct MissionRun: Codable, Identifiable, Equatable {
    let id: String
    let stage: MissionStage
    let agentId: UUID
    var ticketId: String?
    var ticketRevision: Int?
    var status: MissionRunStatus
    var summary: String?
    var error: String?
    var evidence: TicketEvidence?
    /// A stalled worker gets one reminder before its run fails.
    var nudged: Bool
    let startedAt: Date
    var updatedAt: Date
}

enum FindingPriority: String, Codable, CaseIterable { case p0, p1, p2, p3 }
enum FindingState: String, Codable { case open, skipped, fixing, fixed }

struct MissionFinding: Codable, Identifiable, Equatable {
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
}

struct MissionWorktree: Codable, Equatable {
    let repositoryPath: String
    let path: String
    let branch: String
    /// Commit the worktree branched from; ticket commits are verified against it.
    let baseSha: String
}

struct MissionDelivery: Codable, Equatable {
    let repositoryPath: String
    var merged: Bool
    var mergedAt: Date?
}

enum MissionError: LocalizedError, Equatable {
    case stageNotReady(MissionStage)
    case unknownRepository(String)
    case unknownTicket(String)
    case dependencyCycle
    case emptyField(String)
    case worktreeFailed(repository: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .stageNotReady(let stage): return "\(stage.title) is not ready to approve yet."
        case .unknownRepository(let path): return "\(path) is not one of this mission's repositories."
        case .unknownTicket(let id): return "Unknown ticket \(id)."
        case .dependencyCycle: return "These dependencies would create a cycle."
        case .emptyField(let name): return "\(name) cannot be empty."
        case .worktreeFailed(let repository, let reason): return "Could not create a worktree for \(repository): \(reason)"
        }
    }
}

struct Mission: Codable, Identifiable, Equatable {
    let id: UUID
    let workspaceId: UUID
    var title: String
    var stage: MissionStage
    var completed: Bool
    var repositoryPaths: [String]
    var leadAgentId: UUID?
    var requirements: String
    var reviewSummary: String
    var tickets: [MissionTicket]
    var runs: [MissionRun]
    var findings: [MissionFinding]
    var worktrees: [MissionWorktree]
    var deliveries: [MissionDelivery]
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

    func isReady(_ stage: MissionStage) -> Bool {
        switch stage {
        case .requirements:
            return !requirements.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .tickets:
            return !tickets.isEmpty && tickets.allSatisfy { !$0.title.isEmpty && repositoryPaths.contains($0.repositoryPath) }
        case .implementation:
            return !tickets.isEmpty && tickets.allSatisfy(\.done)
        case .review:
            return !reviewSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !findings.contains { $0.state == .fixing }
        case .ship:
            return false
        }
    }

    mutating func advance(now: Date = Date()) throws {
        guard isReady(stage), let next = stage.next else { throw MissionError.stageNotReady(stage) }
        stage = next
        if next == .ship {
            deliveries = worktrees.map { MissionDelivery(repositoryPath: $0.repositoryPath, merged: false, mergedAt: nil) }
        }
        updatedAt = now
    }

    var isShipped: Bool {
        !deliveries.isEmpty && deliveries.allSatisfy(\.merged)
    }

    // MARK: - Tickets

    func activeRun(forTicket id: String) -> MissionRun? {
        runs.first { $0.ticketId == id && $0.status.isActive }
    }

    /// Not done, every dependency done, and nobody working on it.
    var readyTickets: [MissionTicket] {
        let doneIds = Set(tickets.filter(\.done).map(\.id))
        return tickets.filter { !$0.done && Set($0.dependsOn).isSubset(of: doneIds) && activeRun(forTicket: $0.id) == nil }
    }

    /// Ready tickets to start now: tickets in one repository run one at a time, repositories run in parallel.
    var dispatchableTickets: [MissionTicket] {
        var busy = Set(runs.filter { $0.stage == .implementation && $0.status.isActive }.compactMap { run in
            run.ticketId.flatMap { id in tickets.first { $0.id == id }?.repositoryPath }
        })
        var picked: [MissionTicket] = []
        for ticket in readyTickets where !busy.contains(ticket.repositoryPath) {
            picked.append(ticket)
            busy.insert(ticket.repositoryPath)
        }
        return picked
    }

    @discardableResult
    mutating func upsertTicket(id: String?, title: String, body: String, repositoryPath: String, dependsOn: [String], now: Date = Date()) throws -> MissionTicket {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw MissionError.emptyField("title") }
        guard repositoryPaths.contains(repositoryPath) else { throw MissionError.unknownRepository(repositoryPath) }
        let ticketId = id ?? "ticket-\(tickets.count + 1)-\(UUID().uuidString.prefix(6).lowercased())"
        for dependency in dependsOn where dependency == ticketId || !tickets.contains(where: { $0.id == dependency }) {
            throw dependency == ticketId ? MissionError.dependencyCycle : MissionError.unknownTicket(dependency)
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
            guard id == nil else { throw MissionError.unknownTicket(ticketId) }
            updated.append(MissionTicket(id: ticketId, revision: 0, title: title, body: body, repositoryPath: repositoryPath, dependsOn: dependsOn, done: false))
        }
        guard !Self.hasCycle(updated) else { throw MissionError.dependencyCycle }
        tickets = updated
        updatedAt = now
        return updated.first { $0.id == ticketId }!
    }

    static func hasCycle(_ tickets: [MissionTicket]) -> Bool {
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
