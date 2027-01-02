import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

final class WorkspaceTests: XCTestCase {
    @MainActor
    private func container() throws -> ModelContainer {
        let schema = Schema([LocalTeamRecord.self])
        return try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
    }

    @MainActor
    func testFirstImportAfterLoadingTaskReleasesItsStore() throws {
        let catalog = try Catalog.bundled()
        weak var owner: ModelContainer?
        let workspace = try autoreleasepool {
            let store = try container()
            owner = store
            return try Workspace(catalog: catalog, context: store.mainContext)
        }
        // Fetching with an orphaned main context traps inside SwiftData.
        guard owner != nil else { return XCTFail("The workspace lost its store after launch") }
        let preview = ImportPreview(text: "Kingambit\n- Iron Head", mode: .newTeam,
                                    active: workspace.team, catalog: catalog)
        workspace.commit(try preview.confirmed(against: workspace.team))
        XCTAssertNil(workspace.message)
        XCTAssertEqual(workspace.team.members.map(\.set.species), ["kingambit"])
        let reopened = try Workspace(catalog: catalog, context: ModelContext(XCTUnwrap(owner)))
        XCTAssertEqual(reopened.team, workspace.team)
        XCTAssertTrue(reopened.dirty)
        XCTAssertTrue(reopened.savedTeams.isEmpty)
    }

    @MainActor
    func testLastSlotFourthMoveSurvivesImmediateExportSavedCopyAndDraftRecovery() throws {
        let store = try container()
        let catalog = try Catalog.bundled()
        let workspace = try Workspace(catalog: catalog, context: ModelContext(store))
        let builds = ["dragonite-dance", "primarina-pivot", "kingambit-endgame",
                      "dragapult-specs", "greattusk-offensive", "clefable-rocks"]
        for id in builds { workspace.add(try XCTUnwrap(catalog.sets.first { $0.id == id }).set) }
        XCTAssertEqual(workspace.team.members.count, 6)
        let last = try XCTUnwrap(workspace.team.members.last)
        let learned = try XCTUnwrap(catalog.learnsets[last.set.species])
        let move = try XCTUnwrap(learned.sorted().first { !last.set.moves.contains($0) })
        XCTAssertEqual(last.set.moves.count, 4)
        workspace.update(last.id) { $0.set.moves[3] = move }
        let export = ShowdownCodec.export(workspace.team, catalog: catalog)
        XCTAssertTrue(export.contains("- \(catalog.moves[move]?.name ?? move)"))
        XCTAssertTrue(workspace.save())
        let saved = workspace.team

        let restored = try Workspace(catalog: catalog, context: ModelContext(store))
        XCTAssertEqual(saved, restored.team)
        XCTAssertEqual(restored.selectedMember?.id, last.id)
        XCTAssertEqual(restored.selectedMember?.set.moves.last, move)
        XCTAssertEqual(ShowdownCodec.export(restored.team, catalog: catalog), export)
        XCTAssertTrue(restored.save(asCopy: true, name: "Practice"))
        XCTAssertNotEqual(restored.team.id, saved.id)
        XCTAssertEqual(restored.team.members.map(\.set), saved.members.map(\.set))
        let copyLast = try XCTUnwrap(restored.selectedMember)
        restored.update(copyLast.id) { $0.set.level = 31 }
        XCTAssertEqual(restored.savedTeams.first { $0.id == saved.id }, saved)
        let reopened = try Workspace(catalog: catalog, context: ModelContext(store))
        XCTAssertTrue(reopened.dirty)
        XCTAssertEqual(reopened.selectedMember?.set.level, 31)
        XCTAssertEqual(reopened.savedTeams.first { $0.id == saved.id }, saved)
    }

    @MainActor
    func testReplaceAndUndoRestoreOrderAndSelectionAcrossDuplicateSpeciesInstances() throws {
        let store = try container()
        let catalog = try Catalog.bundled()
        let workspace = try Workspace(catalog: catalog, context: ModelContext(store))
        // Older drafts can still contain two members of the same species.
        let set = PokemonSet(species: "rotomwash")
        let legacy = Team(catalogRevision: catalog.revision, members: [Member(set: set), Member(set: set)])
        XCTAssertTrue(workspace.open(legacy))
        workspace.select(legacy.members[1].id)
        workspace.update(legacy.members[0].id) { $0.locked = true }
        XCTAssertTrue(workspace.team.members[0].locked)
        let before = workspace.team
        var proposed = before
        let incoming = Member(set: .init(species: "kingambit"))
        proposed.members[1] = incoming
        workspace.commit(proposed, selecting: incoming.id)
        XCTAssertEqual(workspace.selection, incoming.id)
        workspace.undo()
        XCTAssertEqual(workspace.team.members, before.members)
        XCTAssertEqual(workspace.selection, before.members[1].id)
        XCTAssertGreaterThan(workspace.team.editRevision, proposed.editRevision)
        workspace.remove(before.members[1].id)
        XCTAssertEqual(workspace.selection, before.members[0].id)
        workspace.remove(before.members[0].id)
        XCTAssertNil(workspace.selection)
    }

    @MainActor
    func testReopenDiskStoreWithFreshContainer() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("team-library.store")
        let catalog = try Catalog.bundled()
        func diskStore() throws -> ModelContainer {
            let schema = Schema([LocalTeamRecord.self])
            return try ModelContainer(for: schema, configurations: [
                ModelConfiguration("TestLibrary", schema: schema, url: url, cloudKitDatabase: .none)
            ])
        }
        let saved: Team
        let draft: Team
        do {
            let writer = try diskStore()
            let workspace = try Workspace(catalog: catalog, context: writer.mainContext)
            workspace.add(try XCTUnwrap(catalog.sets.first?.set))
            XCTAssertTrue(workspace.save())
            saved = workspace.team
            workspace.renameDraft("Tournament draft")
            draft = workspace.team
        }
        let reader = try diskStore()
        let reopened = try Workspace(catalog: catalog, context: reader.mainContext)
        XCTAssertEqual(reopened.team, draft)
        XCTAssertEqual(reopened.savedTeams, [saved])
        XCTAssertEqual(reopened.selection, draft.members.first?.id)
        XCTAssertTrue(reopened.dirty)
    }

    @MainActor
    func testWriteFailureKeepsCurrentDraftAndPreviousSave() throws {
        struct StorageFailure: Error {}
        let store = try container()
        let catalog = try Catalog.bundled()
        let workspace = try Workspace(catalog: catalog, context: ModelContext(store))
        workspace.add(try XCTUnwrap(catalog.sets.first?.set))
        XCTAssertTrue(workspace.save())
        let saved = workspace.team
        let failing = try Workspace(catalog: catalog, context: ModelContext(store)) { _ in throw StorageFailure() }
        failing.renameDraft("Keep these edits")
        XCTAssertTrue(failing.dirty)
        XCTAssertFalse(failing.save())
        XCTAssertNotNil(failing.message)
        let edited = failing.team
        let selected = failing.selection
        XCTAssertFalse(failing.open(Team(name: "Next", catalogRevision: catalog.revision)))
        XCTAssertEqual(failing.team, edited)
        XCTAssertEqual(failing.selection, selected)
        XCTAssertTrue(failing.canUndo)
        XCTAssertTrue(failing.dirty)
        XCTAssertEqual(failing.team.name, "Keep these edits")
        let reopen = try Workspace(catalog: catalog, context: ModelContext(store))
        XCTAssertEqual(reopen.team, saved)
        XCTAssertEqual(reopen.savedTeams, [saved])
    }
}

extension WorkspaceTests {
    @MainActor
    func testRestoreAppendsAndPreservesDirtyWork() throws {
        let local = try container()
        let editor = try Workspace(catalog: Catalog.bundled(), context: local.mainContext)
        editor.add(.init(species: "dragonite"))
        XCTAssertTrue(editor.save())
        let first = try XCTUnwrap(editor.base)
        editor.renameDraft("Changed")
        XCTAssertTrue(editor.save())
        let latest = try XCTUnwrap(editor.base)
        editor.renameDraft("Unfinished")
        let dirty = editor.team
        try editor.restore(versionID: first, asCopy: false)
        XCTAssertEqual(editor.store.state.graph.versions.count, 3)
        XCTAssertEqual(editor.store.state.graph.current(dirty.id)?.parents, [latest])
        XCTAssertNotEqual(editor.base, first)
        XCTAssertTrue(editor.drafts.contains { $0.team == dirty })
        XCTAssertFalse(editor.dirty)
        let reopened = try Workspace(catalog: editor.catalog, context: ModelContext(local))
        XCTAssertEqual(reopened.team, editor.team)
        XCTAssertTrue(reopened.save())
        XCTAssertEqual(reopened.store.state.graph.versions.count, 3)
    }

    @MainActor
    func testKeepBothCreatesIndependentHistory() throws {
        let local = try container()
        let editor = try Workspace(catalog: Catalog.bundled(), context: local.mainContext)
        editor.add(.init(species: "dragonite"))
        XCTAssertTrue(editor.save())
        let first = try XCTUnwrap(editor.base)
        var other = editor.team
        other.name = "Alternative"
        let left = TeamVersion(team: editor.team, parents: [first])
        let right = TeamVersion(team: other, parents: [first])
        try editor.store.transaction { try $0.graph.insert([left, right]) }
        let heads: Set<UUID> = [left.id, right.id]
        try editor.resolve(teamID: other.id, heads: heads, choice: .keepBoth(left.id))
        let graph = editor.store.state.graph
        XCTAssertEqual(graph.current(other.id)?.parents, heads)
        let copy = try XCTUnwrap(editor.savedTeams.first { $0.id != other.id })
        XCTAssertEqual(copy.name, "Alternative")
        XCTAssertNotEqual(copy.members.first?.id, other.members.first?.id)
        XCTAssertTrue(graph.current(copy.id)?.parents.isEmpty == true)
        XCTAssertThrowsError(try editor.resolve(teamID: other.id, heads: heads, choice: .use(right.id)))
    }
}

extension WorkspaceTests {
    @MainActor
    func testDelayedLibraryConfirmationCannotOverwriteUnreviewedSave() throws {
        let local = try container()
        let editor = try Workspace(catalog: Catalog.bundled(), context: local.mainContext)
        editor.renameDraft("Opened")
        XCTAssertTrue(editor.save())
        let shown = try XCTUnwrap(editor.base)
        let teamID = editor.team.id
        var other = editor.team
        other.name = "Changed elsewhere"
        let remote = TeamVersion(team: other, parents: [shown])
        editor.renameDraft("Unfinished")
        let dirty = editor.team
        try editor.store.transaction { try $0.graph.insert([remote]) }
        editor.renameSaved(teamID, to: "Unreviewed rename", expectedHead: shown)
        XCTAssertEqual(editor.savedTeams, [other])
        editor.deleteSaved(teamID, expectedHead: shown)
        XCTAssertEqual(editor.savedTeams, [other])
        XCTAssertThrowsError(try editor.restore(versionID: shown, asCopy: false, expectedHeads: [shown],
                                               saveCurrentAsCopy: true))
        XCTAssertEqual(editor.team, dirty)
        XCTAssertTrue(editor.dirty)
        XCTAssertEqual(editor.store.state.graph.versions.count, 2)
        XCTAssertEqual(editor.store.state.graph.heads(for: teamID), [remote.id])
        try editor.restore(versionID: shown, asCopy: false, expectedHeads: [remote.id], saveCurrentAsCopy: true)
        XCTAssertEqual(editor.store.state.graph.versions.count, 4)
        XCTAssertEqual(editor.store.state.graph.current(teamID)?.parents, [remote.id])
        XCTAssertEqual(editor.savedTeams.first { $0.id != teamID }?.name, "Unfinished copy")
    }
}
