import Foundation
import XCTest
@testable import PokelyticsCore

class AnalysisTestCase: XCTestCase {
    private static let loaded = Result { try Catalog.bundled() }
    private(set) var catalog = Catalog(revision: "unloaded")

    override func setUpWithError() throws {
        try super.setUpWithError()
        catalog = try Self.loaded.get()
    }

    func faultLine() throws -> Team {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/ground-six.txt")
        let preview = ImportPreview(text: try String(contentsOf: file, encoding: .utf8), mode: .newTeam,
                                    active: Team(), catalog: catalog)
        return try XCTUnwrap(preview.canConfirm && preview.proposed.members.count == 6 ? preview.proposed : nil)
    }
}

final class MatchupResolverTests: AnalysisTestCase {
    func testEveryPairAndExceptionalMove() throws {
        let all = ThreatTarget.typeCombinations
        XCTAssertEqual(all.count, 171)
        XCTAssertEqual(Set(all).count, 171)
        for pair in all {
            guard case .types(let types) = pair else { return XCTFail() }
            XCTAssertEqual(pair, .types(types.reversed()))
            for type in PokeType.allCases {
                let hit = MatchupResolver.resolve(attack: AttackInput(type: type),
                                                  defender: DefenderInput(types: types), catalog: catalog)
                XCTAssertEqual(hit.effective, type.effectiveness(against: types))
            }
        }
        func hit(_ move: String, _ types: [PokeType]) -> Double? {
            MatchupResolver.resolve(attack: AttackInput(move: move),
                                    defender: DefenderInput(types: types), catalog: catalog).effective
        }
        let effects = try MatchupReference.load().effects
        XCTAssertEqual(hit("Freeze-Dry", [.water, .ground]), effects["freezeDry"])
        XCTAssertEqual(hit("Flying Press", [.ghost]), effects["flyingPress"])
        for move in ["Tera Blast", "Seismic Toss", "Swords Dance", "Fissure", "unknown"] {
            XCTAssertNil(hit(move, [.normal]), move)
        }
        XCTAssertNil(hit("Earthquake", []))
    }

    func testAbilitiesAndBypass() {
        let immunities: [PokeType: [String]] = [
            .ground: ["levitate", "eartheater"], .fire: ["flashfire", "wellbakedbody"],
            .water: ["waterabsorb", "stormdrain", "dryskin"],
            .electric: ["voltabsorb", "motordrive", "lightningrod"], .grass: ["sapsipper"]
        ]
        for (type, abilities) in immunities {
            for source in abilities {
                let defender = DefenderInput(types: [.normal], ability: source)
                let hit = MatchupResolver.resolve(attack: AttackInput(type: type), defender: defender, catalog: catalog)
                XCTAssertEqual(hit.ability, source)
                XCTAssertEqual(hit.base, 1)
                XCTAssertEqual(hit.effective, 0)
                for bypass in ["Mold Breaker", "Teravolt", "Turboblaze"] {
                    let result = MatchupResolver.resolve(attack: AttackInput(type: type, ability: bypass),
                                                         defender: defender, catalog: catalog)
                    XCTAssertEqual(result.effective, 1)
                    XCTAssertEqual(result.bypass, catalog.resolve(bypass))
                }
            }
        }
        for bypass in ["Scrappy", "Mind's Eye"] {
            for type in [PokeType.fighting, .normal] {
                let attack = AttackInput(type: type, ability: bypass)
                let hit = MatchupResolver.resolve(attack: attack, defender: DefenderInput(types: [.ghost, .rock]), catalog: catalog)
                XCTAssertEqual(hit.base, 0)
                XCTAssertEqual(hit.effective, type.effectiveness(against: .rock))
            }
        }
        let attack = AttackInput(type: .ground, ability: "Mold Breaker")
        let hit = MatchupResolver.resolve(attack: attack, defender: DefenderInput(types: [.flying], ability: "Levitate"), catalog: catalog)
        XCTAssertEqual(hit.effective, 0)
    }
}
