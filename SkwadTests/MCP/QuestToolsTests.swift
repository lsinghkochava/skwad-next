import XCTest
@testable import Skwad

final class RecordingQuestPort: QuestToolPort, @unchecked Sendable {
    var calls: [String] = []
    var failure: Error?
    let context: QuestContext

    init(context: QuestContext) { self.context = context }

    func context(agentId: UUID) async throws -> QuestContext {
        calls.append("context \(agentId)")
        if let failure { throw failure }
        return context
    }

    func writeArtifact(agentId: UUID, stage: QuestStage, content: String) async throws {
        calls.append("write \(agentId) \(stage.rawValue) \(content)")
        if let failure { throw failure }
    }

    func submitStage(agentId: UUID, summary: String) async throws {
        calls.append("submit \(agentId) \(summary)")
        if let failure { throw failure }
    }

    func upsertTicket(agentId: UUID, ticketId: String?, title: String, body: String, repositoryPath: String, dependsOn: [String]) async throws -> QuestTicket {
        calls.append("ticket \(agentId) \(ticketId ?? "new") \(title) \(repositoryPath) \(dependsOn)")
        if let failure { throw failure }
        return QuestTicket(id: ticketId ?? "ticket-1", revision: 0, title: title, body: body, repositoryPath: repositoryPath, dependsOn: dependsOn, done: false)
    }

    func completeTicket(agentId: UUID, ticketId: String, summary: String, changes: String, tests: String) async throws -> TicketEvidence {
        calls.append("complete \(agentId) \(ticketId) \(summary) | \(changes) | \(tests)")
        if let failure { throw failure }
        return TicketEvidence(changes: changes, tests: tests, commits: ["c1", "c2"])
    }

    func reportBlocker(agentId: UUID, message: String) async throws {
        calls.append("blocker \(agentId) \(message)")
    }

    func reportFinding(agentId: UUID, priority: FindingPriority, title: String, body: String, repositoryPath: String, file: String?, line: Int?) async throws -> QuestFinding {
        calls.append("finding \(priority.rawValue) \(title) \(repositoryPath) \(file ?? "-"):\(line.map(String.init) ?? "-")")
        return QuestFinding(id: "f1", priority: priority, title: title, body: body, repositoryPath: repositoryPath, file: file, line: line, selected: true, state: .open, evidence: nil)
    }

    func markFindingFixed(agentId: UUID, findingId: String, evidence: String) async throws {
        calls.append("fixed \(findingId) \(evidence)")
    }

    func noteMessage(from sender: UUID, to recipient: UUID) async {}
}

final class QuestToolsTests: XCTestCase {
    private var coordinator: AgentCoordinator!
    private var handler: MCPToolHandler!
    private var port: RecordingQuestPort!
    private var agent: Agent!

    override func setUp() async throws {
        coordinator = AgentCoordinator.shared
        agent = Agent(name: "Lead", folder: "/src/api")
        await coordinator.setAgentDataProvider(MockAgentDataProvider(agents: [agent], workspaces: [Workspace(name: "Test", agentIds: [agent.id])]))
        port = RecordingQuestPort(context: QuestContext(questId: UUID(), title: "CSV export", stage: .requirements, role: "lead", repositories: ["/src/api"],
                                                            instructions: "Interview the user", requirements: "", tickets: [], assignedTicket: nil, worktrees: [], reviewSummary: ""))
        await coordinator.setQuestPort(port)
        handler = MCPToolHandler(mcpService: coordinator)
    }

    override func tearDown() async throws {
        await coordinator.setQuestPort(nil)
    }

    func testQuestToolsAreListedWithTheirRequiredArguments() async {
        let tools = await handler.listTools()
        let write = tools.first { $0.name == "write-quest-artifact" }
        XCTAssertEqual(Set(write?.inputSchema.required ?? []), ["agentId", "stage", "content"])
        XCTAssertEqual(write?.inputSchema.properties["stage"]?.enumValues, ["requirements", "review"])
        XCTAssertTrue(tools.contains { $0.name == "get-quest-context" })
        XCTAssertTrue(tools.contains { $0.name == "submit-quest-stage" })
    }

    func testEachToolPassesItsArgumentsToTheQuestPortForTheResolvedAgent() async {
        let context = await handler.callTool(name: "get-quest-context", arguments: ["agentId": agent.id.uuidString])
        XCTAssertEqual(context.isError, false)
        XCTAssertTrue(context.content.first?.text.contains("CSV export") ?? false)

        let write = await handler.callTool(name: "write-quest-artifact", arguments: ["agentId": agent.id.uuidString, "stage": "requirements", "content": "# Brief"])
        XCTAssertEqual(write.isError, false)
        let submit = await handler.callTool(name: "submit-quest-stage", arguments: ["agentId": "Lead", "summary": "Ready"])
        XCTAssertEqual(submit.isError, false)

        XCTAssertEqual(port.calls, ["context \(agent.id)", "write \(agent.id) requirements # Brief", "submit \(agent.id) Ready"])
    }

    func testRejectsBadArgumentsAndSurfacesOrchestratorErrors() async {
        let badStage = await handler.callTool(name: "write-quest-artifact", arguments: ["agentId": agent.id.uuidString, "stage": "ship", "content": "x"])
        XCTAssertEqual(badStage.isError, true)
        let unknownAgent = await handler.callTool(name: "get-quest-context", arguments: ["agentId": UUID().uuidString])
        XCTAssertEqual(unknownAgent.isError, true)

        port.failure = QuestToolError.notLead
        let notLead = await handler.callTool(name: "submit-quest-stage", arguments: ["agentId": agent.id.uuidString, "summary": "x"])
        XCTAssertEqual(notLead.isError, true)
        XCTAssertEqual(notLead.content.first?.text, "Only the quest lead can do this.")
        XCTAssertEqual(port.calls.count, 1, "bad arguments never reach the port")
    }

    func testUpsertTicketPassesDependenciesAsAnArrayAndTreatsAnEmptyTicketIdAsNew() async {
        let result = await handler.callTool(name: "upsert-quest-ticket", arguments: [
            "agentId": agent.id.uuidString, "ticketId": "", "title": "Button", "body": "Wire it", "repositoryPath": "/src/web", "dependsOn": ["ticket-1", 7],
        ])
        XCTAssertEqual(result.isError, false)
        XCTAssertEqual(port.calls, ["ticket \(agent.id) new Button /src/web [\"ticket-1\"]"])
        XCTAssertTrue(result.content.first?.text.contains("\"repositoryPath\" : \"\\/src\\/web\"") ?? false)
    }

    func testCompleteTicketAndBlockerReachThePort() async {
        let done = await handler.callTool(name: "complete-quest-ticket", arguments: [
            "agentId": agent.id.uuidString, "ticketId": "t1", "summary": "Done", "changes": "a.swift", "tests": "make test ok",
        ])
        XCTAssertEqual(done.isError, false)
        XCTAssertTrue(done.content.first?.text.contains("2 commit(s)") ?? false)
        let blocked = await handler.callTool(name: "report-quest-blocker", arguments: ["agentId": agent.id.uuidString, "message": "Need an API key"])
        XCTAssertEqual(blocked.isError, false)
        XCTAssertEqual(port.calls, ["complete \(agent.id) t1 Done | a.swift | make test ok", "blocker \(agent.id) Need an API key"])
    }

    func testFindingToolsParsePriorityAndOptionalLocation() async {
        let reported = await handler.callTool(name: "report-quest-finding", arguments: [
            "agentId": agent.id.uuidString, "priority": "p0", "title": "Escape", "body": "b", "repositoryPath": "/src/api", "file": "export.go", "line": 42,
        ])
        XCTAssertEqual(reported.isError, false)
        let badPriority = await handler.callTool(name: "report-quest-finding", arguments: ["agentId": agent.id.uuidString, "priority": "urgent", "title": "x", "body": "", "repositoryPath": "/src/api"])
        XCTAssertEqual(badPriority.isError, true)
        let fixed = await handler.callTool(name: "update-quest-finding", arguments: ["agentId": agent.id.uuidString, "findingId": "f1", "status": "fixed", "evidence": "tests pass"])
        XCTAssertEqual(fixed.isError, false)
        let wrongStatus = await handler.callTool(name: "update-quest-finding", arguments: ["agentId": agent.id.uuidString, "findingId": "f1", "status": "skipped", "evidence": ""])
        XCTAssertEqual(wrongStatus.isError, true)
        XCTAssertEqual(port.calls, ["finding p0 Escape /src/api export.go:42", "fixed f1 tests pass"])
    }
}
