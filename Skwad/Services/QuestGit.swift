import Foundation

/// The git operations a quest performs, so orchestration can be tested without repositories.
protocol QuestGit {
    /// Creates a worktree on a new branch and returns the commit it starts from.
    func createWorktree(repoPath: String, branch: String, path: String) throws -> String
    /// Commits on the worktree's branch since `base`, newest first.
    func commits(in path: String, since base: String) -> [String]
    func head(in path: String) -> String?
    /// The branch the repository's primary checkout is on; quest branches merge into it.
    func currentBranch(in path: String) -> String?
    func hasUncommittedChanges(in path: String) -> Bool
    /// Merges `branch` into the checkout at `path`; a conflicted merge is aborted so the checkout is left as it was.
    func merge(branch: String, into path: String) throws
}

enum QuestGitError: LocalizedError, Equatable {
    case uncommittedChanges(String)
    case conflicts(base: String)

    var errorDescription: String? {
        switch self {
        case .uncommittedChanges(let path): return "\(URL(fileURLWithPath: path).lastPathComponent) has uncommitted changes. Commit or stash them, then merge again."
        case .conflicts(let base): return "Merging into \(base) conflicts. The repository's worker was asked to resolve it; merge again when it is done."
        }
    }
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

    func currentBranch(in path: String) -> String? {
        guard case .success(let output) = cli.run(["rev-parse", "--abbrev-ref", "HEAD"], in: path) else { return nil }
        let branch = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return branch == "HEAD" ? nil : branch
    }

    func hasUncommittedChanges(in path: String) -> Bool {
        guard case .success(let output) = cli.run(["status", "--porcelain", "--untracked-files=no"], in: path) else { return true }
        return !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func merge(branch: String, into path: String) throws {
        guard !hasUncommittedChanges(in: path) else { throw QuestGitError.uncommittedChanges(path) }
        if case .failure = cli.run(["merge", "--no-ff", "--no-edit", branch], in: path) {
            _ = cli.run(["merge", "--abort"], in: path)
            throw QuestGitError.conflicts(base: currentBranch(in: path) ?? "the base branch")
        }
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
