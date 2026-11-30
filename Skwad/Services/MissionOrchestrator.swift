import Foundation
import Observation
import os

/// The agent operations a mission needs, so the orchestrator can be tested without terminals.
@MainActor
protocol MissionAgentHost: AnyObject {
    func addMissionAgent(folder: String, name: String, agentType: String, initialPrompt: String) -> UUID?
    func injectText(_ text: String, for agentId: UUID)
    func focusAgent(_ agentId: UUID)
}

/// What get-mission-context returns to an agent.
struct MissionContext: Codable, Equatable {
    let missionId: UUID
    let title: String
    let stage: MissionStage
    let role: String
    let repositories: [String]
    let instructions: String
    let requirements: String
    let tickets: [MissionTicket]
    let worktrees: [MissionWorktree]
    let reviewSummary: String
}

enum MissionToolError: LocalizedError, Equatable {
    case notInMission
    case notLead
    case wrongStage(expected: MissionStage, actual: MissionStage)

    var errorDescription: String? {
        switch self {
        case .notInMission: return "This agent is not part of a mission."
        case .notLead: return "Only the mission lead can do this."
        case .wrongStage(let expected, let actual): return "This is only allowed during \(expected.title); the mission is in \(actual.title)."
        }
    }
}

@Observable
@MainActor
final class MissionOrchestrator {
    @ObservationIgnored private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.kochava.skwad", category: "Missions")

    private(set) var missions: [Mission]
    var activeMissionId: UUID?

    private let store: MissionStore
    private weak var host: MissionAgentHost?
    @ObservationIgnored private let git: MissionGit
    private let now: () -> Date

    init(store: MissionStore = MissionStore(), host: MissionAgentHost?, git: MissionGit = LiveMissionGit(), now: @escaping () -> Date = Date.init) {
        self.store = store
        self.host = host
        self.git = git
        self.now = now
        self.missions = store.loadAll()
    }

    func attach(host: MissionAgentHost) {
        self.host = host
    }

    var activeMission: Mission? {
        activeMissionId.flatMap { id in missions.first { $0.id == id } }
    }

    func missions(inWorkspace workspaceId: UUID) -> [Mission] {
        missions.filter { $0.workspaceId == workspaceId }
    }

    func mission(forAgent agentId: UUID) -> Mission? {
        missions.first { $0.leadAgentId == agentId || $0.runs.contains { $0.agentId == agentId } }
    }

    // MARK: - User actions

    @discardableResult
    func createMission(title: String, workspaceId: UUID, repositoryPaths: [String], agentType: String) -> Mission? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let leadFolder = repositoryPaths.first else { return nil }
        var mission = Mission(workspaceId: workspaceId, title: title, repositoryPaths: repositoryPaths, now: now())
        guard let leadId = host?.addMissionAgent(folder: leadFolder, name: "Mission lead · \(title)", agentType: agentType, initialPrompt: MissionPrompts.leadKickoff(mission)) else { return nil }
        mission.leadAgentId = leadId
        mission.runs.append(newRun(stage: .requirements, agentId: leadId))
        commit(mission)
        activeMissionId = mission.id
        return mission
    }

    func approve(_ missionId: UUID) throws {
        guard var mission = missions.first(where: { $0.id == missionId }) else { return }
        let finished = mission.stage
        guard mission.isReady(finished) else { throw MissionError.stageNotReady(finished) }
        if finished == .tickets {
            try provisionWorktrees(&mission)
        }
        try mission.advance(now: now())
        finishRuns(in: &mission, stage: finished, status: .completed)
        if let leadId = mission.leadAgentId, [.tickets, .review].contains(mission.stage) {
            mission.runs.append(newRun(stage: mission.stage, agentId: leadId))
            host?.injectText(MissionPrompts.stageStarted(mission.stage, mission: mission), for: leadId)
        }
        commit(mission)
    }

    func requestChanges(_ missionId: UUID, feedback: String) {
        let feedback = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !feedback.isEmpty, var mission = missions.first(where: { $0.id == missionId }), let leadId = mission.leadAgentId else { return }
        if let index = mission.runs.lastIndex(where: { $0.stage == mission.stage && $0.agentId == leadId }) {
            mission.runs[index].status = .running
            mission.runs[index].updatedAt = now()
        }
        host?.injectText(MissionPrompts.changesRequested(mission.stage, feedback: feedback), for: leadId)
        commit(mission)
    }

    func delete(_ missionId: UUID) {
        missions.removeAll { $0.id == missionId }
        try? store.delete(missionId)
        if activeMissionId == missionId { activeMissionId = nil }
    }

    func openLead(of missionId: UUID) {
        guard let leadId = missions.first(where: { $0.id == missionId })?.leadAgentId else { return }
        activeMissionId = nil
        host?.focusAgent(leadId)
    }

    // MARK: - Agent tools

    func context(forAgent agentId: UUID) throws -> MissionContext {
        guard let mission = mission(forAgent: agentId) else { throw MissionToolError.notInMission }
        return MissionContext(
            missionId: mission.id,
            title: mission.title,
            stage: mission.stage,
            role: mission.leadAgentId == agentId ? "lead" : "worker",
            repositories: mission.repositoryPaths,
            instructions: MissionPrompts.stageInstructions(mission.stage),
            requirements: mission.requirements,
            tickets: mission.tickets,
            worktrees: mission.worktrees,
            reviewSummary: mission.reviewSummary
        )
    }

    func writeArtifact(agentId: UUID, stage: MissionStage, content: String) throws {
        var mission = try leadMission(agentId)
        guard mission.stage == stage, stage == .requirements || stage == .review else {
            throw MissionToolError.wrongStage(expected: stage, actual: mission.stage)
        }
        if stage == .requirements { mission.requirements = content } else { mission.reviewSummary = content }
        mission.updatedAt = now()
        commit(mission)
    }

    @discardableResult
    func upsertTicket(agentId: UUID, ticketId: String?, title: String, body: String, repositoryPath: String, dependsOn: [String]) throws -> MissionTicket {
        var mission = try leadMission(agentId)
        guard mission.stage == .tickets else { throw MissionToolError.wrongStage(expected: .tickets, actual: mission.stage) }
        let ticket = try mission.upsertTicket(id: ticketId, title: title, body: body, repositoryPath: repositoryPath, dependsOn: dependsOn, now: now())
        commit(mission)
        return ticket
    }

    func submitStage(agentId: UUID, summary: String) throws {
        var mission = try leadMission(agentId)
        guard mission.isReady(mission.stage) else { throw MissionError.stageNotReady(mission.stage) }
        if let index = mission.runs.lastIndex(where: { $0.stage == mission.stage && $0.agentId == agentId }) {
            mission.runs[index].status = .awaitingApproval
            mission.runs[index].summary = summary
            mission.runs[index].updatedAt = now()
        }
        commit(mission)
    }

    // MARK: - Helpers

    /// One worktree per repository that has tickets. Progress is saved as it goes, so a retry only creates what is missing.
    private func provisionWorktrees(_ mission: inout Mission) throws {
        let repositories = mission.tickets.map(\.repositoryPath).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let branch = mission.worktrees.first?.branch ?? MissionNaming.branch(for: mission.title)
        for repository in repositories where !mission.worktrees.contains(where: { $0.repositoryPath == repository }) {
            let path = GitWorktreeManager.shared.suggestedWorktreePath(repoPath: repository, branchName: branch)
            do {
                let base = try git.createWorktree(repoPath: repository, branch: branch, path: path)
                mission.worktrees.append(MissionWorktree(repositoryPath: repository, path: path, branch: branch, baseSha: base))
                commit(mission)
            } catch {
                throw MissionError.worktreeFailed(repository: repository, reason: error.localizedDescription)
            }
        }
    }

    private func leadMission(_ agentId: UUID) throws -> Mission {
        guard let mission = mission(forAgent: agentId) else { throw MissionToolError.notInMission }
        guard mission.leadAgentId == agentId else { throw MissionToolError.notLead }
        return mission
    }

    private func newRun(stage: MissionStage, agentId: UUID, ticket: MissionTicket? = nil) -> MissionRun {
        MissionRun(id: "run-\(UUID().uuidString.prefix(8).lowercased())", stage: stage, agentId: agentId, ticketId: ticket?.id, ticketRevision: ticket?.revision,
                   status: .running, summary: nil, error: nil, evidence: nil, nudged: false, startedAt: now(), updatedAt: now())
    }

    private func finishRuns(in mission: inout Mission, stage: MissionStage, status: MissionRunStatus) {
        for index in mission.runs.indices where mission.runs[index].stage == stage && mission.runs[index].status.isActive {
            mission.runs[index].status = status
            mission.runs[index].updatedAt = now()
        }
    }

    private func commit(_ mission: Mission) {
        if let index = missions.firstIndex(where: { $0.id == mission.id }) {
            missions[index] = mission
        } else {
            missions.append(mission)
        }
        do {
            try store.save(mission)
        } catch {
            Self.logger.error("Failed to save mission \(mission.id): \(error.localizedDescription)")
        }
    }
}
