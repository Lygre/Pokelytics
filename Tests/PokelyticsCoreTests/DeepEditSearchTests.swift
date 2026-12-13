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

    func testAllSixAndTinyOracle() async throws {
        let c = try Catalog.bundled()
        let team = try faultLine(c)
        var slow = team
        for i in slow.members.indices {
            slow.members[i].set.item = "choicescarf"
        }
        // Each member must add a Scarf to reach their own strict benchmark.
        let goals = team.members.map { member in
            EditGoal(metric: .speed(SpeedAnalyzer.line(set: member.set, catalog: c).effective!), desired: 1, memberID: member.id)
        }
        let request = EditRequest(team: team, goal: goals[0], constraints: Array(goals.dropFirst()), allowed: [.item])
        let deep = try await DeepEditSearch.run(request, catalog: c)
        XCTAssertEqual(deep.results.first?.edits.count, 6)
        XCTAssertEqual(deep.progress.depth, 6)
        XCTAssertEqual(deep.results.first?.edits.map(\.proposed.item), slow.members.map(\.set.item))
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
