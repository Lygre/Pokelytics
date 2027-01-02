import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

@MainActor
final class ManualBuilderTests: XCTestCase {
    private func workspace() throws -> Workspace {
        let container = try ModelContainer(for: LocalTeamRecord.self, configurations:
            ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        return try Workspace(catalog: Catalog.bundled(), context: container.mainContext)
    }

    func testDuplicatePicksAcrossFormsAndAliasesLeaveDraftSelectionAndUndoAlone() throws {
        let work = try workspace()
        work.add(.init(species: "rotomwash"))
        work.add(.init(species: "kingambit"))
        let before = work.team
        let active = work.store.state.active
        for species in ["rotomwash", "Rotom-W", "rotomheat"] {
            work.message = nil
            work.add(.init(species: species))
            XCTAssertNotNil(work.message, species)
            XCTAssertEqual(work.team, before, species)
            XCTAssertEqual(work.selection, before.members.last?.id, species)
            XCTAssertEqual(work.store.state.active, active, species)
        }
        work.undo()
        XCTAssertEqual(work.team.members, [before.members[0]])
        XCTAssertEqual(work.selection, before.members[0].id)
    }

    func testReplacementRejectsAnotherMembersSpeciesButAllowsChangingOwnForm() throws {
        let work = try workspace()
        work.add(.init(species: "rotomwash", nickname: "Pivot", moves: ["voltswitch"]))
        work.add(.init(species: "kingambit"))
        let original = work.team
        let active = work.store.state.active
        var conflict = original
        conflict.members[0] = Member(set: .init(species: "kingambit"))
        work.commit(conflict, selecting: conflict.members[0].id)
        XCTAssertNotNil(work.message)
        XCTAssertEqual(work.team, original)
        XCTAssertEqual(work.selection, original.members[1].id)
        XCTAssertEqual(work.store.state.active, active)

        var replacement = original
        var set = original.members[0].set
        set.species = "rotomheat"
        replacement.members[0] = Member(set: set)
        work.commit(replacement, selecting: replacement.members[0].id)
        XCTAssertEqual(work.team.members, replacement.members)
        XCTAssertEqual(work.selectedMember, replacement.members[0])
        work.undo()
        XCTAssertEqual(work.team.members, original.members)
        XCTAssertEqual(work.selection, original.members[1].id)
    }

    func testEveryRosterSizeRoutesToTheRightPlannerAndReopensSlotsOnUndo() async throws {
        let work = try workspace()
        let species = ["kingambit", "irontreads", "dragonite", "primarina", "dragapult", "clefable"]
        let modes: [[PlanningMode]] = [
            [.starter], [.add, .bounded], [.add, .bounded], [.add, .bounded],
            [.finish, .add], [.finish, .add], [.swap]
        ]
        var snapshots = [work.team]
        for size in 0...6 {
            XCTAssertEqual(work.team.members.map(\.set.species), Array(species.prefix(size)))
            XCTAssertEqual(work.selection, work.team.members.last?.id)
            XCTAssertEqual(PlanningMode.options(size), modes[size])
            XCTAssertEqual(AdaptivePlanner(workspace: work).mode, modes[size].first)
            await work.refreshBuilder()
            if size == 0 {
                XCTAssertNil(work.builderSearch.request)
            } else {
                let request = try XCTUnwrap(work.builderSearch.request)
                XCTAssertEqual(request.mode, size == 6 ? .swap : .add)
                let report = try XCTUnwrap(work.builderSearch.currentReport(in: work))
                XCTAssertFalse(report.ranked.isEmpty)
                XCTAssertTrue(report.ranked.allSatisfy { ($0.outgoingID != nil) == (size == 6) })
            }
            if size < 6 {
                work.add(.init(species: species[size]))
                XCTAssertNil(work.builderSearch.request)
                XCTAssertEqual(work.store.state.active?.team, work.team)
                snapshots.append(work.team)
            }
        }
        let full = work.store.state.active
        work.add(.init(species: "blissey"))
        XCTAssertEqual(work.team, snapshots[6])
        XCTAssertEqual(work.store.state.active, full)
        let report = try XCTUnwrap(work.builderSearch.currentReport(in: work))
        let swap = TeammateIntent(try XCTUnwrap(report.ranked.first), request: try XCTUnwrap(work.builderSearch.request))
        work.undo()
        await work.refreshBuilder()
        XCTAssertEqual(work.builderSearch.request?.mode, .add)
        XCTAssertThrowsError(try work.apply(swap))
        for prior in snapshots.dropLast().reversed() {
            XCTAssertEqual(work.team.members, prior.members)
            XCTAssertEqual(work.selection, prior.members.last?.id)
            XCTAssertEqual(work.store.state.active?.team, work.team)
            if !prior.members.isEmpty { work.undo() }
        }
        XCTAssertFalse(work.canUndo)
    }

    func testReorderAndRemovePreserveIdentityAndSelectTheNextNeighbor() throws {
        let work = try workspace()
        for id in ["kingambit", "irontreads", "dragonite", "primarina"] { work.add(.init(species: id)) }
        let members = work.team.members
        work.select(members[1].id)
        var reordered = work.team
        reordered.members.swapAt(1, 2)
        work.commit(reordered)
        XCTAssertEqual(work.selectedMember, members[1])
        work.remove(members[0].id)
        XCTAssertEqual(work.selectedMember, members[1])
        work.remove(members[1].id)
        XCTAssertEqual(work.team.members, [members[2], members[3]])
        XCTAssertEqual(work.selectedMember, members[3])
        let reopened = try Workspace(catalog: work.catalog, context: ModelContext(work.store.container))
        XCTAssertEqual(reopened.team, work.team)
        XCTAssertEqual(reopened.selectedMember, members[3])
        work.undo()
        XCTAssertEqual(work.team.members, [members[2], members[1], members[3]])
        XCTAssertEqual(work.selectedMember, members[1])
        work.undo()
        work.undo()
        XCTAssertEqual(work.team.members, members)
        XCTAssertEqual(work.selectedMember, members[1])
    }

    func testCatalogReviewAndDuplicateLibraryPickDoNotOverwriteAnUnfinishedSet() async throws {
        let work = try workspace()
        let old = Team(catalogRevision: "old", members: [Member(set: .init(species: "rotomheat"))])
        XCTAssertTrue(work.open(old))
        func build(_ id: String) throws -> LibraryBuildSelection {
            LibraryBuildSelection(try XCTUnwrap(work.catalog.sets.first { $0.id == id }), in: work)
        }
        let verified = try build("dragonite-dance")
        await work.refreshBuilder()
        XCTAssertEqual(work.builderSearch.report?.readiness.blocking.first?.field, "Catalog")
        XCTAssertThrowsError(try verified.add(to: work))
        XCTAssertFalse(work.canUndo)
        work.reviewCatalog()
        await work.refreshBuilder()
        XCTAssertFalse(try XCTUnwrap(work.builderSearch.report).ranked.isEmpty)
        let active = work.store.state.active
        let duplicate = try build("rotomwash-pivot")
        XCTAssertThrowsError(try duplicate.add(to: work))
        XCTAssertEqual(work.store.state.active, active)
        XCTAssertEqual(work.team.members, old.members)
        try verified.add(to: work)
        XCTAssertEqual(work.selectedMember?.set, verified.record.set)
        XCTAssertEqual(work.team.members.first, old.members.first)
        work.undo()
        XCTAssertEqual(work.team.members, old.members)
        work.undo()
        XCTAssertTrue(work.needsCatalogReview)
        XCTAssertFalse(work.canUndo)
    }

    func testFinishAndSinglePickKeepSeparateGoalsAndExpirePreviousChoices() async throws {
        let work = try workspace()
        for id in ["dragonite-dance", "primarina-pivot", "kingambit-endgame", "dragapult-specs"] {
            work.add(try XCTUnwrap(work.catalog.sets.first { $0.id == id }).set)
        }
        let source = InsightsModel()
        source.options.pinnedSet = "blissey-support"
        let singleOptions = source.options
        let before = work.store.state.active
        let planner = AdaptivePlanner(workspace: work, source: source)
        planner.draft.completion.fifth.pinnedSet = "greattusk-offensive"
        planner.draft.completion.sixth.pinnedSet = "clefable-rocks"
        let goals = planner.draft
        await planner.search()
        let pair = try XCTUnwrap(planner.pool?.rows.first, planner.notice ?? "")
        XCTAssertEqual(pair.incoming.map(\.id), ["greattusk-offensive", "clefable-rocks"])
        planner.select([pair])
        XCTAssertEqual(planner.selected.count, 1)
        planner.changeMode(.add)
        XCTAssertTrue(planner.selected.isEmpty)
        XCTAssertNil(planner.draft.completion.fifth.pinnedSet)
        XCTAssertNil(planner.draft.completion.sixth.pinnedSet)
        await planner.search()
        let single = try XCTUnwrap(planner.pool?.rows.first, planner.notice ?? "")
        XCTAssertEqual(single.incoming.map(\.id), ["blissey-support"])
        XCTAssertThrowsError(try planner.apply(pair))
        planner.changeMode(.finish)
        XCTAssertEqual(planner.draft, goals)
        await planner.search()
        XCTAssertThrowsError(try planner.apply(single))
        XCTAssertThrowsError(try planner.apply(pair))
        XCTAssertEqual(source.options, singleOptions)
        XCTAssertEqual(work.store.state.active, before)
    }

    func testInsightsRecoveryKeepsDormantSwapPinAndRejectsStaleFilterChanges() async throws {
        let work = try workspace()
        work.add(.init(species: "dragonite"))
        work.add(.init(species: "kingambit"))
        let target = try XCTUnwrap(work.selection)
        let model = InsightsModel()
        model.options.mode = .add
        model.options.pinnedOutgoing = target
        model.options.query = "no-such-build"
        model.options.profile.typeWeights[.ground] = 2
        func refresh() async {
            await model.refresh(team: work.protectedTeam, catalog: work.catalog, savedTeams: work.savedTeams,
                                index: work.recommendationIndex, anchorToken: work.anchorToken)
        }
        await refresh()
        let request = try XCTUnwrap(model.request)
        XCTAssertNil(request.options.pinnedOutgoing)
        let empty = try XCTUnwrap(model.currentReport(in: work))
        let clear = try XCTUnwrap(empty.filterChanges(for: request, catalog: work.catalog).first { $0.id == .name })
        model.choose(clear, from: request, workspace: work)
        XCTAssertEqual(model.options.pinnedOutgoing, target)
        XCTAssertEqual(model.options.profile.typeWeights[.ground], 2)
        await refresh()
        XCTAssertEqual(model.report?.ranked.count, clear.count)
        XCTAssertGreaterThan(clear.count, 0)
        model.options.mode = .swap
        await refresh()
        let swaps = try XCTUnwrap(model.currentReport(in: work))
        XCTAssertFalse(swaps.ranked.isEmpty)
        XCTAssertTrue(swaps.ranked.allSatisfy { $0.outgoingID == target })
        let options = model.options
        model.choose(clear, from: request, workspace: work)
        XCTAssertNil(model.currentReport(in: work))
        XCTAssertEqual(model.options, options)
    }
}
