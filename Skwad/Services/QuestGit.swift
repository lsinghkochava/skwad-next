import Foundation

/// The git operations a quest performs, so orchestration can be tested without repositories.
protocol QuestGit {
    /// Creates a worktree on a new branch cut from the repository's default branch, never from whatever happens to be checked out.
    func createWorktree(repoPath: String, branch: String, path: String) throws -> WorktreeBase
    /// Commits on the worktree's branch since `base`, newest first.
    func commits(in path: String, since base: String) -> [String]
    func head(in path: String) -> String?
    /// The branch the repository's primary checkout is on; quest branches merge into it.
    func currentBranch(in path: String) -> String?
    func hasUncommittedChanges(in path: String) -> Bool
    /// Merges `branch` into `base` in the checkout at `path`, which must have `base` checked out; a conflicted merge is aborted.
    func merge(branch: String, into path: String, base: String) throws
}

struct WorktreeBase: Equatable {
    let sha: String
    let branch: String?
}

enum QuestGitError: LocalizedError, Equatable {
    case uncommittedChanges(String)
    case conflicts(base: String)
    case wrongBranch(expected: String, actual: String?)

    var errorDescription: String? {
        switch self {
        case .uncommittedChanges(let path): return "\(URL(fileURLWithPath: path).lastPathComponent) has uncommitted changes. Commit or stash them, then merge again."
        case .conflicts(let base): return "Merging into \(base) conflicts. The repository's worker was asked to resolve it; merge again when it is done."
        case .wrongBranch(let expected, let actual): return "The quest merges into \(expected), but the main checkout is on \(actual ?? "a detached HEAD"). Check out \(expected) there, then merge again."
        }
    }
}

struct LiveQuestGit: QuestGit {
    private let cli = GitCLI.shared

    func createWorktree(repoPath: String, branch: String, path: String) throws -> WorktreeBase {
        // Best effort: offline or remote-less repositories still get a worktree from their local default branch.
        _ = cli.run(["fetch", "--quiet", "origin"], in: repoPath)
        let start = defaultStart(in: repoPath)
        var args = ["worktree", "add", "-b", branch, path]
        if let ref = start?.ref { args.append(ref) }
        _ = try cli.run(args, in: repoPath).get()
        let sha = try cli.run(["rev-parse", "HEAD"], in: path).get().trimmingCharacters(in: .whitespacesAndNewlines)
        return WorktreeBase(sha: sha, branch: start?.branch ?? currentBranch(in: repoPath))
    }

    /// origin's default branch when there is one, else a local main or master.
    private func defaultStart(in repoPath: String) -> (ref: String, branch: String)? {
        if case .success(let output) = cli.run(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], in: repoPath) {
            let ref = output.trimmingCharacters(in: .whitespacesAndNewlines)
            if ref.hasPrefix("origin/") { return (ref, String(ref.dropFirst("origin/".count))) }
        }
        for name in ["main", "master"] {
            if case .success = cli.run(["rev-parse", "--verify", "--quiet", "refs/remotes/origin/\(name)"], in: repoPath) { return ("origin/\(name)", name) }
        }
        for name in ["main", "master"] {
            if case .success = cli.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(name)"], in: repoPath) { return (name, name) }
        }
        return nil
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

    func merge(branch: String, into path: String, base: String) throws {
        let current = currentBranch(in: path)
        guard current == base else { throw QuestGitError.wrongBranch(expected: base, actual: current) }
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
