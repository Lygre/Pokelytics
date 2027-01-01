import XCTest
@testable import PokelyticsCore

final class MatchupReplyTests: AnalysisTestCase {
    private let primarina = PokemonSet(species: "Primarina", ability: "Torrent", nature: "Modest",
                                      evs: Stats(hp: 252, spa: 252), moves: ["Surf"])
    private let delphox = PokemonSet(species: "Delphox", ability: "Blaze", nature: "Timid",
                                    evs: Stats(spa: 252, spe: 252), moves: ["Mystical Fire"])

    private func reply(to foe: PokemonSet) -> MatchupRule {
        var rule = MatchupRule(kind: .answers)
        rule.target = .set(foe)
        rule.standard = .surviveKO
        rule.count = 1
        rule.incomingMove = foe.moves[0]
        return rule
    }

    #if canImport(JavaScriptCore)
    func testGuaranteedDropsChangeReplyRangeAndPlannerEligibility() throws {
        let wake = PokemonSet(species: "Walking Wake", ability: "Protosynthesis", nature: "Timid",
                              evs: Stats(spa: 252, spe: 252), moves: ["Snarl"])
        // Pinned Gen 9 OU rolls after the opponent's successful hit.
        for (foe, move, reduced, normal) in [(delphox, "Surf", "212–252", "318–374"),
                                              (wake, "Moonblast", "260–308", "390–462")] {
            var own = primarina
            own.moves = [move]
            let test = MatchupTest(name: foe.moves[0], rule: reply(to: foe))
            var team = Team()
            team.matchupTests = [test]
            let requirement = try MatchupRequirementCheck(team: team, required: [test.id], catalog: catalog)
            for item in [nil, "Clear Amulet", "Covert Cloak"] {
                own.item = item
                team.members = [Member(set: own)]
                let verdict = MatchupEvaluator(catalog: catalog).evaluate(test, in: team)
                XCTAssertEqual(verdict.status, item == nil ? .fail : .pass, "\(verdict.details)")
                XCTAssertTrue(verdict.details.joined().contains(item == nil ? reduced : normal), "\(verdict.details)")
                XCTAssertEqual(requirement.passes([own]), item != nil)
            }
        }
    }
    #endif

    // Exercise both HP endpoints even on platforms without JavaScriptCore.
    private struct StageProbe: DamageCalculating {
        let expected: Stats
        var source = "Delphox"
        var immune = false

        func range(_ request: DamageRequest) throws -> DamageRange {
            let hp = request.defender.side.hp ?? request.defender.maxHP
            if request.attacker.species == source {
                return DamageRange(minimum: immune ? 0 : 10, maximum: immune ? 0 : 20,
                                   hp: hp, maxHP: request.defender.maxHP)
            }
            XCTAssertEqual(request.attacker.side.boosts, expected)
            return DamageRange(minimum: hp, maximum: hp, hp: hp, maxHP: request.defender.maxHP)
        }
    }

    func testReplyUsesChangedStagesOnlyAfterAHitAndRespectsAbilityAndStageLimits() {
        func check(_ species: String, _ ability: String, _ move: String, before: Int = 0, after: Int,
                   immune: Bool = false, status: MatchupStatus = .pass) {
            let set = PokemonSet(species: species, ability: ability, nature: "Modest",
                                 evs: Stats(spa: 252), moves: [move])
            var rule = reply(to: delphox)
            rule.conditions.own.boosts = Stats(spa: before, spe: 2)
            let calculator = StageProbe(expected: Stats(spa: after, spe: 2), immune: immune)
            let result = MatchupEvaluator(catalog: catalog, damage: calculator).check(rule, sets: [set])
            XCTAssertEqual(result.status, status, "\(result.lines)")
        }
        check("Primarina", "Torrent", "Surf", before: 2, after: 1)
        check("Primarina", "Torrent", "Surf", before: -6, after: -6)
        check("Dragapult", "Clear Body", "Dragon Pulse", after: 0)
        check("Serperior", "Contrary", "Dragon Pulse", after: 1)
        check("Serperior", "Contrary", "Dragon Pulse", before: 6, after: 6)
        check("Milotic", "Competitive", "Surf", after: 1)
        check("Armarouge", "Flash Fire", "Psychic", after: 0, immune: true)
        check("Corviknight", "Mirror Armor", "Body Press", after: 0, status: .review)
    }

    func testPhysicalDropTriggersDefiantAndMoldBreakerBypassesClearBody() {
        let haxorus = PokemonSet(species: "Haxorus", ability: "Mold Breaker", nature: "Jolly",
                                 evs: Stats(atk: 252, spe: 252), moves: ["Breaking Swipe"])
        let rule = reply(to: haxorus)
        func check(_ species: String, _ ability: String, item: String? = nil, attack: Int) {
            let set = PokemonSet(species: species, item: item, ability: ability, nature: "Adamant",
                                 evs: Stats(atk: 252), moves: ["Iron Head"])
            let calculator = StageProbe(expected: Stats(atk: attack), source: "Haxorus")
            let result = MatchupEvaluator(catalog: catalog, damage: calculator).check(rule, sets: [set])
            XCTAssertEqual(result.status, .pass, "\(result.lines)")
        }
        check("Kingambit", "Defiant", attack: 1)
        check("Metagross", "Clear Body", attack: -1)
        check("Metagross", "Clear Body", item: "Ability Shield", attack: 0)
    }
}
