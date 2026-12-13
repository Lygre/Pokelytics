import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

final class TeamLibraryStoreTests: XCTestCase {
    private struct LegacyDraft: Codable {
        let team: Team
        let selection: UUID?
        let dirty: Bool
    }
    private struct Interrupted: Error {}

    @MainActor
    private func fixture() throws -> (LibraryBootstrap, Team, Team) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // SwiftData can retain SQLite descriptors beyond the teardown block.
        // Let the OS clean this isolated temporary directory after exit.
        let bootstrap = LibraryBootstrap(directory: directory)
        let schema = Schema([LocalTeamRecord.self])
        let writerURL = directory.appendingPathComponent("legacy-writer.store")
        let configuration = ModelConfiguration("PokelyticsTeamsV1", schema: schema,
                                               url: writerURL, cloudKitDatabase: .none)
        let original = try ModelContainer(for: schema, configurations: [configuration])
        let saved = Team(members: [
            Member(set: .init(species: "dragonite")),
            Member(set: .init(species: "gliscor", extraLines: ["Future field"]), locked: true)
        ])
        var draft = saved
        draft.name = "Tournament draft"
        let active = LegacyDraft(team: draft, selection: draft.members[1].id, dirty: true)
        let encoder = JSONEncoder()
        original.mainContext.insert(LocalTeamRecord(key: saved.id.uuidString, payload: try encoder.encode(saved)))
        original.mainContext.insert(LocalTeamRecord(key: "active-draft-v1", payload: try encoder.encode(active)))
        original.mainContext.insert(LocalTeamRecord(key: "unknown", payload: Data([42])))
        try original.mainContext.save()
        // Snapshot the committed WAL while the original writer is still alive.
        // Its asynchronous close can checkpoint its own database after return,
        // so compare the migration input against a separate, frozen copy.
        try withExtendedLifetime(original) {
            for suffix in ["", "-wal"] where FileManager.default.fileExists(atPath: writerURL.path + suffix) {
                try FileManager.default.copyItem(atPath: writerURL.path + suffix,
                                                 toPath: bootstrap.legacyURL.path + suffix)
            }
        }
        return (bootstrap, saved, draft)
    }

    @MainActor
    func testFreshInstallDoesNotCreateLegacyStore() throws {
        let (fixture, _, _) = try fixture()
        let fresh = LibraryBootstrap(directory: fixture.legacyURL.deletingLastPathComponent(), legacyName: "Untouched")
        XCTAssertTrue(try fresh.open().state.savedTeams.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.legacyURL.path))
    }

    @MainActor
    func testVersionOneDiskUpgrade() throws {
        let (bootstrap, saved, _) = try fixture()
        let original = try Data(contentsOf: bootstrap.legacyURL)
        let first = try bootstrap.open()
        let root = try XCTUnwrap(first.state.graph.current(saved.id))
        XCTAssertEqual(root.team, saved)
        XCTAssertTrue(root.parents.isEmpty)
        let workspace = try Workspace(catalog: Catalog.bundled(), store: first)
        XCTAssertTrue(workspace.save())
        let reopened = try bootstrap.open()
        XCTAssertEqual(reopened.state.graph.versions.count, 2)
        XCTAssertEqual(reopened.state.graph.current(saved.id)?.parents, [root.id])
        XCTAssertEqual(try Data(contentsOf: bootstrap.legacyURL), original)
    }

    @MainActor
    func testLegacyDirtyDraftRetainsSelection() throws {
        let (bootstrap, saved, draft) = try fixture()
        let store = try bootstrap.open()
        let workspace = try Workspace(catalog: Catalog.bundled(), store: store)
        XCTAssertEqual(workspace.team, draft)
        XCTAssertEqual(workspace.selection, draft.members[1].id)
        XCTAssertTrue(workspace.dirty)
        XCTAssertEqual(workspace.savedTeams, [saved])
        XCTAssertEqual(store.state.active?.base, store.state.graph.current(saved.id)?.id)
    }

    @MainActor
    func testUnknownRowSurvives() throws {
        let (bootstrap, _, _) = try fixture()
        _ = try bootstrap.open()
        let reopened = try bootstrap.open()
        XCTAssertEqual(reopened.recoveryCount, 1)
        XCTAssertEqual(reopened.recovered["unknown"], Data([42]))
    }

    @MainActor
    func testRetryAfterInterruptedCopy() throws {
        let (bootstrap, saved, _) = try fixture()
        XCTAssertThrowsError(try bootstrap.open { _ in throw Interrupted() })
        let retry = try bootstrap.open()
        XCTAssertEqual(retry.state.graph.versions.count, 1)
        XCTAssertEqual(retry.state.graph.current(saved.id)?.team, saved)
    }

    @MainActor
    func testUnreadableLegacyFileDoesNotMarkEmptyMigrationComplete() throws {
        let (bootstrap, _, _) = try fixture()
        try Data([1, 2]).write(to: bootstrap.legacyURL)
        XCTAssertThrowsError(try bootstrap.open())
        XCTAssertThrowsError(try bootstrap.open())
    }

    @MainActor
    func testUnchangedSaveMakesNoVersion() throws {
        let (bootstrap, saved, _) = try fixture()
        let store = try bootstrap.open()
        let workspace = try Workspace(catalog: Catalog.bundled(), store: store)
        XCTAssertTrue(workspace.open(saved))
        XCTAssertTrue(workspace.save())
        XCTAssertEqual(store.state.graph.versions.count, 1)
        workspace.update(saved.members[1].id) { $0.locked = false }
        XCTAssertTrue(workspace.save())
        XCTAssertEqual(store.state.graph.versions.count, 2)
        workspace.deleteSaved(saved.id)
        XCTAssertTrue(workspace.dirty)
        XCTAssertEqual(workspace.team.id, saved.id)
        XCTAssertEqual(store.state.graph.versions.count, 3)
        XCTAssertTrue(workspace.savedTeams.isEmpty)
    }

    @MainActor
    func testFailedWritePreservesHeads() throws {
        let (bootstrap, saved, draft) = try fixture()
        let expected = try bootstrap.open().state.graph.heads(for: saved.id)
        let failing = try bootstrap.open { _ in throw Interrupted() }
        let workspace = try Workspace(catalog: Catalog.bundled(), store: failing)
        XCTAssertFalse(workspace.save())
        XCTAssertThrowsError(try workspace.commitAtomically(saved))
        XCTAssertFalse(workspace.canUndo)
        XCTAssertEqual(workspace.team, draft)
        XCTAssertEqual(workspace.selection, draft.members.last?.id)
        XCTAssertTrue(workspace.dirty)
        XCTAssertEqual(failing.state.graph.heads(for: saved.id), expected)
        XCTAssertEqual(try bootstrap.open().state.graph.heads(for: saved.id), expected)
    }
}
