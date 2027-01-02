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

    func testIceSpinnerAndSteelRollerRemoveTerrainBeforeTheReply() throws {
        let rillaboom = PokemonSet(species: "Rillaboom", ability: "Grassy Surge", nature: "Adamant",
                                  evs: Stats(hp: 252, atk: 252), moves: ["Wood Hammer"])
        let evs = Stats(hp: 212, atk: 44, spe: 252)
        var tusk = PokemonSet(species: "Great Tusk", ability: "Protosynthesis", nature: "Jolly",
                              evs: evs, moves: ["Ice Spinner"])
        var treads = PokemonSet(species: "Iron Treads", ability: "Quark Drive", nature: "Jolly",
                                evs: evs, moves: ["Steel Roller"])
        var c = MatchupConditions()
        c.terrain = "Grassy"
        let ice = try verify(rillaboom, tusk, .fail, reply: true, conditions: c)
        XCTAssertTrue(ice.details.joined().contains("332–392"), "\(ice.details)")
        tusk.moves = ["Stone Edge"]
        try verify(rillaboom, tusk, .pass, reply: true, conditions: c)
        c.opponent.hp = 220
        let steel = try verify(rillaboom, treads, .fail, reply: true, conditions: c)
        XCTAssertTrue(steel.details.joined().contains("178–211"), "\(steel.details)")
        treads.moves = ["Iron Head"]
        try verify(rillaboom, treads, .pass, reply: true, conditions: c)
    }

    func testSitrusBerryHealsBeforeTorrentAndBeforeTheSurvivalThresholdIsReused() throws {
        var primarina = PokemonSet(species: "Primarina", ability: "Torrent", nature: "Modest",
                                  evs: Stats(hp: 252, spa: 252), moves: ["Surf"])
        let fox = PokemonSet(species: "Delphox", ability: "Blaze", nature: "Timid",
                             evs: Stats(hp: 252, spa: 252), moves: ["Psychic"])
        var c = MatchupConditions()
        c.own.hp = 222
        try verify(primarina, fox, .pass, reply: true, conditions: c)
        primarina.item = "Sitrus Berry"
        let result = try verify(primarina, fox, .fail, reply: true, conditions: c)
        XCTAssertTrue(result.details.joined().contains("318–374"), "\(result.details)")
        XCTAssertTrue(result.details.joined().contains("Sitrus Berry"))
        c.opponent.hp = 318
        try verify(primarina, fox, .pass, reply: true, conditions: c)
        c.own.hp = 141 // A lethal hit cannot activate the berry.
        try verify(primarina, fox, .fail, reply: true, conditions: c)
    }

    func testBerryConsumptionChangesAcrobaticsOnlyOnRollsThatActuallyTriggerIt() throws {
        let own = PokemonSet(species: "Hawlucha", item: "Sitrus Berry", ability: "Limber",
                             nature: "Jolly", evs: physical, moves: ["Acrobatics"])
        var tusk = PokemonSet(species: "Great Tusk", item: "Choice Scarf", ability: "Protosynthesis",
                              nature: "Jolly", evs: physical, moves: ["Ice Spinner"])
        var c = MatchupConditions()
        c.opponent.hp = 200
        let after = try verify(own, tusk, .pass, reply: true, conditions: c)
        XCTAssertTrue(after.details.joined().contains("224–266"), "\(after.details)")
        tusk.moves = ["Iron Head"] // 112–132 HP, activates at 148/297 or below.
        c.own.hp = 260
        try verify(own, tusk, .pass, reply: true, conditions: c)
        c.own.hp = 261
        try verify(own, tusk, .fail, reply: true, conditions: c)
        c.own.hp = nil
        try verify(own, tusk, .fail, reply: true, conditions: c)
        var bird = PokemonSet(species: "Corviknight", item: "Choice Scarf", ability: "Unnerve",
                              nature: "Jolly", evs: physical, moves: ["Iron Head"])
        c.own.hp = 240
        c.opponent.hp = 50
        try verify(own, bird, .fail, reply: true, conditions: c)
        bird.ability = "Pressure"
        try verify(own, bird, .pass, reply: true, conditions: c)
    }

    private func incoming(_ own: PokemonSet, _ foe: PokemonSet, hp: Int? = nil, tera: Bool = false,
                          expected: MatchupStatus, file: StaticString = #filePath,
                          line: UInt = #line) throws -> MatchupResult {
        var rule = MatchupRule(kind: .survival)
        rule.target = .set(foe)
        rule.subject = own.species
        rule.incomingMove = foe.moves[0]
        rule.conditions.own.hp = hp
        rule.conditions.own.tera = tera
        let test = MatchupTest(name: "Incoming", rule: rule)
        let team = Team(members: [Member(set: own)], matchupTests: [test])
        let result = MatchupEvaluator(catalog: catalog).evaluate(test, in: team)
        XCTAssertEqual(result.status, expected, "\(result.details)", file: file, line: line)
        let requirement = try MatchupRequirementCheck(team: team, required: [test.id], catalog: catalog)
        XCTAssertEqual(requirement.passes([own]), expected == .pass, file: file, line: line)
        return result
    }

    func testHalfCurrentHPAttacksCanFinishOneHPAndRespectGhostImmunity() throws {
        let dn = PokemonSet(species: "Dragonite", ability: "Inner Focus", nature: "Jolly",
                            evs: physical, moves: ["Dragon Claw"])
        let ghost = PokemonSet(species: "Dragapult", ability: "Infiltrator", nature: "Jolly",
                               evs: physical, moves: ["Dragon Claw"])
        let lu = PokemonSet(species: "Ting-Lu", ability: "Vessel of Ruin", nature: "Careful",
                            evs: Stats(hp: 252, spd: 252), moves: ["Ruination"])
        let mice = PokemonSet(species: "Maushold", ability: "Technician", nature: "Jolly",
                              evs: physical, moves: ["Super Fang"])
        for attack in [lu, mice] {
            let full = try incoming(dn, attack, expected: .pass)
            XCTAssertTrue(full.details.joined().contains("161–161"), "\(full.details)")
            _ = try incoming(dn, attack, hp: 1, expected: .fail)
            _ = try incoming(dn, attack, hp: 2, expected: .pass)
        }
        _ = try incoming(ghost, mice, hp: 1, expected: .pass)
        _ = try incoming(ghost, lu, hp: 1, expected: .fail)
        var c = MatchupConditions()
        c.opponent.hp = 1
        try verify(mice, dn, .pass, conditions: c)
    }

    func testFickleBeamIncludesBothPowersAndPresentNeedsReview() throws {
        let dn = PokemonSet(species: "Dragonite", ability: "Inner Focus", nature: "Jolly",
                            evs: physical, moves: ["Dragon Claw"])
        let apple = PokemonSet(species: "Hydrapple", ability: "Regenerator", nature: "Modest",
                               evs: Stats(hp: 252, spa: 252), moves: ["Fickle Beam"])
        let result = try incoming(dn, apple, expected: .fail)
        XCTAssertTrue(result.details.joined().contains("270–638"), "\(result.details)")
        var c = MatchupConditions()
        c.trickRoom = true
        try verify(apple, dn, .fail, conditions: c)
        c.opponent.hp = 270
        try verify(apple, dn, .pass, conditions: c)
        let delibird = PokemonSet(species: "Delibird", ability: "Vital Spirit", nature: "Jolly",
                                 evs: physical, moves: ["Present"])
        _ = try incoming(dn, delibird, hp: 1, expected: .review)
    }

    func testContactDamageCanStopPopulationBombBeforeTheLastHit() throws {
        var mice = PokemonSet(species: "Maushold", item: "Wide Lens", ability: "Technician",
                              nature: "Jolly", evs: physical, moves: ["Population Bomb"])
        var shark = PokemonSet(species: "Garchomp", ability: "Rough Skin", nature: "Jolly",
                               evs: physical, moves: ["Earthquake"])
        let result = try verify(mice, shark, .fail)
        XCTAssertTrue(result.details.joined().contains("324–387"), "\(result.details)")
        XCTAssertTrue(result.details.joined().contains("9 hits"))
        shark.item = "Rocky Helmet"
        let hit = try incoming(shark, mice, expected: .pass)
        XCTAssertTrue(hit.details.joined().contains("144–172"), "\(hit.details)")
        var c = MatchupConditions()
        c.own.hp = 84
        c.opponent.hp = 50
        try verify(mice, shark, .fail, conditions: c)
        c.own.hp = 85
        try verify(mice, shark, .pass, conditions: c)
        mice.item = "Protective Pads"
        try verify(mice, shark, .pass)
        mice.item = "Wide Lens"
        let rabbit = PokemonSet(species: "Azumarill", ability: "Huge Power", nature: "Adamant",
                                evs: Stats(hp: 252, atk: 252), moves: ["Play Rough"])
        try verify(mice, rabbit, .pass)
    }

    func testSitrusBerryHealsOnceBetweenHitsAndNeverRescuesAFaintedTarget() throws {
        var rabbit = PokemonSet(species: "Azumarill", item: "Sitrus Berry", ability: "Huge Power",
                                nature: "Adamant", evs: Stats(hp: 252, atk: 252, def: 4), moves: ["Play Rough"])
        let mice = PokemonSet(species: "Maushold", item: "Wide Lens", ability: "Technician",
                              nature: "Jolly", evs: physical, moves: ["Population Bomb"])
        let hit = try incoming(rabbit, mice, expected: .pass)
        XCTAssertTrue(hit.details.joined().contains("15–85 HP"), "\(hit.details)")
        XCTAssertTrue(hit.details.joined().contains("Sitrus Berry"))
        try verify(mice, rabbit, .fail)
        var c = MatchupConditions()
        c.opponent.hp = 235
        try verify(rabbit, mice, .pass, reply: true, conditions: c)
        c.opponent.hp = 320
        try verify(mice, rabbit, .fail, conditions: c)
        c.opponent.hp = 319
        try verify(mice, rabbit, .pass, conditions: c)
        _ = try incoming(rabbit, mice, hp: 389, expected: .fail)
        _ = try incoming(rabbit, mice, hp: 390, expected: .pass)
        rabbit.item = nil
        _ = try incoming(rabbit, mice, expected: .fail)
        try verify(mice, rabbit, .pass)
    }

    func testPinchAndOranBerriesCanMoveAReplyOutOfTorrentRange() throws {
        var singer = PokemonSet(species: "Primarina", item: "Aguav Berry", ability: "Torrent",
                                nature: "Modest", evs: Stats(hp: 252, spa: 252), moves: ["Surf"])
        let fox = PokemonSet(species: "Delphox", ability: "Blaze", nature: "Timid",
                             evs: Stats(hp: 252, spa: 252), moves: ["Psychic"])
        var c = MatchupConditions()
        c.own.hp = 191
        let pinch = try verify(singer, fox, .fail, reply: true, conditions: c)
        XCTAssertTrue(pinch.details.joined().contains("Aguav Berry"))
        singer.item = "Oran Berry"
        c.own.hp = 229
        try verify(singer, fox, .pass, reply: true, conditions: c)
        c.own.hp = 230
        try verify(singer, fox, .fail, reply: true, conditions: c)
        singer.item = nil
        try verify(singer, fox, .pass, reply: true, conditions: c)
    }

    func testProteanAndLiberoChangeTheTypeHitByAReplyButCannotOverrideTera() throws {
        let armor = PokemonSet(species: "Armarouge", item: "Life Orb", ability: "Flash Fire",
                               nature: "Quiet", evs: Stats(hp: 252, spa: 252), moves: ["Aura Sphere"])
        var cat = PokemonSet(species: "Meowscarada", item: "Choice Scarf", ability: "Protean",
                             nature: "Jolly", evs: physical, teraType: .dark, moves: ["Flower Trick"])
        let result = try verify(armor, cat, .fail, reply: true)
        XCTAssertTrue(result.details.joined().contains("Grass"), "\(result.details)")
        var c = MatchupConditions()
        c.opponent.tera = true
        try verify(armor, cat, .pass, reply: true, conditions: c)
        cat.ability = "Overgrow"
        try verify(armor, cat, .pass, reply: true)
        var rabbit = PokemonSet(species: "Azumarill", item: "Assault Vest", ability: "Huge Power",
                                nature: "Adamant", evs: Stats(hp: 252, atk: 252), moves: ["Liquidation"])
        let ace = PokemonSet(species: "Cinderace", item: "Choice Band", ability: "Libero",
                             nature: "Jolly", evs: physical, moves: ["High Jump Kick"])
        try verify(rabbit, ace, .fail, reply: true)
        rabbit.moves = ["Play Rough"]
        try verify(rabbit, ace, .pass, reply: true)
    }

    func testRockyHelmetReducesTheHPToBeatBeforeGigaDrain() throws {
        var mushroom = PokemonSet(species: "Amoonguss", item: "Rocky Helmet", ability: "Regenerator",
                                  nature: "Bold", evs: Stats(hp: 252, def: 252, spd: 4), moves: ["Giga Drain"])
        let fish = PokemonSet(species: "Barraskewda", item: "Choice Band", ability: "Swift Swim",
                              nature: "Adamant", evs: Stats(atk: 252, def: 4, spe: 252), moves: ["Liquidation"])
        let hit = try verify(mushroom, fish, .pass, reply: true)
        XCTAssertTrue(hit.details.joined().contains("220/263 HP"), "\(hit.details)")
        mushroom.item = nil
        try verify(mushroom, fish, .fail, reply: true)
    }

    func testBraveBirdRecoilBreaksSturdyBeforeTheReply() throws {
        let armor = PokemonSet(species: "Armarouge", item: "Life Orb", ability: "Flash Fire",
                               nature: "Quiet", evs: Stats(hp: 252, spa: 252), moves: ["Armor Cannon"])
        var bird = PokemonSet(species: "Skarmory", item: "Leftovers", ability: "Sturdy",
                              nature: "Impish", evs: Stats(hp: 252, def: 252, spd: 4), moves: ["Brave Bird"])
        try verify(armor, bird, .pass, reply: true)
        bird.moves = ["Drill Peck"]
        try verify(armor, bird, .fail, reply: true)
    }

    func testLifeOrbCostsHPBeforeTheReplyUnlessTheCostIsPrevented() throws {
        let rabbit = PokemonSet(species: "Azumarill", item: "Assault Vest", ability: "Huge Power",
                                nature: "Adamant", evs: Stats(hp: 252, atk: 252), moves: ["Liquidation"])
        var armor = PokemonSet(species: "Armarouge", item: "Life Orb", ability: "Flash Fire",
                               nature: "Quiet", evs: Stats(hp: 252, spa: 252), moves: ["Aura Sphere"])
        let hit = try verify(rabbit, armor, .pass, reply: true)
        XCTAssertTrue(hit.details.joined().contains("337/374 HP"), "\(hit.details)")
        armor.item = nil
        try verify(rabbit, armor, .fail, reply: true)
        var clef = PokemonSet(species: "Clefable", item: "Life Orb", ability: "Magic Guard",
                              nature: "Modest", evs: Stats(hp: 252, spa: 252), moves: ["Moonblast"])
        var c = MatchupConditions()
        c.opponent.hp = 240
        try verify(rabbit, clef, .fail, reply: true, conditions: c)
        clef.ability = "Unaware"
        try verify(rabbit, clef, .pass, reply: true, conditions: c)
    }

    func testFlashFireActivatesWhenTheIncomingMoveIsAbsorbed() throws {
        let armor = PokemonSet(species: "Armarouge", item: "Life Orb", ability: "Flash Fire",
                               nature: "Quiet", evs: Stats(hp: 252, spa: 252), moves: ["Armor Cannon"])
        var hat = PokemonSet(species: "Hatterene", ability: "Magic Bounce", nature: "Bold",
                             evs: Stats(hp: 252, def: 252, spd: 4), moves: ["Mystical Fire"])
        let response = try verify(armor, hat, .pass, reply: true)
        XCTAssertTrue(response.details.joined().contains("Flash Fire"))
        hat.moves = ["Psyshock"]
        try verify(armor, hat, .fail, reply: true)
    }

    func testScaleShotChangesTheAttackersDefenseBeforeTheReply() throws {
        let tusk = PokemonSet(species: "Great Tusk", item: "Booster Energy", ability: "Protosynthesis",
                              nature: "Jolly", evs: physical, moves: ["Headlong Rush"])
        var shark = PokemonSet(species: "Garchomp", item: "Loaded Dice", ability: "Rough Skin",
                               nature: "Jolly", evs: physical, moves: ["Scale Shot"])
        var c = MatchupConditions()
        c.hits = 4
        let hit = try verify(tusk, shark, .pass, reply: true, conditions: c)
        XCTAssertTrue(hit.details.joined().contains("DEF"))
        shark.moves = ["Earthquake"]
        try verify(tusk, shark, .fail, reply: true, conditions: c)
    }

    func testAvalancheDoublesOnlyAfterTakingDamage() throws {
        let fish = PokemonSet(species: "Dondozo", ability: "Unaware", nature: "Careful",
                              evs: Stats(hp: 252, def: 4, spd: 252), moves: ["Avalanche"])
        let shark = PokemonSet(species: "Garchomp", ability: "Rough Skin", nature: "Jolly",
                               evs: physical, moves: ["Earthquake"])
        try verify(fish, shark, .pass, reply: true)
        _ = try incoming(shark, fish, expected: .pass)
        let bird = PokemonSet(species: "Articuno", ability: "Pressure", nature: "Modest",
                              evs: Stats(hp: 252, spa: 252), moves: ["Avalanche"])
        try verify(bird, shark, .fail, reply: true)
    }

    func testHighJumpKickCrashesAgainstGhostBeforeTheReply() throws {
        let ghost = PokemonSet(species: "Gholdengo", item: "Air Balloon", ability: "Good as Gold",
                               nature: "Timid", evs: Stats(spa: 252, spe: 252), moves: ["Shadow Ball"])
        let ace = PokemonSet(species: "Cinderace", item: "Choice Band", ability: "Libero",
                             nature: "Jolly", evs: physical, moves: ["High Jump Kick"])
        let hit = try verify(ghost, ace, .pass, reply: true)
        XCTAssertTrue(hit.details.joined().contains("151/301 HP"), "\(hit.details)")
    }

    func testContactCanTriggerTheOpponentsBerryBeforeTheReply() throws {
        let mushroom = PokemonSet(species: "Amoonguss", item: "Rocky Helmet", ability: "Regenerator",
                                  nature: "Bold", evs: Stats(hp: 252, def: 252, spd: 4), moves: ["Sludge Bomb"])
        var rabbit = PokemonSet(species: "Azumarill", item: "Sitrus Berry", ability: "Huge Power",
                                nature: "Adamant", evs: Stats(hp: 252, atk: 252, def: 4), moves: ["Play Rough"])
        let full = try verify(mushroom, rabbit, .fail, reply: true)
        XCTAssertTrue(full.details.joined().contains("337/404 HP"), "\(full.details)")
        var c = MatchupConditions()
        c.opponent.hp = 268
        let healed = try verify(mushroom, rabbit, .fail, reply: true, conditions: c)
        XCTAssertTrue(healed.details.joined().contains("302/404 HP"), "\(healed.details)")
        rabbit.item = nil
        try verify(mushroom, rabbit, .pass, reply: true, conditions: c)
    }

    func testFocusSashOnlyLeavesTheHolderOnALethalRollAndAirBalloonOnlyOnAHit() throws {
        var bird = PokemonSet(species: "Hawlucha", item: "Focus Sash", ability: "Limber",
                              nature: "Jolly", evs: physical, moves: ["Acrobatics"])
        let fairy = PokemonSet(species: "Iron Valiant", item: "Choice Scarf", ability: "Quark Drive",
                               nature: "Timid", evs: Stats(spa: 252, spe: 252), moves: ["Moonblast"])
        var tusk = PokemonSet(species: "Great Tusk", item: "Choice Scarf", ability: "Protosynthesis",
                              nature: "Jolly", evs: physical, moves: ["Iron Head"])
        var c = MatchupConditions()
        c.opponent.hp = 200
        let sash = try verify(bird, fairy, .pass, reply: true, conditions: c)
        XCTAssertTrue(sash.details.joined().contains("Focus Sash"))
        try verify(bird, tusk, .fail, reply: true, conditions: c)
        bird.item = "Air Balloon"
        let balloon = try verify(bird, tusk, .pass, reply: true, conditions: c)
        XCTAssertTrue(balloon.details.joined().contains("Air Balloon"))
        tusk.moves = ["Earthquake"]
        try verify(bird, tusk, .fail, reply: true, conditions: c)
    }

    func testEruptionMinimumCanOccurBetweenTheStrongestAndWeakestIncomingRolls() throws {
        let fire = PokemonSet(species: "Typhlosion", ability: "Blaze", nature: "Timid",
                              evs: Stats(spa: 252, spe: 252), moves: ["Eruption"])
        var foe = PokemonSet(species: "Dragapult", ability: "Infiltrator", nature: "Timid",
                             evs: Stats(spa: 252, spe: 252), moves: ["Shadow Ball"])
        var c = MatchupConditions()
        // Shadow Ball leaves 88–110 HP. Eruption deals at least 60 or 51
        // at the two endpoints, but only 46 at 100 HP just before Blaze.
        c.own.hp = 236
        c.opponent.hp = 50
        try verify(fire, foe, .fail, reply: true, conditions: c)
        c.opponent.hp = 47
        let result = try verify(fire, foe, .fail, reply: true, conditions: c)
        XCTAssertTrue(result.details.joined().contains("46–"), "\(result.details)")
        c.opponent.hp = 46
        try verify(fire, foe, .pass, reply: true, conditions: c)
        foe.moves = ["Dragon Darts"]
        foe.nature = "Hasty"
        c.own.hp = 270 // Two 85 HP hits reach the same threshold.
        c.opponent.hp = 50
        try verify(fire, foe, .fail, reply: true, conditions: c)
        c.opponent.hp = 46
        try verify(fire, foe, .pass, reply: true, conditions: c)
    }

    func testFalseSwipeCannotRemoveTheLastHPOrConsumeFocusSash() throws {
        let fighter = PokemonSet(species: "Breloom", ability: "Technician", nature: "Jolly",
                                 evs: physical, moves: ["False Swipe"])
        let rabbit = PokemonSet(species: "Azumarill", item: "Focus Sash", ability: "Huge Power",
                                nature: "Adamant", evs: Stats(hp: 252, atk: 252), moves: ["Play Rough"])
        for hp in [10, 1] {
            var c = MatchupConditions()
            c.opponent.hp = hp
            try verify(fighter, rabbit, .fail, conditions: c)
            let result = try incoming(rabbit, fighter, hp: hp, expected: .pass)
            XCTAssertTrue(result.details.joined().contains("1–1 HP"), "\(result.details)")
            XCTAssertFalse(result.details.joined().contains("consumed"))
        }
        var lethal = fighter
        lethal.moves = ["Mach Punch"]
        _ = try incoming(rabbit, lethal, hp: 10, expected: .fail)
    }

    func testPaybackUsesActualMoveOrderIncludingTrickRoomAndPriority() throws {
        let dark = PokemonSet(species: "Tyranitar", ability: "Sand Stream", nature: "Adamant",
                              evs: Stats(hp: 252, atk: 252), moves: ["Payback"])
        let ghost = PokemonSet(species: "Dragapult", ability: "Infiltrator", nature: "Timid",
                               evs: Stats(spa: 252, spe: 252), moves: ["Shadow Ball"])
        var c = MatchupConditions()
        c.trickRoom = true
        let first = try verify(dark, ghost, .fail, conditions: c)
        XCTAssertTrue(first.details.joined().contains("236–278"), "\(first.details)")
        c.trickRoom = false
        try verify(dark, ghost, .pass, reply: true, conditions: c)
        let priority = PokemonSet(species: "Azumarill", ability: "Huge Power", nature: "Adamant",
                                  evs: Stats(hp: 252, atk: 252), moves: ["Aqua Jet"])
        c.opponent.hp = 95
        try verify(dark, priority, .pass, reply: true, conditions: c)
    }

    func testLashOutNeedsAnActualDropThisTurnAndAssuranceNeedsPriorDamage() throws {
        var dark = PokemonSet(species: "Tyranitar", ability: "Sand Stream", nature: "Adamant",
                              evs: Stats(hp: 252, atk: 252), moves: ["Lash Out"])
        var dog = PokemonSet(species: "Arcanine", ability: "Flash Fire", nature: "Timid",
                             evs: Stats(spa: 252, spe: 252), moves: ["Snarl"])
        try verify(dark, dog, .pass, reply: true)
        dark.item = "Covert Cloak"
        try verify(dark, dog, .fail, reply: true)
        dark.item = nil
        var c = MatchupConditions()
        c.own.boosts.spa = -6
        try verify(dark, dog, .fail, reply: true, conditions: c)
        dark.moves = ["Assurance"]
        dog.moves = ["Flamethrower"]
        c = MatchupConditions()
        c.opponent.hp = 265
        try verify(dark, dog, .fail, reply: true, conditions: c)
        dog.item = "Life Orb"
        try verify(dark, dog, .pass, reply: true, conditions: c)
    }

    func testGuaranteedFlinchPreventsAReplyUnlessBlocked() throws {
        let monkey = PokemonSet(species: "Ambipom", ability: "Technician", nature: "Jolly",
                                evs: physical, moves: ["Fake Out"])
        var breloom = PokemonSet(species: "Breloom", ability: "Technician", nature: "Jolly",
                                 evs: physical, moves: ["Close Combat"])
        _ = try incoming(breloom, monkey, expected: .pass)
        try verify(breloom, monkey, .fail, reply: true)
        breloom.item = "Covert Cloak"
        try verify(breloom, monkey, .pass, reply: true)
        var lucario = PokemonSet(species: "Lucario", ability: "Inner Focus", nature: "Jolly",
                                 evs: physical, moves: ["Close Combat"])
        try verify(lucario, monkey, .pass, reply: true)
        lucario.ability = "Justified"
        try verify(lucario, monkey, .fail, reply: true)
        lucario.moves = ["Upper Hand"]
        breloom.item = nil
        breloom.moves = ["Mach Punch"]
        var c = MatchupConditions()
        c.opponent.hp = 80
        try verify(breloom, lucario, .fail, reply: true, conditions: c)
    }

    func testCannotCertifyReplyAfterExplosionOrAForcedSwitch() throws {
        var c = MatchupConditions()
        c.opponent.hp = 80
        let gold = PokemonSet(species: "Gholdengo", ability: "Good as Gold", nature: "Timid",
                              evs: Stats(spa: 252, spe: 252), moves: ["Shadow Ball"])
        let spinner = PokemonSet(species: "Forretress", ability: "Overcoat", nature: "Jolly",
                                 evs: physical, moves: ["Explosion"])
        _ = try incoming(gold, spinner, expected: .pass)
        try verify(gold, spinner, .review, reply: true, conditions: c)
        // Both use Dragon Tail. The faster Garchomp can drag Dragonite
        // out if a bench member is still available.
        let dragon = PokemonSet(species: "Dragonite", ability: "Inner Focus", nature: "Jolly",
                                evs: physical, moves: ["Dragon Tail"])
        let shark = PokemonSet(species: "Garchomp", ability: "Rough Skin", nature: "Jolly",
                               evs: physical, moves: ["Dragon Tail"])
        try verify(dragon, shark, .review, reply: true, conditions: c)
    }

    func testPreviousMoveFailureCanTurnSurvivalIntoAKnockout() throws {
        let gold = PokemonSet(species: "Gholdengo", ability: "Good as Gold", nature: "Timid",
                              evs: Stats(spa: 252, spe: 252), moves: ["Make It Rain"])
        for (move, range) in [("Stomping Tantrum", "258–608"), ("Temper Flare", "172–406")] {
            let tusk = PokemonSet(species: "Great Tusk", ability: "Protosynthesis", nature: "Jolly",
                                  evs: physical, moves: [move])
            let result = try incoming(gold, tusk, expected: .fail)
            XCTAssertTrue(result.details.joined().contains(range))
            try verify(tusk, gold, .fail) // Never promise the double-power hit.
        }
    }

    func testStreaksAndPreviousFaintsUseTheFullRange() throws {
        let dragon = PokemonSet(species: "Dragonite", ability: "Inner Focus", nature: "Jolly",
                                evs: physical, moves: ["Dragon Claw"])
        let owl = PokemonSet(species: "Noctowl", ability: "Tinted Lens", nature: "Timid",
                             evs: Stats(spa: 252, spe: 252), moves: ["Echoed Voice"])
        let echo = try incoming(dragon, owl, hp: 250, expected: .fail)
        XCTAssertTrue(echo.details.joined().contains("51–291"))
        let lu = PokemonSet(species: "Ting-Lu", ability: "Vessel of Ruin", nature: "Careful",
                            evs: Stats(hp: 252, spd: 252), moves: ["Ruination"])
        let bug = PokemonSet(species: "Scizor", ability: "Technician", nature: "Jolly",
                             evs: physical, moves: ["Fury Cutter"])
        let fury = try incoming(lu, bug, hp: 500, expected: .fail)
        XCTAssertTrue(fury.details.joined().contains("164–510"))
        let elephant = PokemonSet(species: "Donphan", ability: "Sturdy", nature: "Jolly",
                                  evs: physical, moves: ["Rollout"])
        _ = try incoming(dragon, elephant, expected: .review)
        let fire = PokemonSet(species: "Arcanine", ability: "Flash Fire", nature: "Jolly",
                              evs: physical, moves: ["Retaliate"])
        var c = MatchupConditions()
        c.own.hp = 100
        c.opponent.hp = 50
        try verify(dragon, fire, .pass, reply: true, conditions: c)
        c.opponent.alliesFainted = 1
        try verify(dragon, fire, .fail, reply: true, conditions: c)
    }

    func testLoadedDiceOnlyAllowsAttainableCountsAndForcesTripleAxel() throws {
        let dragon = PokemonSet(species: "Dragonite", ability: "Inner Focus", nature: "Jolly",
                                evs: physical, moves: ["Dragon Claw"])
        let shark = PokemonSet(species: "Garchomp", item: "Loaded Dice", ability: "Rough Skin",
                               nature: "Jolly", evs: physical, moves: ["Scale Shot"])
        let mice = PokemonSet(species: "Maushold", item: "Loaded Dice", ability: "Technician",
                              nature: "Jolly", evs: physical, moves: ["Population Bomb"])
        var c = MatchupConditions()
        c.opponent.hp = 100
        for attacker in [shark, mice] {
            c.outgoingHits = nil
            try verify(attacker, dragon, .review, conditions: c)
            c.outgoingHits = 3
            try verify(attacker, dragon, .review, conditions: c)
            c.outgoingHits = 4
            try verify(attacker, dragon, .pass, conditions: c)
        }
        c.opponent.hp = nil
        c.outgoingHits = 1
        var ice = PokemonSet(species: "Weavile", item: "Loaded Dice", ability: "Pressure",
                             nature: "Jolly", evs: physical, moves: ["Triple Axel"])
        try verify(ice, dragon, .pass, conditions: c)
        ice.item = nil
        try verify(ice, dragon, .fail, conditions: c)
    }

    func testSkillLinkForcesAllHitsOnlyWhileActive() throws {
        let dragon = PokemonSet(species: "Dragonite", ability: "Inner Focus", nature: "Jolly",
                                evs: physical, moves: ["Dragon Claw"])
        var chinchilla = PokemonSet(species: "Cinccino", ability: "Skill Link", nature: "Jolly",
                                    evs: physical, moves: ["Triple Axel"])
        var c = MatchupConditions()
        c.outgoingHits = 1
        try verify(chinchilla, dragon, .pass, conditions: c)
        let gas = PokemonSet(species: "Weezing", ability: "Neutralizing Gas", nature: "Bold",
                             evs: Stats(hp: 252, spa: 252), moves: ["Sludge Bomb"])
        chinchilla.moves = ["Tail Slap"]
        c.outgoingHits = nil
        c.opponent.hp = 50
        try verify(chinchilla, gas, .review, conditions: c)
        chinchilla.item = "Ability Shield"
        try verify(chinchilla, gas, .pass, conditions: c)
    }

    func testNeutralizingGasRestoresLaggingTailBeforeAKnockout() throws {
        let golurk = PokemonSet(species: "Golurk", item: "Lagging Tail", ability: "Klutz", nature: "Jolly",
                                evs: physical, moves: ["High Horsepower"])
        let gas = PokemonSet(species: "Weezing", ability: "Neutralizing Gas", nature: "Modest",
                             evs: Stats(hp: 252, spa: 252), moves: ["Flamethrower"])
        var c = MatchupConditions()
        c.opponent.hp = 100
        try verify(golurk, gas, .review, conditions: c)
    }

    func testSlowStartCannotGuaranteeFullStrengthBeforeTheTimerExpires() throws {
        let giant = PokemonSet(species: "Regigigas", ability: "Slow Start", nature: "Jolly",
                               evs: physical, moves: ["Body Slam"])
        var foe = PokemonSet(species: "Weezing", ability: "Levitate", nature: "Modest",
                             evs: Stats(hp: 252, spa: 252), moves: ["Flamethrower"])
        var c = MatchupConditions()
        c.opponent.hp = 100
        let range = try incoming(foe, giant, hp: 100, expected: .fail)
        XCTAssertTrue(range.details.joined().contains("70–165"))
        try verify(giant, foe, .fail, reply: true, conditions: c)
        foe.ability = "Neutralizing Gas"
        try verify(giant, foe, .pass, reply: true, conditions: c)
    }

    func testForceOutOnlyNeedsReviewWhenItCanChangeTheAnswer() throws {
        let shark = PokemonSet(species: "Garchomp", ability: "Rough Skin", nature: "Jolly",
                               evs: physical, moves: ["Dragon Tail"])
        let dragon = PokemonSet(species: "Dragonite", ability: "Inner Focus", nature: "Jolly",
                                evs: physical, moves: ["Dragon Tail"])
        try verify(dragon, shark, .fail, reply: true) // Even without a switch, the reply falls short.
        var c = MatchupConditions()
        c.opponent.hp = 50
        try verify(dragon, shark, .review, reply: true, conditions: c)
        c.own.alliesFainted = 5
        try verify(dragon, shark, .pass, reply: true, conditions: c)
        c.own.alliesFainted = 0
        let dog = PokemonSet(species: "Mabosstiff", ability: "Guard Dog", nature: "Jolly",
                             evs: physical, moves: ["Crunch"])
        let squid = PokemonSet(species: "Malamar", ability: "Suction Cups", nature: "Jolly",
                               evs: physical, moves: ["Psycho Cut"])
        try verify(dog, shark, .pass, reply: true, conditions: c)
        try verify(squid, shark, .pass, reply: true, conditions: c)
    }

    func testWellspringTeraLosesWaterAbsorbAndGainsOneSpecialDefenseStage() throws {
        let mask = PokemonSet(species: "Ogerpon-Wellspring", item: "Wellspring Mask", ability: "Water Absorb",
                              nature: "Jolly", evs: physical, teraType: .water, moves: ["Ivy Cudgel"])
        let surf = PokemonSet(species: "Primarina", ability: "Torrent", nature: "Modest",
                              evs: Stats(hp: 252, spa: 252), moves: ["Surf"])
        _ = try incoming(mask, surf, hp: 54, expected: .pass)
        let water = try incoming(mask, surf, hp: 54, tera: true, expected: .fail)
        XCTAssertTrue(water.details.joined().contains("54–65"))
        let ghost = PokemonSet(species: "Dragapult", ability: "Infiltrator", nature: "Timid",
                               evs: Stats(spa: 252, spe: 252), moves: ["Shadow Ball"])
        let hit = try incoming(mask, ghost, hp: 100, tera: true, expected: .pass)
        XCTAssertTrue(hit.details.joined().contains("76–90"))
        var c = MatchupConditions()
        c.opponent.hp = 100
        c.opponent.tera = true
        try verify(ghost, mask, .fail, conditions: c)
    }

    func testCornerstoneTeraLosesSturdyAndGainsOneDefenseStage() throws {
        let mask = PokemonSet(species: "Ogerpon-Cornerstone", item: "Cornerstone Mask", ability: "Sturdy",
                              nature: "Jolly", evs: physical, teraType: .rock, moves: ["Ivy Cudgel"])
        let tusk = PokemonSet(species: "Great Tusk", ability: "Protosynthesis", nature: "Jolly",
                              evs: physical, moves: ["Headlong Rush"])
        _ = try incoming(mask, tusk, expected: .pass)
        let hit = try incoming(mask, tusk, tera: true, expected: .fail)
        XCTAssertTrue(hit.details.joined().contains("306–360"))
    }

    func testTealMaskTeraSpeedAffectsElectroBallDamage() throws {
        let mask = PokemonSet(species: "Ogerpon", ability: "Defiant", nature: "Jolly",
                              evs: physical, teraType: .grass, moves: ["Ivy Cudgel"])
        let orb = PokemonSet(species: "Electrode", ability: "Static", nature: "Timid",
                             evs: Stats(spa: 252, spe: 252), moves: ["Electro Ball"])
        _ = try incoming(mask, orb, hp: 35, expected: .fail)
        let hit = try incoming(mask, orb, hp: 35, tera: true, expected: .pass)
        XCTAssertTrue(hit.details.joined().contains("25–30"))
    }

    func testTraceCopiesImmunityAndOffensiveAbilityFromTheOpposingSet() throws {
        var copy = try XCTUnwrap(catalog.sets.first { $0.id == "porygon2-room" }).set
        copy.moves = ["Ice Beam"]
        var heatran = try XCTUnwrap(catalog.sets.first { $0.id == "heatran-balloon" }).set
        heatran.moves = ["Fire Blast"]
        _ = try incoming(copy, heatran, hp: 100, expected: .pass)
        let cat = try XCTUnwrap(catalog.sets.first { $0.id == "meowscarada-scarf" }).set
        let ice = try incoming(cat, copy, expected: .fail)
        XCTAssertTrue(ice.details.joined().contains("270–"))
        copy.item = "Ability Shield"
        _ = try incoming(copy, heatran, hp: 100, expected: .fail)
        _ = try incoming(cat, copy, expected: .pass)
    }

    func testTraceCannotCopyParadoxAbilitiesOrNeutralizingGas() throws {
        let copy = try XCTUnwrap(catalog.sets.first { $0.id == "porygon2-room" }).set
        let gas = PokemonSet(species: "Weezing", ability: "Neutralizing Gas", nature: "Modest",
                             evs: Stats(hp: 252, spa: 252), moves: ["Flamethrower"])
        for foe in [gas, try XCTUnwrap(catalog.sets.first { $0.id == "irontreads-lead" }).set,
                    try XCTUnwrap(catalog.sets.first { $0.id == "greattusk-offensive" }).set] {
            let request = try DamageRequest(attacker: copy, defender: foe, move: "Ice Beam",
                                            conditions: .init(), incoming: false, catalog: catalog)
            XCTAssertEqual(request.attacker.ability, "Trace")
        }
    }

    func testResistanceBerryIsConsumedOnlyWhenItActuallyWeakensTheHit() throws {
        var bird = PokemonSet(species: "Hawlucha", item: "Yache Berry", ability: "Limber",
                              nature: "Adamant", evs: Stats(atk: 252), moves: ["Acrobatics"])
        let tusk = PokemonSet(species: "Great Tusk", ability: "Protosynthesis", nature: "Jolly",
                              evs: physical, moves: ["Ice Spinner"])
        var c = MatchupConditions()
        c.opponent.hp = 240
        let hit = try verify(bird, tusk, .pass, reply: true, conditions: c)
        XCTAssertTrue(hit.details.joined().contains("Yache Berry consumed"))
        XCTAssertTrue(hit.details.joined().contains("248–294"))
        bird.item = "Wacan Berry"
        try verify(bird, tusk, .fail, reply: true, conditions: c)
    }

    func testPinchStatBerryBoostAndItemLossArePairedWithTheActivatingRoll() throws {
        var bird = PokemonSet(species: "Hawlucha", item: "Liechi Berry", ability: "Limber",
                              nature: "Adamant", evs: Stats(hp: 64, atk: 252), moves: ["Acrobatics"])
        let tusk = PokemonSet(species: "Great Tusk", ability: "Protosynthesis", nature: "Jolly",
                              evs: physical, moves: ["Ice Spinner"])
        var c = MatchupConditions()
        c.own.hp = 284
        c.opponent.hp = 340
        let boosted = try verify(bird, tusk, .pass, reply: true, conditions: c)
        XCTAssertTrue(boosted.details.joined().contains("372–438"))
        c.own.hp = 309
        let partial = try verify(bird, tusk, .fail, reply: true, conditions: c)
        XCTAssertTrue(partial.details.joined().contains("consumed on some rolls"))
        c.own.hp = 284
        bird.item = "Ganlon Berry"
        try verify(bird, tusk, .fail, reply: true, conditions: c)
        c.opponent.hp = 240
        try verify(bird, tusk, .pass, reply: true, conditions: c)
    }

    func testRecoilBerryCanRaiseTheOpponentsSpecialDefenseBeforeTheReply() throws {
        let mushroom = PokemonSet(species: "Amoonguss", item: "Rocky Helmet", ability: "Regenerator",
                                  nature: "Bold", evs: Stats(hp: 252, def: 152, spa: 104), moves: ["Pollen Puff"])
        var rabbit = PokemonSet(species: "Azumarill", item: "Apicot Berry", ability: "Huge Power",
                                nature: "Adamant", evs: Stats(hp: 252, atk: 252, def: 4), moves: ["Play Rough"])
        var c = MatchupConditions()
        c.opponent.hp = 104
        let defended = try verify(mushroom, rabbit, .fail, reply: true, conditions: c)
        XCTAssertTrue(defended.details.joined().contains("25–30"))
        rabbit.item = "Liechi Berry"
        try verify(mushroom, rabbit, .pass, reply: true, conditions: c)
    }

    func testDoubleShockRequiresElectricTypingAtTheTimeOfTheMove() throws {
        let dragon = PokemonSet(species: "Dragonite", ability: "Multiscale", nature: "Adamant",
                                evs: Stats(hp: 252, atk: 252), moves: ["Earthquake"])
        var mouse = PokemonSet(species: "Pawmot", ability: "Natural Cure", nature: "Jolly",
                               evs: physical, teraType: .water, moves: ["Double Shock"])
        var c = MatchupConditions()
        c.own.hp = 50
        c.opponent.hp = 100
        c.opponent.tera = true
        try verify(dragon, mouse, .pass, reply: true, conditions: c)
        mouse.teraType = .electric
        try verify(dragon, mouse, .fail, reply: true, conditions: c)
        let painter = PokemonSet(species: "Smeargle", ability: "Own Tempo", nature: "Jolly",
                                 evs: physical, moves: ["Double Shock"])
        _ = try incoming(dragon, painter, hp: 10, expected: .pass)
    }

    func testOnlyASuccessfulNonTeraDoubleShockRemovesTheElectricWeakness() throws {
        let dragon = PokemonSet(species: "Dragonite", ability: "Multiscale", nature: "Adamant",
                                evs: Stats(hp: 252, atk: 252), moves: ["Earthquake"])
        let mouse = PokemonSet(species: "Pawmot", ability: "Natural Cure", nature: "Jolly",
                               evs: physical, teraType: .electric, moves: ["Double Shock"])
        let plain = try verify(dragon, mouse, .fail, reply: true)
        XCTAssertTrue(plain.details.joined().contains("164–194"))
        var c = MatchupConditions()
        c.opponent.tera = true
        try verify(dragon, mouse, .pass, reply: true, conditions: c)
        let immune = PokemonSet(species: "Flygon", ability: "Levitate", nature: "Adamant",
                                evs: Stats(hp: 252, atk: 252), moves: ["Earthquake"])
        let resisted = try verify(immune, mouse, .pass, reply: true)
        XCTAssertFalse(resisted.details.joined().contains("became Fighting"))
    }

    func testTheOpponentsOwnSpeedChangesAffectGyroBallRepliesInBothDirections() throws {
        var ball = PokemonSet(species: "Forretress", ability: "Sturdy", nature: "Brave",
                              evs: Stats(hp: 252, atk: 252), moves: ["Gyro Ball"])
        ball.ivs.spe = 0
        let tusk = PokemonSet(species: "Great Tusk", ability: "Protosynthesis",
                              nature: "Jolly", evs: physical, moves: ["Rapid Spin"])
        var steel = PokemonSet(species: "Metagross", ability: "Clear Body",
                               nature: "Jolly", evs: physical, moves: ["Hammer Arm"])
        var c = MatchupConditions()
        c.opponent.hp = 150
        let faster = try verify(ball, tusk, .pass, reply: true, conditions: c)
        XCTAssertTrue(faster.details.joined().contains("165–195"))
        c.opponent.hp = 44
        let slower = try verify(ball, steel, .fail, reply: true, conditions: c)
        XCTAssertTrue(slower.details.joined().contains("33–39"))
        steel.item = "White Herb"
        try verify(ball, steel, .review, reply: true, conditions: c)
        let axe = PokemonSet(species: "Kleavor", ability: "Sheer Force",
                             nature: "Jolly", evs: physical, moves: ["Trailblaze"])
        let suppressed = try verify(ball, axe, .pass, reply: true)
        XCTAssertTrue(suppressed.details.joined().contains("288–338"))
    }

    func testMudSlapActivatesLashOutOnlyIfTheAccuracyDropGetsThrough() throws {
        var croc = PokemonSet(species: "Krookodile", ability: "Moxie", nature: "Adamant",
                              evs: Stats(hp: 252, atk: 252), moves: ["Lash Out"])
        let fox = PokemonSet(species: "Jolteon", ability: "Volt Absorb", nature: "Timid",
                             evs: Stats(spa: 252, spe: 252), moves: ["Mud-Slap"])
        try verify(croc, fox, .pass, reply: true)
        for item in ["Covert Cloak", "Clear Amulet"] {
            croc.item = item
            try verify(croc, fox, .fail, reply: true)
        }
    }

    func testAbsorbingAnAttackRaisesTheRelevantStatEvenWithAnExistingTypeImmunity() throws {
        let bulky = Stats(hp: 252, spa: 252)
        let fast = Stats(spa: 252, spe: 252)
        let slug = PokemonSet(species: "Gastrodon", ability: "Storm Drain", nature: "Modest",
                              evs: bulky, moves: ["Earth Power"])
        let frog = PokemonSet(species: "Greninja", ability: "Torrent", nature: "Timid",
                              evs: fast, moves: ["Surf"])
        var c = MatchupConditions()
        c.opponent.hp = 230
        try verify(slug, frog, .pass, reply: true, conditions: c)
        let rhino = PokemonSet(species: "Rhydon", ability: "Lightning Rod", nature: "Modest",
                               evs: bulky, moves: ["Earth Power"])
        let fox = PokemonSet(species: "Jolteon", ability: "Volt Absorb", nature: "Timid",
                             evs: fast, moves: ["Thunderbolt"])
        try verify(rhino, fox, .pass, reply: true, conditions: c)
        let rabbit = PokemonSet(species: "Azumarill", ability: "Sap Sipper", nature: "Adamant",
                                evs: Stats(hp: 252, atk: 252), moves: ["Play Rough"])
        let snake = PokemonSet(species: "Serperior", ability: "Contrary", nature: "Timid",
                               evs: fast, moves: ["Leaf Storm"])
        c.opponent.hp = 130
        try verify(rabbit, snake, .pass, reply: true, conditions: c)
        let motor = PokemonSet(species: "Electivire", ability: "Motor Drive", nature: "Modest",
                               evs: bulky, moves: ["Electro Ball"])
        let mouse = PokemonSet(species: "Raichu", ability: "Static", nature: "Modest",
                               evs: fast, moves: ["Thunderbolt"])
        c.opponent.hp = 50
        try verify(motor, mouse, .pass, reply: true, conditions: c)
    }

    func testWellBakedBodyBoostsBodyPressUnlessMoldBreakerBypassesIt() throws {
        var dog = PokemonSet(species: "Dachsbun", ability: "Well-Baked Body", nature: "Impish",
                             evs: Stats(hp: 252, def: 252), moves: ["Body Press"])
        let steel = PokemonSet(species: "Heatran", ability: "Flash Fire", nature: "Timid",
                               evs: Stats(spa: 252, spe: 252), moves: ["Flamethrower"])
        try verify(dog, steel, .pass, reply: true)
        let bird = PokemonSet(species: "Hawlucha", ability: "Mold Breaker", nature: "Jolly",
                              evs: physical, moves: ["Fire Punch"])
        var c = MatchupConditions()
        c.opponent.hp = 100
        try verify(dog, bird, .fail, reply: true, conditions: c)
        dog.item = "Ability Shield"
        try verify(dog, bird, .pass, reply: true, conditions: c)
    }

    func testAbsorptionRecoveryCanWeakenFlailBeforeItHits() throws {
        let fish = PokemonSet(species: "Vaporeon", ability: "Water Absorb", nature: "Adamant",
                              evs: Stats(hp: 252, atk: 252), moves: ["Flail"])
        let frog = PokemonSet(species: "Greninja", ability: "Torrent", nature: "Timid",
                              evs: Stats(spa: 252, spe: 252), moves: ["Surf"])
        var c = MatchupConditions()
        c.own.hp = 15
        c.opponent.hp = 200
        let healed = try verify(fish, frog, .fail, reply: true, conditions: c)
        XCTAssertTrue(healed.details.joined().contains("131–131 HP"))
        XCTAssertTrue(healed.details.joined().contains("85–101"))
    }

    func testDamagingHitsCanRaiseAttackAndSpeedBeforeTheReply() throws {
        let dog = PokemonSet(species: "Lucario", ability: "Justified", nature: "Adamant",
                             evs: Stats(hp: 252, atk: 252), moves: ["Earthquake"])
        let frog = PokemonSet(species: "Greninja", ability: "Torrent", nature: "Timid",
                              evs: Stats(spa: 252, spe: 252), moves: ["Dark Pulse"])
        var c = MatchupConditions()
        c.opponent.hp = 200
        try verify(dog, frog, .pass, reply: true, conditions: c)
        let coal = PokemonSet(species: "Coalossal", ability: "Steam Engine", nature: "Adamant",
                              evs: Stats(hp: 252, atk: 252), moves: ["Gyro Ball"])
        let fire = PokemonSet(species: "Arcanine", ability: "Flash Fire", nature: "Timid",
                              evs: Stats(spa: 252, spe: 252), moves: ["Flamethrower"])
        c.opponent.hp = 32
        try verify(coal, fire, .fail, reply: true, conditions: c)
    }

    func testElectromorphosisAndWindPowerChargeOnlyAnElectricReply() throws {
        let bulb = PokemonSet(species: "Bellibolt", ability: "Electromorphosis", nature: "Modest",
                              evs: Stats(hp: 252, spa: 252), moves: ["Thunderbolt"])
        let fire = PokemonSet(species: "Arcanine", ability: "Intimidate", nature: "Timid",
                              evs: Stats(spa: 252, spe: 252), moves: ["Flamethrower"])
        try verify(bulb, fire, .pass, reply: true)
        var bird = PokemonSet(species: "Kilowattrel", ability: "Wind Power", nature: "Modest",
                              evs: Stats(hp: 252, spa: 252), moves: ["Thunderbolt"])
        var cotton = PokemonSet(species: "Whimsicott", ability: "Prankster", nature: "Timid",
                                evs: Stats(spa: 252, spe: 252), moves: ["Hurricane"])
        var c = MatchupConditions()
        c.opponent.hp = 160
        try verify(bird, cotton, .pass, reply: true, conditions: c)
        cotton.moves = ["Moonblast"]
        try verify(bird, cotton, .fail, reply: true, conditions: c)
        cotton.moves = ["Hurricane"]
        bird.moves = ["Quick Attack"]
        try verify(bird, cotton, .fail, reply: true, conditions: c)
    }

    func testUnburdenWeakensGyroBallOnlyOnRollsThatConsumeAnItem() throws {
        var balloon = PokemonSet(species: "Drifblim", item: "Sitrus Berry", ability: "Unburden",
                                 nature: "Brave", evs: Stats(hp: 252, atk: 252), moves: ["Gyro Ball"])
        balloon.ivs.spe = 0
        let cat = PokemonSet(species: "Weavile", ability: "Pressure", nature: "Jolly",
                             evs: physical, moves: ["Ice Shard"])
        var c = MatchupConditions()
        c.own.hp = 465
        c.opponent.hp = 130
        let hit = try verify(balloon, cat, .fail, reply: true, conditions: c)
        XCTAssertTrue(hit.details.joined().contains("82–98"))
        c.own.hp = nil
        let mixed = try verify(balloon, cat, .fail, reply: true, conditions: c)
        XCTAssertTrue(mixed.details.joined().contains("consumed on some rolls"))
        balloon.item = nil
        try verify(balloon, cat, .pass, reply: true, conditions: c)
    }

    func testUnburdenAfterRockyHelmetCanStrengthenAnOpposingGyroBall() throws {
        let ball = PokemonSet(species: "Forretress", item: "Rocky Helmet", ability: "Sturdy",
                              nature: "Relaxed", evs: Stats(hp: 252, def: 252), moves: ["Gyro Ball"])
        var bird = PokemonSet(species: "Hawlucha", item: "Sitrus Berry", ability: "Unburden",
                              nature: "Jolly", evs: physical, moves: ["Flying Press"])
        var c = MatchupConditions()
        c.opponent.hp = 160
        let hit = try verify(ball, bird, .pass, reply: true, conditions: c)
        XCTAssertTrue(hit.details.joined().contains("187–222"))
        bird.ability = "Limber"
        try verify(ball, bird, .fail, reply: true, conditions: c)
    }

    func testInfernoBurnReducesThePhysicalReplyUnlessPreventedOrCured() throws {
        var dragon = PokemonSet(species: "Dragonite", ability: "Multiscale", nature: "Adamant",
                                evs: Stats(hp: 252, atk: 252), moves: ["Stone Edge"])
        let fire = PokemonSet(species: "Charizard", ability: "Blaze", nature: "Bold",
                              evs: Stats(hp: 252, def: 252), moves: ["Inferno"])
        var c = MatchupConditions()
        c.terrain = "Misty" // Dragonite is airborne.
        let burnt = try verify(dragon, fire, .fail, reply: true, conditions: c)
        XCTAssertTrue(burnt.details.joined().contains("206–244"))
        for item in ["Covert Cloak", "Rawst Berry", "Lum Berry"] {
            dragon.item = item
            try verify(dragon, fire, .pass, reply: true, conditions: c)
        }
        dragon.item = nil
        c.own.status = "psn"
        try verify(dragon, fire, .pass, reply: true, conditions: c)
    }

    func testGuaranteedParalysisAndPoisonPowerUpFacadeAfterTheHit() throws {
        var fighter = PokemonSet(species: "Conkeldurr", ability: "Guts", nature: "Adamant",
                                 evs: Stats(hp: 252, atk: 252), moves: ["Facade"])
        for (name, ability, move, hp) in [("Raichu", "Static", "Nuzzle", 260),
                                          ("Magnezone", "Sturdy", "Zap Cannon", 110),
                                          ("Glimmora", "Toxic Debris", "Mortal Spin", 140)] {
            let foe = PokemonSet(species: name, ability: ability, nature: "Timid",
                                 evs: Stats(spa: 252, spe: 252), moves: [move])
            var c = MatchupConditions()
            c.opponent.hp = hp
            fighter.item = nil
            try verify(fighter, foe, .pass, reply: true, conditions: c)
            c.terrain = "Misty"
            try verify(fighter, foe, .fail, reply: true, conditions: c)
            c.terrain = ""
            fighter.item = move == "Mortal Spin" ? "Pecha Berry" : "Cheri Berry"
            try verify(fighter, foe, .fail, reply: true, conditions: c)
        }
    }

    func testSparklingAriaCuresBurnBeforeGutsAndFacadeUnlessCloaked() throws {
        var fighter = PokemonSet(species: "Conkeldurr", ability: "Guts", nature: "Adamant",
                                 evs: Stats(hp: 252, atk: 252), moves: ["Facade"])
        let singer = PokemonSet(species: "Primarina", ability: "Torrent", nature: "Timid",
                                evs: Stats(spa: 252, spe: 252), moves: ["Sparkling Aria"])
        var c = MatchupConditions()
        c.own.status = "brn"
        let cured = try verify(fighter, singer, .fail, reply: true, conditions: c)
        XCTAssertTrue(cured.details.joined().contains("113–134"))
        fighter.item = "Covert Cloak"
        try verify(fighter, singer, .pass, reply: true, conditions: c)
    }

    func testCheriBerryIsOnlyConsumedWhenNuzzleCanParalyzeTheTarget() throws {
        var bird = PokemonSet(species: "Hawlucha", item: "Cheri Berry", ability: "Unburden",
                              nature: "Adamant", evs: physical, moves: ["Acrobatics"])
        let mouse = PokemonSet(species: "Raichu", ability: "Static", nature: "Bold",
                               evs: Stats(hp: 252, def: 252), moves: ["Nuzzle"])
        var c = MatchupConditions()
        c.opponent.hp = 75
        let spent = try verify(bird, mouse, .pass, reply: true, conditions: c)
        XCTAssertTrue(spent.details.joined().contains("Cheri Berry consumed"))
        bird.ability = "Limber"
        let kept = try verify(bird, mouse, .fail, reply: true, conditions: c)
        XCTAssertFalse(kept.details.joined().contains("consumed"))
    }

    func testAThawingHitLetsTheFrozenResponderAct() throws {
        let fighter = PokemonSet(species: "Conkeldurr", ability: "Guts", nature: "Adamant",
                                 evs: Stats(hp: 252, atk: 252), moves: ["Stone Edge"])
        var c = MatchupConditions()
        c.own.status = "frz"
        c.opponent.hp = 75
        for (name, ability, move) in [("Charizard", "Blaze", "Flamethrower"), ("Milotic", "Marvel Scale", "Scald")] {
            let foe = PokemonSet(species: name, ability: ability, nature: "Timid",
                                 evs: Stats(spa: 252, spe: 252), moves: [move])
            try verify(fighter, foe, .pass, reply: true, conditions: c)
        }
    }

    func testAUserThawingAttackCanStillGuaranteeAKnockoutWhileFrozen() throws {
        let knight = PokemonSet(species: "Corviknight", ability: "Pressure", nature: "Impish",
                                evs: Stats(hp: 252, def: 252), moves: ["Brave Bird"])
        var rabbit = PokemonSet(species: "Cinderace", ability: "Blaze", nature: "Jolly",
                                evs: physical, moves: ["Pyro Ball"])
        var c = MatchupConditions()
        c.own.status = "frz"
        c.opponent.hp = 228
        try verify(rabbit, knight, .pass, conditions: c)
        try verify(rabbit, knight, .pass, reply: true, conditions: c)
        rabbit.moves = ["Fire Punch"]
        try verify(rabbit, knight, .review, conditions: c)
        rabbit.moves = ["Pyro Ball"]
        c.own.status = "slp"
        try verify(rabbit, knight, .review, conditions: c)
    }

    func testEarthEaterRestoresHPBeforeTheReply() throws {
        let worm = PokemonSet(species: "Orthworm", ability: "Earth Eater", nature: "Impish",
                              evs: Stats(hp: 252, def: 252), moves: ["Body Press"])
        let tusk = PokemonSet(species: "Great Tusk", ability: "Protosynthesis", nature: "Jolly",
                              evs: physical, moves: ["Earthquake"])
        var c = MatchupConditions()
        c.own.hp = 80
        c.opponent.hp = 25
        let response = try verify(worm, tusk, .pass, reply: true, conditions: c)
        XCTAssertTrue(response.details.joined().contains("166–166 HP"), "\(response.details)")
        XCTAssertTrue(response.details.joined().contains("Earth Eater"))
    }

    func testSeedSowerStartsGrassyTerrainBeforeTheReplyAndBeforeIceSpinnerClearsIt() throws {
        let tree = PokemonSet(species: "Arboliva", ability: "Seed Sower", nature: "Modest",
                              evs: Stats(hp: 252, spa: 252), moves: ["Energy Ball"])
        let fish = PokemonSet(species: "Dondozo", ability: "Unaware", nature: "Careful",
                              evs: Stats(hp: 252, spd: 252), moves: ["Body Press"])
        var c = MatchupConditions()
        c.opponent.hp = 375
        c.terrain = "Psychic"
        let hit = try verify(tree, fish, .pass, reply: true, conditions: c)
        XCTAssertTrue(hit.details.joined().contains("384–452"))
        let tusk = PokemonSet(species: "Great Tusk", ability: "Protosynthesis", nature: "Jolly",
                              evs: physical, moves: ["Ice Spinner"])
        c.opponent.hp = nil
        let cleared = try verify(tree, tusk, .pass, reply: true, conditions: c)
        XCTAssertTrue(cleared.details.joined().contains("removed Grassy Terrain"))
        XCTAssertTrue(cleared.details.joined().contains("522–614"))
    }

    func testSandSpitRaisesTheRockOpponentsSpecialDefenseBeforeTheReply() throws {
        var snake = PokemonSet(species: "Sandaconda", ability: "Sand Spit", nature: "Modest",
                               evs: Stats(hp: 252, spa: 252), moves: ["Mud Shot"])
        let rock = PokemonSet(species: "Glimmora", ability: "Toxic Debris", nature: "Timid",
                              evs: Stats(spa: 252, spe: 252), moves: ["Power Gem"])
        var c = MatchupConditions()
        c.weather = .rain
        c.opponent.hp = 290
        let hit = try verify(snake, rock, .fail, reply: true, conditions: c)
        XCTAssertTrue(hit.details.joined().contains("204–244"))
        snake.ability = "Shed Skin"
        try verify(snake, rock, .pass, reply: true, conditions: c)
    }

    func testAngerShellChecksTheHalfHPBoundaryBeforeSitrusRecovery() throws {
        var crab = PokemonSet(species: "Klawf", item: "Sitrus Berry", ability: "Anger Shell",
                              nature: "Adamant", evs: physical, moves: ["Stone Edge"])
        var dragon = PokemonSet(species: "Dragonite", ability: "Inner Focus", nature: "Jolly",
                                evs: physical, moves: ["Outrage"])
        let hit = try verify(crab, dragon, .pass, reply: true)
        XCTAssertTrue(hit.details.joined().contains("468–552"))
        crab.item = nil
        try verify(crab, dragon, .pass, reply: true)
        dragon.moves = ["Dragon Claw"] // Only the highest roll reaches half HP.
        try verify(crab, dragon, .fail, reply: true)
        dragon.moves = ["Ice Spinner"]
        var c = MatchupConditions()
        c.own.hp = 140 // Already below half.
        try verify(crab, dragon, .fail, reply: true, conditions: c)
    }

    func testBerserkRequiresEveryRelevantRollToBoostTheReturnHit() throws {
        let bird = PokemonSet(species: "Moltres-Galar", ability: "Berserk", nature: "Modest",
                              evs: Stats(spa: 252, spe: 252), moves: ["Fiery Wrath"])
        var dragon = PokemonSet(species: "Dragonite", ability: "Inner Focus", nature: "Jolly",
                                evs: physical, moves: ["Ice Spinner"])
        var c = MatchupConditions()
        c.opponent.hp = 195
        let hit = try verify(bird, dragon, .pass, reply: true, conditions: c)
        XCTAssertTrue(hit.details.joined().contains("202–238"))
        dragon.moves = ["Dragon Claw"]
        try verify(bird, dragon, .fail, reply: true, conditions: c)
    }

    func testSpitUpSurvivalIncludesOneToThreeStockpiles() throws {
        let defender = PokemonSet(species: "Slowbro", ability: "Regenerator", nature: "Modest",
                                  evs: Stats(hp: 252, spa: 252), moves: ["Surf"])
        let foe = PokemonSet(species: "Drifblim", ability: "Unburden", nature: "Modest",
                             evs: Stats(spa: 252, spe: 252), moves: ["Spit Up", "Stockpile"])
        let hit = try incoming(defender, foe, expected: .fail)
        XCTAssertTrue(hit.details.joined().contains("113–395"), "\(hit.details)")
        var c = MatchupConditions()
        c.own.boosts.spd = 1
        // The number of defensive stages to remove after Spit Up is unknown.
        try verify(defender, foe, .review, reply: true, conditions: c)
    }

    func testAuraWheelRequiresMorpekoEvenWhenSmeargleKnowsIt() throws {
        let defender = PokemonSet(species: "Slowbro", ability: "Regenerator", nature: "Modest",
                                  evs: Stats(hp: 252, spa: 252), moves: ["Surf"])
        var c = MatchupConditions()
        c.opponent.hp = 40
        let painter = PokemonSet(species: "Smeargle", ability: "Own Tempo", nature: "Jolly",
                                 evs: physical, moves: ["Aura Wheel"])
        try verify(painter, defender, .fail, conditions: c)
        _ = try incoming(defender, painter, hp: 40, expected: .pass)
        let rodent = PokemonSet(species: "Morpeko", ability: "Hunger Switch", nature: "Jolly",
                                evs: physical, moves: ["Aura Wheel"])
        try verify(rodent, defender, .pass, conditions: c)
    }

    func testUproarWakesASleepingResponderOnlyWhenItConnects() throws {
        let fighter = PokemonSet(species: "Conkeldurr", ability: "Guts", nature: "Adamant",
                                 evs: Stats(hp: 252, atk: 252), moves: ["Stone Edge"])
        let ghost = PokemonSet(species: "Gengar", ability: "Cursed Body", nature: "Timid",
                               evs: Stats(spa: 252, spe: 252), moves: ["Shadow Ball"])
        let foe = PokemonSet(species: "Azelf", ability: "Levitate", nature: "Timid",
                             evs: Stats(spa: 252, spe: 252), moves: ["Uproar"])
        var c = MatchupConditions()
        c.own.status = "slp"
        c.opponent.hp = 75
        try verify(fighter, foe, .pass, reply: true, conditions: c)
        try verify(ghost, foe, .review, reply: true, conditions: c)
    }

    private let acrobaticsUser = PokemonSet(species: "Hawlucha", ability: "Unburden", nature: "Adamant",
                                         evs: Stats(hp: 252, atk: 252), moves: ["Acrobatics"])

    func testTypeTriggeredItemsAreConsumedAndBoostTheRightStat() throws {
        for (item, species, ability, move, hp, damage) in [
            ("Snowball", "Great Tusk", "Protosynthesis", "Ice Spinner", 371, "372–438"),
            ("Cell Battery", "Raichu", "Static", "Thunder Shock", 180, "188–222"),
            ("Absorb Bulb", "Golduck", "Damp", "Water Pulse", 186, "192–226"),
            ("Luminous Moss", "Golduck", "Damp", "Water Pulse", 186, "192–226")
        ] {
            var bird = acrobaticsUser
            bird.item = item
            let ice = move == "Ice Spinner"
            let foe = PokemonSet(species: species, ability: ability, nature: ice ? "Jolly" : "Timid",
                                 evs: ice ? physical : Stats(spa: 252, spe: 252), moves: [move])
            var c = MatchupConditions()
            c.opponent.hp = hp
            let hit = try verify(bird, foe, .pass, reply: true, conditions: c)
            XCTAssertTrue(hit.details.joined().contains(damage), "\(hit.details)")
            bird.item = ice ? "Cell Battery" : "Snowball"
            try verify(bird, foe, .fail, reply: true, conditions: c)
        }
    }

    func testKeeMarangaAndEnigmaBerriesChangeTheReturnHit() throws {
        let tusk = PokemonSet(species: "Great Tusk", ability: "Protosynthesis", nature: "Jolly",
                              evs: physical, moves: ["Ice Spinner"])
        let duck = PokemonSet(species: "Golduck", ability: "Damp", nature: "Timid",
                              evs: Stats(spa: 252, spe: 252), moves: ["Water Pulse"])
        for (item, foe, hp) in [("Kee Berry", tusk, 245), ("Maranga Berry", duck, 190), ("Enigma Berry", tusk, 245)] {
            var bird = acrobaticsUser
            bird.item = item
            var c = MatchupConditions()
            c.opponent.hp = hp
            let hit = try verify(bird, foe, .pass, reply: true, conditions: c)
            XCTAssertTrue(hit.details.joined().contains(item + " consumed"))
            if item == "Enigma Berry" { XCTAssertTrue(hit.details.joined().contains("186–226 HP")) }
        }
    }

    func testJabocaAndRowapBerriesHurtTheAttackerOnceBeforeAcrobatics() throws {
        let tusk = PokemonSet(species: "Great Tusk", ability: "Protosynthesis", nature: "Jolly",
                              evs: physical, moves: ["Ice Spinner"])
        let duck = PokemonSet(species: "Golduck", ability: "Damp", nature: "Timid",
                              evs: Stats(spa: 252, spe: 252), moves: ["Water Pulse"])
        for (item, foe, hp) in [("Jaboca Berry", tusk, 290), ("Rowap Berry", duck, 225)] {
            var bird = acrobaticsUser
            bird.item = item
            var c = MatchupConditions()
            c.opponent.hp = hp
            try verify(bird, foe, .pass, reply: true, conditions: c)
            bird.item = item == "Jaboca Berry" ? "Rowap Berry" : "Jaboca Berry"
            try verify(bird, foe, .fail, reply: true, conditions: c)
        }
    }

    func testJabocaCanStopANoncontactMoveWithoutReportingContact() throws {
        let mouse = PokemonSet(species: "Cinccino", ability: "Skill Link", nature: "Jolly",
                               evs: physical, moves: ["Bullet Seed"])
        let slow = PokemonSet(species: "Slowbro", item: "Jaboca Berry", ability: "Regenerator",
                              nature: "Modest", evs: Stats(hp: 252, spa: 252), moves: ["Surf"])
        var c = MatchupConditions()
        c.own.hp = 30
        c.opponent.hp = 120
        let result = try verify(mouse, slow, .fail, conditions: c)
        XCTAssertTrue(result.details.joined().contains("1 hit"))
        XCTAssertFalse(result.details.joined().contains("Contact"))
        c.own.hp = 37
        try verify(mouse, slow, .pass, conditions: c)
    }

    func testNormalGemAndThroatSprayLeaveNothingForKnockOff() throws {
        let hammer = PokemonSet(species: "Tinkaton", ability: "Mold Breaker", nature: "Adamant",
                                evs: Stats(hp: 252, atk: 252), moves: ["Knock Off"])
        var foe = PokemonSet(species: "Azelf", ability: "Levitate", nature: "Timid",
                             evs: Stats(spa: 252, spe: 252), moves: ["Uproar"])
        var c = MatchupConditions()
        c.opponent.hp = 180
        for item in ["Normal Gem", "Throat Spray"] {
            foe.item = item
            let result = try verify(hammer, foe, .fail, reply: true, conditions: c)
            XCTAssertTrue(result.details.joined().contains("146–172"))
        }
        foe.item = "Leftovers"
        try verify(hammer, foe, .pass, reply: true, conditions: c)
        foe.item = "Throat Spray"
        foe.moves = ["Psychic"]
        try verify(hammer, foe, .pass, reply: true, conditions: c)
    }

    func testShellBellHealsTheOpponentOnEachRollBeforeTheReply() throws {
        let slow = PokemonSet(species: "Slowbro", ability: "Regenerator", nature: "Modest",
                              evs: Stats(hp: 252, spa: 252), moves: ["Surf"])
        let foe = PokemonSet(species: "Azelf", item: "Shell Bell", ability: "Levitate", nature: "Timid",
                             evs: Stats(spa: 252, spe: 252), moves: ["Uproar"])
        var c = MatchupConditions()
        c.opponent.hp = 164 // Only the larger rolls heal past the weakest Surf.
        try verify(slow, foe, .fail, reply: true, conditions: c)
        c.opponent.hp = 163
        try verify(slow, foe, .pass, reply: true, conditions: c)
    }

    func testGooeyLowersTheAttackersSpeedBeforeGyroBallUnlessContactIsAvoided() throws {
        let slug = PokemonSet(species: "Goodra-Hisui", ability: "Gooey", nature: "Brave",
                              evs: Stats(hp: 252, atk: 252), moves: ["Gyro Ball"])
        var foe = PokemonSet(species: "Weavile", ability: "Pressure", nature: "Jolly",
                             evs: physical, moves: ["Ice Spinner"])
        let slowed = try verify(slug, foe, .fail, reply: true)
        XCTAssertTrue(slowed.details.joined().contains("198–234"), "\(slowed.details)")
        for item in ["Protective Pads", "Clear Amulet"] {
            foe.item = item
            let full = try verify(slug, foe, .pass, reply: true)
            XCTAssertTrue(full.details.joined().contains("294–348"))
        }
    }

    func testLingeringAromaReplacesMultiscaleOnlyAfterUnprotectedContact() throws {
        let boar = PokemonSet(species: "Oinkologne", ability: "Lingering Aroma", nature: "Adamant",
                              evs: Stats(hp: 252, atk: 252), moves: ["Body Slam"])
        var dragon = PokemonSet(species: "Dragonite", ability: "Multiscale", nature: "Jolly",
                                evs: physical, moves: ["Dragon Claw"])
        var c = MatchupConditions()
        c.own.boosts.atk = 4
        try verify(boar, dragon, .pass, reply: true, conditions: c)
        for item in ["Protective Pads", "Ability Shield"] {
            dragon.item = item
            try verify(boar, dragon, .fail, reply: true, conditions: c)
        }
        dragon.item = nil
        dragon.moves = ["Earthquake"]
        try verify(boar, dragon, .fail, reply: true, conditions: c)
    }

    func testThiefCovetAndMagicianTransferAnItemBeforeAcrobatics() throws {
        var bird = acrobaticsUser
        bird.item = "Leftovers"
        var c = MatchupConditions()
        c.opponent.hp = 200
        for move in ["Thief", "Covet", "Flamethrower"] {
            let magic = move == "Flamethrower"
            var thief = PokemonSet(species: magic ? "Delphox" : "Ambipom",
                                   ability: magic ? "Magician" : "Technician", nature: magic ? "Timid" : "Jolly",
                                   evs: magic ? Stats(spa: 252, spe: 252) : physical, moves: [move])
            try verify(bird, thief, .pass, reply: true, conditions: c)
            thief.item = "Choice Scarf"
            try verify(bird, thief, .fail, reply: true, conditions: c)
        }
        XCTAssertEqual(bird.item, "Leftovers")
    }

    func testStickyBarbTransfersOnContactOnlyToAnEmptySlot() throws {
        var bird = acrobaticsUser
        bird.item = "Sticky Barb"
        var c = MatchupConditions()
        c.opponent.hp = 200
        var monkey = PokemonSet(species: "Ambipom", ability: "Technician", nature: "Jolly",
                                evs: physical, moves: ["Fire Punch"])
        try verify(bird, monkey, .pass, reply: true, conditions: c)
        monkey.item = "Leftovers"
        try verify(bird, monkey, .fail, reply: true, conditions: c)
        monkey.item = nil
        monkey.moves = ["Swift"]
        try verify(bird, monkey, .fail, reply: true, conditions: c)
    }

    func testPickpocketTakesTheItemKnockOffWouldOtherwiseHit() throws {
        var thief = PokemonSet(species: "Weavile", ability: "Pickpocket", nature: "Jolly",
                               evs: physical, moves: ["Knock Off"])
        let dragon = PokemonSet(species: "Dragonite", item: "Leftovers", ability: "Inner Focus",
                                nature: "Jolly", evs: physical, moves: ["Dragon Claw"])
        var c = MatchupConditions()
        c.opponent.hp = 150
        let result = try verify(thief, dragon, .fail, reply: true, conditions: c)
        XCTAssertTrue(result.details.joined().contains("105–124"))
        thief.item = "Leftovers"
        try verify(thief, dragon, .pass, reply: true, conditions: c)
    }

    func testCovetCannotStealOnTheTurnItUsesNormalGem() throws {
        var bird = acrobaticsUser
        bird.item = "Leftovers"
        let thief = PokemonSet(species: "Ambipom", item: "Normal Gem", ability: "Technician", nature: "Jolly",
                               evs: physical, moves: ["Covet"])
        var c = MatchupConditions()
        c.opponent.hp = 200
        try verify(bird, thief, .fail, reply: true, conditions: c)
    }

    func testSmackDownGroundsOnlyTheResponderForTerrainBonuses() throws {
        let rotom = PokemonSet(species: "Rotom-Wash", ability: "Levitate", nature: "Modest",
                               evs: Stats(hp: 252, spa: 252), moves: ["Thunderbolt"])
        var glimmora = PokemonSet(species: "Glimmora", ability: "Toxic Debris", nature: "Jolly",
                                  evs: physical, moves: ["Smack Down"])
        var c = MatchupConditions()
        c.terrain = "Electric"
        c.opponent.hp = 210
        let grounded = try verify(rotom, glimmora, .pass, reply: true, conditions: c)
        XCTAssertTrue(grounded.details.joined().contains("216–255"), "\(grounded.details)")
        glimmora.moves = ["Rock Tomb"]
        try verify(rotom, glimmora, .fail, reply: true, conditions: c)
        glimmora.moves = ["Smack Down"]
        c.terrain = ""
        try verify(rotom, glimmora, .fail, reply: true, conditions: c)

        let tropius = PokemonSet(species: "Tropius", ability: "Chlorophyll", nature: "Modest",
                                evs: Stats(hp: 252, spa: 252), moves: ["Energy Ball"])
        c.terrain = "Grassy"
        c.opponent.hp = 165
        let grass = try verify(tropius, glimmora, .pass, reply: true, conditions: c)
        XCTAssertTrue(grass.details.joined().contains("169–201"), "\(grass.details)")

        // Smack Down does not remove another Pokémon's Ground immunity.
        let flygon = PokemonSet(species: "Flygon", ability: "Levitate", nature: "Adamant",
                                evs: Stats(hp: 252, atk: 252), moves: ["Earthquake"])
        glimmora.item = "Air Balloon"
        c.opponent.hp = 1
        try verify(flygon, glimmora, .fail, reply: true, conditions: c)
    }

    func testTerrainSeedChangesMoveOrderAndReleasesAcrobatics() throws {
        let bird = PokemonSet(species: "Hawlucha", item: "Grassy Seed", ability: "Unburden",
                              nature: "Adamant", evs: physical, moves: ["Acrobatics"])
        let pult = PokemonSet(species: "Dragapult", ability: "Infiltrator", nature: "Jolly",
                              evs: physical, moves: ["Dragon Darts"])
        var c = MatchupConditions()
        c.opponent.hp = 190
        c.terrain = "Grassy"
        let ko = try verify(bird, pult, .pass, conditions: c)
        XCTAssertTrue(ko.details.joined().contains("198–234"), "\(ko.details)")
        c.terrain = "Electric"
        try verify(bird, pult, .fail, conditions: c)
    }

    func testTerrainSeedBoostAndItemLossSurviveTerrainRemoval() throws {
        var blimp = PokemonSet(species: "Drifblim", item: "Grassy Seed", ability: "Unburden",
                               nature: "Brave", evs: Stats(hp: 252, atk: 252), moves: ["Gyro Ball"])
        blimp.ivs.spe = 0
        var cat = PokemonSet(species: "Weavile", ability: "Pressure", nature: "Jolly",
                             evs: physical, moves: ["Ice Spinner"])
        var c = MatchupConditions()
        c.terrain = "Grassy"
        c.opponent.hp = 130
        let hit = try verify(blimp, cat, .fail, reply: true, conditions: c)
        XCTAssertTrue(hit.details.joined().contains("314–372"), "\(hit.details)")
        XCTAssertTrue(hit.details.joined().contains("82–98"), "\(hit.details)")
        cat.moves = ["Ice Shard"]
        try verify(blimp, cat, .fail, reply: true, conditions: c)
        blimp.item = "Misty Seed"
        try verify(blimp, cat, .pass, reply: true, conditions: c)
    }

    func testTerrainSeedStagesPersistAfterIceSpinnerButNotAfterClearSmog() throws {
        let spread = Stats(hp: 252, def: 252)
        let corv = PokemonSet(species: "Corviknight", item: "Grassy Seed", ability: "Pressure",
                              nature: "Impish", evs: spread, moves: ["Body Press"])
        let treads = PokemonSet(species: "Iron Treads", ability: "Quark Drive", nature: "Jolly",
                                evs: physical, moves: ["Ice Spinner"])
        var c = MatchupConditions()
        c.terrain = "Grassy"
        c.opponent.hp = 200
        let boost = try verify(corv, treads, .pass, reply: true, conditions: c)
        XCTAssertTrue(boost.details.joined().contains("212–250"), "\(boost.details)")

        let fish = PokemonSet(species: "Dondozo", item: "Grassy Seed", ability: "Unaware",
                              nature: "Impish", evs: spread, moves: ["Body Press"])
        let turtle = PokemonSet(species: "Torkoal", ability: "White Smoke", nature: "Jolly",
                                evs: physical, moves: ["Clear Smog"])
        c.opponent.hp = 90
        let reset = try verify(fish, turtle, .fail, reply: true, conditions: c)
        XCTAssertTrue(reset.details.joined().contains("66–78"), "\(reset.details)")

        // Even the brief terrain between Seed Sower and Ice Spinner
        // activates the attacker's seed before the return hit.
        let tree = PokemonSet(species: "Arboliva", ability: "Seed Sower", nature: "Adamant",
                              evs: Stats(hp: 252, atk: 252), moves: ["Seed Bomb"])
        var spinner = treads
        spinner.item = "Grassy Seed"
        c.terrain = ""
        c.opponent.hp = 75
        let brief = try verify(tree, spinner, .fail, reply: true, conditions: c)
        XCTAssertTrue(brief.details.joined().contains("55–66"), "\(brief.details)")
    }

    func testQuarkDriveSelectsItsStatBeforeElectricSeedBoostsDefense() throws {
        let treads = PokemonSet(species: "Iron Treads", item: "Electric Seed", ability: "Quark Drive",
                                nature: "Jolly", evs: physical, moves: ["Earthquake"])
        let tusk = PokemonSet(species: "Great Tusk", ability: "Protosynthesis", nature: "Adamant",
                              evs: physical, moves: ["Earthquake"])
        var c = MatchupConditions()
        c.terrain = "Electric"
        c.own.hp = 210
        c.opponent.hp = 100
        for explicit in [false, true] {
            c.own.speedBoost = explicit
            let hit = try verify(treads, tusk, .fail, reply: true, conditions: c)
            XCTAssertTrue(hit.details.joined().contains("206–246"), "\(hit.details)")
            var reversed = MatchupConditions()
            reversed.terrain = "Electric"
            reversed.opponent.speedBoost = explicit
            reversed.opponent.hp = 200
            let reply = try verify(tusk, treads, .pass, reply: true, conditions: reversed)
            XCTAssertTrue(reply.details.joined().contains("206–246"), "\(reply.details)")
        }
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
