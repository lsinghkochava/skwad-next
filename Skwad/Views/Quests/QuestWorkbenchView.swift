import SwiftUI

struct QuestWorkbenchView: View {
    @Environment(AgentManager.self) private var agentManager
    @Environment(\.colorScheme) private var colorScheme
    let quest: Quest

    @State private var viewedStage: QuestStage?
    @State private var feedback = ""
    @State private var errorMessage: String?

    private var orchestrator: QuestOrchestrator { agentManager.quests }
    private var shownStage: QuestStage { viewedStage ?? quest.stage }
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
            Button("Open lead") { orchestrator.openLead(of: quest.id) }
                .buttonStyle(.bordered)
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
            artifactStage(markdown: quest.reviewSummary, empty: "The lead is reviewing the implementation.")
        default:
            VStack(spacing: 8) {
                Text(shownStage.title)
                    .font(.system(size: 15, weight: .semibold))
                Text("This stage arrives in a later build.")
                    .foregroundColor(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.surfaceLowest)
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
                            TicketCard(number: index + 1, ticket: ticket, numbers: ticketNumbers)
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
                Button("Request changes", action: sendFeedback)
                    .disabled(feedback.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Approve and continue") {
                    do {
                        try orchestrator.approve(quest.id)
                        errorMessage = nil
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!quest.isReady(quest.stage))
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

    private func sendFeedback() {
        orchestrator.requestChanges(quest.id, feedback: feedback)
        feedback = ""
    }
}

struct TicketCard: View {
    let number: Int
    let ticket: QuestTicket
    let numbers: [String: Int]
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
