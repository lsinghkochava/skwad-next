import XCTest
@testable import Skwad

@MainActor
final class FakeQuestHost: QuestAgentHost {
    struct Added: Equatable { let id: UUID; let folder: String; let name: String; let agentType: String; let initialPrompt: String; let additionalDirectories: [String] }
    var added: [Added] = []
    var injected: [(text: String, agentId: UUID)] = []
    var focused: [UUID] = []

    func addQuestAgent(folder: String, name: String, agentType: String, initialPrompt: String, additionalDirectories: [String]) -> UUID? {
        let id = UUID()
        added.append(Added(id: id, folder: folder, name: name, agentType: agentType, initialPrompt: initialPrompt, additionalDirectories: additionalDirectories))
        return id
    }

    func injectText(_ text: String, for agentId: UUID) { injected.append((text, agentId)) }
    func focusAgent(_ agentId: UUID) { focused.append(agentId) }
}

final class FakeQuestGit: QuestGit {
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
final class QuestOrchestratorTests: XCTestCase {
    private var directory: URL!
    private var host: FakeQuestHost!
    private var orchestrator: QuestOrchestrator!
    private var git: FakeQuestGit!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("QuestOrchestratorTests-\(UUID().uuidString)")
        host = FakeQuestHost()
        git = FakeQuestGit()
        orchestrator = QuestOrchestrator(store: QuestStore(directory: directory), host: host, git: git)
    }

    private func questInTickets() throws -> (Quest, UUID) {
        let (quest, leadId) = try createQuest()
        try orchestrator.writeArtifact(agentId: leadId, stage: .requirements, content: "# Brief")
        try orchestrator.approve(quest.id)
        return (quest, leadId)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func createQuest() throws -> (Quest, UUID) {
        let quest = try XCTUnwrap(orchestrator.createQuest(description: "CSV export\nOnly admins can export; escape formulas.", workspaceId: UUID(), repositoryPaths: ["/src/api", "/src/web"], agentType: "claude"))
        return (quest, try XCTUnwrap(quest.leadAgentId))
    }

    func testCreatingAQuestStartsALeadInTheFirstRepositoryWithTheShapingPromptAndPersistsIt() throws {
        let (quest, leadId) = try createQuest()

        XCTAssertEqual(host.added.count, 1)
        XCTAssertEqual(host.added[0].folder, "/src/api")
        XCTAssertEqual(host.added[0].additionalDirectories, ["/src/web"], "the lead can read every other quest repository")
        XCTAssertEqual(host.added[0].name, "Quest lead · CSV export")
        XCTAssertTrue(host.added[0].initialPrompt.contains("get-quest-context"))
        XCTAssertTrue(host.added[0].initialPrompt.contains("Stage: Requirements"))
        XCTAssertEqual(quest.runs.map(\.stage), [.requirements])
        XCTAssertEqual(quest.runs.first?.agentId, leadId)
        XCTAssertEqual(orchestrator.activeQuestId, quest.id)
        XCTAssertEqual(QuestStore(directory: directory).loadAll().map(\.id), [quest.id])
    }

    func testTheLeadWritesAndSubmitsTheBriefThenApprovalMovesToTicketsAndBriefsTheLead() throws {
        let (quest, leadId) = try createQuest()

        XCTAssertThrowsError(try orchestrator.submitStage(agentId: leadId, summary: "Brief")) {
            XCTAssertEqual($0 as? QuestError, .stageNotReady(.requirements))
        }
        try orchestrator.writeArtifact(agentId: leadId, stage: .requirements, content: "# Brief\n- [ ] exports CSV")
        try orchestrator.submitStage(agentId: leadId, summary: "Brief ready")
        XCTAssertEqual(orchestrator.quests[0].runs.last?.status, .awaitingApproval)

        try orchestrator.approve(quest.id)

        let updated = orchestrator.quests[0]
        XCTAssertEqual(updated.stage, .tickets)
        XCTAssertEqual(updated.runs.map(\.status), [.completed, .running])
        XCTAssertEqual(host.injected.last?.agentId, leadId)
        XCTAssertTrue(host.injected.last?.text.contains("Stage: Tickets") ?? false)
    }

    func testRequestingChangesSendsTheFeedbackToTheLeadAndReopensItsRun() throws {
        let (quest, leadId) = try createQuest()
        try orchestrator.writeArtifact(agentId: leadId, stage: .requirements, content: "# Brief")
        try orchestrator.submitStage(agentId: leadId, summary: "Brief")

        orchestrator.requestChanges(quest.id, feedback: "  Add an auth requirement  ")

        XCTAssertEqual(orchestrator.quests[0].runs.last?.status, .running)
        XCTAssertTrue(host.injected.last?.text.contains("Add an auth requirement") ?? false)
        orchestrator.requestChanges(quest.id, feedback: "   ")
        XCTAssertEqual(host.injected.count, 1, "blank feedback is not sent")
    }

    func testOnlyTheLeadCanWriteArtifactsAndOnlyForTheCurrentStage() throws {
        let (_, leadId) = try createQuest()
        XCTAssertThrowsError(try orchestrator.writeArtifact(agentId: UUID(), stage: .requirements, content: "x")) {
            XCTAssertEqual($0 as? QuestToolError, .notInQuest)
        }
        XCTAssertThrowsError(try orchestrator.writeArtifact(agentId: leadId, stage: .review, content: "x")) {
            XCTAssertEqual($0 as? QuestToolError, .wrongStage(expected: .review, actual: .requirements))
        }
    }

    func testContextTellsTheLeadItsRoleStageAndInstructions() throws {
        let (quest, leadId) = try createQuest()
        let context = try orchestrator.context(forAgent: leadId)
        XCTAssertEqual(context.questId, quest.id)
        XCTAssertEqual(context.role, "lead")
        XCTAssertEqual(context.stage, .requirements)
        XCTAssertEqual(context.repositories, ["/src/api", "/src/web"])
        XCTAssertTrue(context.instructions.contains("write-quest-artifact"))
    }

    func testQuestsReloadFromDiskAndDeleteRemovesTheFile() throws {
        let (quest, _) = try createQuest()
        let reloaded = QuestOrchestrator(store: QuestStore(directory: directory), host: host)
        XCTAssertEqual(reloaded.quests.map(\.id), [quest.id])
        reloaded.delete(quest.id)
        XCTAssertEqual(QuestStore(directory: directory).loadAll(), [])
    }

    func testNewQuestRepositoriesAreTheWorkspaceAgentFoldersWithoutDuplicatesCompanionsOrShells() {
        let api = Agent(name: "api", folder: "/src/api")
        let apiTwo = Agent(name: "api 2", folder: "/src/api")
        let companion = Agent(name: "helper", folder: "/src/helper", createdBy: api.id, isCompanion: true)
        let shell = Agent(name: "sh", folder: "/src/shell", agentType: "shell")
        let web = Agent(name: "web", folder: "/src/web")
        XCTAssertEqual(NewQuestSheet.repositories(from: [api, apiTwo, companion, shell, web]), ["/src/api", "/src/web"])
    }

    func testTheLeadUpsertsTicketsOnlyDuringTickets() throws {
        let (quest, leadId) = try createQuest()
        XCTAssertThrowsError(try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "Endpoint", body: "", repositoryPath: "/src/api", dependsOn: [])) {
            XCTAssertEqual($0 as? QuestToolError, .wrongStage(expected: .tickets, actual: .requirements))
        }
        try orchestrator.writeArtifact(agentId: leadId, stage: .requirements, content: "# Brief")
        try orchestrator.approve(quest.id)

        let endpoint = try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "Endpoint", body: "Add GET /export", repositoryPath: "/src/api", dependsOn: [])
        try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "Button", body: "", repositoryPath: "/src/web", dependsOn: [endpoint.id])
        XCTAssertEqual(orchestrator.quests[0].tickets.map(\.title), ["Endpoint", "Button"])
        XCTAssertEqual(QuestStore(directory: directory).loadAll().first?.tickets.count, 2, "tickets are persisted")
    }

    func testApprovingTicketsCreatesOneWorktreePerTicketRepositoryOnASharedQuestBranch() throws {
        let (quest, leadId) = try questInTickets()
        try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "A", body: "", repositoryPath: "/src/api", dependsOn: [])
        try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "B", body: "", repositoryPath: "/src/api", dependsOn: [])

        try orchestrator.approve(quest.id)

        let updated = orchestrator.quests[0]
        XCTAssertEqual(updated.stage, .implementation)
        XCTAssertEqual(git.created.map(\.repo), ["/src/api"], "web has no tickets, so no worktree")
        XCTAssertTrue(git.created[0].branch.hasPrefix("quest/csv-export-"))
        XCTAssertEqual(git.created[0].path, "/src/api-\(git.created[0].branch.replacingOccurrences(of: "/", with: "-"))")
        XCTAssertEqual(updated.worktrees, [QuestWorktree(repositoryPath: "/src/api", path: git.created[0].path, branch: git.created[0].branch, baseSha: "base-1")])
    }

    func testAFailedWorktreeKeepsTheQuestInTicketsAndARetryOnlyCreatesWhatIsMissing() throws {
        let (quest, leadId) = try questInTickets()
        try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "A", body: "", repositoryPath: "/src/api", dependsOn: [])
        try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "B", body: "", repositoryPath: "/src/web", dependsOn: [])
        git.failingRepositories = ["/src/web"]

        XCTAssertThrowsError(try orchestrator.approve(quest.id))
        XCTAssertEqual(orchestrator.quests[0].stage, .tickets)
        XCTAssertEqual(orchestrator.quests[0].worktrees.map(\.repositoryPath), ["/src/api"])

        git.failingRepositories = []
        try orchestrator.approve(quest.id)
        XCTAssertEqual(git.created.map(\.repo), ["/src/api", "/src/web"])
        XCTAssertEqual(Set(git.created.map(\.branch)).count, 1, "the retry reuses the quest branch")
        XCTAssertEqual(orchestrator.quests[0].stage, .implementation)
    }

    func testBranchNamesAreSlugifiedAndBounded() {
        XCTAssertEqual(QuestNaming.branch(for: "Add CSV export!! to /reports", suffix: "ab12"), "quest/add-csv-export-to-reports-ab12")
        XCTAssertEqual(QuestNaming.branch(for: String(repeating: "x", count: 80), suffix: "ab12"), "quest/\(String(repeating: "x", count: 40))-ab12")
    }

    func testTheTitleIsTheDescriptionsFirstLineAndTheLeadSeesTheFullDescription() throws {
        let (quest, _) = try createQuest()
        XCTAssertEqual(quest.title, "CSV export")
        XCTAssertEqual(quest.details, "CSV export\nOnly admins can export; escape formulas.")
        XCTAssertTrue(host.added[0].initialPrompt.contains("Only admins can export; escape formulas."))
        XCTAssertEqual(QuestOrchestrator.title(fromDescription: "  \n\n  Short  "), "Short")
        XCTAssertEqual(QuestOrchestrator.title(fromDescription: String(repeating: "a", count: 80)).count, 60)
        XCTAssertNil(orchestrator.createQuest(description: "   ", workspaceId: UUID(), repositoryPaths: ["/src/api"], agentType: "claude"))
    }
}
