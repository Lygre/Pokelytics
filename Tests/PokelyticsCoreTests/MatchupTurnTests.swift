import XCTest
@testable import PokelyticsCore

#if canImport(JavaScriptCore)
final class MatchupTurnTests: AnalysisTestCase {
    private let physical = Stats(atk: 252, spe: 252)

    // Exercise the same rule in the saved test and as an opt-in planner constraint.
    @discardableResult
    private func verify(_ own: PokemonSet, _ foe: PokemonSet, _ expected: MatchupStatus,
                        reply: Bool = false, conditions: MatchupConditions = .init(),
                        file: StaticString = #filePath, line: UInt = #line) throws -> MatchupResult {
        var rule = MatchupRule(kind: .answers)
        rule.target = .set(foe)
        rule.count = 1
        rule.standard = reply ? .surviveKO : .fasterKO
        rule.incomingMove = foe.moves[0]
        rule.conditions = conditions
        let test = MatchupTest(name: "Turn", rule: rule)
        let team = Team(members: [Member(set: own)], matchupTests: [test])
        let result = MatchupEvaluator(catalog: catalog).evaluate(test, in: team)
        XCTAssertEqual(result.status, expected, "\(result.details)", file: file, line: line)
        let requirement = try MatchupRequirementCheck(team: team, required: [test.id], catalog: catalog)
        XCTAssertEqual(requirement.passes([own]), expected == .pass, file: file, line: line)
        return result
    }

    func testAbilityShieldPreservesSturdyAgainstMoldBreakerAtFullHP() throws {
        var drill = PokemonSet(species: "Excadrill", item: "Choice Band", ability: "Mold Breaker",
                               nature: "Adamant", evs: physical, moves: ["Earthquake"])
        var golem = PokemonSet(species: "Golem", item: "Ability Shield", ability: "Sturdy",
                               nature: "Jolly", evs: physical, moves: ["Rock Slide"])
        try verify(drill, golem, .fail)
        var chipped = MatchupConditions()
        chipped.opponent.hp = 300
        try verify(drill, golem, .pass, conditions: chipped)
        golem.item = nil
        try verify(drill, golem, .pass)
        drill.ability = "Sand Rush"
        try verify(drill, golem, .fail)
        golem.item = "Ability Shield"
        golem.ability = "Rock Head"
        try verify(drill, golem, .pass)
    }
}
#endif
