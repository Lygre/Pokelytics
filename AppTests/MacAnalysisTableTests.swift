#if os(macOS)
import Foundation
import PokelyticsCore
import XCTest
@testable import Pokelytics

final class MacAnalysisTableTests: XCTestCase {
    func testCoverageSortPreservesTypesAndDistinguishesMovesFromAttackers() throws {
        let team = Team(members: [
            Member(set: .init(species: "irontreads", moves: ["earthquake", "bulldoze"])),
            Member(set: .init(species: "dragonite", moves: ["earthquake"]))
        ])
        let report = TeamReport.make(team: team, catalog: try Catalog.bundled())
        let rows = MacAnalysisRow.rows(for: report, sortedBy: [KeyPathComparator(\.attackers)])
        XCTAssertEqual(rows.count, PokeType.allCases.count)
        XCTAssertEqual(Set(rows.map(\.id)), Set(PokeType.allCases))
        XCTAssertEqual(rows.first?.attackers, 0)
        XCTAssertEqual(rows.last?.attackers, 2)
        let electric = try XCTUnwrap(rows.first { $0.id == .electric })
        XCTAssertEqual(electric.attackers, 2)
        XCTAssertEqual(electric.stabAttackers, 1)
        XCTAssertEqual(electric.moves, 3)
        let reversed = MacAnalysisRow.rows(for: report, sortedBy: [KeyPathComparator(\.moves, order: .reverse)])
        XCTAssertEqual(reversed.first?.moves, 3)
        XCTAssertEqual(reversed.first { $0.id == electric.id }?.attackers, electric.attackers)
    }

    func testWeaknessUsesActiveAbilitiesAndCountsFourfoldAsWeak() throws {
        let team = Team(members: [
            Member(set: .init(species: "rotomwash", ability: "levitate")),
            Member(set: .init(species: "dragonite"))
        ])
        let catalog = try Catalog.bundled()
        let active = TeamReport.make(team: team, catalog: catalog)
        let base = TeamReport.make(team: team, context: .init(scenario: .init(withAbilities: false)), catalog: catalog)
        let rows = MacAnalysisRow.rows(for: active, sortedBy: [KeyPathComparator(\.fourfold, order: .reverse)])
        let ice = try XCTUnwrap(rows.first)
        XCTAssertEqual(ice.id, .ice)
        XCTAssertEqual(ice.fourfold, 1)
        XCTAssertEqual(ice.weak, 1)
        XCTAssertEqual(ice.resistant, 1)
        let ground = try XCTUnwrap(rows.first { $0.id == .ground })
        XCTAssertEqual(ground.immune, 2)
        XCTAssertEqual(ground.weak, 0)
        let baseGround = try XCTUnwrap(MacAnalysisRow.rows(for: base, sortedBy: []).first { $0.id == ground.id })
        XCTAssertEqual(baseGround.immune, 1)
        XCTAssertEqual(baseGround.weak, 1)
    }
}
#endif
