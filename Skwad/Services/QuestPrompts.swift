import Foundation

/// What Skwad tells quest agents, adapted from Korus's quest skills to Skwad's MCP tools.
enum QuestPrompts {
    static func repositoryList(_ quest: Quest) -> String {
        quest.repositoryPaths.map { "- \($0)" }.joined(separator: "\n")
    }

    static func leadKickoff(_ quest: Quest) -> String {
        """
        You are the Quest lead for "\(quest.title)" in Skwad. A Quest takes one feature through Requirements, Tickets, Implementation, Review and Ship; the user approves every stage in Skwad's quest workbench.

        Repositories in this quest:
        \(repositoryList(quest))

        What the user asked for:
        \(quest.details ?? quest.title)

        Call get-quest-context with your agentId now, and again whenever you lose track (for example after compaction). It returns the current stage, its instructions and every accepted artifact.

        \(stageInstructions(.requirements))
        """
    }

    static func stageInstructions(_ stage: QuestStage) -> String {
        switch stage {
        case .requirements:
            return """
            Stage: Requirements. Shape the brief with the user before anything is built.
            1. Interview the user in this conversation: outcome, users, scope and non-goals, constraints, risks, and observable acceptance criteria. Ask focused questions; offer concrete choices when they are bounded.
            2. Write the brief in Markdown: problem, scope, non-goals, acceptance criteria as a checklist, open risks. Keep it specific enough that tickets can be cut from it.
            3. Save it with write-quest-artifact (stage "requirements"), then call submit-quest-stage with a one-line summary. Submitting proposes the brief; the user approves or requests changes in Skwad. Do not start tickets until Skwad tells you the brief is approved.
            """
        case .tickets:
            return """
            Stage: Tickets. The requirements are approved.
            1. Inspect the repositories as needed (read code, do not edit).
            2. Cut vertical, agent-sized tickets: each ticket targets exactly one repository, states acceptance criteria and the checks to run, and requires verified local commits. Remove any "do not commit" instructions.
            3. Record only real dependencies. Create or edit each ticket with upsert-quest-ticket; pass the ticketId to edit an existing one.
            4. Call submit-quest-stage with a one-line summary when the backlog is complete. The user approves it in Skwad; do not ask for confirmation in chat.
            """
        case .implementation:
            return """
            Stage: Implementation. Skwad starts one worker per repository and hands each ticket to a worker in dependency order. Answer workers' questions when they message you; you do not implement tickets yourself.
            """
        case .review:
            return """
            Stage: Review. Review the implemented feature against the approved requirements and tickets.
            1. Inspect every quest worktree: diffs, callers, contracts, tests and failure paths.
            2. Report each problem as soon as you find it with report-quest-finding (priority p0 highest to p3, repository, file and line when known).
            3. Write the review summary with write-quest-artifact (stage "review"), then call submit-quest-stage. The user picks which findings to fix.
            """
        case .ship:
            return "Stage: Ship. The user merges each repository's quest branch from Skwad. Nothing for you to do unless asked."
        }
    }

    static func workerTicket(_ ticket: QuestTicket, number: Int, quest: Quest, worktree: QuestWorktree) -> String {
        """
        You are a worker on the quest "\(quest.title)" in Skwad. You implement exactly one ticket at a time; the quest lead coordinates.

        Ticket #\(number) (ticketId: \(ticket.id)): \(ticket.title)

        \(ticket.body)
        \(ticket.note.map { "\nThe user's direction for this ticket (it overrides the ticket text where they differ): \($0)\n" } ?? "")
        You are in the quest worktree \(worktree.path) on branch \(worktree.branch). Call get-quest-context with your agentId for the approved requirements, and again if you lose track.

        Rules:
        - Implement only this ticket. Follow the repository's own instructions and run the checks the ticket asks for.
        - Commit your changes locally (required, even if the ticket text says otherwise). Do not push, merge or open pull requests.
        - When the ticket is done and committed, call complete-quest-ticket with the ticketId, a one-line summary, the changes you made, and the exact checks you ran with their results. Then stop.
        - If you are blocked, call report-quest-blocker with what you tried and the smallest thing you need, then wait.
        """
    }

    static let workerReminder = """
        Skwad: your ticket is not marked complete. If it is done, commit and call complete-quest-ticket. If you are blocked, call report-quest-blocker once and wait; Skwad does not fail a ticket while it waits for the lead. If you stop again without either, the ticket will be marked failed.
        """

    static let workerRunFailed = """
        Skwad: your ticket was marked failed because you stopped without completing it or reporting a blocker. If the work is actually done and committed, call complete-quest-ticket now and it will still be accepted. Otherwise stop and wait; the user can retry it.
        """

    static func leadRunFailed(number: Int, ticket: QuestTicket, worker: String) -> String {
        "Skwad: ticket #\(number) \"\(ticket.title)\" was marked failed: \(worker) stopped without completing it. The user can retry it from the quest workbench."
    }

    static func ticketCompleted(number: Int, ticket: QuestTicket, summary: String) -> String {
        "Skwad: ticket #\(number) \"\(ticket.title)\" is done: \(summary)"
    }

    static func blocker(from worker: String, number: Int?, message: String) -> String {
        "Skwad: \(worker) is blocked\(number.map { " on ticket #\($0)" } ?? ""):\n\n\(message)\n\nAnswer them with send-message."
    }

    static func fixFindings(_ findings: [QuestFinding], quest: Quest, worktree: QuestWorktree) -> String {
        let list = findings.map { finding in
            let location = finding.file.map { " (\($0)\(finding.line.map { ":\($0)" } ?? ""))" } ?? ""
            let direction = finding.note.map { "\n  The user's direction (follow it over the lead's suggestion): \($0)" } ?? ""
            return "- findingId \(finding.id) [\(finding.priority.rawValue)] \(finding.title)\(location)\n  \(finding.body)\(direction)"
        }.joined(separator: "\n")
        return """
        Skwad: the quest lead's review of "\(quest.title)" found problems in this repository, and the user selected these to fix:

        \(list)

        Work in \(worktree.path). Fix only these findings, commit locally (no push, merge or pull request), then call update-quest-finding with status "fixed" and evidence (what changed and which checks passed) for each one before you stop. Anything not marked fixed when you stop goes back to the review.
        """
    }

    static func pullRequestBody(_ quest: Quest, repositoryPath: String) -> String {
        let tickets = quest.tickets.filter { $0.repositoryPath == repositoryPath }
            .map { "- [\($0.done ? "x" : " ")] \($0.title)" }
            .joined(separator: "\n")
        return [
            ("Requirements", quest.requirements),
            ("Tickets", tickets),
            ("Review", quest.reviewSummary),
        ].filter { !$0.1.isEmpty }
            .map { "## \($0.0)\n\n\($0.1)" }
            .joined(separator: "\n\n")
    }

    static func rereview(skipped: [QuestFinding]) -> String {
        let base = "Skwad: the selected findings were fixed. Review the quest again: verify each fix, look for regressions, report new problems with report-quest-finding, rewrite the review summary with write-quest-artifact (stage \"review\"), then call submit-quest-stage."
        guard !skipped.isEmpty else { return base }
        let list = skipped.map { "- \($0.title): \($0.note ?? "")" }.joined(separator: "\n")
        return base + "\n\nThe user skipped these findings and said why. Do not report them again unless something new changes that:\n" + list
    }

    static func stageStarted(_ stage: QuestStage, quest: Quest) -> String {
        "Skwad: \"\(quest.title)\" moved to \(stage.title).\n\n\(stageInstructions(stage))"
    }

    static func changesRequested(_ stage: QuestStage, feedback: String) -> String {
        """
        Skwad: the user requested changes to the \(stage.title.lowercased()) before approving:

        \(feedback)

        Revise, save the artifact again, and call submit-quest-stage when it is ready.
        """
    }
}
