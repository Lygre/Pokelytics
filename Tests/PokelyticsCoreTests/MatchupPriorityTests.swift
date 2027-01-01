import XCTest
@testable import PokelyticsCore

final class MatchupPriorityTests: AnalysisTestCase {
    private let comfey = PokemonSet(species: "Comfey", ability: "Triage", nature: "Modest",
                                    evs: Stats(hp: 252, spa: 252), moves: ["Draining Kiss"])
    private let dragapult = PokemonSet(species: "Dragapult", ability: "Infiltrator", nature: "Timid",
                                       evs: Stats(spa: 252, spe: 252), moves: ["Shadow Ball"])

    func testDamageRequestCarriesTheAttackersEffectivePriorityInBothDirections() throws {
        var attacker = comfey
        attacker.moves.append("Dazzling Gleam")
        func priority(_ move: String, incoming: Bool) throws -> Int? {
            try DamageRequest(attacker: attacker, defender: dragapult, move: move,
                              conditions: .init(), incoming: incoming, catalog: catalog).priority
        }
        XCTAssertEqual(try priority("drainingkiss", incoming: false), 3)
        XCTAssertEqual(try priority("Draining Kiss", incoming: true), 3)
        XCTAssertEqual(try priority("Dazzling Gleam", incoming: false), 0)
        attacker.ability = "Flower Veil"
        XCTAssertEqual(try priority("Draining Kiss", incoming: true), 0)
    }

    #if canImport(JavaScriptCore)
    func testNeutralizingGasSuppressesTriageUnlessAbilityShieldIsHeld() throws {
        let weezing = PokemonSet(species: "Weezing", ability: "Neutralizing Gas", nature: "Timid",
                                  evs: Stats(spa: 252, spe: 252), moves: ["Sludge Bomb"])
        var attacker = comfey
        var rule = MatchupRule(kind: .answers)
        rule.standard = .fasterKO
        rule.count = 1
        rule.target = .set(weezing)
        rule.incomingMove = "Sludge Bomb"
        rule.conditions.opponent.hp = 20
        func status() -> MatchupStatus {
            let team = Team(members: [Member(set: attacker)])
            return MatchupEvaluator(catalog: catalog).evaluate(.init(name: "Order", rule: rule), in: team).status
        }
        func psychicTerrainHit() throws -> DamageRange {
            var field = rule.conditions
            field.terrain = "Psychic"
            let request = try DamageRequest(attacker: attacker, defender: weezing, move: "Draining Kiss",
                                            conditions: field, incoming: false, catalog: catalog)
            return try OfflineDamageCalculator.shared.range(request)
        }
        XCTAssertEqual(status(), .fail, "Weezing outspeeds Comfey without Triage.")
        XCTAssertTrue(try psychicTerrainHit().guaranteesKO)
        attacker.item = "Ability Shield"
        XCTAssertEqual(status(), .pass)
        XCTAssertEqual(try psychicTerrainHit().maximum, 0)
    }

    func testPsychicTerrainBlocksTriageOnlyAgainstGroundedTargets() throws {
        var team = Team(members: [Member(set: comfey)])
        var rule = MatchupRule(kind: .answers)
        rule.standard = .fasterKO
        rule.count = 1
        rule.target = .set(dragapult)
        rule.incomingMove = "Shadow Ball"
        rule.conditions.opponent.hp = 50

        func check(_ expected: MatchupStatus, damage: String) throws {
            let test = MatchupTest(name: "Triage", rule: rule)
            team.matchupTests = [test]
            let result = MatchupEvaluator(catalog: catalog).evaluate(test, in: team)
            XCTAssertEqual(result.status, expected, "\(result.details)")
            XCTAssertTrue(result.details.joined().contains("\(damage) damage"), "\(result.details)")
            let requirement = try MatchupRequirementCheck(team: team, required: [test.id], catalog: catalog)
            XCTAssertEqual(requirement.passes([comfey]), expected == .pass)
        }
        try check(.pass, damage: "168–200")
        rule.conditions.terrain = "Psychic"
        try check(.fail, damage: "0–0")
        var airborne = dragapult
        airborne.item = "Air Balloon"
        rule.target = .set(airborne)
        try check(.pass, damage: "168–200")
    }

    func testPriorityBlockingAbilitiesStopTriageButAllowOrdinaryDamage() throws {
        for (species, ability) in [("Farigiraf", "Armor Tail"), ("Tsareena", "Queenly Majesty"), ("Bruxish", "Dazzling")] {
            let defender = PokemonSet(species: species, ability: ability, nature: "Modest", evs: Stats(hp: 252))
            func hit(_ source: PokemonSet, _ move: String) throws -> DamageRange {
                let request = try DamageRequest(attacker: source, defender: defender, move: move,
                                                conditions: .init(), incoming: false, catalog: catalog)
                return try OfflineDamageCalculator.shared.range(request)
            }
            let blocked = try hit(comfey, "Draining Kiss")
            XCTAssertEqual(blocked.maximum, 0, ability)
            var regular = comfey
            regular.ability = "Flower Veil"
            XCTAssertGreaterThan(try hit(regular, "Draining Kiss").minimum, 0, ability)
            var nonDraining = comfey
            nonDraining.moves = ["Dazzling Gleam"]
            XCTAssertGreaterThan(try hit(nonDraining, "Dazzling Gleam").minimum, 0, ability)
        }
    }

    func testIncomingTriageIsBlockedWhenEvaluatingSurvival() {
        let team = Team(members: [Member(set: dragapult)])
        var rule = MatchupRule(kind: .survival)
        rule.subject = "Dragapult"
        rule.target = .set(comfey)
        rule.incomingMove = "Draining Kiss"
        rule.conditions.own.hp = 50
        func status() -> MatchupStatus {
            MatchupEvaluator(catalog: catalog).evaluate(.init(name: "Survive", rule: rule), in: team).status
        }
        XCTAssertEqual(status(), .fail)
        rule.conditions.terrain = "Psychic"
        XCTAssertEqual(status(), .pass)
    }
    #endif
}
