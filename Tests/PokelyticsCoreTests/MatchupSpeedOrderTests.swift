import XCTest
@testable import PokelyticsCore

final class MatchupSpeedOrderTests: AnalysisTestCase {
    private let dragapult = PokemonSet(species: "Dragapult", item: "Choice Specs", ability: "Infiltrator",
                                      nature: "Timid", evs: Stats(spa: 252, spe: 252), moves: ["Shadow Ball"])
    private let raichu = PokemonSet(species: "Raichu-Alola", ability: "Surge Surfer", nature: "Timid",
                                   evs: Stats(spa: 252, spe: 252), moves: ["Thunderbolt"])
    private let treads = PokemonSet(species: "Iron Treads", item: "Booster Energy", ability: "Quark Drive",
                                   nature: "Jolly", evs: Stats(atk: 252, spe: 252), moves: ["Rapid Spin"])

    @discardableResult
    private func verify(_ subject: PokemonSet, _ rule: MatchupRule, _ expected: MatchupStatus,
                        file: StaticString = #filePath, line: UInt = #line) throws -> MatchupResult {
        let test = MatchupTest(name: "Order", rule: rule)
        var team = Team(members: [Member(set: subject)])
        team.matchupTests = [test]
        let result = MatchupEvaluator(catalog: catalog).evaluate(test, in: team)
        XCTAssertEqual(result.status, expected, "\(result.details)", file: file, line: line)
        let check = try MatchupRequirementCheck(team: team, required: [test.id], catalog: catalog)
        XCTAssertEqual(check.passes([subject]), expected == .pass, file: file, line: line)
        return result
    }

    func testSurgeSurferUsesSharedTerrainOnEitherSide() throws {
        var rule = MatchupRule(kind: .speed)
        rule.subject = "dragapult"
        rule.target = .set(raichu)
        rule.conditions.terrain = "Psychic"
        try verify(dragapult, rule, .pass)
        rule.conditions.terrain = "Electric"
        let result = try verify(dragapult, rule, .fail)
        XCTAssertTrue(result.details.joined().contains("Surge Surfer"))
        XCTAssertTrue(result.details[0].contains("700"))
        rule.subject = "raichualola"
        rule.target = .set(dragapult)
        try verify(raichu, rule, .pass)
        rule.conditions.own.paralyzed = true
        try verify(raichu, rule, .fail)
    }

    func testSurgeSurferChecksNeutralizingGasAndAbilityShieldOnEitherSide() throws {
        let weezing = PokemonSet(species: "Weezing", item: "Choice Scarf", ability: "Neutralizing Gas",
                                 nature: "Timid", evs: Stats(spa: 252, spe: 252), moves: ["Sludge Bomb"])
        var rule = MatchupRule(kind: .speed)
        rule.conditions.terrain = "Electric"
        var surfer = raichu
        for shield in [false, true] {
            surfer.item = shield ? "Ability Shield" : nil
            rule.subject = "raichualola"
            rule.target = .set(weezing)
            let result = try verify(surfer, rule, shield ? .pass : .fail)
            XCTAssertTrue(result.details[0].contains(shield ? "700" : "350"))
            rule.subject = "weezing"
            rule.target = .set(surfer)
            try verify(weezing, rule, shield ? .fail : .pass)
        }
    }

    func testTrickRoomUsesThirteenBitActionSpeedAndPreservesDisplayedSpeed() throws {
        var rule = MatchupRule(kind: .speed)
        rule.subject = "dragapult"
        rule.target = .set(treads)
        rule.conditions.trickRoom = true
        rule.conditions.opponent.speedBoost = true
        rule.conditions.opponent.tailwind = true
        rule.conditions.opponent.boosts.spe = 2
        // Pinned Showdown getActionSpeed() yields 1387 for Dragapult and 7948 for Iron Treads.
        let result = try verify(dragapult, rule, .fail)
        XCTAssertTrue(result.details[0].contains("421 vs Iron Treads 2052"))
        rule.conditions.opponent.tailwind = false
        try verify(dragapult, rule, .pass)
        rule.benchmark = 1808
        try verify(dragapult, rule, .pass)
        rule.benchmark = 1809
        try verify(dragapult, rule, .fail)
        rule.benchmark = 421 + 8192
        for trickRoom in [false, true] {
            rule.conditions.trickRoom = trickRoom
            let tie = try verify(dragapult, rule, .fail)
            XCTAssertTrue(tie.details[0].contains("Tie"))
        }
    }

    func testElectricTerrainActivatesQuarkDriveSpeedOnceOnlyWhenHighest() throws {
        var set = treads
        set.item = nil
        var rule = MatchupRule(kind: .speed)
        rule.subject = "irontreads"
        rule.benchmark = 500
        try verify(set, rule, .fail)
        rule.conditions.terrain = "Electric"
        let automatic = try verify(set, rule, .pass)
        XCTAssertTrue(automatic.details[0].contains("513"))
        rule.conditions.own.speedBoost = true
        let explicit = try verify(set, rule, .pass)
        XCTAssertTrue(explicit.details[0].contains("513"))
        rule.conditions.own.speedBoost = false
        rule.conditions.own.boosts.atk = 1
        try verify(set, rule, .fail)
    }

    func testTrickRoomPreviewSavedTestAndEditGoalAgreeAcrossWraparound() throws {
        let member = Member(set: treads)
        let modifiers = SpeedModifiers(stage: 2, tailwind: true, speedBoost: true)
        let scenario = AnalysisScenario(speed: [member.id: modifiers], trickRoom: true)
        let context = AnalysisContext(scenario: scenario, benchmark: 421)
        let report = TeamReport.make(team: Team(members: [member]), context: context, catalog: catalog)
        XCTAssertEqual(report.speeds[member.id]?.effective, 2052)
        XCTAssertEqual(report.earlier, [member.id])
        XCTAssertEqual(EditGoal(metric: .speed(421), desired: 1).count(in: report), 1)
        var rule = MatchupRule(kind: .speed)
        rule.subject = "irontreads"
        rule.benchmark = 421
        rule.conditions = try XCTUnwrap(.speedPreview(own: modifiers, opponent: nil, trickRoom: true))
        try verify(treads, rule, .pass)
    }

    #if canImport(JavaScriptCore)
    func testTerrainAndTrickRoomAffectBothFasterKOAndEndgame() throws {
        var electric = MatchupConditions()
        electric.terrain = "Electric"
        var trickRoom = MatchupConditions()
        trickRoom.trickRoom = true
        trickRoom.opponent.speedBoost = true
        trickRoom.opponent.tailwind = true
        trickRoom.opponent.boosts.spe = 2
        trickRoom.opponent.hp = 50
        for (foe, move, field) in [(raichu, "Thunderbolt", electric), (treads, "Rapid Spin", trickRoom)] {
            var control = field
            control.terrain = ""
            control.opponent.tailwind = false
            for (conditions, expected) in [(control, MatchupStatus.pass), (field, .fail)] {
                var answers = MatchupRule(kind: .answers)
                answers.standard = .fasterKO
                answers.target = .set(foe)
                answers.incomingMove = move
                answers.count = 1
                answers.conditions = conditions
                try verify(dragapult, answers, expected)
                var endgame = MatchupRule(kind: .endgame)
                endgame.subject = "dragapult"
                endgame.finishes = [.init(target: .set(foe), move: "Shadow Ball",
                                          incomingMove: move, conditions: conditions)]
                try verify(dragapult, endgame, expected)
            }
        }
    }
    #endif
}
