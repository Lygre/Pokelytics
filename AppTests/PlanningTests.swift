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

    func testStalePlansCannotOverwriteDraftOrBypassFilters() async throws {
        let workspace = try workspace()
        workspace.add(.init(species: "kingambit"))
        let member = try XCTUnwrap(workspace.selection)
        try workspace.beginPlan(memberID: member)
        let plan = try BuildAroundPlan(team: workspace.team, anchor: XCTUnwrap(workspace.anchor),
                                       choice: .current, catalog: workspace.catalog)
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
