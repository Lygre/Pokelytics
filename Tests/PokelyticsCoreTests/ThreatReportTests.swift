import XCTest
@testable import PokelyticsCore

final class ThreatReportTests: XCTestCase {
    let catalog = AnalysisFixture.catalog

    func testCorviknightDistinctAttackers() throws {
        var team = try AnalysisFixture.faultLine()
        func report() -> ThreatReport {
            ThreatAnalyzer.report(team: team, target: .species("Corviknight"), catalog: catalog)
        }
        let reference = try MatchupReference.load()
        let before = report()
        XCTAssertEqual(team.members.filter { before.attackerIDs.contains($0.id) }.map(\.set.species), reference.actors["original"])
        XCTAssertEqual(before.attackerIDs, [team.members[4].id])
        XCTAssertEqual(before.outgoing[team.members[2].id]?["earthquake"]?.effective, 0)
        XCTAssertEqual(before.outgoing[team.members[2].id]?["icespinner"]?.effective, 1)
        team.members[2].set.moves[3] = "firepunch"
        team.members[5].set.moves[2] = "thunderbolt"
        let paired = report()
        XCTAssertEqual(team.members.filter { paired.attackerIDs.contains($0.id) }.map(\.set.species), reference.actors["paired"])
        team.members[4].set.moves[1] = "thunderbolt"
        XCTAssertEqual(report().attackerIDs, Set([2, 4, 5].map { team.members[$0].id }))
    }

    func testChangingTargetDropsSetOnlyFacts() throws {
        var team = try AnalysisFixture.faultLine()
        let set = PokemonSet(species: "rotomwash", ability: "Levitate", nature: "Timid",
                             evs: Stats(spe: 252), moves: ["Hydro Pump"])
        let member = team.members[1].id
        func check(_ target: ThreatTarget) -> ThreatReport {
            ThreatAnalyzer.report(team: team, target: target, catalog: catalog)
        }
        let known = check(.set(set))
        XCTAssertEqual(known.outgoing[member]?["earthquake"]?.effective, 0)
        XCTAssertEqual(known.outgoing[member]?["earthquake"]?.base, 2)
        XCTAssertEqual(known.incoming["hydropump"]?[member]?.effective, 2)
        let species = check(.species("rotomwash"))
        XCTAssertEqual(species.outgoing[member]?["earthquake"]?.effective, 2)
        XCTAssertNil(species.set)
        XCTAssertTrue(species.incoming.isEmpty)
        team.members[1].set = PokemonSet(species: "excadrill", ability: "Mold Breaker", moves: ["earthquake"])
        XCTAssertEqual(check(.set(set)).outgoing[member]?["earthquake"]?.effective, 2)
    }

    func testIncompleteThreatDoesNotInventResistance() throws {
        let team = try AnalysisFixture.faultLine()
        let report = ThreatAnalyzer.report(team: team, target: .species("???"), catalog: catalog)
        XCTAssertEqual(report.unknownIDs.count, 6)
        XCTAssertFalse(report.available)
        XCTAssertNil(report.outgoing[team.members[2].id]?["earthquake"]?.effective)
        XCTAssertNil(OpponentPreview(text: "Dragonite\n\nGengar", catalog: catalog).target)
        XCTAssertNil(OpponentPreview(text: "Dragonite\n- Mystery", catalog: catalog).target)
        XCTAssertNotNil(OpponentPreview(text: "Dragonite\n- Earthquake", catalog: catalog).target)
    }
}
