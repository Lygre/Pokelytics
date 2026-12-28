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
    func testFlingCannotSatisfyGhostCoverageWithBoosterEnergy() async throws {
        let c = try Catalog.bundled()
        let valiant = try XCTUnwrap(c.sets.first { $0.id == "ironvaliant-mixed" })
        let member = Member(set: valiant.set)
        let team = Team(catalogRevision: c.revision, members: [member])
        let request = EditRequest(team: team, goal: .init(metric: .attackers(.types([.ghost])), desired: 1),
            protected: [member.id: EditField.all.subtracting([.move(3)])],
            allowed: [.move], movePool: [member.id: ["fling"]])
        let report = try await EditSearch.quick(request, catalog: c)
        XCTAssertEqual(report.progress.generated, 1)
        XCTAssertTrue(report.results.isEmpty)
        let hit = MatchupResolver.resolve(attack: .init(move: "fling"), defender: .init(types: [.ghost]), catalog: c)
        XCTAssertNil(hit.effective)
        XCTAssertFalse(hit.limitations.isEmpty)
    }

    func testToxicDebrisCountsExactlyOnceInLastProviderRanking() async throws {
        let catalog = try Catalog.bundled()
        let set = try XCTUnwrap(catalog.sets.first { $0.id == "glimmora-meteor" }?.set)
        let member = Member(set: set)
        let team = Team(catalogRevision: catalog.revision, members: [member])
        let request = EditRequest(team: team, goal: .init(metric: .role(.recovery), desired: 1),
                                  context: .init(scenario: .init(withAbilities: true)))
        let evaluation = try EditEvaluation(request, catalog: catalog)
        var changed = set
        changed.ability = "corrosion"
        let change = try XCTUnwrap(MemberEdit(member: member, proposed: changed, catalog: catalog))
        XCTAssertEqual(evaluation.option(change).rank.lost, 1)
        let lead = try XCTUnwrap(catalog.sets.first { $0.id == "glimmora-lead" }?.set)
        let setter = Member(set: lead)
        let original = Team(catalogRevision: catalog.revision, members: [setter])
        let second = try EditEvaluation(EditRequest(team: original, goal: request.goal, context: request.context), catalog: catalog)
        var withAbility = lead
        withAbility.moves[0] = "sludgewave"
        let kept = try XCTUnwrap(MemberEdit(member: setter, proposed: withAbility, catalog: catalog))
        XCTAssertEqual(second.option(kept).rank.lost, 0)
    }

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

    func testSwiftSwimEditOnlyMeetsRainSpeedGoalWithAbilitiesEnabled() async throws {
        let catalog = try Catalog.bundled()
        let kingdra = Member(set: PokemonSet(species: "kingdra", ability: "sniper", nature: "serious",
                                             evs: Stats(spe: 252), moves: ["surf"]))
        let team = Team(catalogRevision: catalog.revision, members: [kingdra])
        func request(withAbilities: Bool) -> EditRequest {
            let scenario = AnalysisScenario(withAbilities: withAbilities, speed: [kingdra.id: .init(weather: .rain)])
            return EditRequest(team: team, goal: .init(metric: .speed(300), desired: 1),
                               context: .init(scenario: scenario), allowed: [.ability])
        }

        let disabled = try await EditSearch.quick(request(withAbilities: false), catalog: catalog)
        XCTAssertTrue(disabled.results.isEmpty)

        let enabled = try await EditSearch.quick(request(withAbilities: true), catalog: catalog)
        let plan = try XCTUnwrap(enabled.results.first)
        XCTAssertEqual(plan.edits.first?.proposed.ability, "swiftswim")
        XCTAssertEqual(plan.before.speeds[kingdra.id]?.effective, 269)
        XCTAssertEqual(plan.after.speeds[kingdra.id]?.effective, 538)
    }

    func testInvalidBoostCandidateCannotInvalidateAllResults() async throws {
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

    func testExactMovePoolAndOrderAcrossPermutations() async throws {
        let c = try Catalog.bundled()
        var team = try faultLine(c)
        team.members = [team.members[2], team.members[5], team.members[1]]
        let moves = [["firepunch", "thunderpunch"], ["thunderbolt"], ["voltswitch"]]
        let pools = Dictionary(uniqueKeysWithValues: zip(team.members, moves).map { ($0.id, Set($1)) })
        let expected = EditSearchOracle.combinations(team: team, catalog: c, moves: moves, threshold: 2)
        XCTAssertEqual(expected.count, 7)
        for _ in 0..<3 {
            let request = EditRequest(team: team, goal: .init(metric: .attackers(.species("corviknight")), desired: 2),
                protected: Dictionary(uniqueKeysWithValues: team.members.map { ($0.id, EditField.all.subtracting([.move(3)])) }),
                allowed: [.move], movePool: pools)
            let quick = try await EditSearch.quick(request, catalog: c)
            let deep = try await DeepEditSearch.run(request, catalog: c)
            XCTAssertFalse(quick.limited || deep.limited)
            let plans = quick.results + deep.results
            XCTAssertEqual(plans.count, expected.count)
            for (plan, reference) in zip(plans, expected) {
                XCTAssertEqual(Set(plan.after.team.members), Set(reference.0.members))
                XCTAssertEqual(plan.score.quarterPoints, reference.1)
            }
            team.members.append(team.members.removeFirst())
        }
    }
}
