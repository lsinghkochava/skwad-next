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
        .overlay(alignment: .bottomLeading) {
            ThemeToggleButton().padding(.bottom, 14).padding(.leading, 12)
        }
        .sheet(isPresented: $showNewQuestSheet) { NewQuestSheet() }
        .sheet(isPresented: $showNewWorkspaceSheet) { WorkspaceSheet() }
    }

    private var hero: some View {
        VStack(spacing: 10) {
            // applicationIconImage can come from a stale icon cache; read the bundle's own icns.
            Image(nsImage: Bundle.main.image(forResource: "AppIcon") ?? NSApplication.shared.applicationIconImage)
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
                backgroundColor: Theme.surfaceLow,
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
        .background(Theme.surfaceLow.opacity(0.88))
        .floatingCard()
    }
}

/// What an empty workspace shows: that it is empty, and the two ways to start in it.
struct EmptyWorkspaceView: View {
    @Environment(AgentManager.self) private var agentManager
    @Binding var showNewAgentSheet: Bool
    @State private var showNewQuestSheet = false

    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 8) {
                Image(systemName: "square.dashed")
                    .font(.system(size: 30, weight: .light))
                    .foregroundColor(Theme.secondaryText)
                Text("\(agentManager.currentWorkspace?.name ?? "This workspace") is empty")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(Theme.primaryText)
                Text("Start an agent in a repository, or describe a goal and let a quest plan, build and review it.")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
            }
            HStack(spacing: 12) {
                StartTile(icon: "terminal", title: "New Agent", text: "Claude, Codex or a shell, working in a folder.") { showNewAgentSheet = true }
                StartTile(icon: "flag.checkered", title: "New Quest", text: "A lead and workers take a goal from brief to review.") { showNewQuestSheet = true }
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showNewQuestSheet) { NewQuestSheet() }
    }
}

private struct StartTile: View {
    let icon: String
    let title: String
    let text: String
    let onTap: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(Theme.primary)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.primaryContainer.opacity(0.7)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Theme.primaryText)
                    Text(text)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(width: 250, alignment: .leading)
            .background(hovering ? Theme.surfaceBase : Theme.surfaceLow.opacity(0.88))
            .floatingCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
