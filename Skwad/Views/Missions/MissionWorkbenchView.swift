import SwiftUI

struct MissionWorkbenchView: View {
    @Environment(AgentManager.self) private var agentManager
    @Environment(\.colorScheme) private var colorScheme
    let mission: Mission

    @State private var viewedStage: MissionStage?
    @State private var feedback = ""
    @State private var errorMessage: String?

    private var orchestrator: MissionOrchestrator { agentManager.missions }
    private var shownStage: MissionStage { viewedStage ?? mission.stage }
    private var currentRun: MissionRun? { mission.runs.last { $0.stage == mission.stage } }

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
        .onChange(of: mission.stage) { _, _ in viewedStage = nil }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "flag.checkered")
                .foregroundColor(Theme.primary)
            Text(mission.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(Theme.primaryText)
                .lineLimit(1)
            Spacer()
            Button("Open lead") { orchestrator.openLead(of: mission.id) }
                .buttonStyle(.bordered)
            Button {
                orchestrator.activeMissionId = nil
            } label: {
                Image(systemName: "xmark")
                    .foregroundColor(Theme.secondaryText)
            }
            .buttonStyle(.plain)
            .help("Close mission")
        }
        .padding(.horizontal, 24)
        .padding(.top, 40)
        .padding(.bottom, 14)
    }

    private var stageTabs: some View {
        HStack(spacing: 6) {
            ForEach(MissionStage.allCases, id: \.self) { stage in
                let reached = MissionStage.allCases.firstIndex(of: stage)! <= MissionStage.allCases.firstIndex(of: mission.stage)!
                Button {
                    viewedStage = stage == mission.stage ? nil : stage
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(stage == mission.stage ? Theme.primary : (reached ? Theme.success : Theme.border))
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
            artifactStage(markdown: mission.requirements, empty: "The lead is interviewing you in its terminal. The brief appears here once it is saved.")
        case .review:
            artifactStage(markdown: mission.reviewSummary, empty: "The lead is reviewing the implementation.")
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

    private func artifactStage(markdown: String, empty: String) -> some View {
        VStack(spacing: 0) {
            if markdown.isEmpty {
                Text(empty)
                    .foregroundColor(Theme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                MarkdownWebView(markdown: markdown, backgroundColor: Theme.surfaceLowest, isDarkMode: colorScheme == .dark)
            }
            if shownStage == mission.stage {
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
                        try orchestrator.approve(mission.id)
                        errorMessage = nil
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!mission.isReady(mission.stage))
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
        case .running: return "The lead is working on the \(mission.stage.title.lowercased())."
        default: return mission.stage.title
        }
    }

    private func sendFeedback() {
        orchestrator.requestChanges(mission.id, feedback: feedback)
        feedback = ""
    }
}
