import Foundation

/// The quest operations MCP tools call, bridged onto the main-actor orchestrator.
protocol QuestToolPort: Sendable {
    func context(agentId: UUID) async throws -> QuestContext
    func writeArtifact(agentId: UUID, stage: QuestStage, content: String) async throws
    func submitStage(agentId: UUID, summary: String) async throws
    func upsertTicket(agentId: UUID, ticketId: String?, title: String, body: String, repositoryPath: String, dependsOn: [String]) async throws -> QuestTicket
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
