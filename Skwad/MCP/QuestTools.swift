import Foundation

/// The quest operations MCP tools call, bridged onto the main-actor orchestrator.
protocol QuestToolPort: Sendable {
    func context(agentId: UUID) async throws -> QuestContext
    func writeArtifact(agentId: UUID, stage: QuestStage, content: String) async throws
    func submitStage(agentId: UUID, summary: String) async throws
    func upsertTicket(agentId: UUID, ticketId: String?, title: String, body: String, repositoryPath: String, dependsOn: [String]) async throws -> QuestTicket
    func completeTicket(agentId: UUID, ticketId: String, summary: String, changes: String, tests: String) async throws -> TicketEvidence
    func reportBlocker(agentId: UUID, message: String) async throws
    func reportFinding(agentId: UUID, priority: FindingPriority, title: String, body: String, repositoryPath: String, file: String?, line: Int?) async throws -> QuestFinding
    func markFindingFixed(agentId: UUID, findingId: String, evidence: String) async throws
    func noteMessage(from sender: UUID, to recipient: UUID) async
}

final class QuestPortWrapper: QuestToolPort, @unchecked Sendable {
    private weak var manager: AgentManager?

    init(manager: AgentManager) {
        self.manager = manager
    }

    private func orchestrator() async throws -> QuestOrchestrator {
        guard let quests = await MainActor.run(body: { manager?.quests }) else { throw QuestToolError.notInQuest }
        return quests
    }

    func context(agentId: UUID) async throws -> QuestContext {
        let quests = try await orchestrator()
        return try await MainActor.run { try quests.context(forAgent: agentId) }
    }

    func writeArtifact(agentId: UUID, stage: QuestStage, content: String) async throws {
        let quests = try await orchestrator()
        try await MainActor.run { try quests.writeArtifact(agentId: agentId, stage: stage, content: content) }
    }

    func submitStage(agentId: UUID, summary: String) async throws {
        let quests = try await orchestrator()
        try await MainActor.run { try quests.submitStage(agentId: agentId, summary: summary) }
    }

    func upsertTicket(agentId: UUID, ticketId: String?, title: String, body: String, repositoryPath: String, dependsOn: [String]) async throws -> QuestTicket {
        let quests = try await orchestrator()
        return try await MainActor.run {
            try quests.upsertTicket(agentId: agentId, ticketId: ticketId, title: title, body: body, repositoryPath: repositoryPath, dependsOn: dependsOn)
        }
    }

    func completeTicket(agentId: UUID, ticketId: String, summary: String, changes: String, tests: String) async throws -> TicketEvidence {
        let quests = try await orchestrator()
        return try await MainActor.run { try quests.completeTicket(agentId: agentId, ticketId: ticketId, summary: summary, changes: changes, tests: tests) }
    }

    func reportBlocker(agentId: UUID, message: String) async throws {
        let quests = try await orchestrator()
        try await MainActor.run { try quests.reportBlocker(agentId: agentId, message: message) }
    }

    func reportFinding(agentId: UUID, priority: FindingPriority, title: String, body: String, repositoryPath: String, file: String?, line: Int?) async throws -> QuestFinding {
        let quests = try await orchestrator()
        return try await MainActor.run {
            try quests.reportFinding(agentId: agentId, priority: priority, title: title, body: body, repositoryPath: repositoryPath, file: file, line: line)
        }
    }

    func markFindingFixed(agentId: UUID, findingId: String, evidence: String) async throws {
        let quests = try await orchestrator()
        try await MainActor.run { try quests.markFindingFixed(agentId: agentId, findingId: findingId, evidence: evidence) }
    }

    func noteMessage(from sender: UUID, to recipient: UUID) async {
        guard let quests = try? await orchestrator() else { return }
        await MainActor.run { quests.noteMessage(from: sender, to: recipient) }
    }
}

struct QuestAcknowledgement: Codable {
    let ok: Bool
    let message: String
}

extension MCPToolHandler {
    func questToolDefinitions() -> [ToolDefinition] {
        let agentId = PropertySchema(type: "string", description: "Your agent ID")
        return [
            ToolDefinition(
                name: MCPToolName.getQuestContext.rawValue,
                description: "Get your quest: stage, your role, what to do now, repositories, requirements and tickets. Call it first and again after losing context.",
                inputSchema: ToolInputSchema(properties: ["agentId": agentId], required: ["agentId"])
            ),
            ToolDefinition(
                name: MCPToolName.writeQuestArtifact.rawValue,
                description: "Quest lead only: save the Markdown artifact for the current stage (requirements brief or review summary). Replaces the previous version.",
                inputSchema: ToolInputSchema(properties: [
                    "agentId": agentId,
                    "stage": .oneOf([QuestStage.requirements.rawValue, QuestStage.review.rawValue], description: "Which artifact to write; must be the current stage"),
                    "content": PropertySchema(type: "string", description: "Full Markdown content"),
                ], required: ["agentId", "stage", "content"])
            ),
            ToolDefinition(
                name: MCPToolName.upsertQuestTicket.rawValue,
                description: "Quest lead only, during Tickets: create a ticket, or edit one by passing its ticketId. A ticket targets exactly one quest repository. Editing a ticket's content makes it need implementing again.",
                inputSchema: ToolInputSchema(properties: [
                    "agentId": agentId,
                    "ticketId": PropertySchema(type: "string", description: "Existing ticket to edit; omit to create"),
                    "title": PropertySchema(type: "string", description: "Short outcome-focused title"),
                    "body": PropertySchema(type: "string", description: "Markdown: what to build, acceptance criteria, checks to run, and that changes must be committed locally"),
                    "repositoryPath": PropertySchema(type: "string", description: "One of the quest repositories from get-quest-context"),
                    "dependsOn": .array(of: PropertySchema(type: "string", description: "Ticket ID"), description: "Tickets that must be done first (create those first)"),
                ], required: ["agentId", "title", "body", "repositoryPath"])
            ),
            ToolDefinition(
                name: MCPToolName.completeQuestTicket.rawValue,
                description: "Quest worker: mark your assigned ticket done after committing it locally. Skwad checks the worktree has new commits since the ticket started.",
                inputSchema: ToolInputSchema(properties: [
                    "agentId": agentId,
                    "ticketId": PropertySchema(type: "string", description: "The ticketId from your assignment"),
                    "summary": PropertySchema(type: "string", description: "One line describing what you delivered"),
                    "changes": PropertySchema(type: "string", description: "Files and behaviour you changed"),
                    "tests": PropertySchema(type: "string", description: "Exact checks you ran and their results"),
                ], required: ["agentId", "ticketId", "summary", "changes", "tests"])
            ),
            ToolDefinition(
                name: MCPToolName.reportQuestBlocker.rawValue,
                description: "Quest worker: tell the lead you are blocked, with what you tried and the smallest thing you need. Then wait for an answer.",
                inputSchema: ToolInputSchema(properties: [
                    "agentId": agentId,
                    "message": PropertySchema(type: "string", description: "What blocks you and what you need"),
                ], required: ["agentId", "message"])
            ),
            ToolDefinition(
                name: MCPToolName.reportQuestFinding.rawValue,
                description: "Quest lead only, during Review: report one problem as soon as you find it.",
                inputSchema: ToolInputSchema(properties: [
                    "agentId": agentId,
                    "priority": .oneOf(FindingPriority.allCases.map(\.rawValue), description: "p0 = must fix (broken, unsafe), p3 = nice to have"),
                    "title": PropertySchema(type: "string", description: "Short problem statement"),
                    "body": PropertySchema(type: "string", description: "What is wrong, why it matters, and the expected fix"),
                    "repositoryPath": PropertySchema(type: "string", description: "Quest repository the problem is in"),
                    "file": PropertySchema(type: "string", description: "File path, when known"),
                    "line": PropertySchema(type: "integer", description: "Line number, when known"),
                ], required: ["agentId", "priority", "title", "body", "repositoryPath"])
            ),
            ToolDefinition(
                name: MCPToolName.updateQuestFinding.rawValue,
                description: "Quest worker: mark a finding you were asked to fix as fixed, after committing the fix locally.",
                inputSchema: ToolInputSchema(properties: [
                    "agentId": agentId,
                    "findingId": PropertySchema(type: "string", description: "The findingId from your instructions"),
                    "status": .oneOf(["fixed"], description: "Only \"fixed\" is accepted"),
                    "evidence": PropertySchema(type: "string", description: "What changed and which checks passed"),
                ], required: ["agentId", "findingId", "status", "evidence"])
            ),
            ToolDefinition(
                name: MCPToolName.submitQuestStage.rawValue,
                description: "Quest lead only: propose the current stage for the user's approval in Skwad once its artifact is complete.",
                inputSchema: ToolInputSchema(properties: [
                    "agentId": agentId,
                    "summary": PropertySchema(type: "string", description: "One line describing what you are submitting"),
                ], required: ["agentId", "summary"])
            ),
        ]
    }

    func handleQuestTool(_ tool: MCPToolName, _ arguments: [String: Any]) async -> ToolCallResult {
        guard let agentIdString = arguments["agentId"] as? String else {
            return errorResult("Missing required parameter: agentId")
        }
        guard let agent = await mcpService.findAgent(byNameOrId: agentIdString) else {
            return await agentNotFoundError(agentIdString)
        }
        guard let port = await mcpService.questPort else {
            return errorResult("Quests are not available.")
        }
        do {
            switch tool {
            case .getQuestContext:
                return successResult(try await port.context(agentId: agent.id))
            case .writeQuestArtifact:
                guard let stage = (arguments["stage"] as? String).flatMap(QuestStage.init(rawValue:)), stage == .requirements || stage == .review else {
                    return errorResult("stage must be \"requirements\" or \"review\"")
                }
                guard let content = arguments["content"] as? String, !content.isEmpty else {
                    return errorResult("Missing required parameter: content")
                }
                try await port.writeArtifact(agentId: agent.id, stage: stage, content: content)
                return successResult(QuestAcknowledgement(ok: true, message: "Saved the \(stage.rawValue) artifact."))
            case .upsertQuestTicket:
                guard let title = arguments["title"] as? String, let repositoryPath = arguments["repositoryPath"] as? String else {
                    return errorResult("Missing required parameters: title, repositoryPath")
                }
                let ticket = try await port.upsertTicket(
                    agentId: agent.id,
                    ticketId: (arguments["ticketId"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                    title: title,
                    body: (arguments["body"] as? String) ?? "",
                    repositoryPath: repositoryPath,
                    dependsOn: (arguments["dependsOn"] as? [Any])?.compactMap { $0 as? String } ?? []
                )
                return successResult(ticket)
            case .completeQuestTicket:
                guard let ticketId = arguments["ticketId"] as? String, !ticketId.isEmpty else {
                    return errorResult("Missing required parameter: ticketId")
                }
                let evidence = try await port.completeTicket(
                    agentId: agent.id, ticketId: ticketId,
                    summary: (arguments["summary"] as? String) ?? "",
                    changes: (arguments["changes"] as? String) ?? "",
                    tests: (arguments["tests"] as? String) ?? ""
                )
                return successResult(QuestAcknowledgement(ok: true, message: "Ticket complete with \(evidence.commits.count) commit(s). Wait for your next assignment."))
            case .reportQuestBlocker:
                guard let message = arguments["message"] as? String, !message.isEmpty else {
                    return errorResult("Missing required parameter: message")
                }
                try await port.reportBlocker(agentId: agent.id, message: message)
                return successResult(QuestAcknowledgement(ok: true, message: "Sent to the quest lead. Wait for their answer."))
            case .reportQuestFinding:
                guard let priority = (arguments["priority"] as? String).flatMap(FindingPriority.init(rawValue:)) else {
                    return errorResult("priority must be one of p0, p1, p2, p3")
                }
                guard let title = arguments["title"] as? String, let repositoryPath = arguments["repositoryPath"] as? String else {
                    return errorResult("Missing required parameters: title, repositoryPath")
                }
                let finding = try await port.reportFinding(
                    agentId: agent.id, priority: priority, title: title, body: (arguments["body"] as? String) ?? "",
                    repositoryPath: repositoryPath,
                    file: (arguments["file"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                    line: (arguments["line"] as? Int) ?? (arguments["line"] as? String).flatMap(Int.init)
                )
                return successResult(finding)
            case .updateQuestFinding:
                guard (arguments["status"] as? String) == "fixed" else { return errorResult("status must be \"fixed\"") }
                guard let findingId = arguments["findingId"] as? String, !findingId.isEmpty else {
                    return errorResult("Missing required parameter: findingId")
                }
                try await port.markFindingFixed(agentId: agent.id, findingId: findingId, evidence: (arguments["evidence"] as? String) ?? "")
                return successResult(QuestAcknowledgement(ok: true, message: "Marked fixed."))
            case .submitQuestStage:
                let summary = (arguments["summary"] as? String) ?? ""
                try await port.submitStage(agentId: agent.id, summary: summary)
                return successResult(QuestAcknowledgement(ok: true, message: "Submitted for the user's approval in Skwad. Wait for their decision."))
            default:
                return errorResult("Unknown quest tool: \(tool.rawValue)")
            }
        } catch {
            return errorResult(error.localizedDescription)
        }
    }
}
