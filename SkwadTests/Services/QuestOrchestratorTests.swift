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

    var closed: Set<UUID> = []

    func injectText(_ text: String, for agentId: UUID) { injected.append((text, agentId)) }
    func focusAgent(_ agentId: UUID) { focused.append(agentId) }
    func hasAgent(_ agentId: UUID) -> Bool { added.contains { $0.id == agentId } && !closed.contains(agentId) }
    func closeAgent(_ agentId: UUID) { closed.insert(agentId) }
    var notifications: [(title: String, body: String)] = []
    func notify(title: String, body: String, agentId: UUID) { notifications.append((title, body)) }
}

final class FakeQuestGit: QuestGit {
    var created: [(repo: String, branch: String, path: String)] = []
    var failingRepositories: Set<String> = []

    func createWorktree(repoPath: String, branch: String, path: String) throws -> WorktreeBase {
        if failingRepositories.contains(repoPath) { throw GitError.commandFailed(command: "git worktree add", message: "branch exists", exitCode: 128) }
        created.append((repoPath, branch, path))
        return WorktreeBase(sha: "base-\(created.count)", branch: "main")
    }

    /// Commits per worktree path; `head` is the newest one.
    var commitsByPath: [String: [String]] = [:]

    func commits(in path: String, since base: String) -> [String] {
        let all = commitsByPath[path] ?? []
        guard let index = all.firstIndex(of: base) else { return all }
        return Array(all[..<index])
    }

    func head(in path: String) -> String? { commitsByPath[path]?.first }

    func commit(_ sha: String, in path: String) { commitsByPath[path, default: []].insert(sha, at: 0) }

    func currentBranch(in path: String) -> String? { "main" }
    func diff(in path: String, since base: String) -> [FileDiff] { [] }

    var pushes: [(path: String, branch: String, base: String, title: String, body: String)] = []
    var pushError: QuestGitError?
    func pushAndOpenPullRequest(in path: String, branch: String, base: String, title: String, body: String) throws -> String {
        if let pushError { throw pushError }
        pushes.append((path, branch, base, title, body))
        return "https://github.com/acme/repo/pull/\(pushes.count)"
    }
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

    func testTicketCommentsAloneRequestChangesFromTheLeadAndClearOnceSent() throws {
        let (quest, leadId) = try questInTickets()
        let ticket = try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "Export", body: "Option A: sync. Option B: queue.", repositoryPath: "/src/api", dependsOn: [])
        orchestrator.setTicketNote(quest.id, ticketId: ticket.id, note: "  go with option B  ")
        XCTAssertEqual(QuestStore(directory: directory).loadAll().first?.tickets.first?.note, "go with option B")

        orchestrator.requestChanges(quest.id, feedback: "")

        let sent = try XCTUnwrap(host.injected.last { $0.agentId == leadId }?.text)
        XCTAssertTrue(sent.contains("#1 Export (ticketId \(ticket.id)): go with option B"))
        XCTAssertNil(orchestrator.quests[0].tickets[0].note)
    }

    func testATicketCommentLeftAtApprovalReachesItsWorker() throws {
        let (quest, leadId) = try questInTickets()
        let ticket = try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "Export", body: "", repositoryPath: "/src/api", dependsOn: [])
        orchestrator.setTicketNote(quest.id, ticketId: ticket.id, note: "go with option B")

        try orchestrator.approve(quest.id)

        XCTAssertTrue(host.added.last?.initialPrompt.contains("The user's direction for this ticket (it overrides the ticket text where they differ): go with option B") ?? false)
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
        XCTAssertEqual(updated.worktrees, [QuestWorktree(repositoryPath: "/src/api", path: git.created[0].path, branch: git.created[0].branch, baseSha: "base-1", baseBranch: "main")])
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

    // MARK: - Implementation

    private func questInImplementation() throws -> (quest: Quest, lead: UUID, a: QuestTicket, b: QuestTicket, c: QuestTicket) {
        let (quest, leadId) = try questInTickets()
        let a = try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "Endpoint", body: "", repositoryPath: "/src/api", dependsOn: [])
        let b = try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "Auth", body: "", repositoryPath: "/src/api", dependsOn: [])
        let c = try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "Button", body: "", repositoryPath: "/src/web", dependsOn: [a.id])
        try orchestrator.approve(quest.id)
        return (quest, leadId, a, b, c)
    }

    private func worktreePath(_ repo: String) -> String {
        orchestrator.quests[0].worktrees.first { $0.repositoryPath == repo }!.path
    }

    func testApprovingTicketsStartsOneWorkerPerRepositoryInItsWorktreeAndDependentsWait() throws {
        let (_, _, a, _, _) = try questInImplementation()
        let workers = host.added.dropFirst()
        XCTAssertEqual(workers.map(\.folder), [worktreePath("/src/api")], "api runs one ticket at a time; web waits for the endpoint")
        XCTAssertTrue(workers.first!.initialPrompt.contains("ticketId: \(a.id)"))
        XCTAssertTrue(workers.first!.initialPrompt.contains("complete-quest-ticket"))
        XCTAssertEqual(orchestrator.quests[0].runs.filter { $0.stage == .implementation }.map(\.ticketId), [a.id])
    }

    func testApprovingTicketsInTheBackgroundAddsWorktreesThenStartsImplementation() async throws {
        let (quest, leadId) = try questInTickets()
        _ = try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "Endpoint", body: "", repositoryPath: "/src/api", dependsOn: [])
        try await orchestrator.approveAndContinue(quest.id)
        XCTAssertEqual(orchestrator.quests[0].stage, .implementation)
        XCTAssertEqual(git.created.map(\.repo), ["/src/api"])
        XCTAssertEqual(host.added.dropFirst().map(\.folder), [worktreePath("/src/api")])
        XCTAssertTrue(orchestrator.preparingWorktrees.isEmpty)
    }

    func testAWorktreeFailureInTheBackgroundKeepsTheQuestInTickets() async throws {
        let (quest, leadId) = try questInTickets()
        _ = try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "Endpoint", body: "", repositoryPath: "/src/api", dependsOn: [])
        git.failingRepositories = ["/src/api"]
        do {
            try await orchestrator.approveAndContinue(quest.id)
            XCTFail("expected a worktree failure")
        } catch {
            XCTAssertEqual(error as? QuestError, .worktreeFailed(repository: "/src/api", reason: GitError.commandFailed(command: "git worktree add", message: "branch exists", exitCode: 128).localizedDescription))
        }
        XCTAssertEqual(orchestrator.quests[0].stage, .tickets)
        XCTAssertTrue(orchestrator.preparingWorktrees.isEmpty)
    }

    func testDeletingAQuestClosesItsLeadAndWorkersOnly() throws {
        let (quest, leadId, _, _, _) = try questInImplementation()
        let apiWorker = host.added[1].id
        let unrelated = host.addQuestAgent(folder: "/src/other", name: "other", agentType: "claude", initialPrompt: "", additionalDirectories: [])!
        orchestrator.delete(quest.id)
        XCTAssertEqual(host.closed, [leadId, apiWorker])
        XCTAssertTrue(host.hasAgent(unrelated))
    }

    func testCompletionNeedsNewCommitsThenReusesTheWorkerAndStartsDependents() throws {
        let (_, leadId, a, b, c) = try questInImplementation()
        let apiWorker = host.added[1].id
        XCTAssertThrowsError(try orchestrator.completeTicket(agentId: apiWorker, ticketId: a.id, summary: "", changes: "", tests: "")) {
            XCTAssertEqual($0 as? QuestToolError, .noNewCommits)
        }

        git.commit("c1", in: worktreePath("/src/api"))
        let evidence = try orchestrator.completeTicket(agentId: apiWorker, ticketId: a.id, summary: "Endpoint added", changes: "api/export.go", tests: "go test ./... ok")

        XCTAssertEqual(evidence.commits, ["c1"])
        let quest = orchestrator.quests[0]
        XCTAssertTrue(quest.tickets.first { $0.id == a.id }!.done)
        XCTAssertTrue(host.injected.contains { $0.agentId == leadId && $0.text.contains("ticket #1") && $0.text.contains("Endpoint added") })
        XCTAssertTrue(host.injected.contains { $0.agentId == apiWorker && $0.text.contains("ticketId: \(b.id)") }, "the api worker gets the next api ticket")
        XCTAssertEqual(host.added.last?.folder, worktreePath("/src/web"))
        XCTAssertTrue(host.added.last?.initialPrompt.contains("ticketId: \(c.id)") ?? false)
        XCTAssertEqual(quest.runs.first { $0.ticketId == b.id }?.startSha, "c1", "the next ticket's commits are counted from the current head")
    }

    func testOnlyTheAssignedWorkerCanCompleteATicket() throws {
        let (_, leadId, a, _, _) = try questInImplementation()
        git.commit("c1", in: worktreePath("/src/api"))
        XCTAssertThrowsError(try orchestrator.completeTicket(agentId: leadId, ticketId: a.id, summary: "", changes: "", tests: "")) {
            XCTAssertEqual($0 as? QuestToolError, .notAssigned(a.id))
        }
    }

    func testAStalledWorkerIsRemindedOnceThenTheTicketFailsAndWaitsForARetry() throws {
        let (quest, _, a, b, _) = try questInImplementation()
        let apiWorker = host.added[1].id

        orchestrator.agentWentIdle(apiWorker)
        XCTAssertEqual(host.injected.last?.agentId, apiWorker)
        XCTAssertTrue(host.injected.last?.text.contains("not marked complete") ?? false)
        orchestrator.agentWentIdle(apiWorker)

        var updated = orchestrator.quests[0]
        XCTAssertEqual(updated.runs.last { $0.ticketId == a.id }?.status, .failed)
        XCTAssertTrue(updated.isParked(updated.tickets[0]))
        XCTAssertEqual(updated.activeRun(forTicket: b.id)?.agentId, apiWorker, "the freed repository moves on to its next ready ticket")
        XCTAssertFalse(orchestrator.canRetry(updated, ticketId: a.id), "no second agent on the same worktree")

        git.commit("c1", in: worktreePath("/src/api"))
        try orchestrator.completeTicket(agentId: apiWorker, ticketId: b.id, summary: "Auth", changes: "", tests: "")
        updated = orchestrator.quests[0]
        XCTAssertNil(updated.activeRun(forTicket: a.id), "a failed ticket is not restarted on its own")

        orchestrator.retryTicket(quest.id, ticketId: a.id)
        updated = orchestrator.quests[0]
        XCTAssertEqual(updated.activeRun(forTicket: a.id)?.agentId, apiWorker, "the retry goes back to the same worker")
    }

    func testStoppingATicketParksItAndIdleSignalsFromOtherAgentsAreIgnored() throws {
        let (quest, leadId, a, _, _) = try questInImplementation()
        orchestrator.agentWentIdle(leadId)
        XCTAssertEqual(orchestrator.quests[0].runs.last { $0.ticketId == a.id }?.nudged, false)

        orchestrator.stopTicket(quest.id, ticketId: a.id)
        XCTAssertEqual(orchestrator.quests[0].runs.last { $0.ticketId == a.id }?.status, .cancelled)
        XCTAssertTrue(orchestrator.quests[0].isParked(orchestrator.quests[0].tickets[0]))
        XCTAssertThrowsError(try orchestrator.approve(quest.id), "review needs every ticket done")
    }

    // MARK: - Review

    private func questInReview() throws -> (quest: Quest, lead: UUID, apiWorker: UUID) {
        let (quest, leadId, a, b, c) = try questInImplementation()
        let apiWorker = host.added[1].id
        git.commit("a1", in: worktreePath("/src/api"))
        try orchestrator.completeTicket(agentId: apiWorker, ticketId: a.id, summary: "A", changes: "", tests: "")
        git.commit("b1", in: worktreePath("/src/api"))
        try orchestrator.completeTicket(agentId: apiWorker, ticketId: b.id, summary: "B", changes: "", tests: "")
        let webWorker = host.added.last!.id
        git.commit("c1", in: worktreePath("/src/web"))
        try orchestrator.completeTicket(agentId: webWorker, ticketId: c.id, summary: "C", changes: "", tests: "")
        try orchestrator.approve(quest.id)
        return (quest, leadId, apiWorker)
    }

    func testContinuingToReviewBriefsTheLeadWhoAloneReportsFindingsInQuestRepositories() throws {
        let (_, leadId, apiWorker) = try questInReview()
        XCTAssertEqual(orchestrator.quests[0].stage, .review)
        XCTAssertTrue(host.injected.last { $0.agentId == leadId }?.text.contains("Stage: Review") ?? false)

        XCTAssertThrowsError(try orchestrator.reportFinding(agentId: apiWorker, priority: .p1, title: "x", body: "", repositoryPath: "/src/api", file: nil, line: nil)) {
            XCTAssertEqual($0 as? QuestToolError, .notLead)
        }
        XCTAssertThrowsError(try orchestrator.reportFinding(agentId: leadId, priority: .p1, title: "x", body: "", repositoryPath: "/elsewhere", file: nil, line: nil))
        let finding = try orchestrator.reportFinding(agentId: leadId, priority: .p0, title: "Formula injection", body: "Escape =", repositoryPath: "/src/api", file: "export.go", line: 42)
        XCTAssertEqual(finding.state, .open)
        XCTAssertTrue(finding.selected)
    }

    func testFixingSelectedFindingsUsesTheRepoWorkerAndNeedsCommitsWhileUnselectedOnesAreSkipped() throws {
        let (quest, leadId, apiWorker) = try questInReview()
        let apiFinding = try orchestrator.reportFinding(agentId: leadId, priority: .p0, title: "Escape formulas", body: "", repositoryPath: "/src/api", file: "export.go", line: 42)
        let webFinding = try orchestrator.reportFinding(agentId: leadId, priority: .p3, title: "Rename label", body: "", repositoryPath: "/src/web", file: nil, line: nil)
        orchestrator.setFindingSelected(quest.id, findingId: webFinding.id, selected: false)

        orchestrator.fixSelectedFindings(quest.id)

        var findings = orchestrator.quests[0].findings
        XCTAssertEqual(findings.first { $0.id == apiFinding.id }?.state, .fixing)
        XCTAssertEqual(findings.first { $0.id == apiFinding.id }?.assignedAgentId, apiWorker)
        XCTAssertEqual(findings.first { $0.id == webFinding.id }?.state, .skipped)
        XCTAssertTrue(host.injected.last?.text.contains("findingId \(apiFinding.id)") ?? false)
        XCTAssertTrue(host.injected.last?.text.contains("export.go:42") ?? false)
        XCTAssertFalse(orchestrator.quests[0].isReady(.review), "review waits while a fix is in progress")

        XCTAssertThrowsError(try orchestrator.markFindingFixed(agentId: apiWorker, findingId: apiFinding.id, evidence: "done")) {
            XCTAssertEqual($0 as? QuestToolError, .noNewCommits)
        }
        git.commit("fix1", in: worktreePath("/src/api"))
        try orchestrator.markFindingFixed(agentId: apiWorker, findingId: apiFinding.id, evidence: "escaped; tests pass")
        findings = orchestrator.quests[0].findings
        XCTAssertEqual(findings.first { $0.id == apiFinding.id }?.state, .fixed)
        XCTAssertEqual(findings.first { $0.id == apiFinding.id }?.evidence, "escaped; tests pass")
    }

    func testFindingCommentsSteerTheFixAndSkippedOnesTellTheLeadWhy() throws {
        let (quest, leadId, apiWorker) = try questInReview()
        let fix = try orchestrator.reportFinding(agentId: leadId, priority: .p2, title: "Stale main", body: "Rebase or reset", repositoryPath: "/src/api", file: nil, line: nil)
        let skip = try orchestrator.reportFinding(agentId: leadId, priority: .p3, title: "Rename label", body: "", repositoryPath: "/src/web", file: nil, line: nil)
        orchestrator.setFindingNote(quest.id, findingId: fix.id, note: "reset local main, don't rebase")
        orchestrator.setFindingSelected(quest.id, findingId: skip.id, selected: false)
        orchestrator.setFindingNote(quest.id, findingId: skip.id, note: "label matches the design")

        orchestrator.fixSelectedFindings(quest.id)
        XCTAssertTrue(host.injected.last { $0.agentId == apiWorker }?.text.contains("The user's direction (follow it over the lead's suggestion): reset local main, don't rebase") ?? false)

        git.commit("fix1", in: worktreePath("/src/api"))
        try orchestrator.markFindingFixed(agentId: apiWorker, findingId: fix.id, evidence: "reset")
        orchestrator.rerunReview(quest.id)
        let rereview = try XCTUnwrap(host.injected.last { $0.agentId == leadId }?.text)
        XCTAssertTrue(rereview.contains("- Rename label: label matches the design"))
        XCTAssertFalse(rereview.contains("Stale main"), "only skipped findings with a comment are repeated to the lead")
    }

    func testAFixLeftUnfinishedWhenTheWorkerStopsGoesBackToOpen() throws {

        let (quest, leadId, apiWorker) = try questInReview()
        let finding = try orchestrator.reportFinding(agentId: leadId, priority: .p1, title: "Bug", body: "", repositoryPath: "/src/api", file: nil, line: nil)
        orchestrator.fixSelectedFindings(quest.id)
        orchestrator.agentWentIdle(apiWorker)
        let reverted = orchestrator.quests[0].findings.first { $0.id == finding.id }
        XCTAssertEqual(reverted?.state, .open)
        XCTAssertNil(reverted?.assignedAgentId)
    }

    func testRerunningTheReviewClearsTheSummaryAndApprovalNeedsANewOne() throws {
        let (quest, leadId, _) = try questInReview()
        try orchestrator.writeArtifact(agentId: leadId, stage: .review, content: "Two issues")
        orchestrator.rerunReview(quest.id)
        XCTAssertEqual(orchestrator.quests[0].reviewSummary, "")
        XCTAssertTrue(host.injected.last?.text.contains("Review the quest again") ?? false)
        XCTAssertThrowsError(try orchestrator.approve(quest.id))

        try orchestrator.writeArtifact(agentId: leadId, stage: .review, content: "All fixed")
        try orchestrator.approve(quest.id)
        XCTAssertEqual(orchestrator.quests[0].stage, .ship)
        XCTAssertEqual(orchestrator.quests[0].deliveries.map(\.repositoryPath), ["/src/api", "/src/web"])
    }

    // MARK: - Ship

    func testShippingPushesEachRepositoryToAPullRequestOrLeavesItAndCompletesTheQuest() throws {
        let (quest, leadId, _) = try questInReview()
        try orchestrator.writeArtifact(agentId: leadId, stage: .review, content: "Looks good")
        try orchestrator.approve(quest.id)
        git.pushError = .pushFailed("no remote")

        let failed = expectation(description: "push fails")
        Task {
            do { try await self.orchestrator.openPullRequest(quest.id, repositoryPath: "/src/api") } catch {
                XCTAssertEqual(error as? QuestGitError, .pushFailed("no remote"))
                failed.fulfill()
            }
        }
        wait(for: [failed], timeout: 2)
        XCTAssertNil(orchestrator.quests[0].deliveries[0].outcome, "a failed push leaves the repository to ship")

        git.pushError = nil
        let pushed = expectation(description: "pull request opened")
        Task {
            try await self.orchestrator.openPullRequest(quest.id, repositoryPath: "/src/api")
            pushed.fulfill()
        }
        wait(for: [pushed], timeout: 2)
        let push = try XCTUnwrap(git.pushes.first)
        XCTAssertEqual(push.path, worktreePath("/src/api"))
        XCTAssertTrue(push.branch.hasPrefix("quest/csv-export-"))
        XCTAssertEqual(push.base, "main")
        XCTAssertEqual(push.title, "CSV export")
        XCTAssertTrue(push.body.contains("## Review\n\nLooks good"))
        XCTAssertEqual(orchestrator.quests[0].deliveries[0].outcome, .pullRequest)
        XCTAssertEqual(orchestrator.quests[0].deliveries[0].pullRequestURL, "https://github.com/acme/repo/pull/1")
        XCTAssertFalse(orchestrator.quests[0].completed)

        orchestrator.leaveAsIs(quest.id, repositoryPath: "/src/web")
        XCTAssertEqual(orchestrator.quests[0].deliveries[1].outcome, .leftAsIs)
        XCTAssertTrue(orchestrator.quests[0].completed)
        XCTAssertEqual(git.pushes.count, 1, "leaving a repository as is pushes nothing")
    }

    // MARK: - Relaunch

    func testAfterARelaunchClosedAgentsFailTheirRunsAndRestoredOnesResumeOnceTheyRegister() throws {
        let (_, _, a, _, _) = try questInImplementation()
        let apiWorker = host.added[1].id
        let relaunched = QuestOrchestrator(store: QuestStore(directory: directory), host: host, git: git)

        relaunched.recoverAfterLaunch()
        XCTAssertEqual(relaunched.quests[0].runs.last { $0.ticketId == a.id }?.status, .running, "the worker still exists")
        let before = host.injected.count
        relaunched.agentRegistered(apiWorker)
        XCTAssertEqual(host.injected.count, before + 1)
        XCTAssertTrue(host.injected.last?.text.contains("Skwad restarted") ?? false)
        XCTAssertTrue(host.injected.last?.text.contains("ticketId: \(a.id)") ?? false)
        relaunched.agentRegistered(apiWorker)
        XCTAssertEqual(host.injected.count, before + 1, "resume is sent once")

        host.closed = [apiWorker]
        let again = QuestOrchestrator(store: QuestStore(directory: directory), host: host, git: git)
        again.recoverAfterLaunch()
        XCTAssertEqual(again.quests[0].runs.last { $0.ticketId == a.id }?.status, .failed)
        XCTAssertEqual(again.quests[0].runs.last { $0.ticketId == a.id }?.error, "Its agent was closed.")
    }

    func testApprovalRequestsAndFailedTicketsNotify() throws {
        let (_, leadId) = try createQuest()
        try orchestrator.writeArtifact(agentId: leadId, stage: .requirements, content: "# Brief")
        try orchestrator.submitStage(agentId: leadId, summary: "Ready")
        XCTAssertEqual(host.notifications.last?.body, "Requirements is ready for your approval.")
    }

    func testTestsNeverUseTheRealQuestFolder() {
        XCTAssertFalse(QuestStore.defaultDirectory.path.contains("Application Support"))
    }

    // MARK: - Blockers and late completion (live-run bug report)

    func testABlockedWorkerIsNeitherRemindedNorFailedWhileItWaitsForTheLead() throws {
        let (_, _, a, _, _) = try questInImplementation()
        let apiWorker = host.added[1].id
        try orchestrator.reportBlocker(agentId: apiWorker, message: "Worktree has the wrong base")
        let before = host.injected.count

        orchestrator.agentWentIdle(apiWorker)
        orchestrator.agentWentIdle(apiWorker)

        let run = orchestrator.quests[0].runs.last { $0.ticketId == a.id }
        XCTAssertEqual(run?.status, .running)
        XCTAssertEqual(run?.nudged, false)
        XCTAssertNotNil(run?.blockedAt)
        XCTAssertEqual(host.injected.count, before, "no reminder while blocked")
    }

    func testTheLeadsAnswerUnblocksTheWorkerAndStallDetectionResumes() throws {
        let (_, leadId, a, _, _) = try questInImplementation()
        let apiWorker = host.added[1].id
        try orchestrator.reportBlocker(agentId: apiWorker, message: "Need a decision")
        orchestrator.noteMessage(from: apiWorker, to: leadId)
        XCTAssertNotNil(orchestrator.quests[0].runs.last { $0.ticketId == a.id }?.blockedAt, "only the lead's message unblocks")

        orchestrator.noteMessage(from: leadId, to: apiWorker)
        XCTAssertNil(orchestrator.quests[0].runs.last { $0.ticketId == a.id }?.blockedAt)
        orchestrator.agentWentIdle(apiWorker)
        XCTAssertTrue(host.injected.last?.text.contains("not marked complete") ?? false)
        orchestrator.agentWentIdle(apiWorker)
        XCTAssertEqual(orchestrator.quests[0].runs.last { $0.ticketId == a.id }?.status, .failed)
    }

    func testAFailedRunIsAnnouncedToTheWorkerAndTheLead() throws {
        let (_, leadId, _, _, _) = try questInImplementation()
        let apiWorker = host.added[1].id
        orchestrator.agentWentIdle(apiWorker)
        orchestrator.agentWentIdle(apiWorker)
        XCTAssertTrue(host.injected.contains { $0.agentId == apiWorker && $0.text.contains("marked failed") })
        XCTAssertTrue(host.injected.contains { $0.agentId == leadId && $0.text.contains("ticket #1") && $0.text.contains("marked failed") })
    }

    func testAStaleFailedRunIsNotCompletedWhileItsWorkerRunsAnotherTicket() throws {
        let (_, _, a, b, _) = try questInImplementation()
        let apiWorker = host.added[1].id
        orchestrator.agentWentIdle(apiWorker)
        orchestrator.agentWentIdle(apiWorker)
        let bRun = orchestrator.quests[0].activeRun(forTicket: b.id)
        XCTAssertNotNil(bRun, "the freed repository already moved on")
        git.commit("late1", in: worktreePath("/src/api"))
        XCTAssertThrowsError(try orchestrator.completeTicket(agentId: apiWorker, ticketId: a.id, summary: "", changes: "", tests: ""),
            "while the worker runs another ticket, a stale failed run is not resurrected")
    }

    func testLateCompletionOfAFailedRunWhenNothingElseIsRunning() throws {
        let (quest, leadId) = try questInTickets()
        let only = try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "Only", body: "", repositoryPath: "/src/api", dependsOn: [])
        try orchestrator.approve(quest.id)
        let apiWorker = host.added[1].id
        orchestrator.agentWentIdle(apiWorker)
        orchestrator.agentWentIdle(apiWorker)
        XCTAssertEqual(orchestrator.quests[0].runs.last?.status, .failed)

        git.commit("514ae11", in: worktreePath("/src/api"))
        try orchestrator.completeTicket(agentId: apiWorker, ticketId: only.id, summary: "Done after the lead replied", changes: "", tests: "green")

        XCTAssertTrue(orchestrator.quests[0].tickets[0].done)
        XCTAssertEqual(orchestrator.quests[0].runs.last?.status, .completed)
        XCTAssertNil(orchestrator.quests[0].runs.last?.error)
        XCTAssertTrue(orchestrator.quests[0].isReady(.implementation))
    }

    func testARetryCountsCommitsFromTheOriginalBaseline() throws {
        let (quest, leadId) = try questInTickets()
        let only = try orchestrator.upsertTicket(agentId: leadId, ticketId: nil, title: "Only", body: "", repositoryPath: "/src/api", dependsOn: [])
        try orchestrator.approve(quest.id)
        let apiWorker = host.added[1].id
        git.commit("finished", in: worktreePath("/src/api"))
        orchestrator.stopTicket(quest.id, ticketId: only.id)

        orchestrator.retryTicket(quest.id, ticketId: only.id)
        let evidence = try orchestrator.completeTicket(agentId: apiWorker, ticketId: only.id, summary: "", changes: "", tests: "")
        XCTAssertEqual(evidence.commits, ["finished"], "the commit made before the retry still counts")
    }

    func testAPullRequestBodyListsOnlyThatRepositorysTickets() throws {
        let (_, _, a, _, c) = try questInImplementation()
        var quest = orchestrator.quests[0]
        quest.requirements = "# Brief"
        let body = QuestPrompts.pullRequestBody(quest, repositoryPath: "/src/web")
        XCTAssertTrue(body.hasPrefix("## Requirements\n\n# Brief"))
        XCTAssertTrue(body.contains("- [ ] \(c.title)"))
        XCTAssertFalse(body.contains(a.title))
        XCTAssertFalse(body.contains("## Review"), "empty sections are left out")
    }
}
