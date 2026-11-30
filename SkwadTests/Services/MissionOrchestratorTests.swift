import XCTest
@testable import Skwad

@MainActor
final class FakeMissionHost: MissionAgentHost {
    struct Added: Equatable { let id: UUID; let folder: String; let name: String; let agentType: String; let initialPrompt: String }
    var added: [Added] = []
    var injected: [(text: String, agentId: UUID)] = []
    var focused: [UUID] = []

    func addMissionAgent(folder: String, name: String, agentType: String, initialPrompt: String) -> UUID? {
        let id = UUID()
        added.append(Added(id: id, folder: folder, name: name, agentType: agentType, initialPrompt: initialPrompt))
        return id
    }

    func injectText(_ text: String, for agentId: UUID) { injected.append((text, agentId)) }
    func focusAgent(_ agentId: UUID) { focused.append(agentId) }
}

final class FakeMissionGit: MissionGit {
    var created: [(repo: String, branch: String, path: String)] = []
    var failingRepositories: Set<String> = []

    func createWorktree(repoPath: String, branch: String, path: String) throws -> String {
        if failingRepositories.contains(repoPath) { throw GitError.commandFailed(command: "git worktree add", message: "branch exists", exitCode: 128) }
        created.append((repoPath, branch, path))
        return "base-\(created.count)"
    }

    func commits(in path: String, since base: String) -> [String] { [] }
}

@MainActor
final class MissionOrchestratorTests: XCTestCase {
    private var directory: URL!
    private var host: FakeMissionHost!
    private var orchestrator: MissionOrchestrator!
    private var git: FakeMissionGit!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("MissionOrchestratorTests-\(UUID().uuidString)")
        host = FakeMissionHost()
        git = FakeMissionGit()
        orchestrator = MissionOrchestrator(store: MissionStore(directory: directory), host: host, git: git)
    }

    private func missionInTickets() throws -> (Mission, UUID) {
        let (mission, leadId) = try createMission()
        try orchestrator.writeArtifact(agentId: leadId, stage: .requirements, content: "# Brief")
        try orchestrator.approve(mission.id)
        return (mission, leadId)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func createMission() throws -> (Mission, UUID) {
        let mission = try XCTUnwrap(orchestrator.createMission(title: "CSV export", workspaceId: UUID(), repositoryPaths: ["/src/api", "/src/web"], agentType: "claude"))
        return (mission, try XCTUnwrap(mission.leadAgentId))
    }

    func testCreatingAMissionStartsALeadInTheFirstRepositoryWithTheShapingPromptAndPersistsIt() throws {
        let (mission, leadId) = try createMission()

        XCTAssertEqual(host.added.count, 1)
        XCTAssertEqual(host.added[0].folder, "/src/api")
        XCTAssertEqual(host.added[0].name, "Mission lead · CSV export")
        XCTAssertTrue(host.added[0].initialPrompt.contains("get-mission-context"))
        XCTAssertTrue(host.added[0].initialPrompt.contains("Stage: Requirements"))
        XCTAssertEqual(mission.runs.map(\.stage), [.requirements])
        XCTAssertEqual(mission.runs.first?.agentId, leadId)
        XCTAssertEqual(orchestrator.activeMissionId, mission.id)
        XCTAssertEqual(MissionStore(directory: directory).loadAll().map(\.id), [mission.id])
    }

    func testTheLeadWritesAndSubmitsTheBriefThenApprovalMovesToTicketsAndBriefsTheLead() throws {
        let (mission, leadId) = try createMission()

        XCTAssertThrowsError(try orchestrator.submitStage(agentId: leadId, summary: "Brief")) {
            XCTAssertEqual($0 as? MissionError, .stageNotReady(.requirements))
        }
        try orchestrator.writeArtifact(agentId: leadId, stage: .requirements, content: "# Brief\n- [ ] exports CSV")
        try orchestrator.submitStage(agentId: leadId, summary: "Brief ready")
        XCTAssertEqual(orchestrator.missions[0].runs.last?.status, .awaitingApproval)

        try orchestrator.approve(mission.id)

        let updated = orchestrator.missions[0]
        XCTAssertEqual(updated.stage, .tickets)
        XCTAssertEqual(updated.runs.map(\.status), [.completed, .running])
        XCTAssertEqual(host.injected.last?.agentId, leadId)
        XCTAssertTrue(host.injected.last?.text.contains("Stage: Tickets") ?? false)
    }

    func testRequestingChangesSendsTheFeedbackToTheLeadAndReopensItsRun() throws {
        let (mission, leadId) = try createMission()
        try orchestrator.writeArtifact(agentId: leadId, stage: .requirements, content: "# Brief")
        try orchestrator.submitStage(agentId: leadId, summary: "Brief")

        orchestrator.requestChanges(mission.id, feedback: "  Add an auth requirement  ")

        XCTAssertEqual(orchestrator.missions[0].runs.last?.status, .running)
        XCTAssertTrue(host.injected.last?.text.contains("Add an auth requirement") ?? false)
        orchestrator.requestChanges(mission.id, feedback: "   ")
        XCTAssertEqual(host.injected.count, 1, "blank feedback is not sent")
    }

    func testOnlyTheLeadCanWriteArtifactsAndOnlyForTheCurrentStage() throws {
        let (_, leadId) = try createMission()
        XCTAssertThrowsError(try orchestrator.writeArtifact(agentId: UUID(), stage: .requirements, content: "x")) {
            XCTAssertEqual($0 as? MissionToolError, .notInMission)
        }
        XCTAssertThrowsError(try orchestrator.writeArtifact(agentId: leadId, stage: .review, content: "x")) {
            XCTAssertEqual($0 as? MissionToolError, .wrongStage(expected: .review, actual: .requirements))
        }
    }

    func testContextTellsTheLeadItsRoleStageAndInstructions() throws {
        let (mission, leadId) = try createMission()
        let context = try orchestrator.context(forAgent: leadId)
        XCTAssertEqual(context.missionId, mission.id)
        XCTAssertEqual(context.role, "lead")
        XCTAssertEqual(context.stage, .requirements)
        XCTAssertEqual(context.repositories, ["/src/api", "/src/web"])
        XCTAssertTrue(context.instructions.contains("write-mission-artifact"))
    }

    func testMissionsReloadFromDiskAndDeleteRemovesTheFile() throws {
        let (mission, _) = try createMission()
        let reloaded = MissionOrchestrator(store: MissionStore(directory: directory), host: host)
        XCTAssertEqual(reloaded.missions.map(\.id), [mission.id])
        reloaded.delete(mission.id)
        XCTAssertEqual(MissionStore(directory: directory).loadAll(), [])
    }

    func testNewMissionRepositoriesAreTheWorkspaceAgentFoldersWithoutDuplicatesCompanionsOrShells() {
        let api = Agent(name: "api", folder: "/src/api")
        let apiTwo = Agent(name: "api 2", folder: "/src/api")
        let companion = Agent(name: "helper", folder: "/src/helper", createdBy: api.id, isCompanion: true)
        let shell = Agent(name: "sh", folder: "/src/shell", agentType: "shell")
        let web = Agent(name: "web", folder: "/src/web")
        XCTAssertEqual(NewMissionSheet.repositories(from: [api, apiTwo, companion, shell, web]), ["/src/api", "/src/web"])
    }

    func testTheLeadUpsertsTicketsOnlyDuringTickets() throws {
        let (mission, leadId) = try createMission()
        XCTAssertThrowsError(try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "Endpoint", body: "", repositoryPath: "/src/api", dependsOn: [])) {
            XCTAssertEqual($0 as? MissionToolError, .wrongStage(expected: .tickets, actual: .requirements))
        }
        try orchestrator.writeArtifact(agentId: leadId, stage: .requirements, content: "# Brief")
        try orchestrator.approve(mission.id)

        let endpoint = try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "Endpoint", body: "Add GET /export", repositoryPath: "/src/api", dependsOn: [])
        try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "Button", body: "", repositoryPath: "/src/web", dependsOn: [endpoint.id])
        XCTAssertEqual(orchestrator.missions[0].tickets.map(\.title), ["Endpoint", "Button"])
        XCTAssertEqual(MissionStore(directory: directory).loadAll().first?.tickets.count, 2, "tickets are persisted")
    }

    func testApprovingTicketsCreatesOneWorktreePerTicketRepositoryOnASharedMissionBranch() throws {
        let (mission, leadId) = try missionInTickets()
        try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "A", body: "", repositoryPath: "/src/api", dependsOn: [])
        try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "B", body: "", repositoryPath: "/src/api", dependsOn: [])

        try orchestrator.approve(mission.id)

        let updated = orchestrator.missions[0]
        XCTAssertEqual(updated.stage, .implementation)
        XCTAssertEqual(git.created.map(\.repo), ["/src/api"], "web has no tickets, so no worktree")
        XCTAssertTrue(git.created[0].branch.hasPrefix("mission/csv-export-"))
        XCTAssertEqual(git.created[0].path, "/src/api-\(git.created[0].branch.replacingOccurrences(of: "/", with: "-"))")
        XCTAssertEqual(updated.worktrees, [MissionWorktree(repositoryPath: "/src/api", path: git.created[0].path, branch: git.created[0].branch, baseSha: "base-1")])
    }

    func testAFailedWorktreeKeepsTheMissionInTicketsAndARetryOnlyCreatesWhatIsMissing() throws {
        let (mission, leadId) = try missionInTickets()
        try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "A", body: "", repositoryPath: "/src/api", dependsOn: [])
        try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "B", body: "", repositoryPath: "/src/web", dependsOn: [])
        git.failingRepositories = ["/src/web"]

        XCTAssertThrowsError(try orchestrator.approve(mission.id))
        XCTAssertEqual(orchestrator.missions[0].stage, .tickets)
        XCTAssertEqual(orchestrator.missions[0].worktrees.map(\.repositoryPath), ["/src/api"])

        git.failingRepositories = []
        try orchestrator.approve(mission.id)
        XCTAssertEqual(git.created.map(\.repo), ["/src/api", "/src/web"])
        XCTAssertEqual(Set(git.created.map(\.branch)).count, 1, "the retry reuses the mission branch")
        XCTAssertEqual(orchestrator.missions[0].stage, .implementation)
    }

    func testBranchNamesAreSlugifiedAndBounded() {
        XCTAssertEqual(MissionNaming.branch(for: "Add CSV export!! to /reports", suffix: "ab12"), "mission/add-csv-export-to-reports-ab12")
        XCTAssertEqual(MissionNaming.branch(for: String(repeating: "x", count: 80), suffix: "ab12"), "mission/\(String(repeating: "x", count: 40))-ab12")
    }
}
