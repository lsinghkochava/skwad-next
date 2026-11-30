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
                                                            instructions: "Interview the user", requirements: "", tickets: [], worktrees: [], reviewSummary: ""))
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
}
