import XCTest
@testable import PokelyticsCore

final class RoleEvidenceTests: XCTestCase {
    let catalog = AnalysisFixture.catalog

    func testExplicitRoles() throws {
        let positive: [(TeamRole, String)] = [
            (.pivot, "uturn"), (.priority, "suckerpunch"), (.speedControl, "thunderwave"),
            (.itemRemoval, "knockoff"), (.recovery, "recover"), (.teamHealing, "wish"),
            (.status, "willowisp"), (.setup, "dragondance"), (.disruption, "taunt"),
            (.terrainRemoval, "icespinner"), (.weather, "raindance"), (.terrain, "electricterrain"),
            (.courtChange, "courtchange")
        ]
        for (role, id) in positive {
            let set = PokemonSet(species: "clefable", moves: [id])
            let found = RoleEvidence.collect(set: set, catalog: catalog)
            XCTAssertEqual(found[role]?.first?.source, id)
            if role == .priority || role == .courtChange { XCTAssertNotNil(found[role]?.first?.condition) }
            if role == .courtChange { XCTAssertNil(found[.hazardRemoval]) }
            XCTAssertNil(RoleEvidence.collect(set: .init(species: "clefable", moves: ["moonblast"]), catalog: catalog)[role])
        }
        let drizzle = PokemonSet(species: "pelipper", ability: "Drizzle")
        XCTAssertEqual(RoleEvidence.collect(set: drizzle, catalog: catalog)[.weather]?.first?.source, "drizzle")
        let surge = PokemonSet(species: "rillaboom", ability: "Grassy Surge")
        XCTAssertTrue(RoleEvidence.collect(set: surge, catalog: catalog)[.terrain]?.first?.isAbility == true)
    }

    func testGroupMultipleMovesAndTrackDistribution() throws {
        var team = try AnalysisFixture.faultLine()
        team.members[1].set.moves[3] = "spikes"
        let report = TeamReport.make(team: team, context: .init(), catalog: catalog)
        XCTAssertEqual(report.roles[.hazards]?.count, 2)
        XCTAssertEqual(report.roles[.hazards]?[team.members[1].id]?.count, 2)
        XCTAssertEqual(report.attacks[team.members[4].id]?.special.count, 3)
        XCTAssertEqual(report.attacks[team.members[4].id]?.physical.count, 1)
    }
}
