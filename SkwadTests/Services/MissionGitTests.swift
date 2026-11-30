import XCTest
@testable import Skwad

final class MissionGitTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MissionGitTests-\(UUID().uuidString)")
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

        let path = root.appendingPathComponent("api-mission").path
        let base = try LiveMissionGit().createWorktree(repoPath: repo.path, branch: "mission/csv-ab12", path: path)
        XCTAssertEqual(base, head)
        XCTAssertEqual(LiveMissionGit().commits(in: path, since: base), [])

        try git(["commit", "-q", "--allow-empty", "-m", "ticket work"], in: URL(fileURLWithPath: path))
        let work = try git(["rev-parse", "HEAD"], in: URL(fileURLWithPath: path))
        XCTAssertEqual(LiveMissionGit().commits(in: path, since: base), [work])
        XCTAssertEqual(try git(["rev-parse", "HEAD"], in: repo), head, "the primary checkout is untouched")
    }
}
