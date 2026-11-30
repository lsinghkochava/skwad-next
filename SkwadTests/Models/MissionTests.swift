import XCTest
@testable import Skwad

final class MissionTests: XCTestCase {
    private let api = "/src/api"
    private let web = "/src/web"

    private func mission() -> Mission {
        Mission(workspaceId: UUID(), title: "CSV export", repositoryPaths: [api, web])
    }

    private func run(_ ticket: MissionTicket, status: MissionRunStatus = .running) -> MissionRun {
        MissionRun(id: UUID().uuidString, stage: .implementation, agentId: UUID(), ticketId: ticket.id, ticketRevision: ticket.revision,
                   status: status, summary: nil, error: nil, evidence: nil, nudged: false, startedAt: Date(), updatedAt: Date())
    }

    func testAdvancesOnlyWhenTheCurrentStageIsReady() throws {
        var m = mission()
        XCTAssertThrowsError(try m.advance()) { XCTAssertEqual($0 as? MissionError, .stageNotReady(.requirements)) }
        m.requirements = "# Brief"
        try m.advance()
        XCTAssertEqual(m.stage, .tickets)
        XCTAssertThrowsError(try m.advance())
        try m.upsertTicket(id: nil, title: "API endpoint", body: "", repositoryPath: api, dependsOn: [])
        try m.advance()
        XCTAssertEqual(m.stage, .implementation)
    }

    func testShipStartsWithOnePendingDeliveryPerWorktreeAndCompletesWhenAllMerge() throws {
        var m = mission()
        m.stage = .review
        m.reviewSummary = "Looks good"
        m.worktrees = [MissionWorktree(repositoryPath: api, path: "/wt/api", branch: "mission/csv", baseSha: "abc")]
        try m.advance()
        XCTAssertEqual(m.stage, .ship)
        XCTAssertEqual(m.deliveries, [MissionDelivery(repositoryPath: api, merged: false, mergedAt: nil)])
        XCTAssertFalse(m.isShipped)
        m.deliveries[0].merged = true
        XCTAssertTrue(m.isShipped)
    }

    func testReviewIsNotReadyWhileAFindingIsBeingFixed() {
        var m = mission()
        m.reviewSummary = "Two issues"
        m.findings = [MissionFinding(id: "f1", priority: .p1, title: "Escape formulas", body: "", repositoryPath: api, file: nil, line: nil, selected: true, state: .fixing, evidence: nil)]
        XCTAssertFalse(m.isReady(.review))
        m.findings[0].state = .fixed
        XCTAssertTrue(m.isReady(.review))
    }

    func testDispatchRunsOneTicketPerRepositoryAndWaitsForDependencies() throws {
        var m = mission()
        let endpoint = try m.upsertTicket(id: nil, title: "Endpoint", body: "", repositoryPath: api, dependsOn: [])
        let auth = try m.upsertTicket(id: nil, title: "Auth", body: "", repositoryPath: api, dependsOn: [])
        let button = try m.upsertTicket(id: nil, title: "Button", body: "", repositoryPath: web, dependsOn: [endpoint.id])

        XCTAssertEqual(m.dispatchableTickets.map(\.id), [endpoint.id])

        m.runs = [run(endpoint)]
        XCTAssertEqual(m.dispatchableTickets.map(\.id), [], "api is busy and the web ticket waits on the endpoint")

        m.runs[0].status = .completed
        m.tickets[0].done = true
        XCTAssertEqual(m.dispatchableTickets.map(\.id), [auth.id, button.id])
    }

    func testEditingATicketBumpsItsRevisionAndReopensItButResavingDoesNot() throws {
        var m = mission()
        let ticket = try m.upsertTicket(id: nil, title: "Endpoint", body: "v1", repositoryPath: api, dependsOn: [])
        m.tickets[0].done = true
        try m.upsertTicket(id: ticket.id, title: "Endpoint", body: "v1", repositoryPath: api, dependsOn: [])
        XCTAssertEqual(m.tickets[0].revision, 0)
        XCTAssertTrue(m.tickets[0].done)
        try m.upsertTicket(id: ticket.id, title: "Endpoint", body: "v2", repositoryPath: api, dependsOn: [])
        XCTAssertEqual(m.tickets[0].revision, 1)
        XCTAssertFalse(m.tickets[0].done)
    }

    func testRejectsUnknownRepositoriesUnknownDependenciesAndCycles() throws {
        var m = mission()
        XCTAssertThrowsError(try m.upsertTicket(id: nil, title: "X", body: "", repositoryPath: "/elsewhere", dependsOn: [])) {
            XCTAssertEqual($0 as? MissionError, .unknownRepository("/elsewhere"))
        }
        XCTAssertThrowsError(try m.upsertTicket(id: nil, title: "X", body: "", repositoryPath: api, dependsOn: ["ghost"])) {
            XCTAssertEqual($0 as? MissionError, .unknownTicket("ghost"))
        }
        let a = try m.upsertTicket(id: nil, title: "A", body: "", repositoryPath: api, dependsOn: [])
        let b = try m.upsertTicket(id: nil, title: "B", body: "", repositoryPath: api, dependsOn: [a.id])
        XCTAssertThrowsError(try m.upsertTicket(id: a.id, title: "A", body: "", repositoryPath: api, dependsOn: [b.id])) {
            XCTAssertEqual($0 as? MissionError, .dependencyCycle)
        }
        XCTAssertEqual(m.tickets.first { $0.id == a.id }?.dependsOn, [], "a rejected edit leaves the ticket unchanged")
    }

    func testRoundTripsThroughJSON() throws {
        var m = mission()
        m.requirements = "# Brief"
        try m.upsertTicket(id: nil, title: "Endpoint", body: "Add it", repositoryPath: api, dependsOn: [])
        let decoded = try JSONDecoder().decode(Mission.self, from: JSONEncoder().encode(m))
        XCTAssertEqual(decoded, m)
    }
}
