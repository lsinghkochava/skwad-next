import SwiftUI

extension Notification.Name {
    static let closeWorkspace = Notification.Name("closeWorkspace")
}

struct WorkspaceBarView: View {
    @Environment(AgentManager.self) var agentManager
    @ObservedObject private var settings = AppSettings.shared
    @Binding var sidebarVisible: Bool

    @State private var showingNewWorkspaceSheet = false
    @State private var showingNewAgentSheet = false
    @State private var showingNewQuestSheet = false
    @State private var workspaceToEdit: Workspace?
    @State private var workspaceToRestart: Workspace?
    @State private var workspaceToClose: Workspace?
    @State private var workspaceToDetach: Workspace?
    @State private var suppressDetachWarning = false

    var body: some View {
        VStack(spacing: 0) {
        ScrollView {
            LazyVStack(spacing: 8) {
                Spacer(minLength: 32)

                // Global dashboard button
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        agentManager.showGlobalDashboard.toggle()
                        if agentManager.showGlobalDashboard {
                            agentManager.showDashboard = false
                        }
                    }
                } label: {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundColor(agentManager.showGlobalDashboard ? Theme.primaryText : Theme.secondaryText)
                        .frame(width: WorkspaceAvatarView.size, height: WorkspaceAvatarView.size)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.radiusLarge)
                                .fill(Theme.surfaceLowest)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.radiusLarge)
                                .strokeBorder(agentManager.showGlobalDashboard ? Theme.borderStrong : Theme.border, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Global Dashboard")

                // Workspace list
                ForEach(agentManager.attachedWorkspaces) { workspace in
                    WorkspaceAvatarView(
                        workspace: workspace,
                        isSelected: !agentManager.showGlobalDashboard && workspace.id == agentManager.currentWorkspaceId,
                        activityStatus: agentManager.workspaceStatus(workspace)
                    )
                    .onTapGesture {
                        agentManager.showGlobalDashboard = false
                        agentManager.switchToWorkspace(workspace.id)
                    }
                    .contextMenu {
                        Button {
                            workspaceToEdit = workspace
                        } label: {
                            Label("Edit Workspace...", systemImage: "pencil")
                        }

                        Button {
                            workspaceToRestart = workspace
                        } label: {
                            Label("Restart Workspace", systemImage: "arrow.clockwise")
                        }
                        .disabled(workspace.agentIds.isEmpty)

                        Divider()

                        Button {
                            if agentManager.detachNeedsConfirmation(workspace) {
                                suppressDetachWarning = settings.suppressDetachWarning
                                workspaceToDetach = workspace
                            } else {
                                agentManager.detachWorkspace(workspace)
                            }
                        } label: {
                            Label("Detach to Window", systemImage: "macwindow.on.rectangle")
                        }

                        Divider()

                        Button(role: .destructive) {
                            workspaceToClose = workspace
                        } label: {
                            Label("Close Workspace", systemImage: "xmark.circle")
                        }
                    }
                    .draggable(workspace.id.uuidString) {
                        WorkspaceAvatarView(
                            workspace: workspace,
                            isSelected: true,
                            activityStatus: nil
                        )
                        .opacity(0.8)
                    }
                    .dropDestination(for: String.self) { items, _ in
                        guard let droppedId = items.first,
                              let droppedUUID = UUID(uuidString: droppedId),
                              let fromIndex = agentManager.workspaces.firstIndex(where: { $0.id == droppedUUID }),
                              let toIndex = agentManager.workspaces.firstIndex(where: { $0.id == workspace.id }) else {
                            return false
                        }
                        if fromIndex != toIndex {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                let destination = toIndex > fromIndex ? toIndex + 1 : toIndex
                                agentManager.moveWorkspace(from: IndexSet(integer: fromIndex), to: destination)
                            }
                        }
                        return true
                    }
                }

                CreateMenu(
                    onNewAgent: { showingNewAgentSheet = true },
                    onNewQuest: { showingNewQuestSheet = true },
                    onNewWorkspace: { showingNewWorkspaceSheet = true }
                )
            }
            .padding(.horizontal, 10)
        }

            ThemeToggleButton()
                .padding(.bottom, 14)
        }
        .frame(width: 56)
        .background(Theme.shellSidebar)
        .sheet(isPresented: $showingNewWorkspaceSheet) {
            WorkspaceSheet()
        }
        .sheet(isPresented: $showingNewAgentSheet) {
            AgentSheet()
        }
        .sheet(isPresented: $showingNewQuestSheet) {
            NewQuestSheet()
        }
        .sheet(item: $workspaceToEdit) { workspace in
            WorkspaceSheet(workspace: workspace)
        }
        .onReceive(NotificationCenter.default.publisher(for: .closeWorkspace)) { notification in
            if let workspace = notification.object as? Workspace {
                workspaceToClose = workspace
            }
        }
        .alert("Restart Workspace", isPresented: Binding(
            get: { workspaceToRestart != nil },
            set: { if !$0 { workspaceToRestart = nil } }
        )) {
            Button("Cancel", role: .cancel) {
                workspaceToRestart = nil
            }
            Button("Restart All", role: .destructive) {
                if let workspace = workspaceToRestart {
                    restartWorkspace(workspace)
                }
                workspaceToRestart = nil
            }
        } message: {
            if let workspace = workspaceToRestart {
                let count = workspace.agentIds.count
                Text("This will restart \(count) agent\(count == 1 ? "" : "s") in \"\(workspace.name)\", resetting their context.")
            }
        }
        .alert("Close Workspace", isPresented: Binding(
            get: { workspaceToClose != nil },
            set: { if !$0 { workspaceToClose = nil } }
        )) {
            Button("Cancel", role: .cancel) {
                workspaceToClose = nil
            }
            Button("Close", role: .destructive) {
                if let workspace = workspaceToClose {
                    agentManager.removeWorkspace(workspace)
                }
                workspaceToClose = nil
            }
        } message: {
            if let workspace = workspaceToClose {
                let count = workspace.agentIds.count
                if count > 0 {
                    Text("This will close \(count) agent\(count == 1 ? "" : "s") in \"\(workspace.name)\".")
                } else {
                    Text("Close workspace \"\(workspace.name)\"?")
                }
            }
        }
        .sheet(item: $workspaceToDetach) { workspace in
            DetachConfirmationSheet(
                workspaceName: workspace.name,
                suppressWarning: $suppressDetachWarning
            ) {
                // On confirm
                if suppressDetachWarning {
                    settings.suppressDetachWarning = true
                }
                agentManager.detachWorkspace(workspace)
                workspaceToDetach = nil
            } onCancel: {
                workspaceToDetach = nil
            }
        }
    }

    private func restartWorkspace(_ workspace: Workspace) {
        let agents = agentManager.agents.filter { workspace.agentIds.contains($0.id) }
        for agent in agents {
            agentManager.restartAgent(agent)
        }
    }
}

// MARK: - Workspace Avatar View

/// The one place to create things: agents, quests, workspaces, or a saved bench agent.
struct CreateMenu: View {
    @Environment(AgentManager.self) private var agentManager
    @ObservedObject private var settings = AppSettings.shared
    let onNewAgent: () -> Void
    let onNewQuest: () -> Void
    let onNewWorkspace: () -> Void

    var body: some View {
        Menu {
            Button("New Agent…", systemImage: "person.badge.plus", action: onNewAgent)
            Button("New Quest…", systemImage: "flag.checkered", action: onNewQuest)
                .disabled(agentManager.attachedWorkspaces.isEmpty)
            Button("New Workspace…", systemImage: "square.stack", action: onNewWorkspace)
            if !settings.benchAgents.isEmpty {
                Divider()
                Menu("From Bench") {
                    ForEach(settings.benchAgents) { benchAgent in
                        Button("\(benchAgent.avatar) \(benchAgent.name)") {
                            agentManager.deployBenchAgent(benchAgent)
                        }
                    }
                    Divider()
                    Menu("Remove from Bench") {
                        ForEach(settings.benchAgents) { benchAgent in
                            Button("\(benchAgent.avatar) \(benchAgent.name)", role: .destructive) {
                                settings.removeFromBench(benchAgent)
                            }
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 15, weight: .light))
                .foregroundColor(Theme.secondaryText)
                .frame(width: WorkspaceAvatarView.size, height: WorkspaceAvatarView.size)
                .background(RoundedRectangle(cornerRadius: Theme.radiusLarge).fill(Theme.surfaceLowest))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusLarge).strokeBorder(Theme.border, lineWidth: 1))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .focusable(false)
        .help("New agent, quest or workspace")
    }
}

struct ThemeToggleButton: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { settings.toggleAppearance() }
        } label: {
            Image(systemName: colorScheme == .dark ? "sun.max" : "moon")
                .font(.system(size: 15))
                .foregroundColor(Theme.secondaryText)
                .frame(width: WorkspaceAvatarView.size, height: WorkspaceAvatarView.size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(colorScheme == .dark ? "Switch to light" : "Switch to dark")
    }
}

struct WorkspaceAvatarView: View {
    let workspace: Workspace
    let isSelected: Bool
    let activityStatus: AgentState?

    static let size: CGFloat = 35

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: Theme.radiusLarge)
                .fill(workspace.color.opacity(isSelected ? 1 : 0.55))
                .frame(width: Self.size, height: Self.size)
                .overlay(
                    Text(workspace.initials)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                )
                .padding(2)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusLarge + 2)
                        .strokeBorder(isSelected ? workspace.color : Color.clear, lineWidth: 2)
                )

            if let status = activityStatus {
                Circle()
                    .fill(status.color)
                    .frame(width: 9, height: 9)
                    .overlay(Circle().strokeBorder(Theme.surfaceLowest, lineWidth: 2))
                    .offset(x: 1, y: 1)
            }
        }
        .frame(width: Self.size + 4, height: Self.size + 4)
        .help(workspace.name)
    }
}

// MARK: - Detach Confirmation Sheet

struct DetachConfirmationSheet: View {
    let workspaceName: String
    @Binding var suppressWarning: Bool
    let onConfirm: () -> Void
    let onCancel: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "macwindow.on.rectangle")
                .font(.system(size: 32))
                .foregroundColor(Theme.primary)

            Text("Detach Workspace?")
                .font(.headline)

            Text("All agents in \"\(workspaceName)\" will be restarted.")
                .font(.body)
                .foregroundColor(Theme.secondaryText)
                .multilineTextAlignment(.center)

            Toggle("Don't ask again", isOn: $suppressWarning)
                .font(.callout)
                .padding(.top, 4)

            HStack {
                Button("Cancel") {
                    dismiss()
                    onCancel()
                }
                .keyboardShortcut(.escape, modifiers: [])

                Spacer()

                Button("Detach") {
                    dismiss()
                    onConfirm()
                }
                .keyboardShortcut(.return, modifiers: [])
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .frame(width: 320)
    }
}

// Preview helper to create a populated AgentManager
@MainActor
private func previewAgentManager() -> AgentManager {
    let manager = AgentManager()
    manager.workspaces = [
        Workspace(name: "Skwad", colorHex: WorkspaceColor.blue.rawValue),
        Workspace(name: "My Project", colorHex: WorkspaceColor.purple.rawValue),
        Workspace(name: "Work", colorHex: WorkspaceColor.green.rawValue),
        Workspace(name: "Side Project", colorHex: WorkspaceColor.orange.rawValue),
    ]
    manager.currentWorkspaceId = manager.workspaces[0].id
    return manager
}

#Preview {
    HStack(spacing: 0) {
        WorkspaceBarView(sidebarVisible: .constant(true))
            .environment(previewAgentManager())

        Rectangle()
            .fill(Color(nsColor: .windowBackgroundColor))
            .frame(width: 200)
    }
    .frame(height: 400)
}
