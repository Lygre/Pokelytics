import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

@MainActor
final class MatchupPlannerSessionTests: XCTestCase {
    private func workspace() throws -> Workspace {
        let container = try ModelContainer(for: LocalTeamRecord.self, configurations:
            ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let work = try Workspace(catalog: Catalog.bundled(), context: container.mainContext)
        var team = work.team
        for id in ["dragonite-dance", "primarina-pivot", "kingambit-endgame", "dragapult-specs"] {
            team.members.append(Member(set: try XCTUnwrap(work.catalog.sets.first { $0.id == id }?.set)))
        }
        team.matchupTests = [.init(name: "Backup removal", rule: .init(kind: .resilience))]
        try work.commitAtomically(team)
        return work
    }

    func testSelectionIsPerSearchAndFifthOnlyKeepsTheSixthRequirement() async throws {
        let work = try workspace()
        let test = try XCTUnwrap(work.team.matchupTests.first)
        let session = PlanningSession(team: work.team)
        let model = TwoPickModel()
        XCTAssertTrue(model.goals.requiredMatchupTests.isEmpty)
        model.goals.requiredMatchupTests = [test.id]
        model.goals.fifth.pinnedSet = "irontreads-support"
        model.goals.sixth.pinnedSet = "tentacruel-spin"
        await model.refresh(session, in: work)
        let pair = try XCTUnwrap(model.report?.ranked.first)
        model.goals.requiredMatchupTests = []
        model.goals.requiredMatchupTests = [test.id]
        XCTAssertThrowsError(try model.apply(pair, session: session, in: work))
        XCTAssertEqual(work.team, session.original)
        await model.refresh(session, in: work)
        let refreshed = try XCTUnwrap(model.report?.ranked.first)
        try model.apply(refreshed, firstOnly: true, session: session, in: work)
        let retained = try XCTUnwrap(work.finishGoals)
        XCTAssertEqual(retained.requiredMatchupTests, [test.id])
        XCTAssertTrue(work.builderSearch.options.requiredMatchupTests.isEmpty)
        let evaluator = MatchupEvaluator(catalog: work.catalog)
        XCTAssertEqual(evaluator.evaluate(test, in: work.team).status, .fail)
        let tail = TwoPickModel(goals: retained)
        let five = PlanningSession(team: work.team)
        await tail.refresh(five, in: work)
        let sixth = try XCTUnwrap(tail.report?.ranked.first)
        try tail.apply(sixth, session: five, in: work)
        XCTAssertEqual(evaluator.evaluate(test, in: work.team).status, .pass)
        XCTAssertNil(work.finishGoals)
    }

    func testChangingMatchupSelectionInvalidatesPreviewAndPreservesSavedTests() throws {
        let work = try workspace()
        let original = work.team
        let test = try XCTUnwrap(original.matchupTests.first)
        let source = InsightsModel()
        source.options.requiredMatchupTests = [test.id]
        let adaptive = AdaptivePlanner(workspace: work, source: source)
        XCTAssertTrue(adaptive.draft.completion.requiredMatchupTests.isEmpty)
        adaptive.changeMode(.add)
        XCTAssertEqual(adaptive.effectiveSingleOptions.requiredMatchupTests, [test.id])
        adaptive.draft.completion.requiredMatchupTests = []
        XCTAssertTrue(adaptive.effectiveSingleOptions.requiredMatchupTests.isEmpty)
        XCTAssertEqual(source.options.requiredMatchupTests, [test.id])

        work.requestFix(.role(.hazards), context: .init(), requiredMatchupTests: [test.id])
        let session = EditSession(workspace: work)
        let request = session.settings.request(team: work.team, desired: 1)
        XCTAssertEqual(request.requiredMatchupTests, [test.id])
        session.run(request, deepSearch: false, in: work)
        session.settings.requiredMatchupTests = []
        session.settings.requiredMatchupTests = [test.id]
        XCTAssertNil(work.activeEditID)
        XCTAssertNil(session.request)
        XCTAssertEqual(work.team, original)
        work.builderSearch.options.requiredMatchupTests = [test.id]
        try work.commitAtomically(original.independentCopy())
        XCTAssertTrue(work.builderSearch.options.requiredMatchupTests.isEmpty)
    }
}
