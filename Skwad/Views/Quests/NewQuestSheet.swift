import SwiftUI

struct NewQuestSheet: View {
    @Environment(AgentManager.self) private var agentManager
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var selectedRepositories: Set<String> = []
    @State private var agentType = "claude"

    /// The repositories a quest can target: the folders of this workspace's agents.
    static func repositories(from agents: [Agent]) -> [String] {
        var seen = Set<String>()
        return agents.filter { !$0.isCompanion && !$0.isShell }.map(\.folder).filter { seen.insert($0).inserted }
    }

    private var repositories: [String] { Self.repositories(from: agentManager.currentWorkspaceAgents) }
    private var orderedSelection: [String] { repositories.filter(selectedRepositories.contains) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("New Quest")
                    .font(.system(size: 17, weight: .semibold))
                Text("A lead agent shapes the brief with you, then tickets, implementation, review and ship.")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.secondaryText)
            }

            Form {
                Section("What should this quest deliver?") {
                    TextField("", text: $title, prompt: Text("Describe the outcome, constraints and how you'll know it works. The first line becomes the quest's title."), axis: .vertical)
                        .lineLimit(6...14)
                        .labelsHidden()
                }
                Picker("Lead agent", selection: $agentType) {
                    Text("Claude Code").tag("claude")
                    Text("Codex").tag("codex")
                }
                Section("Repositories") {
                    if repositories.isEmpty {
                        Text("Add an agent for each repository to this workspace first.")
                            .foregroundColor(Theme.secondaryText)
                    }
                    ForEach(repositories, id: \.self) { path in
                        Toggle(isOn: Binding(
                            get: { selectedRepositories.contains(path) },
                            set: { isOn in if isOn { selectedRepositories.insert(path) } else { selectedRepositories.remove(path) } }
                        )) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(URL(fileURLWithPath: path).lastPathComponent)
                                Text(path).font(.system(size: 11)).foregroundColor(Theme.secondaryText)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Start Quest") {
                    guard let workspaceId = agentManager.currentWorkspaceId else { return }
                    agentManager.quests.createQuest(description: title, workspaceId: workspaceId, repositoryPaths: orderedSelection, agentType: agentType)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || selectedRepositories.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 560, height: 640)
        .onAppear {
            if repositories.count == 1 { selectedRepositories = Set(repositories) }
        }
    }
}
