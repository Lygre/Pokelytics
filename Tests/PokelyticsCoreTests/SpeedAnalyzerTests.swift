import Foundation
import XCTest
@testable import PokelyticsCore

final class SpeedAnalyzerTests: AnalysisTestCase {

    func testSavedSpeedPreviewRequiresSharedWeatherOnlyForAnOpponent() throws {
        let rain = SpeedModifiers(stage: 1, tailwind: true, weather: .rain)
        let clear = SpeedModifiers()
        XCTAssertNil(MatchupConditions.speedPreview(own: rain, opponent: clear, trickRoom: false))
        XCTAssertNil(MatchupConditions.speedPreview(own: clear, opponent: rain, trickRoom: false))
        XCTAssertNil(MatchupConditions.speedPreview(own: rain, opponent: .init(weather: .sun), trickRoom: false))
        let foe = SpeedModifiers(stage: -1, paralyzed: true, weather: .rain, speedBoost: true)
        let match = try XCTUnwrap(MatchupConditions.speedPreview(own: rain, opponent: foe, trickRoom: true))
        XCTAssertEqual(match.weather, .rain)
        XCTAssertTrue(match.trickRoom)
        XCTAssertEqual(match.own.boosts.spe, 1)
        XCTAssertTrue(match.own.tailwind)
        XCTAssertEqual(match.opponent.boosts.spe, -1)
        XCTAssertTrue(match.opponent.paralyzed)
        XCTAssertTrue(match.opponent.speedBoost)
        let benchmark = try XCTUnwrap(MatchupConditions.speedPreview(own: rain, opponent: nil, trickRoom: false))
        XCTAssertEqual(benchmark.weather, .rain)
        XCTAssertEqual(benchmark.opponent, MatchupSide())
    }

    func testFaultLineOrder() throws {
        let team = try faultLine()
        let reference = try MatchupReference.load()
        let lines = team.members.map { SpeedAnalyzer.line(set: $0.set, catalog: catalog) }
        XCTAssertEqual(lines.compactMap(\.effective).sorted(by: >), [421,342,259,156,156,136])
        for (member, line) in zip(team.members, lines) {
            XCTAssertEqual(line.effective, reference.speeds[member.set.species])
        }
        let dragonite = team.members[2].set
        XCTAssertEqual(SpeedAnalyzer.line(set: dragonite, modifiers: .init(stage: 1), catalog: catalog).effective, reference.speeds["plusOne"])
        var slow = dragonite
        slow.level = 50
        slow.ivs.spe = 27
        XCTAssertEqual(SpeedAnalyzer.line(set: slow, catalog: catalog).raw, reference.speeds["level50IV27"])
        slow.nature = "brave"
        XCTAssertEqual(SpeedAnalyzer.line(set: slow, catalog: catalog).raw, 117)
    }

    func testKlutzSuppressesScarfAndIronBallButNotPowerItems() throws {
        var set = PokemonSet(species: "golurk", ability: "klutz", nature: "adamant", evs: Stats(spe: 252))
        let base = try XCTUnwrap(SpeedAnalyzer.line(set: set, catalog: catalog).raw)
        for item in ["Choice Scarf", "Iron Ball"] {
            set.item = item
            let line = SpeedAnalyzer.line(set: set, catalog: catalog)
            XCTAssertEqual(line.effective, base, item)
            XCTAssertTrue(line.factors.joined().contains("Klutz"))
        }
        for item in ["Power Anklet", "Power Band", "Power Bracer", "Power Belt", "Power Lens", "Power Weight"] {
            set.item = item
            XCTAssertEqual(SpeedAnalyzer.line(set: set, catalog: catalog).effective, base / 2, item)
        }
    }

    func testScarfRounding() throws {
        let references = try MatchupReference.load()
        let set = PokemonSet(species: "gholdengo", item: "Choice Scarf", ability: "Good as Gold", nature: "Timid", evs: Stats(spe: 252))
        let line = SpeedAnalyzer.line(set: set, catalog: catalog)
        XCTAssertEqual(line.raw, 293)
        XCTAssertEqual(line.effective, references.speeds["scarf"])
        let modifiers = SpeedModifiers(stage: 1, paralyzed: true, tailwind: true)
        XCTAssertEqual(SpeedAnalyzer.line(set: set, modifiers: modifiers, catalog: catalog).effective,
                       references.speeds["scarfPlusOneTailwindParalyzed"])
    }

    func testEqualPriorityOrder() throws {
        let team = try faultLine()
        let lines = team.members.map { SpeedAnalyzer.line(set: $0.set, catalog: catalog) }
        let reference = try MatchupReference.load()
        XCTAssertEqual(SpeedAnalyzer.compare(lines[3], lines[5], trickRoom: true), .tie)
        XCTAssertEqual(SpeedAnalyzer.compare(lines[3], lines[5], trickRoom: false), .tie)
        XCTAssertEqual(SpeedAnalyzer.compare(lines[2], lines[4], trickRoom: false), .later)
        XCTAssertEqual(SpeedAnalyzer.compare(lines[2], lines[4], trickRoom: true), .earlier)
        XCTAssertEqual(lines[2].priority["extremespeed"]?.value, reference.priority["extremespeed"])
        XCTAssertNotNil(lines[0].priority["suckerpunch"]?.condition)
        let missing = SpeedAnalyzer.line(set: .init(species: "dragonite"), catalog: catalog)
        XCTAssertEqual(SpeedAnalyzer.compare(lines[2], missing, trickRoom: true), .unknown)
    }

    func testSwiftSwimFollowsAbilitySettingForBothSidesAndBenchmark() {
        let kingdra = Member(set: .init(species: "kingdra", ability: "swiftswim", nature: "serious", evs: Stats(spe: 252)))
        let target = ThreatTarget.set(kingdra.set)
        let rain = SpeedModifiers(weather: .rain)
        func report(withAbilities: Bool) -> TeamReport {
            let scenario = AnalysisScenario(withAbilities: withAbilities, speed: [kingdra.id: rain],
                                            opponent: target, opponentSpeed: rain)
            return TeamReport.make(team: Team(members: [kingdra]),
                                   context: .init(scenario: scenario, targets: [target], benchmark: 300), catalog: catalog)
        }

        let disabled = report(withAbilities: false)
        XCTAssertEqual(disabled.speeds[kingdra.id]?.effective, 269)
        XCTAssertEqual(disabled.opponentSpeeds[target]?.effective, 269)
        XCTAssertEqual(disabled.speeds[kingdra.id]?.factors, [])
        XCTAssertEqual(disabled.speeds[kingdra.id]?.limitations, [])
        XCTAssertTrue(disabled.earlier.isEmpty)

        let enabled = report(withAbilities: true)
        XCTAssertEqual(enabled.speeds[kingdra.id]?.effective, 538)
        XCTAssertEqual(enabled.opponentSpeeds[target]?.effective, 538)
        XCTAssertEqual(enabled.earlier, [kingdra.id])
    }

    func testDisablingAbilitiesIgnoresSelectedSpeedTriggerAndKeepsTailwind() throws {
        let team = try faultLine()
        let member = team.members[1]
        let scenario = AnalysisScenario(withAbilities: false, speed: [member.id: .init(tailwind: true, speedBoost: true)])
        let report = TeamReport.make(team: team, context: .init(scenario: scenario), catalog: catalog)
        XCTAssertEqual(report.speeds[member.id]?.effective, 342 * 2)
        XCTAssertTrue(report.canSearch)
    }

    func testWeatherAndBoostTriggers() throws {
        for (species, ability, weather) in [("kingdra", "swiftswim", SpeedWeather.rain), ("venusaur", "chlorophyll", .sun),
                                             ("excadrill", "sandrush", .sand), ("beartic", "slushrush", .snow)] {
            let set = PokemonSet(species: species, ability: ability, nature: "serious", evs: Stats(spe: 252))
            let active = SpeedAnalyzer.line(set: set, modifiers: .init(weather: weather), catalog: catalog)
            XCTAssertEqual(active.effective, try XCTUnwrap(active.raw) * 2, species)
            let inactive = SpeedAnalyzer.line(set: set, catalog: catalog)
            XCTAssertEqual(inactive.raw, inactive.effective)
            XCTAssertNil(SpeedAnalyzer.line(set: set, modifiers: .init(speedBoost: true), catalog: catalog).effective)
        }
        let team = try faultLine()
        let line = SpeedAnalyzer.line(set: team.members[1].set, modifiers: .init(speedBoost: true), catalog: catalog)
        XCTAssertEqual(line.effective, 513)
        let invalid = SpeedAnalyzer.line(set: team.members[1].set, modifiers: .init(stage: 7), catalog: catalog)
        XCTAssertNil(invalid.effective)
    }
}
