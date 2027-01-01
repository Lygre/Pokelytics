import XCTest
@testable import PokelyticsCore

@MainActor
final class DeepEditSearchTests: XCTestCase {
    private func dragon(_ catalog: Catalog, mixed: Bool = false) throws -> EditRequest {
        var team = try faultLine(catalog)
        team.members[2].set.evs = Stats(hp: 252, atk: 252, spd: 4)
        for i in team.members.indices where i != 2 && !(mixed && i == 5) { team.members[i].locked = true }
        let dragon = team.members[2].id, clefable = team.members[5].id
        return EditRequest(team: team, goal: EditGoal(metric: .speed(270), desired: 1, memberID: dragon),
            constraints: mixed ? [EditGoal(metric: .attackers(.species("corviknight")), desired: 2)] : [],
            protected: [dragon: EditField.all.subtracting([.nature, .evs]), clefable: EditField.all.subtracting([.move(2)])],
            movePool: [clefable: ["thunderbolt"]])
    }

    func testNaturePlusEVsBeat270() async throws {
        let all = try Catalog.bundled()
        let c = Catalog(revision: all.revision, species: all.species, moves: all.moves, items: all.items,
                        abilities: all.abilities, natures: all.natures, sets: all.sets.filter {
                            $0.set.species != "dragonite" || $0.id == "dragonite-dance"
                        }, learnsets: all.learnsets, aliases: all.aliases)
        let request = try dragon(c), m = request.team.members[2]
        let fixture = try MatchupReference.load()
        var set = m.set
        for (nature, fast, id) in [("adamant", false, "adamantBulky"), ("jolly", false, "jollyBulky"),
                                   ("adamant", true, "adamantFast"), ("jolly", true, "jollyFast")] {
            set.nature = nature
            set.evs = fast ? Stats(atk: 252, spd: 4, spe: 252) : m.set.evs
            XCTAssertEqual(SpeedAnalyzer.line(set: set, catalog: c).effective, fixture.speeds[id])
        }
        let quick = try await EditSearch.quick(request, catalog: c)
        XCTAssertTrue(quick.results.isEmpty)
        let report = try await DeepEditSearch.run(request, catalog: c)
        let plan = try XCTUnwrap(report.results.first)
        XCTAssertEqual(plan.edits.first?.fields, [.nature, .evs])
        XCTAssertEqual(plan.before.speeds[m.id]?.effective, 196)
        XCTAssertEqual(plan.after.speeds[m.id]?.effective, 284)
        XCTAssertTrue(report.results.contains { $0.edits.first?.proposed.nature == "jolly" })
    }

    func testMixedWithinAndAcrossMembers() async throws {
        let c = try Catalog.bundled()
        let request = try dragon(c, mixed: true)
        let deep = try await DeepEditSearch.run(request, catalog: c)
        let plan = try XCTUnwrap(deep.results.first)
        XCTAssertEqual(plan.edits.count, 2)
        XCTAssertTrue(plan.edits.contains { $0.fields == [.nature, .evs] })
        XCTAssertEqual(plan.after.threats[.species("corviknight")]?.attackerIDs.count, 2)
    }

    func testQuickResultsDoNotHideDeepAlternatives() async throws {
        let c = try Catalog.bundled()
        var team = try faultLine(c)
        team.members[2].set.evs = Stats(hp: 252, atk: 252, spd: 4)
        let request = EditRequest(team: team, goal: EditGoal(metric: .speed(185), desired: 6), allowed: [.item, .nature, .evs])
        let quick = try await EditSearch.quick(request, catalog: c)
        let deep = try await DeepEditSearch.run(request, catalog: c)
        XCTAssertFalse(deep.results.isEmpty)
        XCTAssertTrue(Set(quick.results.map(\.id)).isDisjoint(with: deep.results.map(\.id)))
        XCTAssertTrue(deep.results.allSatisfy { $0.edits.count >= 3 })
    }

    func testAllDepthsReachEachMembersStrictSpeedGoal() async throws {
        let c = try Catalog.bundled()
        let original = try faultLine(c)
        // Iron Treads can use Booster Energy, which wins the item tie-break.
        // Lock the suffix to make the requested depth the only possible solution.
        for depth in 1...6 {
            var team = original
            for i in team.members.indices where i >= depth { team.members[i].locked = true }
            let goals = try team.members.prefix(depth).map { member in
                let speed = try XCTUnwrap(SpeedAnalyzer.line(set: member.set, catalog: c).effective)
                return EditGoal(metric: .speed(speed), desired: 1, memberID: member.id)
            }
            let request = EditRequest(team: team, goal: goals[0], constraints: Array(goals.dropFirst()), allowed: [.item])
            let quick = try await EditSearch.quick(request, catalog: c)
            let deep = try await DeepEditSearch.run(request, catalog: c)
            XCTAssertEqual(quick.results.isEmpty, depth > 2)
            XCTAssertEqual(deep.results.isEmpty, depth <= 2)
            let report = depth <= 2 ? quick : deep
            let plan = try XCTUnwrap(report.results.first, "Depth \(depth)")
            XCTAssertEqual(plan.edits.count, depth)
            XCTAssertEqual(report.progress.depth, depth)
            XCTAssertTrue(goals.allSatisfy { $0.count(in: plan.after) == 1 })
            var expected = team
            for i in 0..<depth {
                expected.members[i].set.item = i == 1 ? "boosterenergy" : "choicescarf"
            }
            XCTAssertEqual(try EditSearch.proposedTeam(for: plan, current: request, team: team, catalog: c), expected)
        }
    }

    func testThreeMembersMustTransferHazardsWhileAddingTwoAttackers() async throws {
        let c = try Catalog.bundled()
        var team = try faultLine(c)
        team.members[1].set.moves[1] = "icespinner"
        let treads = team.members[1].id, dragon = team.members[2].id, clefable = team.members[5].id
        for i in [0, 3, 4] { team.members[i].locked = true }
        let slots: [UUID: Int] = [treads: 1, dragon: 3, clefable: 2]
        func makeRequest(_ team: Team) -> EditRequest {
            EditRequest(team: team, goal: .init(metric: .attackers(.species("corviknight")), desired: 3),
                        constraints: [.init(metric: .role(.hazards), desired: 1),
                                      .init(metric: .role(.hazardRemoval), desired: 1)],
                        protected: slots.mapValues { EditField.all.subtracting([.move($0)]) },
                        allowed: [.move], movePool: [treads: ["stealthrock"], dragon: ["firepunch"], clefable: ["thunderbolt"]])
        }
        let request = makeRequest(team)
        let quick = try await EditSearch.quick(request, catalog: c)
        XCTAssertTrue(quick.results.isEmpty)
        XCTAssertEqual(quick.partials.first?.afterCount, 2)
        let deep = try await DeepEditSearch.run(request, catalog: c)
        XCTAssertFalse(deep.limited)
        XCTAssertEqual(deep.results.count, 1)
        let plan = try XCTUnwrap(deep.results.first)
        XCTAssertEqual(plan.beforeCount, 1)
        XCTAssertEqual(plan.afterCount, 3)
        XCTAssertEqual(plan.before.roles[.hazards]?.keys.first, clefable)
        XCTAssertEqual(plan.after.roles[.hazards]?.keys.first, treads)
        XCTAssertEqual(plan.after.roles[.hazardRemoval]?.keys.first, treads)
        var expected = team
        expected.members[1].set.moves[1] = "stealthrock"
        expected.members[2].set.moves[3] = "firepunch"
        expected.members[5].set.moves[2] = "thunderbolt"
        XCTAssertEqual(try EditSearch.proposedTeam(for: plan, current: request, team: team, catalog: c), expected)

        // If Iron Treads cannot receive the role, reaching three attackers
        // would leave the team with no setter. Only one partial remains legal.
        team.members[1].locked = true
        let blocked = makeRequest(team)
        let near = try await EditSearch.quick(blocked, catalog: c)
        let none = try await DeepEditSearch.run(blocked, catalog: c)
        XCTAssertTrue(near.results.isEmpty && none.results.isEmpty && none.partials.isEmpty)
        XCTAssertEqual(near.partials.count, 1)
        XCTAssertEqual(near.partials.first?.edits.first?.memberID, dragon)
        XCTAssertEqual(near.partials.first?.after.roles[.hazards]?.keys.first, clefable)
    }

    func testTinyPoolAlreadyCoveredByQuick() async throws {
        let c = try Catalog.bundled()
        let tiny = try await DeepEditSearch.run(pairRequest(c), catalog: c)
        XCTAssertTrue(tiny.results.isEmpty, "The only plan is already available in Quick")
    }

    func testBudgetStopsDeterministically() async throws {
        let c = try Catalog.bundled(), request = try dragon(c, mixed: true)
        let budget = SearchBudget(states: 5)
        let left = try await DeepEditSearch.run(request, catalog: c, budget: budget)
        let right = try await DeepEditSearch.run(request, catalog: c, budget: budget)
        XCTAssertEqual(left.results.map(\.id), right.results.map(\.id))
        XCTAssertTrue(left.limited)
        XCTAssertLessThanOrEqual(left.progress.composed, 5)
        XCTAssertEqual(left.progress.composed, right.progress.composed)
    }

    func testCancelledProgressCannotPublish() async throws {
        let c = try Catalog.bundled(), request = try dragon(c)
        let task = Task { try await DeepEditSearch.run(request, catalog: c) }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled search returned a result") }
        catch is CancellationError {}
    }
}
