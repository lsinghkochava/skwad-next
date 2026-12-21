import SwiftUI

struct QuestWorkbenchView: View {
    @Environment(AgentManager.self) private var agentManager
    @Environment(\.colorScheme) private var colorScheme
    let quest: Quest

    @State private var viewedStage: QuestStage?
    @State private var feedback = ""
    @State private var errorMessage: String?
    @State private var reviewingRepository: String?

    private var orchestrator: QuestOrchestrator { agentManager.quests }
    private var preparingWorktrees: Bool { orchestrator.preparingWorktrees.contains(quest.id) }
    private var shownStage: QuestStage { viewedStage ?? (preparingWorktrees ? .implementation : quest.stage) }
    private var currentRun: QuestRun? { quest.runs.last { $0.stage == quest.stage } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            stageTabs
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
            content
                .floatingCard()
                .padding(EdgeInsets(top: 0, leading: 16, bottom: 16, trailing: 16))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: quest.stage) { _, _ in viewedStage = nil }
        .sheet(item: Binding(get: { reviewingRepository.map(RepositoryRef.init) }, set: { reviewingRepository = $0?.id })) { ref in
            QuestCodeSheet(quest: quest, repositoryPath: ref.id)
        }
    }

    private var questAgents: [Agent] {
        var ids: [UUID] = quest.leadAgentId.map { [$0] } ?? []
        for id in quest.runs.map(\.agentId) + quest.findings.compactMap(\.assignedAgentId) where !ids.contains(id) {
            ids.append(id)
        }
        return ids.compactMap { id in agentManager.agents.first { $0.id == id } }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "flag.checkered")
                .foregroundColor(Theme.primary)
            Text(quest.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(Theme.primaryText)
                .lineLimit(1)
            Spacer()
            ForEach(questAgents) { agent in
                Button { orchestrator.openAgent(agent.id) } label: {
                    HStack(spacing: 5) {
                        AvatarView(avatar: agent.avatar, size: 16, font: .caption)
                        Text(agent.id == quest.leadAgentId ? "\(agent.name) · lead" : agent.name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Theme.primaryText)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Theme.primaryContainer.opacity(0.6)))
                }
                .buttonStyle(.plain)
                .help("Open \(agent.name)")
            }
            Button {
                orchestrator.activeQuestId = nil
            } label: {
                Image(systemName: "xmark")
                    .foregroundColor(Theme.secondaryText)
            }
            .buttonStyle(.plain)
            .help("Close quest")
        }
        .padding(.horizontal, 24)
        .padding(.top, 40)
        .padding(.bottom, 14)
    }

    private var stageTabs: some View {
        HStack(spacing: 6) {
            ForEach(QuestStage.allCases, id: \.self) { stage in
                let reached = QuestStage.allCases.firstIndex(of: stage)! <= QuestStage.allCases.firstIndex(of: quest.stage)!
                Button {
                    viewedStage = stage == quest.stage ? nil : stage
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(stage == quest.stage ? Theme.primary : (reached ? Theme.success : Theme.border))
                            .frame(width: 7, height: 7)
                        Text(stage.title)
                            .font(.system(size: 13, weight: stage == shownStage ? .semibold : .regular))
                            .foregroundColor(reached ? Theme.primaryText : Theme.secondaryText)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: Theme.radiusMedium).fill(stage == shownStage ? Theme.surfaceLowest : Color.clear))
                }
                .buttonStyle(.plain)
                .disabled(!reached)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch shownStage {
        case .requirements:
            artifactStage(markdown: quest.requirements, empty: "The lead is interviewing you in its terminal. The brief appears here once it is saved.")
        case .tickets:
            ticketsStage
        case .implementation:
            implementationStage
        case .review:
            reviewStage
        case .ship:
            shipStage
        }
    }

    private var ticketsStage: some View {
        VStack(spacing: 0) {
            if quest.tickets.isEmpty {
                Text("The lead is cutting tickets from the approved brief.")
                    .foregroundColor(Theme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(quest.tickets.enumerated()), id: \.element.id) { index, ticket in
                            TicketCard(number: index + 1, ticket: ticket, numbers: ticketNumbers, questId: quest.id, editable: shownStage == quest.stage)
                        }
                    }
                    .padding(16)
                }
            }
            if shownStage == quest.stage {
                Rectangle().fill(Theme.border).frame(height: 1)
                approvalBar
            }
        }
        .background(Theme.surfaceLowest)
    }

    private var implementationStage: some View {
        VStack(spacing: 0) {
            if preparingWorktrees {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Setting up worktrees…")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.secondaryText)
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(quest.tickets.enumerated()), id: \.element.id) { index, ticket in
                        ImplementationRow(number: index + 1, ticket: ticket, quest: quest, numbers: ticketNumbers)
                    }
                }
                .padding(16)
            }
            if shownStage == quest.stage {
                Rectangle().fill(Theme.border).frame(height: 1)
                HStack(spacing: 10) {
                    let done = quest.tickets.filter(\.done).count
                    Text("\(done) of \(quest.tickets.count) tickets done")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.secondaryText)
                    if let errorMessage {
                        Text(errorMessage).font(.system(size: 12)).foregroundColor(Theme.error)
                    }
                    Spacer()
                    Button("Continue to Review") {
                        do {
                            try orchestrator.approve(quest.id)
                            errorMessage = nil
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!quest.isReady(.implementation))
                }
                .padding(14)
            }
        }
        .background(Theme.surfaceLowest)
    }

    private var reviewStage: some View {
        VStack(spacing: 0) {
            Group {
                if quest.reviewSummary.isEmpty {
                    Text(quest.findings.isEmpty ? "The lead is reviewing the implementation." : "The lead is still writing the review summary.")
                        .foregroundColor(Theme.secondaryText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    MarkdownWebView(markdown: quest.reviewSummary, backgroundColor: Theme.surfaceLowest, isDarkMode: colorScheme == .dark)
                }
            }
            .frame(minHeight: 120, maxHeight: quest.findings.isEmpty ? .infinity : 220)
            if !quest.findings.isEmpty {
                Rectangle().fill(Theme.border).frame(height: 1)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(quest.findings) { finding in
                            FindingRow(finding: finding, questId: quest.id, editable: shownStage == quest.stage)
                        }
                    }
                    .padding(16)
                }
            }
            if shownStage == quest.stage {
                Rectangle().fill(Theme.border).frame(height: 1)
                reviewBar
            }
        }
        .background(Theme.surfaceLowest)
    }

    private var reviewBar: some View {
        let selected = quest.findings.filter { $0.state == .open && $0.selected }.count
        let fixing = quest.findings.contains { $0.state == .fixing }
        return HStack(spacing: 8) {
            Text(fixing ? "Workers are fixing the selected findings." : "\(quest.findings.filter { $0.state == .open }.count) open · \(quest.findings.filter { $0.state == .fixed }.count) fixed")
                .font(.system(size: 13))
                .foregroundColor(Theme.secondaryText)
            if let errorMessage {
                Text(errorMessage).font(.system(size: 12)).foregroundColor(Theme.error)
            }
            Spacer()
            reviewCodeButton
            Button("Fix \(selected) selected") { orchestrator.fixSelectedFindings(quest.id) }
                .disabled(selected == 0 || fixing)
            Button("Re-run review") { orchestrator.rerunReview(quest.id) }
                .disabled(fixing)
            Button("Approve and continue") {
                do {
                    try orchestrator.approve(quest.id)
                    errorMessage = nil
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!quest.isReady(.review))
        }
        .padding(14)
    }

    @ViewBuilder
    private var reviewCodeButton: some View {
        let repositories = quest.worktrees.map(\.repositoryPath)
        if repositories.count == 1 {
            Button("Review code") { reviewingRepository = repositories[0] }
        } else if repositories.count > 1 {
            Menu("Review code") {
                ForEach(repositories, id: \.self) { path in
                    Button(URL(fileURLWithPath: path).lastPathComponent) { reviewingRepository = path }
                }
            }
            .fixedSize()
        }
    }

    private var shipStage: some View {
        VStack(alignment: .leading, spacing: 12) {
            if quest.completed {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill").foregroundColor(Theme.success)
                    Text("Quest complete. Every repository is shipped.")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Theme.primaryText)
                }
            } else {
                Text("For each repository, review the code, then push its quest branch and open a pull request, or leave the branch as it is.")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.secondaryText)
            }
            ForEach(quest.deliveries, id: \.repositoryPath) { delivery in
                DeliveryCard(quest: quest, delivery: delivery) { reviewingRepository = delivery.repositoryPath }
            }
            if let errorMessage {
                Text(errorMessage).font(.system(size: 12)).foregroundColor(Theme.error)
            }
            Spacer()
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.surfaceLowest)
    }

    private var ticketNumbers: [String: Int] {
        Dictionary(uniqueKeysWithValues: quest.tickets.enumerated().map { ($0.element.id, $0.offset + 1) })
    }

    private func artifactStage(markdown: String, empty: String) -> some View {
        VStack(spacing: 0) {
            if markdown.isEmpty {
                Text(empty)
                    .foregroundColor(Theme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                MarkdownWebView(markdown: markdown, backgroundColor: Theme.surfaceLowest, isDarkMode: colorScheme == .dark)
            }
            if shownStage == quest.stage {
                Rectangle().fill(Theme.border).frame(height: 1)
                approvalBar
            }
        }
        .background(Theme.surfaceLowest)
    }

    private var approvalBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(currentRun?.status == .awaitingApproval ? Theme.primary : Theme.warning)
                    .frame(width: 7, height: 7)
                Text(statusLine)
                    .font(.system(size: 13))
                    .foregroundColor(Theme.secondaryText)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                TextField("Request changes…", text: $feedback)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(sendFeedback)
                Button(ticketNoteCount > 0 ? "Request changes (\(ticketNoteCount) comments)" : "Request changes", action: sendFeedback)
                    .disabled(feedback.trimmingCharacters(in: .whitespaces).isEmpty && ticketNoteCount == 0)
                Button("Approve and continue") {
                    errorMessage = nil
                    Task {
                        do {
                            try await orchestrator.approveAndContinue(quest.id)
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!quest.isReady(quest.stage) || preparingWorktrees)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.error)
            }
        }
        .padding(14)
    }

    private var statusLine: String {
        switch currentRun?.status {
        case .awaitingApproval: return "Awaiting your approval: \(currentRun?.summary ?? "")"
        case .running: return "The lead is working on the \(quest.stage.title.lowercased())."
        default: return quest.stage.title
        }
    }

    private var ticketNoteCount: Int {
        quest.stage == .tickets ? quest.tickets.filter { $0.note != nil }.count : 0
    }

    private func sendFeedback() {
        orchestrator.requestChanges(quest.id, feedback: feedback)
        feedback = ""
    }
}

struct TicketCard: View {
    @Environment(AgentManager.self) private var agentManager
    let number: Int
    let ticket: QuestTicket
    let numbers: [String: Int]
    let questId: UUID
    let editable: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("#\(number)")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(Theme.secondaryText)
                Text(ticket.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.primaryText)
                Spacer()
                if ticket.done {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(Theme.success)
                }
                Text(URL(fileURLWithPath: ticket.repositoryPath).lastPathComponent)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Theme.onPrimaryContainer)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: Theme.radiusSmall).fill(Theme.primaryContainer))
            }
            if !ticket.dependsOn.isEmpty {
                Text("After " + ticket.dependsOn.map { numbers[$0].map { "#\($0)" } ?? $0 }.joined(separator: ", "))
                    .font(.system(size: 12))
                    .foregroundColor(Theme.secondaryText)
            }
            if !ticket.body.isEmpty {
                Text(ticket.body)
                    .font(.system(size: 13))
                    .foregroundColor(Theme.secondaryText)
                    .lineLimit(expanded ? nil : 3)
                    .textSelection(.enabled)
                Button(expanded ? "Show less" : "Show more") { expanded.toggle() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.primary)
            }
            NoteField(note: ticket.note, editable: editable && !ticket.done) {
                agentManager.quests.setTicketNote(questId, ticketId: ticket.id, note: $0)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLarge).fill(Theme.surfaceLow))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLarge).strokeBorder(Theme.border, lineWidth: 1))
    }
}

struct ImplementationRow: View {
    @Environment(AgentManager.self) private var agentManager
    let number: Int
    let ticket: QuestTicket
    let quest: Quest
    let numbers: [String: Int]

    private var orchestrator: QuestOrchestrator { agentManager.quests }
    private var status: TicketStatus { quest.status(of: ticket) }
    private var lastRun: QuestRun? { quest.runs.last { $0.ticketId == ticket.id } }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            statusIcon
                .frame(width: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("#\(number)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundColor(Theme.secondaryText)
                    Text(ticket.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Theme.primaryText)
                    Text(URL(fileURLWithPath: ticket.repositoryPath).lastPathComponent)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Theme.onPrimaryContainer)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall).fill(Theme.primaryContainer))
                }
                Text(statusText)
                    .font(.system(size: 12))
                    .foregroundColor(statusColor)
                if status == .done, let run = lastRun, let evidence = run.evidence {
                    Text("\(run.summary ?? "") · \(evidence.commits.count) commit\(evidence.commits.count == 1 ? "" : "s")")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.secondaryText)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            actions
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLarge).fill(Theme.surfaceLow))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLarge).strokeBorder(Theme.border, lineWidth: 1))
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch status {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundColor(Theme.success)
        case .working: ProgressView().controlSize(.small)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundColor(Theme.error)
        case .stopped: Image(systemName: "stop.circle").foregroundColor(Theme.secondaryText)
        case .waitingOnDependencies, .waitingForRepository, .notStarted: Image(systemName: "circle.dashed").foregroundColor(Theme.secondaryText)
        }
    }

    private var statusText: String {
        switch status {
        case .done: return "Done"
        case .working: return lastRun?.nudged == true ? "Working (reminded to finish)" : "Working"
        case .failed(let reason): return "Failed: \(reason)"
        case .stopped: return "Stopped"
        case .waitingOnDependencies(let ids): return "Waiting for " + ids.map { numbers[$0].map { "#\($0)" } ?? $0 }.joined(separator: ", ")
        case .waitingForRepository: return "Waiting for its repository's current ticket"
        case .notStarted: return "Not started"
        }
    }

    private var statusColor: Color {
        switch status {
        case .done: return Theme.success
        case .working: return Theme.warning
        case .failed: return Theme.error
        default: return Theme.secondaryText
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 6) {
            if let agentId = lastRun?.agentId, agentManager.hasAgent(agentId) {
                Button("Open worker") { orchestrator.openAgent(agentId) }
            }
            switch status {
            case .working:
                Button("Stop") { orchestrator.stopTicket(quest.id, ticketId: ticket.id) }
            case .failed, .stopped:
                Button("Retry") { orchestrator.retryTicket(quest.id, ticketId: ticket.id) }
                    .disabled(!orchestrator.canRetry(quest, ticketId: ticket.id))
                    .help(orchestrator.canRetry(quest, ticketId: ticket.id) ? "Start this ticket again" : "Waits for this repository's current ticket to finish")
            default:
                EmptyView()
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

struct FindingRow: View {
    @Environment(AgentManager.self) private var agentManager
    let finding: QuestFinding
    let questId: UUID
    let editable: Bool

    private var priorityColor: Color {
        switch finding.priority {
        case .p0: return Theme.error
        case .p1: return Theme.warning
        case .p2: return Theme.primary
        case .p3: return Theme.secondaryText
        }
    }

    private var stateText: String {
        switch finding.state {
        case .open: return "Open"
        case .skipped: return "Skipped"
        case .fixing: return "Fixing"
        case .fixed: return "Fixed"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(
                get: { finding.selected && finding.state == .open },
                set: { agentManager.quests.setFindingSelected(questId, findingId: finding.id, selected: $0) }
            ))
            .labelsHidden()
            .disabled(!editable || finding.state != .open)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(finding.priority.rawValue.uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(priorityColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall).strokeBorder(priorityColor, lineWidth: 1))
                    Text(finding.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Theme.primaryText)
                    Spacer()
                    Text(stateText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(finding.state == .fixed ? Theme.success : (finding.state == .fixing ? Theme.warning : Theme.secondaryText))
                }
                Text([URL(fileURLWithPath: finding.repositoryPath).lastPathComponent, finding.file.map { f in f + (finding.line.map { ":\($0)" } ?? "") }].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Theme.secondaryText)
                if !finding.body.isEmpty {
                    Text(finding.body)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.secondaryText)
                        .textSelection(.enabled)
                }
                NoteField(note: finding.note, editable: editable && [.open, .skipped].contains(finding.state)) {
                    agentManager.quests.setFindingNote(questId, findingId: finding.id, note: $0)
                }
                if let evidence = finding.evidence, finding.state == .fixed {
                    Text("Fix: \(evidence)")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.success)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLarge).fill(Theme.surfaceLow))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLarge).strokeBorder(Theme.border, lineWidth: 1))
        .opacity(finding.state == .skipped ? 0.6 : 1)
    }
}

struct DeliveryCard: View {
    @Environment(AgentManager.self) private var agentManager
    let quest: Quest
    let delivery: QuestDelivery
    let reviewCode: () -> Void
    @State private var error: String?
    @State private var pushing = false

    var body: some View {
        let details = agentManager.quests.deliveryDetails(quest, repositoryPath: delivery.repositoryPath)
        let branch = quest.worktrees.first { $0.repositoryPath == delivery.repositoryPath }?.branch ?? ""
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: delivery.outcome == nil ? "shippingbox" : "checkmark.circle.fill")
                    .foregroundColor(delivery.outcome == nil ? Theme.primary : Theme.success)
                Text(URL(fileURLWithPath: delivery.repositoryPath).lastPathComponent)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.primaryText)
                Text("\(branch) → \(details.base ?? "?") · \(details.commits) commit\(details.commits == 1 ? "" : "s")")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Review code", action: reviewCode)
                switch delivery.outcome {
                case .pullRequest:
                    if let link = delivery.pullRequestURL.flatMap(URL.init(string:)) {
                        Link("Open pull request", destination: link)
                            .font(.system(size: 12, weight: .medium))
                    }
                case .leftAsIs:
                    Text("Left as is").font(.system(size: 12, weight: .medium)).foregroundColor(Theme.secondaryText)
                case nil:
                    Button("Leave as is") { agentManager.quests.leaveAsIs(quest.id, repositoryPath: delivery.repositoryPath) }
                        .disabled(pushing)
                    Button {
                        Task { await push() }
                    } label: {
                        if pushing { ProgressView().controlSize(.small) } else { Text("Push and open PR") }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(pushing || details.base == nil || details.commits == 0)
                }
            }
            if let error {
                Text(error).font(.system(size: 12)).foregroundColor(Theme.error).textSelection(.enabled)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLarge).fill(Theme.surfaceLow))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLarge).strokeBorder(Theme.border, lineWidth: 1))
    }

    private func push() async {
        pushing = true
        defer { pushing = false }
        do {
            try await agentManager.quests.openPullRequest(quest.id, repositoryPath: delivery.repositoryPath)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct RepositoryRef: Identifiable { let id: String }

struct QuestCodeSheet: View {
    @Environment(AgentManager.self) private var agentManager
    @Environment(\.dismiss) private var dismiss
    let quest: Quest
    let repositoryPath: String
    @State private var diffs: [FileDiff]?
    @State private var selected: FileDiff.ID?

    private var worktreePath: String? { quest.worktrees.first { $0.repositoryPath == repositoryPath }?.path }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(URL(fileURLWithPath: repositoryPath).lastPathComponent)
                    .font(.system(size: 15, weight: .semibold))
                if let diffs {
                    Text("\(diffs.count) files · +\(diffs.reduce(0) { $0 + $1.additions }) −\(diffs.reduce(0) { $0 + $1.deletions })")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Theme.secondaryText)
                }
                Spacer()
                if let worktreePath {
                    Menu("Open in") {
                        ForEach(availableOpenWithApps, id: \.id) { app in
                            Button(app.name) { OpenWithProvider.open(worktreePath, with: app) }
                        }
                    }
                    .fixedSize()
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Rectangle().fill(Theme.border).frame(height: 1)
            content
        }
        .frame(minWidth: 960, minHeight: 620)
        .task {
            let loaded = await agentManager.quests.codeChanges(quest, repositoryPath: repositoryPath)
            diffs = loaded
            selected = loaded.first?.id
        }
    }

    @ViewBuilder
    private var content: some View {
        if let diffs {
            if diffs.isEmpty {
                Text("No committed changes on the quest branch yet.")
                    .foregroundColor(Theme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(diffs, selection: $selected) { diff in
                        HStack {
                            Text(diff.path)
                                .font(.system(size: 12, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.head)
                            Spacer()
                            Text("+\(diff.additions)").foregroundColor(Theme.success)
                            Text("−\(diff.deletions)").foregroundColor(Theme.error)
                        }
                        .font(.system(size: 11, design: .monospaced))
                    }
                    .frame(minWidth: 240, idealWidth: 300, maxWidth: 420)
                    if let diff = diffs.first(where: { $0.id == selected }) {
                        DiffView(diff: diff).frame(minWidth: 500)
                    } else {
                        Text("Select a file").foregroundColor(Theme.secondaryText).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct NoteField: View {
    let note: String?
    let editable: Bool
    let save: (String) -> Void
    @State private var editing = false
    @State private var draft = ""

    var body: some View {
        if editing {
            HStack(spacing: 6) {
                TextField("Your direction, e.g. go with option B", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .onSubmit(commit)
                Button("Save", action: commit)
                Button("Cancel") { editing = false }
            }
            .controlSize(.small)
        } else if let note {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "text.bubble.fill")
                    .foregroundColor(Theme.primary)
                Text(note)
                    .font(.system(size: 13))
                    .foregroundColor(Theme.primaryText)
                    .textSelection(.enabled)
                Spacer()
                if editable {
                    Button("Edit") { draft = note; editing = true }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.primary)
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: Theme.radiusSmall).fill(Theme.primaryContainer.opacity(0.35)))
        } else if editable {
            Button {
                draft = ""
                editing = true
            } label: {
                Label("Comment", systemImage: "text.bubble")
            }
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .foregroundColor(Theme.primary)
        }
    }

    private func commit() {
        save(draft)
        editing = false
    }
}
