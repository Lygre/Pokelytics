import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

@MainActor
final class PlanningTests: XCTestCase {
    private func workspace(writer: @escaping TeamLibraryStore.Writer = { try $0.save() }) throws -> Workspace {
        let store = try ModelContainer(for: LocalTeamRecord.self, configurations:
            ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        return try Workspace(catalog: Catalog.bundled(), context: store.mainContext, writer: writer)
    }

    func testFullPlanIsOneAtomicEditAndSurvivesReopening() async throws {
        final class Writer { var fails = false; var saves = 0 }
        let writer = Writer()
        let workspace = try workspace { context in
            if writer.fails { throw CocoaError(.fileWriteOutOfSpace) }
            try context.save()
            writer.saves += 1
        }
        let initial = workspace.team
        let originalDraft = workspace.store.state.active
        let writes = writer.saves
        let plan = try BuildAroundPlan(team: initial, choice: .strategy(.dance), catalog: workspace.catalog)
        let session = PlanningSession(core: plan)
        let model = TwoPickModel()
        await model.refresh(session, in: workspace)
        let pair = try XCTUnwrap(model.report?.ranked.first)
        XCTAssertEqual(workspace.team, initial)
        XCTAssertNil(workspace.selection)
        XCTAssertEqual(writer.saves, writes)
        writer.fails = true
        XCTAssertThrowsError(try model.apply(pair, session: session, in: workspace))
        XCTAssertFalse(workspace.canUndo)
        XCTAssertEqual(workspace.team, initial)
        XCTAssertNil(workspace.selection)
        XCTAssertEqual(workspace.store.state.active, originalDraft)
        writer.fails = false
        try model.apply(pair, session: session, in: workspace)
        XCTAssertEqual(writer.saves, writes + 1)
        XCTAssertEqual(workspace.team.editRevision, initial.editRevision + 1)
        XCTAssertEqual(workspace.team.members.map(\.set), plan.builds.map(\.set) + [pair.first.set, pair.second.set])
        XCTAssertEqual(workspace.team.members.filter(\.locked).map(\.id), [plan.favoriteID])
        XCTAssertEqual(workspace.selection, pair.secondID)
        XCTAssertNil(model.report)
        XCTAssertThrowsError(try model.apply(pair, session: session, in: workspace))
        let reopened = try Workspace(catalog: workspace.catalog, store: workspace.store)
        XCTAssertEqual(reopened.team, workspace.team)
        XCTAssertEqual(reopened.selection, pair.secondID)
        workspace.undo()
        XCTAssertFalse(workspace.canUndo)
        XCTAssertNil(workspace.selection)
        XCTAssertTrue(workspace.team.hasSameContent(as: initial))
    }

    func testApplyFavoriteThenOnlyFirstAndUndo() async throws {
        let workspace = try workspace()
        let plan = try BuildAroundPlan(team: workspace.team, choice: .species("kingambit"), catalog: workspace.catalog)
        try workspace.apply(plan)
        XCTAssertEqual(workspace.selection, plan.favoriteID)
        let session = PlanningSession(team: workspace.team)
        let model = TwoPickModel()
        await model.refresh(session, in: workspace)
        let pair = try XCTUnwrap(model.report?.ranked.first)
        XCTAssertEqual(pair.evidence, .typesOnly)
        try model.apply(pair, firstOnly: true, session: session, in: workspace)
        XCTAssertEqual(workspace.team.members.count, 2)
        XCTAssertEqual(workspace.selection, pair.firstID)
        XCTAssertEqual(workspace.team.members.last?.set, pair.first.set)
        workspace.undo()
        XCTAssertEqual(workspace.selection, plan.favoriteID)
        XCTAssertEqual(workspace.team.members, plan.proposed.members)
        workspace.undo()
        XCTAssertTrue(workspace.team.members.isEmpty)
    }

    func testStalePlansCannotOverwriteDraftOrBypassFilters() async throws {
        let workspace = try workspace()
        workspace.add(.init(species: "kingambit"))
        let member = try XCTUnwrap(workspace.selection)
        let plan = try BuildAroundPlan(team: workspace.team, choice: .current(member), catalog: workspace.catalog)
        let session = PlanningSession(team: workspace.team)
        let model = TwoPickModel()
        await model.refresh(session, in: workspace)
        let prior = try XCTUnwrap(model.report?.ranked.first)
        model.options.query = "Dragonite"
        model.options.query = ""
        XCTAssertNil(model.currentReport(session, in: workspace))
        await model.refresh(session, in: workspace)
        XCTAssertThrowsError(try model.apply(prior, session: session, in: workspace))
        let pair = try XCTUnwrap(model.report?.ranked.first)
        workspace.update(member) { $0.set.moves = ["ironhead"] }
        XCTAssertNil(model.currentReport(session, in: workspace))
        XCTAssertThrowsError(try model.apply(pair, session: session, in: workspace))
        XCTAssertThrowsError(try workspace.apply(plan))
        XCTAssertEqual(workspace.team.members.count, 1)
        XCTAssertEqual(workspace.selectedMember?.set.moves, ["ironhead"])
        XCTAssertEqual(workspace.selectedMember?.locked, false)
    }

    func testNewerRequestWinsWhenSearchFinishesOutOfOrder() async throws {
        actor Gate {
            private var first = true
            func shouldPause() -> Bool {
                defer { first = false }
                return first
            }
        }
        let gate = Gate()
        let entered = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let workspace = try workspace()
        workspace.add(.init(species: "kingambit"))
        let session = PlanningSession(team: workspace.team)
        let model = TwoPickModel { request, catalog, index in
            if await gate.shouldPause() {
                entered.continuation.finish()
                for await _ in release.stream {}
            }
            return try await RecommendationEngine.lookahead(request, catalog: catalog, index: index)
        }
        let old = Task { await model.refresh(session, in: workspace) }
        for await _ in entered.stream {}
        model.options.pinnedSet = "dragonite-band"
        await model.refresh(session, in: workspace)
        let latest = try XCTUnwrap(model.report)
        XCTAssertFalse(latest.ranked.isEmpty)
        XCTAssertTrue(latest.ranked.allSatisfy { [$0.first.id, $0.second.id].contains("dragonite-band") })
        release.continuation.finish()
        await old.value
        XCTAssertEqual(model.report?.requestID, latest.requestID)
    }
}
