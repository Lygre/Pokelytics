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

    func testChargeMovesCannotCertifyImmediateDamageWithoutSkippingTheCharge() throws {
        let tusk = PokemonSet(species: "Great Tusk", ability: "Protosynthesis",
                              nature: "Jolly", evs: physical, moves: ["Ice Spinner"])
        var c = MatchupConditions()
        c.opponent.hp = 100
        for move in ["Sky Attack", "Bounce"] {
            var hawlucha = PokemonSet(species: "Hawlucha", ability: "Limber", nature: "Jolly",
                                      evs: physical, moves: [move])
            try verify(hawlucha, tusk, .review, conditions: c)
            try verify(hawlucha, tusk, .review, reply: true, conditions: c)
            hawlucha.item = "Power Herb"
            try verify(hawlucha, tusk, .pass, conditions: c)
        }
        var fox = PokemonSet(species: "Delphox", ability: "Blaze", nature: "Timid",
                             evs: Stats(spa: 252, spe: 252), moves: ["Solar Beam"])
        try verify(fox, tusk, .review, conditions: c)
        c.weather = .sun
        try verify(fox, tusk, .pass, conditions: c)
        fox.item = "Utility Umbrella"
        try verify(fox, tusk, .review, conditions: c)
        fox.item = nil
        let altaria = PokemonSet(species: "Altaria", ability: "Cloud Nine", nature: "Timid",
                                 evs: Stats(spa: 252, spe: 252), moves: ["Dragon Pulse"])
        try verify(fox, altaria, .review, conditions: c)
    }

    func testDelayedAndHistoryDependentAttacksCannotWinTheCurrentTurn() throws {
        let tusk = PokemonSet(species: "Great Tusk", ability: "Protosynthesis",
                              nature: "Jolly", evs: physical, moves: ["Ice Spinner"])
        var c = MatchupConditions()
        c.opponent.hp = 100
        let espeon = PokemonSet(species: "Espeon", ability: "Magic Bounce", nature: "Timid",
                                evs: Stats(spa: 252, spe: 252), moves: ["Future Sight"])
        let ambipom = PokemonSet(species: "Ambipom", ability: "Technician", nature: "Jolly",
                                 evs: physical, moves: ["Last Resort"])
        try verify(espeon, tusk, .review, conditions: c)
        try verify(ambipom, tusk, .review, conditions: c)
        var alternative = espeon
        alternative.moves.append("Psychic")
        try verify(alternative, tusk, .pass, conditions: c)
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
