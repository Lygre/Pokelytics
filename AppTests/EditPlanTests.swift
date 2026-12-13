import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

@MainActor
final class EditPlanTests: XCTestCase {
    private func prepared(writer: @escaping TeamLibraryStore.Writer = { try $0.save() }) async throws
        -> (Workspace, EditRequest, EditPlan) {
        let c = try Catalog.bundled()
        let store = try ModelContainer(for: LocalTeamRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let workspace = try Workspace(catalog: c, context: store.mainContext, writer: writer)
        for id in ["kingambit-endgame", "irontreads-support", "dragonite-dance",
                   "primarina-pivot", "dragapult-specs", "clefable-rocks"] {
            workspace.add(try XCTUnwrap(c.sets.first { $0.id == id }).set)
        }
        let team = workspace.team
        let request = EditRequest(team: team, goal: .init(metric: .attackers(.species("corviknight")), desired: 3),
            protected: Dictionary(uniqueKeysWithValues: team.members.enumerated().map { i, member in
                (member.id, EditField.all.subtracting(i == 5 ? [.move(2)] : (i == 2 ? [.move(3)] : [])))
            }), allowed: [.move], movePool: [team.members[2].id: ["firepunch"], team.members[5].id: ["thunderbolt"]])
        workspace.activeEditID = request.id
        let report = try await EditSearch.quick(request, catalog: c)
        return (workspace, request, try XCTUnwrap(report.results.first))
    }

    func testPreviewCancelApplyUndo() async throws {
        let (workspace, request, plan) = try await prepared()
        let selection = workspace.selection
        XCTAssertEqual(workspace.team, request.team)
        try workspace.applyPlan(plan, current: request)
        XCTAssertEqual(workspace.team.members[2].set.moves[3], "firepunch")
        XCTAssertEqual(workspace.team.members[5].set.moves[2], "thunderbolt")
        XCTAssertEqual(workspace.team.editRevision, request.team.editRevision + 1)
        workspace.undo()
        XCTAssertEqual(workspace.team.members, request.team.members)
        XCTAssertEqual(workspace.selection, selection)
        XCTAssertThrowsError(try workspace.applyPlan(plan, current: request))
    }

    func testAtoBtoAIsStale() async throws {
        let (workspace, request, plan) = try await prepared()
        let session = EditSession(workspace: workspace)
        session.run(request, deepSearch: false, in: workspace)
        XCTAssertEqual(workspace.activeEditID, request.id)
        let original = session.settings.metric
        // Both writes happen before SwiftUI has a chance to render or coalesce changes.
        session.settings.metric = .speed(270)
        session.settings.metric = original
        XCTAssertNil(workspace.activeEditID)
        XCTAssertNil(session.request)
        XCTAssertThrowsError(try workspace.applyPlan(plan, current: request))
        XCTAssertEqual(workspace.team, request.team)
    }

    func testDeepFirstIncludesQuickAndSurvivesCancellation() async throws {
        let (workspace, request, plan) = try await prepared()
        let session = EditSession(workspace: workspace)
        session.run(request, deepSearch: true, in: workspace)
        for _ in 0..<500 where session.progress != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(session.error)
        XCTAssertEqual(session.quick?.results.first?.id, plan.id)
        XCTAssertEqual(session.deep?.results.count, 0)
        session.run(request, deepSearch: true, in: workspace)
        session.stop(in: workspace, clear: false)
        XCTAssertEqual(session.quick?.results.first?.id, plan.id)
        XCTAssertNil(session.deep)
        XCTAssertNil(session.progress)
    }

    func testManualPreviewDoesNotChangeDraftAndChecksForStaleness() async throws {
        let (workspace, request, _) = try await prepared()
        let member = workspace.team.members[5]
        let preview = try MoveImpact(workspace: workspace, memberID: member.id, slot: 2, move: "thunderbolt")
        XCTAssertEqual(workspace.team, request.team)
        XCTAssertEqual(preview.before.roles[.hazards]?.count, 2)
        XCTAssertEqual(preview.after.roles[.hazards]?.count, 1)
        try preview.apply(in: workspace)
        XCTAssertEqual(workspace.team.members[5].set.moves[2], "thunderbolt")
        workspace.undo()
        XCTAssertEqual(workspace.team.members, request.team.members)
        XCTAssertThrowsError(try preview.apply(in: workspace))
    }

    func testReplacedMemberCannotLeaveAnUnusableProtection() async throws {
        let (workspace, _, _) = try await prepared()
        let teammate = workspace.team.members[0].id
        workspace.requestFix(.role(.recovery), context: .init(), protecting: [teammate])
        let original = workspace.searchScope
        XCTAssertEqual(SearchSettings(workspace: workspace).protected[teammate], EditField.all)
        workspace.remove(teammate)
        XCTAssertNotEqual(workspace.searchScope, original)
        XCTAssertNil(workspace.fixIntent)
        XCTAssertTrue(SearchSettings(workspace: workspace).protected.isEmpty)
        let removed = workspace.searchScope
        workspace.analysis.pin(.species("corviknight"), for: workspace.team.id)
        XCTAssertNotEqual(removed, workspace.searchScope)
        workspace.analysis.unpin(.species("corviknight"), for: workspace.team.id)
    }

    func testWriteFailureRollsBackEntirePlan() async throws {
        final class Failure { var enabled = false }
        let failure = Failure()
        let (workspace, request, plan) = try await prepared { context in
            if failure.enabled { throw CocoaError(.fileWriteOutOfSpace) }
            try context.save()
        }
        let draft = workspace.store.state.active
        failure.enabled = true
        XCTAssertThrowsError(try workspace.applyPlan(plan, current: request))
        XCTAssertEqual(workspace.team, request.team)
        XCTAssertEqual(workspace.store.state.active, draft)
        failure.enabled = false
        try workspace.applyPlan(plan, current: request)
        workspace.undo()
        XCTAssertEqual(workspace.team.members, request.team.members)
    }

    func testFullTeamKeepsThreeModesDistinct() {
        XCTAssertEqual(InsightAction.available(count: 6), [.swap, .keep])
        XCTAssertEqual(InsightAction.available(count: 4), [.add, .swap, .keep])
        XCTAssertEqual(InsightAction.available(count: 0), [.add])
    }
}
