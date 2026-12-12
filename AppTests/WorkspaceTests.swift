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
    func testLastSlotFourthMoveSurvivesImmediateExportSavedCopyAndDraftRecovery() throws {
        let store = try container()
        let catalog = try Catalog.bundled()
        let workspace = try Workspace(catalog: catalog, context: ModelContext(store))
        let seeds = Array(catalog.sets.prefix(6))
        XCTAssertEqual(seeds.count, 6)
        for seed in seeds { workspace.add(seed.set) }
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
        let set = try XCTUnwrap(catalog.sets.first?.set)
        workspace.add(set)
        workspace.add(set)
        let before = workspace.team
        var proposed = before
        let incoming = Member(set: set)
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
        XCTAssertEqual(failing.team.name, "Keep these edits")
        let reopen = try Workspace(catalog: catalog, context: ModelContext(store))
        XCTAssertEqual(reopen.team, saved)
        XCTAssertEqual(reopen.savedTeams, [saved])
    }
}
