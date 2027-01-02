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

    func testMatchingTerrainSeedsActivateUnburdenEvenForFlyingTypes() throws {
        var hawlucha = PokemonSet(species: "Hawlucha", ability: "Unburden", nature: "Adamant",
                                  evs: Stats(atk: 252, spe: 252), moves: ["Acrobatics"])
        let pult = PokemonSet(species: "Dragapult", ability: "Infiltrator", nature: "Jolly",
                              evs: Stats(atk: 252, spe: 252), moves: ["Dragon Darts"])
        for terrain in ["Grassy", "Misty", "Electric", "Psychic"] {
            hawlucha.item = terrain + " Seed"
            var rule = MatchupRule(kind: .speed)
            rule.subject = "hawlucha"
            rule.target = .set(pult)
            try verify(hawlucha, rule, .fail)
            rule.conditions.terrain = terrain
            let result = try verify(hawlucha, rule, .pass)
            XCTAssertTrue(result.details.joined().contains("670"))
            XCTAssertTrue(result.details.joined().contains("Unburden"))
            rule.conditions.usesSpeedAbilities = false
            try verify(hawlucha, rule, .fail)
            rule.conditions.usesSpeedAbilities = true
            rule.subject = "dragapult"
            rule.target = .set(hawlucha)
            try verify(pult, rule, .fail)
            rule.conditions.trickRoom = true
            try verify(pult, rule, .pass)
        }
    }

    func testNeutralizingGasCanRestoreAnOrderChangingItemOnEitherSide() throws {
        let golurk = PokemonSet(species: "Golurk", item: "Lagging Tail", ability: "Klutz",
                                nature: "Jolly", evs: Stats(atk: 252, spe: 252), moves: ["High Horsepower"])
        var gas = PokemonSet(species: "Weezing", ability: "Neutralizing Gas", nature: "Modest",
                             evs: Stats(hp: 252, spa: 252), moves: ["Flamethrower"])
        var rule = MatchupRule(kind: .speed)
        rule.subject = "golurk"
        rule.target = .set(gas)
        try verify(golurk, rule, .review)
        rule.subject = "weezing"
        rule.target = .set(golurk)
        try verify(gas, rule, .review)
        gas.ability = "Levitate"
        rule.subject = "golurk"
        rule.target = .set(gas)
        try verify(golurk, rule, .pass)
        rule.conditions.usesSpeedAbilities = false
        try verify(golurk, rule, .review)
    }

    func testSlowStartTimerIsUnknownUnlessTheAbilityIsSuppressed() throws {
        let giant = PokemonSet(species: "Regigigas", ability: "Slow Start", nature: "Jolly",
                               evs: Stats(atk: 252, spe: 252), moves: ["Body Slam"])
        var rule = MatchupRule(kind: .speed)
        rule.subject = "regigigas"
        rule.benchmark = 200
        try verify(giant, rule, .review)
        rule.conditions.usesSpeedAbilities = false
        try verify(giant, rule, .pass)
        rule.conditions.usesSpeedAbilities = true
        rule.benchmark = nil
        rule.target = .set(PokemonSet(species: "Weezing", ability: "Neutralizing Gas", nature: "Timid",
                                      evs: Stats(spa: 252, spe: 252), moves: ["Flamethrower"]))
        try verify(giant, rule, .pass)
    }

    func testTraceCanCopySwiftSwimUnlessShieldedOrAbilitiesAreDisabled() throws {
        var fairy = PokemonSet(species: "Gardevoir", ability: "Trace", nature: "Timid",
                               evs: Stats(spa: 252, spe: 252), moves: ["Moonblast"])
        let kingdra = PokemonSet(species: "Kingdra", ability: "Swift Swim", nature: "Modest",
                                 evs: Stats(spa: 252, spe: 252), moves: ["Surf"])
        var rule = MatchupRule(kind: .speed)
        rule.subject = "gardevoir"
        rule.target = .set(kingdra)
        rule.conditions.weather = .rain
        let race = try verify(fairy, rule, .pass)
        XCTAssertTrue(race.details[0].contains("568 vs Kingdra 538"))
        fairy.item = "Ability Shield"
        try verify(fairy, rule, .fail)
        rule.conditions.usesSpeedAbilities = false
        let plain = try verify(fairy, rule, .pass)
        XCTAssertTrue(plain.details[0].contains("284 vs Kingdra 269"))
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

    func testSunAndBoosterEnergyActivateTheHighestStatOnce() throws {
        var wake = PokemonSet(species: "Walking Wake", ability: "Protosynthesis", nature: "Timid",
                              evs: Stats(spa: 244, spe: 252), moves: ["Draco Meteor"])
        var rule = MatchupRule(kind: .speed)
        rule.subject = "walkingwake"
        rule.target = .set(dragapult)
        try verify(wake, rule, .fail)
        rule.conditions.weather = .sun
        let automatic = try verify(wake, rule, .pass)
        XCTAssertTrue(automatic.details[0].contains("522"))
        wake.item = "Utility Umbrella"
        try verify(wake, rule, .pass)
        rule.target = .set(.init(species: "Altaria", ability: "Cloud Nine", nature: "Timid",
                                 evs: Stats(spa: 252, spe: 252)))
        let suppressed = try verify(wake, rule, .pass)
        XCTAssertTrue(suppressed.details[0].contains("348 vs Altaria"))
        rule.target = .set(dragapult)
        wake.item = "Booster Energy"
        rule.conditions.own.speedBoost = true
        let explicit = try verify(wake, rule, .pass)
        XCTAssertTrue(explicit.details[0].contains("522"))
        rule.conditions.own.speedBoost = false
        rule.conditions.weather = .clear
        try verify(wake, rule, .pass)
        // At 252 SpA, Special Attack reaches 349 and wins the boost over 348 Speed.
        wake.evs.spa = 252
        try verify(wake, rule, .fail)
        rule.conditions.own.boosts.spe = 1
        rule.conditions.own.boosts.spa = 2
        rule.benchmark = 550
        try verify(wake, rule, .fail)
        XCTAssertEqual(SpeedAnalyzer.line(set: treads, catalog: catalog).effective, 513)
        XCTAssertEqual(SpeedAnalyzer.line(set: treads, modifiers: .init(), tera: nil,
                                          withAbilities: false, catalog: catalog).effective, 342)
        rule.subject = "irontreads"
        rule.conditions = .init()
        rule.conditions.terrain = "Electric"
        rule.benchmark = 513
        let tie = try verify(treads, rule, .fail)
        XCTAssertTrue(tie.details[0].contains("Tie"))
    }

    func testAdaptiveDefaultSpeedDoesNotAssumeActivationButRequiredMatchupsDo() throws {
        let plan = try PlanContext(AdaptiveGoals(), pins: [], tier: .complete, catalog: catalog)
        let lead = try XCTUnwrap(catalog.sets.first { $0.id == "irontreads-lead" })
        XCTAssertEqual(plan.source(lead).speed, 342)
        var rule = MatchupRule(kind: .speed)
        rule.subject = "irontreads"
        rule.benchmark = 421
        let battle = try verify(lead.set, rule, .pass)
        XCTAssertTrue(battle.details[0].contains("513"))
    }

    func testCloudNineSuppressesWeatherOnBothSidesAndUmbrellaOnlyForItsHolder() throws {
        var kingdra = PokemonSet(species: "Kingdra", ability: "Swift Swim", nature: "Modest",
                                 evs: Stats(spa: 252, spe: 252), moves: ["Dragon Pulse"])
        var altaria = PokemonSet(species: "Altaria", ability: "Cloud Nine", nature: "Timid",
                                 evs: Stats(spa: 252, spe: 252), moves: ["Dragon Pulse"])
        var rule = MatchupRule(kind: .speed)
        rule.subject = "altaria"
        rule.target = .set(kingdra)
        rule.conditions.weather = .rain
        let order = try verify(altaria, rule, .pass)
        XCTAssertTrue(order.details[0].contains("284 vs Kingdra 269"))
        rule.subject = "kingdra"
        rule.target = .set(altaria)
        try verify(kingdra, rule, .fail)
        altaria.ability = "Natural Cure"
        altaria.item = "Utility Umbrella"
        rule.target = .set(altaria)
        try verify(kingdra, rule, .pass)
        kingdra.item = "Utility Umbrella"
        try verify(kingdra, rule, .fail)
        rule.benchmark = 300
        kingdra.item = nil
        try verify(kingdra, rule, .pass)
    }

    func testSavingSpeedWithAbilitiesDisabledPreservesBothSidesAndOlderSaves() throws {
        let kingdra = PokemonSet(species: "Kingdra", ability: "Swift Swim", nature: "Modest",
                                 evs: Stats(spa: 252, spe: 252), moves: ["Dragon Pulse"])
        let member = Member(set: kingdra)
        let weather = SpeedModifiers(weather: .rain)
        let scenario = AnalysisScenario(withAbilities: false, speed: [member.id: weather])
        let preview = TeamReport.make(team: Team(members: [member]),
                                      context: .init(scenario: scenario, benchmark: 300), catalog: catalog)
        XCTAssertEqual(preview.speeds[member.id]?.effective, 269)
        XCTAssertTrue(preview.earlier.isEmpty)
        var rule = MatchupRule(kind: .speed)
        rule.subject = "kingdra"
        rule.benchmark = 300
        let original = try XCTUnwrap(MatchupConditions.speedPreview(own: weather, opponent: nil, trickRoom: false))
        let oldSave = try JSONEncoder().encode(original)
        rule.conditions = try JSONDecoder().decode(MatchupConditions.self, from: oldSave)
        try verify(kingdra, rule, .pass)
        XCTAssertNil((try JSONSerialization.jsonObject(with: oldSave) as? [String: Any])?["speedAbilities"])
        let saved = try XCTUnwrap(MatchupConditions.speedPreview(own: weather, opponent: nil, trickRoom: false,
                                                               withAbilities: scenario.withAbilities))
        let disabled = try JSONEncoder().encode(saved)
        rule.conditions = try JSONDecoder().decode(MatchupConditions.self, from: disabled)
        XCTAssertFalse(rule.conditions.usesSpeedAbilities)
        try verify(kingdra, rule, .fail)
        rule.benchmark = nil
        rule.subject = "dragapult"
        rule.target = .set(kingdra)
        try verify(dragapult, rule, .pass)
        rule.conditions = original
        try verify(dragapult, rule, .fail)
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
    func testAutomaticSpeedEffectsReverseMoveFirstAndKO() throws {
        let wake = PokemonSet(species: "Walking Wake", ability: "Protosynthesis", nature: "Timid",
                              evs: Stats(spa: 244, spe: 252), moves: ["Draco Meteor"])
        var iron = treads
        iron.moves = ["Earthquake"]
        let kingdra = PokemonSet(species: "Kingdra", ability: "Swift Swim", nature: "Modest",
                                evs: Stats(spa: 252, spe: 252), moves: ["Dragon Pulse"])
        let altaria = PokemonSet(species: "Altaria", ability: "Cloud Nine", nature: "Timid",
                                evs: Stats(spa: 252, spe: 252), moves: ["Dragon Pulse"])
        var own = dragapult
        own.item = nil
        for (subject, foe, weather) in [(own, wake, SpeedWeather.sun), (own, iron, .clear),
                                        (kingdra, altaria, .rain)] {
            var rule = MatchupRule(kind: .answers)
            rule.count = 1
            rule.standard = .fasterKO
            rule.target = .set(foe)
            rule.incomingMove = foe.moves[0]
            rule.conditions.opponent.hp = 50
            rule.conditions.weather = weather
            try verify(subject, rule, .fail)
            var endgame = MatchupRule(kind: .endgame)
            endgame.subject = subject.species
            endgame.finishes = [.init(target: .set(foe), move: subject.moves[0], incomingMove: foe.moves[0],
                                      conditions: rule.conditions)]
            try verify(subject, endgame, .fail)
        }
    }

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
