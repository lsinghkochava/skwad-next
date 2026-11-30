import Foundation

/// What Skwad tells mission agents, adapted from Korus's mission skills to Skwad's MCP tools.
enum MissionPrompts {
    static func repositoryList(_ mission: Mission) -> String {
        mission.repositoryPaths.map { "- \($0)" }.joined(separator: "\n")
    }

    static func leadKickoff(_ mission: Mission) -> String {
        """
        You are the Mission lead for "\(mission.title)" in Skwad. A Mission takes one feature through Requirements, Tickets, Implementation, Review and Ship; the user approves every stage in Skwad's mission workbench.

        Repositories in this mission:
        \(repositoryList(mission))

        Call get-mission-context with your agentId now, and again whenever you lose track (for example after compaction). It returns the current stage, its instructions and every accepted artifact.

        \(stageInstructions(.requirements))
        """
    }

    static func stageInstructions(_ stage: MissionStage) -> String {
        switch stage {
        case .requirements:
            return """
            Stage: Requirements. Shape the brief with the user before anything is built.
            1. Interview the user in this conversation: outcome, users, scope and non-goals, constraints, risks, and observable acceptance criteria. Ask focused questions; offer concrete choices when they are bounded.
            2. Write the brief in Markdown: problem, scope, non-goals, acceptance criteria as a checklist, open risks. Keep it specific enough that tickets can be cut from it.
            3. Save it with write-mission-artifact (stage "requirements"), then call submit-mission-stage with a one-line summary. Submitting proposes the brief; the user approves or requests changes in Skwad. Do not start tickets until Skwad tells you the brief is approved.
            """
        case .tickets:
            return """
            Stage: Tickets. The requirements are approved.
            1. Inspect the repositories as needed (read code, do not edit).
            2. Cut vertical, agent-sized tickets: each ticket targets exactly one repository, states acceptance criteria and the checks to run, and requires verified local commits. Remove any "do not commit" instructions.
            3. Record only real dependencies. Create or edit each ticket with upsert-mission-ticket; pass the ticketId to edit an existing one.
            4. Call submit-mission-stage with a one-line summary when the backlog is complete. The user approves it in Skwad; do not ask for confirmation in chat.
            """
        case .implementation:
            return """
            Stage: Implementation. Skwad starts one worker per repository and hands each ticket to a worker in dependency order. Answer workers' questions when they message you; you do not implement tickets yourself.
            """
        case .review:
            return """
            Stage: Review. Review the implemented feature against the approved requirements and tickets.
            1. Inspect every mission worktree: diffs, callers, contracts, tests and failure paths.
            2. Report each problem as soon as you find it with report-mission-finding (priority p0 highest to p3, repository, file and line when known).
            3. Write the review summary with write-mission-artifact (stage "review"), then call submit-mission-stage. The user picks which findings to fix.
            """
        case .ship:
            return "Stage: Ship. The user merges each repository's mission branch from Skwad. Nothing for you to do unless asked."
        }
    }

    static func stageStarted(_ stage: MissionStage, mission: Mission) -> String {
        "Skwad: \"\(mission.title)\" moved to \(stage.title).\n\n\(stageInstructions(stage))"
    }

    static func changesRequested(_ stage: MissionStage, feedback: String) -> String {
        """
        Skwad: the user requested changes to the \(stage.title.lowercased()) before approving:

        \(feedback)

        Revise, save the artifact again, and call submit-mission-stage when it is ready.
        """
    }
}
