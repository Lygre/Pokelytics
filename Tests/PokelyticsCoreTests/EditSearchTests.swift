import XCTest
@testable import PokelyticsCore

func pairRequest(_ c: Catalog, doubleLoss: Bool = false, handoff: Bool = false) throws -> EditRequest {
    var team = try faultLine(c)
    let slot = doubleLoss || handoff ? 1 : 2
    if handoff { team.members[1].set.moves[1] = "voltswitch" }
    let first = team.members[slot].id, second = team.members[5].id
    for i in team.members.indices where i != slot && i != 5 { team.members[i].locked = true }
    return EditRequest(team: team, goal: EditGoal(metric: .attackers(.species("corviknight")), desired: 3),
        constraints: [EditGoal(metric: .role(.hazards), desired: 1), EditGoal(metric: .role(.hazardRemoval), desired: 1)],
        protected: [first: EditField.all.subtracting([.move(slot == 1 ? 1 : 3)]),
                    second: EditField.all.subtracting([.move(2)])],
        allowed: [.move], movePool: [first: [doubleLoss ? "voltswitch" : (handoff ? "stealthrock" : "firepunch")],
                                     second: ["thunderbolt"]])
}

@MainActor
final class EditSearchTests: XCTestCase {
    func testTwoMembersReachThreeAttackers() async throws {
        let c = try Catalog.bundled(), request = try pairRequest(c)
        let report = try await EditSearch.quick(request, catalog: c)
        let plan = try XCTUnwrap(report.results.first)
        XCTAssertEqual(plan.beforeCount, 1)
        XCTAssertEqual(plan.afterCount, 3)
        XCTAssertEqual(plan.edits.count, 2)
        XCTAssertEqual(plan.after.roles[.hazards]?.count, 1)
        XCTAssertEqual(plan.after.roles[.hazardRemoval]?.count, 1)
        XCTAssertEqual(plan.validation, .local)
        XCTAssertFalse(report.limited)
        XCTAssertEqual(plan.score.quarterPoints, try EditSearchOracle.pairDelta(request, catalog: c))
        let proposed = try EditSearch.proposedTeam(for: plan, current: request, team: request.team, catalog: c)
        XCTAssertEqual(proposed.members.map(\.id), request.team.members.map(\.id))
        XCTAssertEqual(proposed.members[2].set.moves[3], "firepunch")
        XCTAssertEqual(proposed.members[5].set.moves[2], "thunderbolt")
    }

    func testCompatibleIndividualEditsLoseBothSetters() async throws {
        let c = try Catalog.bundled()
        let report = try await EditSearch.quick(pairRequest(c, doubleLoss: true), catalog: c)
        XCTAssertTrue(report.results.isEmpty)
        XCTAssertEqual(report.partials.count, 2)
        XCTAssertTrue(report.rejected.keys.contains { $0.contains("Entry hazards") })
    }

    func testRoleHandoffRequiresBothChanges() async throws {
        let c = try Catalog.bundled()
        var team = try pairRequest(c, handoff: true).team
        // A neutral outgoing move means the handoff is a net gain.
        team.members[1].set.moves[1] = "icespinner"
        let a = team.members[1].id, b = team.members[5].id
        let request = EditRequest(team: team, goal: EditGoal(metric: .attackers(.species("corviknight")), desired: 2),
            constraints: [EditGoal(metric: .role(.hazards), desired: 1)],
            protected: [a: EditField.all.subtracting([.move(1)]), b: EditField.all.subtracting([.move(2)])],
            allowed: [.move], movePool: [a: ["stealthrock"], b: ["thunderbolt"]])
        let report = try await EditSearch.quick(request, catalog: c)
        XCTAssertEqual(report.results.first?.edits.count, 2)
        XCTAssertEqual(report.results.first?.after.roles[.hazards]?.keys.first, a)
    }

    func testAllLockedAndLimited() async throws {
        let c = try Catalog.bundled()
        var team = try faultLine(c)
        for i in team.members.indices { team.members[i].locked = true }
        let goal = EditGoal(metric: .attackers(.species("corviknight")), desired: 2)
        let blocked = try await EditSearch.quick(EditRequest(team: team, goal: goal), catalog: c)
        XCTAssertEqual(blocked.progress.evaluated, 0)
        XCTAssertFalse(blocked.rejected.isEmpty)
        team.members[2].locked = false
        let quick = try await EditSearch.quick(EditRequest(team: team, goal: goal), catalog: c)
        XCTAssertTrue(quick.limited)
        XCTAssertEqual(quick.results.count, 5)
        XCTAssertTrue(quick.results.allSatisfy { $0.edits.count == 1 })
    }

    func testNoChangeDoesNotGenerateUnusedCandidates() async throws {
        let c = try Catalog.bundled()
        let request = EditRequest(team: try faultLine(c), goal: EditGoal(metric: .role(.hazards), desired: 1))
        let report = try await EditSearch.quick(request, catalog: c)
        XCTAssertEqual(report.progress.generated, 0)
        let deep = try await DeepEditSearch.run(request, catalog: c)
        XCTAssertEqual(deep.progress.composed, 0)
    }

    func testInvalidBoostCandidateCannotInvalidateAllResults() throws {
        let c = try Catalog.bundled()
        let team = try faultLine(c)
        let member = team.members[1]
        let context = AnalysisContext(scenario: .init(speed: [member.id: .init(speedBoost: true)]))
        let request = EditRequest(team: team, goal: EditGoal(metric: .speed(600), desired: 1),
                                  context: context, allowed: [.nature, .item])
        var evaluation = try EditEvaluation(request, catalog: c)
        let options = try evaluation.options(for: member)
        XCTAssertTrue(options.contains { $0.edit.proposed.item == "choicescarf" })
        XCTAssertFalse(options.contains { $0.speed == nil })
    }
}
