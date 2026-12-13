import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

final class SetLibraryTests: XCTestCase {
    @MainActor
    private func fixture() throws -> (Workspace, TeamVersion, LibraryBuildSelection) {
        let schema = Schema([LocalTeamRecord.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let workspace = try Workspace(catalog: Catalog.bundled(), context: container.mainContext)
        let set = try XCTUnwrap(workspace.catalog.sets.first(where: \.validated)).set
        let team = Team(catalogRevision: workspace.catalog.revision, members: [Member(set: set)])
        let root = TeamVersion(team: team)
        try workspace.store.transaction { try $0.append(root) }
        let index = SetLibraryIndex(catalog: workspace.catalog, localTeams: workspace.savedTeams)
        let record = try XCTUnwrap(index.groups().first?.records.first)
        return (workspace, root, LibraryBuildSelection(record, in: workspace))
    }

    @MainActor
    func testCurrentSavedBuildCanBeAddedAfterAnUnrelatedSave() throws {
        let (workspace, _, selection) = try fixture()
        try workspace.store.transaction { try $0.append(TeamVersion(team: Team())) }
        try selection.add(to: workspace)
        XCTAssertEqual(workspace.selectedMember?.set, selection.record.set)
        XCTAssertEqual(workspace.store.state.active?.team, workspace.team)
        XCTAssertTrue(workspace.canUndo)
    }

    @MainActor
    func testSourceChangeInvalidatesOpenBuildEvenAfterRestore() throws {
        let (workspace, root, selection) = try fixture()
        let original = try XCTUnwrap(root.team)
        var edited = original
        edited.members[0].set.nickname = "Updated"
        let change = TeamVersion(team: edited, parents: [root.id])
        try workspace.store.transaction { try $0.append(change) }
        assertStale(selection, in: workspace)
        // A row from a background index can still be visible during a refresh.
        assertStale(LibraryBuildSelection(selection.record, in: workspace), in: workspace)

        let restored = TeamVersion(team: original, parents: [change.id], operation: .restored)
        try workspace.store.transaction { try $0.append(restored) }
        assertStale(selection, in: workspace)
        try LibraryBuildSelection(selection.record, in: workspace).add(to: workspace)
        XCTAssertEqual(workspace.team.members.count, 1)
    }

    @MainActor
    func testDeletedOrConflictedSourceCannotChangeDraft() throws {
        let (workspace, root, selection) = try fixture()
        let team = try XCTUnwrap(root.team)
        let deletion = TeamVersion(deleting: team.id, parents: [root.id])
        try workspace.store.transaction { try $0.append(deletion) }
        assertStale(selection, in: workspace)
        try workspace.store.transaction { try $0.append(TeamVersion(team: team, parents: [root.id])) }
        XCTAssertEqual(workspace.store.state.graph.heads(for: team.id).count, 2)
        assertStale(selection, in: workspace)
        assertStale(LibraryBuildSelection(selection.record, in: workspace), in: workspace)

        let verified = try XCTUnwrap(workspace.catalog.sets.first(where: \.validated))
        try LibraryBuildSelection(verified, in: workspace).add(to: workspace)
        XCTAssertEqual(workspace.selectedMember?.set, verified.set)
    }

    @MainActor
    private func assertStale(_ selection: LibraryBuildSelection, in workspace: Workspace,
                             file: StaticString = #filePath, line: UInt = #line) {
        let before = workspace.team
        let draft = workspace.store.state.active
        XCTAssertThrowsError(try selection.add(to: workspace), file: file, line: line) { error in
            guard case LibraryError.stale = error else {
                return XCTFail("Expected a stale source, got \(error)", file: file, line: line)
            }
        }
        XCTAssertEqual(workspace.team, before, file: file, line: line)
        XCTAssertEqual(workspace.store.state.active, draft, file: file, line: line)
        XCTAssertFalse(workspace.canUndo, file: file, line: line)
    }
}
