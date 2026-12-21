import Foundation

/// The git operations a quest performs, so orchestration can be tested without repositories.
protocol QuestGit {
    /// Creates a worktree on a new branch cut from the repository's default branch, never from whatever happens to be checked out.
    func createWorktree(repoPath: String, branch: String, path: String) throws -> WorktreeBase
    /// Commits on the worktree's branch since `base`, newest first.
    func commits(in path: String, since base: String) -> [String]
    func head(in path: String) -> String?
    func currentBranch(in path: String) -> String?
    func diff(in path: String, since base: String) -> [FileDiff]
    /// Pushes the branch to origin and opens a pull request against `base` (or finds the one already open); returns its URL.
    func pushAndOpenPullRequest(in path: String, branch: String, base: String, title: String, body: String) throws -> String
}

struct WorktreeBase: Equatable {
    let sha: String
    let branch: String?
}

enum QuestGitError: LocalizedError, Equatable {
    case pushFailed(String)
    case pullRequestFailed(String)
    case ghMissing

    var errorDescription: String? {
        switch self {
        case .pushFailed(let message): return "Push failed: \(message)"
        case .pullRequestFailed(let message): return "Opening the pull request failed: \(message)"
        case .ghMissing: return "The GitHub CLI (gh) is not installed."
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

    func diff(in path: String, since base: String) -> [FileDiff] {
        guard case .success(let output) = cli.run(["diff", "--no-color", base, "HEAD"], in: path) else { return [] }
        return GitOutputParser.parseDiff(output)
    }

    func pushAndOpenPullRequest(in path: String, branch: String, base: String, title: String, body: String) throws -> String {
        if case .failure(let error) = cli.run(["push", "-u", "origin", "\(branch):refs/heads/\(branch)"], in: path) {
            throw QuestGitError.pushFailed(error.localizedDescription)
        }
        guard let gh = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"].first(where: FileManager.default.isExecutableFile) else {
            throw QuestGitError.ghMissing
        }
        let created = Self.run(gh, ["pr", "create", "--base", base, "--head", branch, "--title", title, "--body", body], in: path)
        if created.status == 0, let url = created.output.split(separator: "\n").last(where: { $0.hasPrefix("https://") }) {
            return String(url)
        }
        // A retry after a successful create would fail with "already exists"; reuse the open one.
        let existing = Self.run(gh, ["pr", "view", branch, "--json", "url", "--jq", ".url"], in: path)
        if existing.status == 0, existing.output.hasPrefix("https://") { return existing.output }
        throw QuestGitError.pullRequestFailed(created.error.isEmpty ? created.output : created.error)
    }

    private static func run(_ executable: String, _ arguments: [String], in path: String) -> (status: Int32, output: String, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: path)
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch { return (-1, "", error.localizedDescription) }
        let output = out.fileHandleForReading.readDataToEndOfFile()
        let error = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let trim = { (data: Data) in String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        return (process.terminationStatus, trim(output), trim(error))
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
