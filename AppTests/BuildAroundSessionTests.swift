import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

@MainActor
final class BuildAroundSessionTests: XCTestCase {
    private func workspace(writer: @escaping TeamLibraryStore.Writer = { try $0.save() }) throws -> Workspace {
        let container = try ModelContainer(for: LocalTeamRecord.self, configurations:
            ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let workspace = try Workspace(catalog: Catalog.bundled(), context: container.mainContext, writer: writer)
        workspace.add(.init(species: "dragonite"))
        try workspace.beginPlan(memberID: XCTUnwrap(workspace.selection))
        return workspace
    }

    private func plan(_ strategy: DragoniteStrategy, _ workspace: Workspace) throws -> BuildAroundPlan {
        try BuildAroundPlan(team: workspace.team, anchor: XCTUnwrap(workspace.anchor),
                            choice: .strategy(strategy), catalog: workspace.catalog)
    }

    func testCopiesPreserveUnfinishedSourceAndItsPreviousUndo() throws {
        final class Writer { var fail = false }
        let writer = Writer()
        let workspace = try workspace { context in
            if writer.fail { throw CocoaError(.fileWriteOutOfSpace) }
            try context.save()
        }
        let source = workspace.team
        XCTAssertTrue(workspace.save())
        workspace.renameDraft("My unfinished team")
        let draft = try XCTUnwrap(workspace.store.state.active)
        XCTAssertNotNil(draft.base)
        XCTAssertNotNil(draft.session)
        XCTAssertTrue(draft.dirty)
        let dance = try plan(.dance, workspace)
        let band = try plan(.band, workspace)
        writer.fail = true
        XCTAssertThrowsError(try workspace.savePlanCopy(dance))
        XCTAssertEqual(workspace.savedTeams.count, 1)
        writer.fail = false
        let first = try workspace.savePlanCopy(dance)
        let second = try workspace.savePlanCopy(band)
        XCTAssertEqual(workspace.savedTeams.count, 3)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertNotEqual(first.id, draft.team.id)
        XCTAssertEqual(first.members.map(\.set), dance.builds.map(\.set))
        XCTAssertEqual(second.members.map(\.set), band.builds.map(\.set))
        let identities = Set((first.members + second.members + draft.team.members).map(\.id))
        XCTAssertEqual(identities.count, 13)
        XCTAssertEqual(workspace.team, draft.team)
        XCTAssertEqual(workspace.selection, draft.selection)
        XCTAssertEqual(workspace.base, draft.base)
        XCTAssertEqual(workspace.dirty, draft.dirty)
        XCTAssertEqual(workspace.store.state.active, draft)
        let restored = try Workspace(catalog: workspace.catalog, context: ModelContext(workspace.store.container))
        XCTAssertEqual(restored.store.state.active, draft)
        XCTAssertNil(restored.anchor)
        XCTAssertEqual(restored.savedTeams.count, 3)
        workspace.undo()
        XCTAssertTrue(workspace.team.hasSameContent(as: source))
    }

    func testAnchorSurvivesNavigationAndManualEditsButNotReplacement() async throws {
        let workspace = try workspace()
        let id = try XCTUnwrap(workspace.selection)
        let draft = workspace.team
        let preview = try plan(.dance, workspace)
        workspace.endPlan()
        try workspace.beginPlan(memberID: id)
        XCTAssertThrowsError(try workspace.apply(preview))
        let core = try plan(.dance, workspace)
        try workspace.apply(core)
        XCTAssertThrowsError(try workspace.apply(core))
        let favorite = try XCTUnwrap(workspace.anchor)
        workspace.select(workspace.team.members[1].id)
        XCTAssertEqual(workspace.anchor, favorite)
        XCTAssertEqual(workspace.protectedTeam.members.first?.locked, true)
        XCTAssertEqual(workspace.team.members.first?.locked, false)
        XCTAssertEqual(SearchSettings(workspace: workspace).protected[id], EditField.all)
        workspace.update(id) { $0.set.nickname = "Keeper" }
        XCTAssertEqual(workspace.anchor?.set.nickname, "Keeper")
        XCTAssertEqual(workspace.anchor?.policy, .exact)
        workspace.undo()
        workspace.undo()
        XCTAssertTrue(workspace.team.hasSameContent(as: draft))
        workspace.remove(id)
        XCTAssertNil(workspace.anchor)
    }

    func testOnlyFreshlyPickedBlankSetsDefaultToSpeciesMode() throws {
        let workspace = try workspace()
        let id = try XCTUnwrap(workspace.selection)
        XCTAssertEqual(workspace.anchor?.policy, .species)
        workspace.endPlan()
        workspace.update(id) { $0.set.moves = ["roost"] }
        workspace.update(id) { $0.set.moves = [] }
        try workspace.beginPlan(memberID: id)
        XCTAssertEqual(workspace.anchor?.policy, .exact)
        let imported = Team(catalogRevision: workspace.catalog.revision,
                            members: [Member(set: .init(species: "dragonite"))])
        XCTAssertTrue(workspace.open(imported))
        try workspace.beginPlan(memberID: imported.members[0].id)
        XCTAssertEqual(workspace.anchor?.policy, .exact)
        try workspace.beginPlan(memberID: imported.members[0].id, policy: .species)
        XCTAssertEqual(workspace.anchor?.policy, .species)
    }

    func testAutomaticSwapsAvoidFavoriteWithoutPersistingAnExtraLock() async throws {
        let workspace = try workspace()
        let id = try XCTUnwrap(workspace.selection)
        try workspace.apply(plan(.dance, workspace))
        workspace.add(.init(species: "greattusk"))
        workspace.add(.init(species: "clefable"))
        await workspace.refreshBuilder()
        let report = try XCTUnwrap(workspace.builderSearch.currentReport(in: workspace))
        let best = try XCTUnwrap(report.ranked.first)
        XCTAssertTrue(report.ranked.allSatisfy { $0.outgoingID != id })
        try workspace.apply(best, currentRequest: XCTUnwrap(workspace.builderSearch.request))
        XCTAssertEqual(workspace.team.members.first?.id, id)
        XCTAssertEqual(workspace.team.members.first?.locked, false)
        let copy = workspace.team.independentCopy()
        XCTAssertTrue(workspace.open(copy))
        XCTAssertNil(workspace.anchor)
        XCTAssertNil(workspace.finishGoals)
    }
}
