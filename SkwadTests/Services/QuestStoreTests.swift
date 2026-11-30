import XCTest
@testable import Skwad

final class QuestStoreTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("QuestStoreTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    func testSavesLoadsInCreationOrderAndDeletes() throws {
        let store = QuestStore(directory: directory)
        var first = Quest(workspaceId: UUID(), title: "First", repositoryPaths: ["/src/a"], now: Date(timeIntervalSince1970: 100))
        first.requirements = "# Brief"
        let second = Quest(workspaceId: UUID(), title: "Second", repositoryPaths: ["/src/b"], now: Date(timeIntervalSince1970: 200))
        try store.save(second)
        try store.save(first)

        XCTAssertEqual(store.loadAll(), [first, second])

        try store.delete(first.id)
        XCTAssertEqual(store.loadAll(), [second])
        XCTAssertNoThrow(try store.delete(first.id), "deleting twice is harmless")
    }

    func testSkipsAnUnreadableFileAndKeepsTheRest() throws {
        let store = QuestStore(directory: directory)
        let quest = Quest(workspaceId: UUID(), title: "Kept", repositoryPaths: ["/src/a"])
        try store.save(quest)
        try Data("{ not json".utf8).write(to: directory.appendingPathComponent("\(UUID().uuidString).json"))

        XCTAssertEqual(store.loadAll(), [quest])
    }

    func testLoadingAMissingDirectoryReturnsNothing() {
        XCTAssertEqual(QuestStore(directory: directory).loadAll(), [])
    }
}
