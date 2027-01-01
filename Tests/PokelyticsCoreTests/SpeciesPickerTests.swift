import Foundation
import XCTest
@testable import PokelyticsCore

final class SpeciesPickerTests: AnalysisTestCase {
    func testRegularTiersAndIndependentEligibilityFilter() {
        let regular = catalog.speciesChoices()
        let ids = Set(regular.map(\.id))
        XCTAssertEqual(ids.count, 455)
        XCTAssertEqual(ids, Set(catalog.species.values.filter(\.isRegularChoice).map(\.id)))
        XCTAssertTrue(["chansey", "porygon2", "bisharp", "scyther", "pikachuoriginal", "mausholdfour",
                       "dudunsparcethreesegment"].allSatisfy(ids.contains))
        let eligible = catalog.speciesChoices(includeAdditional: true)
        XCTAssertEqual(eligible.count, 842)
        XCTAssertEqual(Set(eligible.map(\.id)), Set(catalog.species.values.filter(\.eligible).map(\.id)))
        XCTAssertEqual(catalog.speciesChoices(eligibleOnly: false).count, 994)
        XCTAssertEqual(catalog.speciesChoices(eligibleOnly: false, includeAdditional: true).count, 1419)
        XCTAssertTrue(catalog.sets.allSatisfy { catalog.effectiveSpecies(for: $0.set)?.isRegularChoice == true })
    }

    func testSearchAndExplicitOpponents() throws {
        XCTAssertEqual(catalog.speciesChoices(matching: "Rotom-W").map(\.id), ["rotomwash"])
        XCTAssertTrue(catalog.speciesChoices(matching: "Mewtwo", includeAdditional: true).isEmpty)
        XCTAssertEqual(catalog.speciesChoices(matching: "Mewtwo", eligibleOnly: false).first?.eligible, false)
        for name in ["Ivysaur", "Bulbasaur", "Gastrodon-East", "Sawsbuck-Winter"] {
            let id = catalog.resolve(name)
            XCTAssertTrue(catalog.speciesChoices(matching: name).isEmpty, name)
            XCTAssertTrue(catalog.speciesChoices(matching: name, eligibleOnly: false).isEmpty, name)
            XCTAssertEqual(catalog.speciesChoices(matching: name, includeAdditional: true).map(\.id), [id])
            let paste = ImportPreview(text: name, mode: .newTeam, active: Team(), catalog: catalog)
            XCTAssertTrue(paste.canConfirm, name)
            let team = try JSONDecoder().decode(Team.self, from: JSONEncoder().encode(paste.proposed))
            XCTAssertEqual(ShowdownCodec.export(team, catalog: catalog), name)
            let opponent = try XCTUnwrap(OpponentPreview(text: name, catalog: catalog).target)
            XCTAssertEqual(opponent.knownSet(catalog: catalog), team.members.first?.set)
            let saved = try JSONDecoder().decode(ThreatTarget.self, from: JSONEncoder().encode(opponent))
            XCTAssertEqual(saved, opponent)
            XCTAssertFalse(opponent.typing(catalog: catalog).isEmpty)
            XCTAssertEqual(opponent.typing(catalog: catalog), ThreatTarget.species(id).typing(catalog: catalog))
        }
    }
}
