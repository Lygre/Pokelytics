import Foundation
import XCTest
@testable import PokelyticsCore

final class MatchupTestTests: AnalysisTestCase {
    func testQuickFeetUsesAnyMajorStatusWithoutAddingParalysis() {
        let jolteon = PokemonSet(species: "Jolteon", ability: "Quick Feet", nature: "Timid", evs: Stats(spe: 252))
        let evaluator = MatchupEvaluator(catalog: catalog)
        var side = MatchupSide()
        func speed() -> Int? { evaluator.line(jolteon, side, MatchupConditions())?.effective }
        XCTAssertEqual(speed(), 394)
        for status in ["brn", "psn", "tox", "slp", "frz"] {
            side.status = status
            XCTAssertEqual(speed(), 591, status)
        }
        side.status = "unknown"
        XCTAssertNil(speed())
        side.status = "brn"
        side.paralyzed = true
        XCTAssertNil(speed())
        side.status = ""
        XCTAssertEqual(speed(), 591)
    }

    func testSpeedTriggerComparesAllStagedStatsOnEitherSide() {
        let valiant = PokemonSet(species: "Iron Valiant", ability: "Quark Drive", nature: "Jolly",
                                 evs: Stats(atk: 252, spe: 252))
        let team = Team(members: [Member(set: valiant)])
        let evaluator = MatchupEvaluator(catalog: catalog)
        var rule = MatchupRule(kind: .speed)
        rule.subject = "ironvaliant"
        rule.benchmark = 500
        rule.conditions.own.speedBoost = true
        func status() -> MatchupStatus { evaluator.evaluate(.init(name: "Trigger", rule: rule), in: team).status }
        XCTAssertEqual(status(), .pass)
        for stat in [Stat.atk, .def, .spa, .spd] {
            rule.conditions.own.boosts = .zero
            rule.conditions.own.boosts[stat] = 4
            XCTAssertEqual(status(), .review, stat.rawValue)
        }
        rule.conditions.own.boosts = Stats(atk: 2)
        XCTAssertEqual(status(), .review)
        rule.conditions.own.boosts.spe = 2
        XCTAssertEqual(status(), .pass)
        rule.benchmark = nil
        rule.target = .set(valiant)
        rule.conditions.opponent.speedBoost = true
        rule.conditions.opponent.boosts.atk = 2
        XCTAssertEqual(status(), .review)
    }

    func testSpeedTracksFormTrainingTiesAndUnresolvedSets() throws {
        var team = try faultLine()
        var rule = MatchupRule(kind: .speed)
        rule.subject = "dragonite"
        rule.target = .set(team.members[4].set)
        rule.conditions.own.boosts.spe = 1
        let engine = MatchupEvaluator(catalog: catalog)
        func result() -> MatchupResult { engine.evaluate(.init(name: "Dance", rule: rule), in: team) }
        XCTAssertEqual(result().status, .fail)
        XCTAssertTrue(result().details[0].contains("388"))
        team.members[2].set.nature = "jolly"
        team.members[2].set.evs.spe = 240
        XCTAssertEqual(result().status, .fail)
        XCTAssertTrue(result().details[0].contains("Tie"))
        team.members[2].set.evs.spe = 244
        team.members.reverse()
        XCTAssertEqual(result().status, .pass)
        rule.conditions.trickRoom = true
        XCTAssertEqual(result().status, .fail)
        rule.benchmark = 430
        XCTAssertEqual(result().status, .pass)
        team.members[3].set.nature = nil
        XCTAssertEqual(result().status, .review)
        team.members.remove(at: 3)
        XCTAssertEqual(result().status, .fail)
    }

    func testOnlyDistinctProvidersCountAndUnknownOnlyMattersAtBoundary() throws {
        var team = try faultLine()
        let rule = MatchupRule(kind: .resilience)
        let test = MatchupTest(name: "Backup removal", rule: rule)
        let engine = MatchupEvaluator(catalog: catalog)
        XCTAssertEqual(engine.evaluate(test, in: team).status, .fail)
        team.members[1].set.moves.append("Rapid Spin")
        XCTAssertEqual(engine.evaluate(test, in: team).status, .fail)
        team.members[2].set.moves = []
        XCTAssertEqual(engine.evaluate(test, in: team).status, .review)
        team.members[0].set = PokemonSet(species: "corviknight", moves: ["Defog"])
        XCTAssertEqual(engine.evaluate(test, in: team).status, .pass)
        team.members[0].set = PokemonSet(species: "cinderace", moves: ["Court Change"])
        team.members[2].set.moves = ["Ice Spinner"]
        XCTAssertEqual(engine.evaluate(test, in: team).status, .fail)
    }

    func testRoundTripAndIndependentCopies() throws {
        let suite = MatchupSuite(name: "OU", tests: [.init(name: "Speed", note: "Turn 18", rule: .init(kind: .speed))])
        let copy = suite.independentCopy()
        XCTAssertNotEqual(suite.id, copy.id)
        XCTAssertNotEqual(suite.tests.first?.id, copy.tests.first?.id)
        XCTAssertEqual(suite.tests.first?.rule, copy.tests.first?.rule)
        XCTAssertEqual(try JSONDecoder().decode(MatchupSuite.self, from: JSONEncoder().encode(suite)), suite)
    }
}
