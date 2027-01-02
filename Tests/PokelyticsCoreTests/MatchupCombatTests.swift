import Foundation
import XCTest
@testable import PokelyticsCore

final class MatchupCombatTests: AnalysisTestCase {
    private struct RecordedDamage: DamageCalculating {
        func range(_ request: DamageRequest) throws -> DamageRange {
            let hp = request.defender.side.hp ?? request.defender.maxHP
            switch request.move {
            case "Ice Beam":
                return DamageRange(minimum: hp == 323 ? 212 : 424, maximum: hp == 323 ? 250 : 500,
                                   hp: hp, maxHP: request.defender.maxHP)
            case "Ice Spinner" where request.attacker.tera == nil:
                return DamageRange(minimum: 340, maximum: 400, hp: hp, maxHP: request.defender.maxHP)
            default: throw DamageIssue("Not in fixture")
            }
        }
    }

    private func result(_ team: Team, _ rule: MatchupRule, _ calculator: any DamageCalculating) -> MatchupResult {
        MatchupEvaluator(catalog: catalog, damage: calculator).evaluate(.init(name: "Test", rule: rule), in: team)
    }

    func testSurvivalBoundaryAndNoImplicitTera() throws {
        var team = try faultLine()
        var foe = team.members[3].set
        foe.moves[2] = "Ice Beam"
        var rule = MatchupRule(kind: .survival)
        rule.subject = "dragonite"
        rule.target = .set(foe)
        rule.incomingMove = "icebeam"
        let recorded = RecordedDamage()
        XCTAssertEqual(result(team, rule, recorded).status, .pass)
        rule.conditions.own.hp = 322
        XCTAssertEqual(result(team, rule, recorded).status, .fail)
        XCTAssertFalse(DamageRange(minimum: 254, maximum: 300, hp: 300, maxHP: 404).survives)
        rule.conditions.own.hp = 324
        XCTAssertEqual(result(team, rule, recorded).status, .review)
        team.members[2].set.nature = nil
        rule.conditions.own.hp = nil
        XCTAssertEqual(result(team, rule, recorded).status, .review)
    }

    func testEndgameRequiresEveryClauseAndIgnoresOwnTera() throws {
        var team = try faultLine()
        var rule = MatchupRule(kind: .endgame)
        rule.subject = "dragonite"
        rule.requiredMoves = ["Dragon Dance"]
        rule.support = [.hazardRemoval]
        var c = MatchupConditions()
        c.own.boosts = Stats(atk: 1, spe: 1)
        c.own.tera = true
        rule.finishes = [.init(target: .set(team.members[4].set), move: "Ice Spinner",
                               incomingMove: "Shadow Ball", conditions: c)]
        func status() -> MatchupStatus { result(team, rule, RecordedDamage()).status }
        XCTAssertEqual(status(), .fail)
        team.members[2].set.nature = "Jolly"
        team.members[2].set.evs.spe = 240
        XCTAssertEqual(status(), .fail)
        team.members[2].set.evs.spe = 244
        XCTAssertEqual(status(), .pass)
        var bulky = team.members[4].set
        bulky.evs = Stats(hp: 252, spd: 4, spe: 252)
        rule.finishes.append(.init(target: .set(bulky), move: "Ice Spinner", incomingMove: "Shadow Ball", conditions: c))
        XCTAssertEqual(status(), .fail)
        rule.finishes.removeLast()
        team.members[2].set.moves[2] = "Fire Punch"
        XCTAssertEqual(status(), .fail)
        team.members[2].set.moves[2] = "Dragon Dance"
        team.members.remove(at: 1)
        XCTAssertEqual(status(), .fail)
    }

    func testIndependentCoverageCountsMembersOnce() throws {
        var team = try faultLine()
        var rule = MatchupRule(kind: .answers)
        rule.target = .species("Corviknight")
        team.members[4].set.moves[1] = "Thunderbolt"
        XCTAssertEqual(result(team, rule, RecordedDamage()).status, .fail)
        team.members[2].set.moves[3] = "Fire Punch"
        XCTAssertEqual(result(team, rule, RecordedDamage()).status, .pass)
    }

    #if canImport(JavaScriptCore)
    func testClearSmogResetsStagesBeforeSurviveAndKOReply() throws {
        let dragonite = PokemonSet(species: "Dragonite", ability: "Multiscale", nature: "Adamant",
                                   evs: Stats(atk: 252, spe: 252), moves: ["Ice Spinner"])
        let foe = PokemonSet(species: "Amoonguss", ability: "Regenerator", nature: "Bold",
                             evs: Stats(hp: 252, def: 252), moves: ["Clear Smog", "Sludge Bomb"])
        var team = Team(members: [Member(set: dragonite)])
        var rule = MatchupRule(kind: .answers)
        rule.target = .set(foe)
        rule.standard = .surviveKO
        rule.count = 1
        rule.conditions.own.boosts.atk = 6
        rule.incomingMove = "Sludge Bomb"
        XCTAssertEqual(result(team, rule, OfflineDamageCalculator.shared).status, .pass)
        rule.incomingMove = "Clear Smog"
        let verdict = result(team, rule, OfflineDamageCalculator.shared)
        XCTAssertEqual(verdict.status, .fail, "\(verdict.details)")
        XCTAssertTrue(verdict.details.joined().contains("178–210"), "\(verdict.details)")
        let test = MatchupTest(name: "Clear Smog", rule: rule)
        team.matchupTests = [test]
        let check = try MatchupRequirementCheck(team: team, required: [test.id], catalog: catalog)
        XCTAssertFalse(check.passes([dragonite]))
        rule.conditions.opponent.hp = 100
        XCTAssertEqual(result(team, rule, OfflineDamageCalculator.shared).status, .pass)
    }

    func testQuickFeetChangesFasterKOAndRequiredAnswersOnEitherSide() throws {
        let jolteon = PokemonSet(species: "Jolteon", ability: "Quick Feet", nature: "Timid",
                                 evs: Stats(spa: 252, spe: 252), moves: ["Shadow Ball"])
        let dragapult = PokemonSet(species: "Dragapult", ability: "Infiltrator", nature: "Timid",
                                   evs: Stats(spa: 252, spe: 252), moves: ["Shadow Ball"])
        var team = Team(members: [Member(set: jolteon)])
        var rule = MatchupRule(kind: .answers)
        rule.standard = .fasterKO
        rule.count = 1
        rule.target = .set(dragapult)
        rule.incomingMove = "shadowball"
        rule.conditions.opponent.hp = 50
        XCTAssertEqual(result(team, rule, OfflineDamageCalculator.shared).status, .fail)
        rule.conditions.own.status = "brn"
        let test = MatchupTest(name: "Quick Feet", rule: rule)
        team.matchupTests = [test]
        let check = try MatchupRequirementCheck(team: team, required: [test.id], catalog: catalog)
        XCTAssertTrue(check.passes([jolteon]))
        XCTAssertEqual(result(team, rule, OfflineDamageCalculator.shared).status, .pass)
        var endgame = MatchupRule(kind: .endgame)
        endgame.subject = "jolteon"
        endgame.finishes = [.init(target: .set(dragapult), move: "Shadow Ball", incomingMove: "Shadow Ball",
                                  conditions: rule.conditions)]
        XCTAssertEqual(result(team, endgame, OfflineDamageCalculator.shared).status, .pass)
        endgame.finishes[0].conditions.own.status = ""
        XCTAssertEqual(result(team, endgame, OfflineDamageCalculator.shared).status, .fail)
        team.members = [Member(set: dragapult)]
        rule.target = .set(jolteon)
        rule.conditions.own.status = ""
        rule.conditions.opponent.status = "tox"
        XCTAssertEqual(result(team, rule, OfflineDamageCalculator.shared).status, .fail)
    }

    func testParadoxDamageUsesAutomaticActivationAndValidatesExplicitSpeed() throws {
        var bolt = PokemonSet(species: "Raging Bolt", ability: "Protosynthesis", nature: "Modest",
                              evs: Stats(spa: 252), moves: ["Thunderbolt"])
        let blissey = PokemonSet(species: "Blissey", ability: "Natural Cure", nature: "Calm",
                                 evs: Stats(hp: 252, spd: 252))
        var conditions = MatchupConditions()
        func range() throws -> [Int] {
            let request = try DamageRequest(attacker: bolt, defender: blissey, move: "Thunderbolt",
                                            conditions: conditions, incoming: false, catalog: catalog)
            let hit = try OfflineDamageCalculator.shared.range(request)
            return [hit.minimum, hit.maximum]
        }
        XCTAssertEqual(try range(), [99, 117])
        bolt.item = "Booster Energy"
        XCTAssertEqual(try range(), [127, 151])
        bolt.item = nil
        conditions.weather = .sun
        XCTAssertEqual(try range(), [127, 151])
        conditions.own.speedBoost = true
        XCTAssertThrowsError(try range())
    }

    func testTriageChangesOrderOnlyForDrainingAttacks() {
        let dragapult = PokemonSet(species: "Dragapult", ability: "Infiltrator", nature: "Timid",
                                   evs: Stats(spa: 252, spe: 252), moves: ["Shadow Ball"])
        let comfey = PokemonSet(species: "Comfey", ability: "Triage", nature: "Modest",
                                evs: Stats(hp: 252, spa: 252), moves: ["Draining Kiss", "Dazzling Gleam"])
        var rule = MatchupRule(kind: .answers)
        rule.standard = .fasterKO
        rule.count = 1
        rule.conditions.own.hp = 100
        rule.conditions.opponent.hp = 100
        func status(_ own: PokemonSet, _ foe: PokemonSet, _ incoming: String) -> MatchupStatus {
            rule.target = .set(foe)
            rule.incomingMove = incoming
            return result(Team(members: [Member(set: own)]), rule, OfflineDamageCalculator.shared).status
        }
        XCTAssertEqual(status(dragapult, comfey, "Draining Kiss"), .fail)
        XCTAssertEqual(status(dragapult, comfey, "Dazzling Gleam"), .pass)
        XCTAssertEqual(status(comfey, dragapult, "Shadow Ball"), .pass)
    }

    func testMeteorBeamCannotCertifyAnImmediateFinish() {
        let glimmora = PokemonSet(species: "Glimmora", ability: "Toxic Debris", nature: "Timid",
                                  evs: Stats(spa: 252, spe: 252), moves: ["Meteor Beam"])
        let foe = PokemonSet(species: "Dragonite", ability: "Inner Focus", nature: "Adamant",
                             evs: Stats(atk: 252, spe: 252), moves: ["Earthquake"])
        var rule = MatchupRule(kind: .endgame)
        rule.subject = "glimmora"
        rule.finishes = [.init(target: .set(foe), move: "Meteor Beam", incomingMove: "Earthquake")]
        rule.finishes[0].conditions.opponent.hp = 100
        let verdict = result(Team(members: [Member(set: glimmora)]), rule, OfflineDamageCalculator.shared)
        XCTAssertEqual(verdict.status, .review)
        XCTAssertTrue(verdict.details.joined().contains("turn condition"))
    }

    func testEmbeddedGenNineEngineAndDistinctReplies() throws {
        let calculator = OfflineDamageCalculator.shared
        var team = try faultLine()
        var foe = team.members[3].set
        foe.moves[2] = "Ice Beam"
        var rule = MatchupRule(kind: .survival)
        rule.subject = "dragonite"
        rule.target = .set(foe)
        rule.incomingMove = "Ice Beam"
        let full = result(team, rule, calculator)
        XCTAssertEqual(full.status, .pass, "\(full.details)")
        XCTAssertTrue(full.details[0].contains("212–250"))
        rule.conditions.own.hp = 322
        XCTAssertTrue(result(team, rule, calculator).details[0].contains("424–500"))
        rule = MatchupRule(kind: .answers)
        rule.target = .set(team.members[4].set)
        rule.incomingMove = "Shadow Ball"
        rule.standard = .surviveKO
        team.members = [team.members[0], team.members[3]]
        let answers = result(team, rule, calculator)
        XCTAssertEqual(answers.status, .pass, "\(answers.details)")
        for range in ["93–110", "476–564", "96–114", "422–498"] {
            XCTAssertTrue(answers.details.joined().contains(range), "\(answers.details)")
        }
        rule.conditions.outgoingHits = 5
        XCTAssertEqual(result(team, rule, calculator).status, .pass, "Single-hit replies ignore the multi-hit setting")
        rule.standard = .fasterKO
        XCTAssertNotEqual(result(team, rule, calculator).status, .pass)
    }

    func testRecoveryBeforeReplyCannotCertifyKnockout() throws {
        var team = try faultLine()
        var foe = team.members[3].set
        foe.moves[2] = "Draining Kiss"
        team.members = [team.members[2]]
        var rule = MatchupRule(kind: .answers)
        rule.standard = .surviveKO
        rule.count = 1
        rule.target = .set(foe)
        rule.incomingMove = "Draining Kiss"
        rule.conditions.own.hp = 300
        rule.conditions.opponent.hp = 120
        rule.conditions.opponent.tailwind = true
        let reply = result(team, rule, OfflineDamageCalculator.shared)
        XCTAssertEqual(reply.status, .review)
        XCTAssertTrue(reply.details.joined().contains("recovery"))
    }

    func testEmbeddedEndgameAndIncompleteTarget() throws {
        var team = try faultLine()
        team.members[2].set.nature = "Jolly"
        team.members[2].set.evs.spe = 244
        var c = MatchupConditions()
        c.own.boosts = Stats(atk: 1, spe: 1)
        var rule = MatchupRule(kind: .endgame)
        rule.subject = "dragonite"
        rule.finishes = [.init(target: .set(team.members[4].set), move: "Ice Spinner",
                               incomingMove: "Shadow Ball", conditions: c)]
        let finish = result(team, rule, OfflineDamageCalculator.shared)
        XCTAssertEqual(finish.status, .pass, "\(finish.details)")
        XCTAssertTrue(finish.details.joined().contains("340–400"))
        let boots = team.members[2].set.item
        team.members[2].set.item = "Lagging Tail"
        XCTAssertEqual(result(team, rule, OfflineDamageCalculator.shared).status, .review)
        team.members[2].set.item = boots
        var shield = team.members[4].set
        shield.species = "mimikyu"
        shield.ability = "Disguise"
        shield.moves = ["Play Rough"]
        team.members[2].set.moves[0] = "Iron Head"
        rule.finishes = [.init(target: .set(shield), move: "Iron Head", incomingMove: "Play Rough", conditions: c)]
        let uncertain = result(team, rule, OfflineDamageCalculator.shared)
        XCTAssertEqual(uncertain.status, .review)
        XCTAssertTrue(uncertain.details.joined().contains("Disguise"))
        rule.finishes[0].target = .species("Dragapult")
        XCTAssertEqual(result(team, rule, OfflineDamageCalculator.shared).status, .review)
    }
    #endif
}
