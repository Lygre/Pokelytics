import XCTest
@testable import PokelyticsCore

enum AnalysisFixture {
    static let catalog = try! Catalog.bundled()
    static func faultLine() throws -> Team {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/ground-six.txt")
        let preview = ImportPreview(text: try String(contentsOf: file, encoding: .utf8), mode: .newTeam,
                                    active: Team(), catalog: catalog)
        XCTAssertTrue(preview.canConfirm)
        return preview.proposed
    }
}

final class MatchupResolverTests: XCTestCase {
    let catalog = AnalysisFixture.catalog
    func testEveryPairAndExceptionalMove() {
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
        XCTAssertEqual(hit("Freeze-Dry", [.water, .ground]), 4)
        XCTAssertEqual(hit("Flying Press", [.ghost]), 0)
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
