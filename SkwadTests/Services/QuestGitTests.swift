import XCTest
@testable import Skwad

final class QuestGitTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("QuestGitTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func git(_ args: [String], in dir: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"] + args
        process.currentDirectoryURL = dir
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(args.joined(separator: " ")) failed")
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testCreatesAWorktreeAtTheRepoHeadAndListsOnlyCommitsMadeSince() throws {
        let repo = root.appendingPathComponent("api")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"], in: repo)
        try git(["commit", "-q", "--allow-empty", "-m", "initial"], in: repo)
        let head = try git(["rev-parse", "HEAD"], in: repo)

        let path = root.appendingPathComponent("api-quest").path
        let base = try LiveQuestGit().createWorktree(repoPath: repo.path, branch: "quest/csv-ab12", path: path).sha
        XCTAssertEqual(base, head)
        XCTAssertEqual(LiveQuestGit().commits(in: path, since: base), [])

        try git(["commit", "-q", "--allow-empty", "-m", "ticket work"], in: URL(fileURLWithPath: path))
        let work = try git(["rev-parse", "HEAD"], in: URL(fileURLWithPath: path))
        XCTAssertEqual(LiveQuestGit().commits(in: path, since: base), [work])
        XCTAssertEqual(try git(["rev-parse", "HEAD"], in: repo), head, "the primary checkout is untouched")
    }

    private func makeRepo() throws -> (repo: URL, worktree: String) {
        let repo = root.appendingPathComponent("api")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"], in: repo)
        try "one\n".write(to: repo.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try git(["add", "file.txt"], in: repo)
        try git(["commit", "-q", "-m", "initial"], in: repo)
        let worktree = root.appendingPathComponent("api-quest").path
        _ = try LiveQuestGit().createWorktree(repoPath: repo.path, branch: "quest/x-ab12", path: worktree)
        return (repo, worktree)
    }

    func testTheDiffShowsOnlyWhatTheQuestBranchCommitted() throws {
        let (_, worktree) = try makeRepo()
        let base = try XCTUnwrap(LiveQuestGit().head(in: worktree))
        try "two\n".write(to: URL(fileURLWithPath: worktree).appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try git(["commit", "-q", "-am", "quest work"], in: URL(fileURLWithPath: worktree))
        try "uncommitted\n".write(to: URL(fileURLWithPath: worktree).appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)

        let diffs = LiveQuestGit().diff(in: worktree, since: base)
        XCTAssertEqual(diffs.map(\.path), ["file.txt"])
        XCTAssertEqual(diffs.first?.additions, 1)
        XCTAssertEqual(diffs.first?.deletions, 1)
    }

    func testPushingSendsTheQuestBranchToOriginEvenWhenThePullRequestCannotOpen() throws {
        let (repo, worktree) = try makeRepo()
        let remote = root.appendingPathComponent("remote.git")
        try git(["init", "-q", "--bare", remote.path], in: root)
        try git(["remote", "add", "origin", remote.path], in: repo)
        try git(["commit", "-q", "--allow-empty", "-m", "quest work"], in: URL(fileURLWithPath: worktree))

        XCTAssertThrowsError(try LiveQuestGit().pushAndOpenPullRequest(in: worktree, branch: "quest/x-ab12", base: "main", title: "X", body: "")) { error in
            switch error as? QuestGitError {
            case .pullRequestFailed?, .ghMissing?: break
            default: XCTFail("expected a pull request error for a non-GitHub remote, got \(error)")
            }
        }
        XCTAssertEqual(try git(["rev-parse", "refs/heads/quest/x-ab12"], in: remote), try git(["rev-parse", "HEAD"], in: URL(fileURLWithPath: worktree)))
    }

    func testTheWorktreeComesFromTheDefaultBranchNotTheCheckedOutFeatureBranch() throws {
        let repo = root.appendingPathComponent("bbq")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"], in: repo)
        try git(["commit", "-q", "--allow-empty", "-m", "main work"], in: repo)
        let mainHead = try git(["rev-parse", "HEAD"], in: repo)
        try git(["checkout", "-q", "-b", "fix/pusher-drain-on-shutdown"], in: repo)
        try git(["commit", "-q", "--allow-empty", "-m", "unrelated feature work"], in: repo)

        let path = root.appendingPathComponent("bbq-quest").path
        let base = try LiveQuestGit().createWorktree(repoPath: repo.path, branch: "quest/probe-ab12", path: path)
        XCTAssertEqual(base, WorktreeBase(sha: mainHead, branch: "main"), "cut from main, not the checked-out feature branch")
    }
}
