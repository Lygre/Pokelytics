import Foundation
import PokelyticsCore
import SwiftData

/// Once the marker is committed, recover forward from V2. The original file is
/// a fallback only for pre-upgrade records, never for subsequent edits.
@MainActor
struct LibraryBootstrap {
    let legacyURL: URL
    let libraryURL: URL

    init(directory: URL? = nil, legacyName: String = "PokelyticsTeamsV1") {
        let name = legacyName == "PokelyticsTeamsV1" ? "PokelyticsTeamsV2" : legacyName + "-V2"
        func url(_ key: String) -> URL {
            directory?.appendingPathComponent(key + ".store")
                ?? ModelConfiguration(key, schema: Schema([LocalTeamRecord.self]), cloudKitDatabase: .none).url
        }
        legacyURL = url(legacyName)
        libraryURL = url(name)
    }

    func open(writer: @escaping TeamLibraryStore.Writer = { try $0.save() }) throws -> TeamLibraryStore {
        guard legacyURL != libraryURL else { throw LibraryError.incompleteMigration }
        func load() throws -> TeamLibraryStore {
            let container = try container(at: libraryURL, name: "PokelyticsTeamsV2")
            return try TeamLibraryStore(context: container.mainContext, writer: writer)
        }
        let first = try load()
        guard !first.state.migrated else { return first }
        let records = try legacyRecords()
        try first.migrate(records)
        let verified = try load()
        guard verified.state == first.state, verified.recovered == first.recovered else {
            throw LibraryError.incompleteMigration
        }
        return verified
    }

    private func container(at url: URL, name: String) throws -> ModelContainer {
        let schema = Schema([LocalTeamRecord.self])
        let configuration = ModelConfiguration(name, schema: schema, url: url, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func legacyRecords() throws -> [String: Data] {
        let manager = FileManager.default
        // A read-only handle distinguishes a fresh install from denied access.
        // Open SwiftData against a private copy so SQLite cannot checkpoint V1.
        do {
            let file = try FileHandle(forReadingFrom: legacyURL)
            defer { try? file.close() }
            guard try file.read(upToCount: 16) == Data("SQLite format 3\0".utf8) else {
                throw LibraryError.incompleteMigration
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return [:]
        }
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let copy = folder.appendingPathComponent(legacyURL.lastPathComponent)
        try manager.copyItem(at: legacyURL, to: copy)
        for suffix in ["-wal", "-journal"] {
            let path = legacyURL.path + suffix
            if manager.fileExists(atPath: path) { try manager.copyItem(atPath: path, toPath: copy.path + suffix) }
        }
        let original = try container(at: copy, name: "PokelyticsTeamsV1")
        var values: [String: Data] = [:]
        for row in try original.mainContext.fetch(FetchDescriptor<LocalTeamRecord>()) {
            guard values[row.key] == nil else { throw LibraryError.invalidRecord }
            values[row.key] = row.payload
        }
        return values
    }
}
