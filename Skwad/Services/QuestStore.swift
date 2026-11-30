import Foundation
import os

/// One JSON file per quest, so a corrupt or hand-edited file only loses that quest.
struct QuestStore {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.kochava.skwad", category: "QuestStore")

    let directory: URL

    static var defaultDirectory: URL {
        // Tests create AgentManagers that recover quests on init; they must never touch the user's real quests.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return FileManager.default.temporaryDirectory.appendingPathComponent("skwad-test-quests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Skwad/quests", isDirectory: true)
    }

    init(directory: URL = QuestStore.defaultDirectory) {
        self.directory = directory
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder = JSONDecoder()

    func fileURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    func save(_ quest: Quest) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.encoder.encode(quest).write(to: fileURL(for: quest.id), options: .atomic)
    }

    func loadAll() -> [Quest] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            do {
                return try Self.decoder.decode(Quest.self, from: Data(contentsOf: url))
            } catch {
                Self.logger.error("Skipping unreadable quest \(url.lastPathComponent): \(error.localizedDescription)")
                return nil
            }
        }
        .sorted { $0.createdAt < $1.createdAt }
    }

    func delete(_ id: UUID) throws {
        let url = fileURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}
