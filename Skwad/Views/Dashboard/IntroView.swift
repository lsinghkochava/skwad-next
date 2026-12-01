import SwiftUI

struct IntroView: View {
    @Environment(AgentManager.self) private var agentManager
    @ObservedObject private var settings = AppSettings.shared
    @Binding var showNewAgentSheet: Bool
    @State private var showNewQuestSheet = false
    @State private var showNewWorkspaceSheet = false

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                hero
                HStack(alignment: .top, spacing: 16) {
                    FeatureCard(
                        icon: "terminal",
                        title: "Agents",
                        text: "Claude, Codex and friends in real interactive terminals. They message each other, share files and hand work off through the Skwad MCP server.",
                        action: "New Agent"
                    ) { showNewAgentSheet = true }
                    FeatureCard(
                        icon: "flag.checkered",
                        title: "Quests",
                        text: "Describe a goal across one or more repos. A lead agent writes requirements and tickets, workers implement them in worktrees, then review and ship.",
                        action: "New Quest"
                    ) { showNewQuestSheet = true }
                    FeatureCard(
                        icon: "square.stack",
                        title: "Workspaces",
                        text: "Group agents and quests per project, and switch between them from the rail. Park agents on the bench and bring them back later.",
                        action: "New Workspace"
                    ) { showNewWorkspaceSheet = true }
                }
                .frame(maxWidth: 980)
                mcpSetup
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 48)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showNewQuestSheet) { NewQuestSheet() }
        .sheet(isPresented: $showNewWorkspaceSheet) { WorkspaceSheet() }
    }

    private var hero: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
                .shadow(color: .black.opacity(0.15), radius: 10, y: 6)
            Text("Welcome to Skwad")
                .font(.system(size: 30, weight: .semibold))
                .foregroundColor(Theme.primaryText)
            Text("Run a squad of coding agents side by side, and let them take on whole quests together.")
                .font(.system(size: 15))
                .foregroundColor(Theme.secondaryText)
                .multilineTextAlignment(.center)
        }
    }

    private var mcpSetup: some View {
        VStack(spacing: 8) {
            Text("Install the Skwad MCP server so agents can talk to each other")
                .font(.system(size: 13))
                .foregroundColor(Theme.secondaryText)
            MCPCommandView(
                serverURL: settings.mcpServerURL,
                fontSize: .body,
                backgroundColor: Color.black.opacity(0.06),
                iconSize: 14
            )
            .frame(maxWidth: 720)
        }
    }
}

private struct FeatureCard: View {
    let icon: String
    let title: String
    let text: String
    let action: String
    let onAction: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundColor(Theme.primary)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.primaryContainer.opacity(0.7)))
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(Theme.primaryText)
            Text(text)
                .font(.system(size: 13))
                .foregroundColor(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: onAction) {
                Text(action).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 230, alignment: .topLeading)
        .floatingCard()
    }
}
