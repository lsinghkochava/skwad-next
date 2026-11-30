import Foundation

/// The git operations a quest performs, so orchestration can be tested without repositories.
protocol QuestGit {
    /// Creates a worktree on a new branch and returns the commit it starts from.
    func createWorktree(repoPath: String, branch: String, path: String) throws -> String
    /// Commits on the worktree's branch since `base`, newest first.
    func commits(in path: String, since base: String) -> [String]
    func head(in path: String) -> String?
}

struct LiveQuestGit: QuestGit {
    private let cli = GitCLI.shared

    func createWorktree(repoPath: String, branch: String, path: String) throws -> String {
        try GitWorktreeManager.shared.createWorktree(repoPath: repoPath, branchName: branch, destinationPath: path)
        return try cli.run(["rev-parse", "HEAD"], in: path).get().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func commits(in path: String, since base: String) -> [String] {
        guard case .success(let output) = cli.run(["rev-list", "\(base)..HEAD"], in: path) else { return [] }
        return output.split(separator: "\n").map(String.init)
    }

    func head(in path: String) -> String? {
        guard case .success(let output) = cli.run(["rev-parse", "HEAD"], in: path) else { return nil }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum QuestNaming {
    /// `quest/<slug>-<suffix>`: readable, and unique across quests with similar titles.
    static func branch(for title: String, suffix: String = String(UUID().uuidString.prefix(4)).lowercased()) -> String {
        let slug = title.lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : "-" }
            .reduce(into: "") { result, char in if !(char == "-" && result.hasSuffix("-")) { result.append(char) } }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "quest/\(String(slug.prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "-")))-\(suffix)"
    }
}
