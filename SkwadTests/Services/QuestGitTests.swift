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

    func testMergesTheQuestBranchIntoTheMainCheckout() throws {
        let (repo, worktree) = try makeRepo()
        try "two\n".write(to: URL(fileURLWithPath: worktree).appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try git(["commit", "-q", "-am", "quest work"], in: URL(fileURLWithPath: worktree))

        XCTAssertEqual(LiveQuestGit().currentBranch(in: repo.path), "main")
        try LiveQuestGit().merge(branch: "quest/x-ab12", into: repo.path, base: "main")
        XCTAssertEqual(try String(contentsOf: repo.appendingPathComponent("file.txt"), encoding: .utf8), "two\n")
    }

    func testAConflictingMergeIsAbortedAndADirtyCheckoutIsRefused() throws {
        let (repo, worktree) = try makeRepo()
        try "quest\n".write(to: URL(fileURLWithPath: worktree).appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try git(["commit", "-q", "-am", "quest change"], in: URL(fileURLWithPath: worktree))
        try "main\n".write(to: repo.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try git(["commit", "-q", "-am", "main change"], in: repo)

        XCTAssertThrowsError(try LiveQuestGit().merge(branch: "quest/x-ab12", into: repo.path, base: "main")) {
            XCTAssertEqual($0 as? QuestGitError, .conflicts(base: "main"))
        }
        XCTAssertFalse(LiveQuestGit().hasUncommittedChanges(in: repo.path), "the aborted merge leaves the checkout clean")
        XCTAssertEqual(try String(contentsOf: repo.appendingPathComponent("file.txt"), encoding: .utf8), "main\n")

        try "dirty\n".write(to: repo.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try LiveQuestGit().merge(branch: "quest/x-ab12", into: repo.path, base: "main")) {
            XCTAssertEqual($0 as? QuestGitError, .uncommittedChanges(repo.path))
        }
    }

    func testTheWorktreeComesFromTheDefaultBranchNotTheCheckedOutFeatureBranchAndMergesRefuseOtherBranches() throws {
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

        try git(["commit", "-q", "--allow-empty", "-m", "quest work"], in: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try LiveQuestGit().merge(branch: "quest/probe-ab12", into: repo.path, base: "main")) {
            XCTAssertEqual($0 as? QuestGitError, .wrongBranch(expected: "main", actual: "fix/pusher-drain-on-shutdown"))
        }
        XCTAssertEqual(try git(["log", "-1", "--format=%s"], in: repo), "unrelated feature work", "the feature branch is untouched")
    }
}
