import Foundation
import XCTest
@testable import PokelyticsCore

final class TeraPreviewTests: AnalysisTestCase {

    func testNormalDragonite() throws {
        var team = try faultLine()
        let id = team.members[2].id
        team.members[2].set.moves[2] = "dragonclaw"
        let export = ShowdownCodec.export(team, catalog: catalog)
        let delta = try TeraPreview.compare(team: team, choice: .init(memberID: id, type: .ordinary(.normal)),
                                            target: .species("corviknight"), catalog: catalog)
        let effects = try MatchupReference.load().effects
        XCTAssertEqual(delta.before[.ground]?.effective, effects["ground"])
        XCTAssertEqual(delta.before[.ice]?.effective, effects["ice"])
        XCTAssertEqual(delta.after[.ground]?.effective, effects["teraNormalGround"])
        XCTAssertEqual(delta.after[.ice]?.effective, effects["teraNormalIce"])
        XCTAssertEqual(delta.offenseBefore["extremespeed"]?.stab, 1)
        XCTAssertEqual(delta.offenseAfter["extremespeed"]?.stab, 1.5)
        XCTAssertEqual(delta.offenseAfter["dragonclaw"]?.stab, 1.5)
        XCTAssertEqual(delta.offenseAfter["extremespeed"]?.effective, 0.5)
        XCTAssertEqual(ShowdownCodec.export(team, catalog: catalog), export)
        XCTAssertEqual(TeamAnalyzer.analyze(team, catalog: catalog).defense[.ground]?.multipliers[id], 0)
        XCTAssertThrowsError(try TeraPreview.compare(team: team, choice: .init(memberID: UUID(), type: .stellar), catalog: catalog))
    }

    func testSameTypeAndStellar() throws {
        let team = try faultLine()
        let id = team.members[4].id
        let same = try TeraPreview.compare(team: team, choice: .init(memberID: id, type: .ordinary(.ghost)), catalog: catalog)
        XCTAssertEqual(same.offenseAfter["shadowball"]?.stab, 2)
        let stellar = try TeraPreview.compare(team: team, choice: .init(memberID: id, type: .stellar), catalog: catalog)
        XCTAssertEqual(stellar.before, stellar.after)
        XCTAssertNil(stellar.offenseAfter["shadowball"]?.stab)
        XCTAssertFalse(stellar.limitations.isEmpty)
    }

    func testBaseTypingToggleAcrossPreview() throws {
        let set = PokemonSet(species: "rotomwash", ability: "levitate", moves: ["hydropump"])
        let member = Member(set: set)
        let team = Team(members: [member])
        let delta = try TeraPreview.compare(team: team, choice: .init(memberID: member.id, type: .ordinary(.fire)),
                                            withAbilities: false, catalog: catalog)
        XCTAssertEqual(delta.before[.ground]?.effective, 2)
        XCTAssertEqual(delta.after[.ground]?.effective, 2)
        XCTAssertNil(delta.offenseBefore["hydropump"]?.effective, "No target was specified")
        let target = ThreatTarget.species("rotomwash")
        let context = AnalysisContext(scenario: .init(opposingTera: .ordinary(.fire), opponent: target), targets: [target])
        let report = TeamReport.make(team: team, context: context, catalog: catalog)
        XCTAssertEqual(report.threats[target]?.types, [.electric, .water])
        XCTAssertFalse(report.canSearch)
    }

    func testAdaptabilityFollowsCurrentTypeAndRetainsOriginalSTAB() throws {
        let set = PokemonSet(species: "crawdaunt", ability: "adaptability", moves: ["crabhammer", "knockoff", "icebeam"])
        let member = Member(set: set)
        let team = Team(members: [member])
        let water = try TeraPreview.compare(team: team, choice: .init(memberID: member.id, type: .ordinary(.water)), catalog: catalog)
        XCTAssertEqual(water.offenseBefore["crabhammer"]?.stab, 2)
        XCTAssertEqual(water.offenseAfter["crabhammer"]?.stab, 2.25)
        XCTAssertEqual(water.offenseAfter["knockoff"]?.stab, 1.5)
        let ice = try TeraPreview.compare(team: team, choice: .init(memberID: member.id, type: .ordinary(.ice)), catalog: catalog)
        XCTAssertEqual(ice.offenseAfter["icebeam"]?.stab, 2)
        XCTAssertEqual(ice.offenseAfter["crabhammer"]?.stab, 1.5)
    }

    func testTealMaskSpeedUsesTransformedAbility() {
        let set = PokemonSet(species: "ogerpon", ability: "defiant", nature: "jolly", evs: Stats(spe: 252), moves: ["knockoff"])
        let member = Member(set: set)
        let team = Team(members: [member])
        let target = ThreatTarget.set(set)
        let type = TeraKind.ordinary(.grass)
        let scenario = AnalysisScenario(tera: .init(memberID: member.id, type: type), opposingTera: type, opponent: target)
        let report = TeamReport.make(team: team, context: .init(scenario: scenario, targets: [target]), catalog: catalog)
        let line = report.speeds[member.id]
        XCTAssertEqual(line?.raw, 350)
        XCTAssertEqual(line?.effective, 525)
        XCTAssertEqual(report.opponentSpeeds[target]?.effective, 525)
        XCTAssertTrue(line?.factors.joined().contains("Embody Aspect") == true)

        let disabled = AnalysisScenario(withAbilities: false, tera: scenario.tera, opposingTera: type, opponent: target)
        let base = TeamReport.make(team: team, context: .init(scenario: disabled, targets: [target]), catalog: catalog)
        XCTAssertEqual(base.speeds[member.id]?.effective, 350)
        XCTAssertEqual(base.opponentSpeeds[target]?.effective, 350)
    }

    func testRequiredFormAndTransformation() throws {
        let set = PokemonSet(species: "Ogerpon", item: "Wellspring Mask", ability: "Water Absorb", moves: ["Ivy Cudgel"])
        let member = Member(set: set)
        let team = Team(members: [member])
        XCTAssertThrowsError(try TeraPreview.compare(team: team, choice: .init(memberID: member.id, type: .stellar), catalog: catalog))
        let choice = TeraChoice(memberID: member.id, type: .ordinary(.water))
        let result = try TeraPreview.compare(team: team, choice: choice, catalog: catalog)
        XCTAssertEqual(result.before[.water]?.effective, 0)
        XCTAssertEqual(result.after[.water]?.effective, 0.5)
        XCTAssertTrue(result.limitations.joined().contains("Embody Aspect"))
        let opponent = ThreatAnalyzer.report(team: Team(members: [.init(set: .init(species: "primarina", moves: ["surf"]))]),
                                             target: .set(set), scenario: .init(opposingTera: .ordinary(.water)),
                                             catalog: catalog)
        XCTAssertEqual(opponent.outgoing.first?.value["surf"]?.effective, 0.5)
    }
}
