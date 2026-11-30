import Foundation
import os

/// One JSON file per mission, so a corrupt or hand-edited file only loses that mission.
struct MissionStore {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.kochava.skwad", category: "MissionStore")

    let directory: URL

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Skwad/missions", isDirectory: true)
    }

    init(directory: URL = MissionStore.defaultDirectory) {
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

    func save(_ mission: Mission) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.encoder.encode(mission).write(to: fileURL(for: mission.id), options: .atomic)
    }

    func loadAll() -> [Mission] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            do {
                return try Self.decoder.decode(Mission.self, from: Data(contentsOf: url))
            } catch {
                Self.logger.error("Skipping unreadable mission \(url.lastPathComponent): \(error.localizedDescription)")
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
