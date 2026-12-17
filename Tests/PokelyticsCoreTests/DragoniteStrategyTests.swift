import XCTest
@testable import PokelyticsCore

final class DragoniteStrategyTests: XCTestCase {
    func testDistinctCoresUseExactVerifiedBuildsAndLeaveTwoSlots() throws {
        let catalog = try Catalog.bundled()
        var partners = Set<Int>()
        for strategy in DragoniteStrategy.allCases {
            let records = try strategy.resolve(in: catalog)
            XCTAssertEqual(records.count, 4)
            XCTAssertEqual(records.map(\.id), strategy.buildIDs)
            for record in records {
                XCTAssertTrue(record.validated)
                XCTAssertEqual(catalog.sets.first { $0.id == record.id }, record)
            }
            let favorite = try XCTUnwrap(records.first?.set)
            XCTAssertEqual(favorite.species, "dragonite")
            XCTAssertEqual(favorite.ability, "multiscale")
            for partner in records.dropFirst() {
                let species = try XCTUnwrap(catalog.effectiveSpecies(for: partner.set))
                XCTAssertTrue(partners.insert(species.num).inserted)
            }
            let moves = Set(records.dropFirst().flatMap(\.set.moves))
            switch strategy {
            case .dance:
                XCTAssertTrue(favorite.moves.contains("dragondance"))
                XCTAssertTrue(moves.isSuperset(of: ["reflect", "lightscreen", "partingshot"]))
            case .band:
                XCTAssertEqual(favorite.item, "choiceband")
                XCTAssertTrue(favorite.moves.contains("extremespeed"))
                XCTAssertTrue(moves.isSuperset(of: ["futuresight", "chillyreception", "flipturn", "rapidspin"]))
            case .encore:
                XCTAssertTrue(favorite.moves.contains("encore"))
                XCTAssertTrue(moves.isSuperset(of: ["swordsdance", "stealthrock", "voltswitch"]))
                XCTAssertFalse(moves.contains("rapidspin"))
            }
        }
    }

    func testCoreRejectsMissingUnverifiedChangedSpeciesAndInvalidBuilds() throws {
        let catalog = try Catalog.bundled()
        let strategy = DragoniteStrategy.dance
        let records = try strategy.resolve(in: catalog)
        let first = try XCTUnwrap(records.first)
        func check(_ replacement: PokemonSet?, validated: Bool = true) {
            var altered = Array(records.dropFirst())
            if let replacement {
                altered.append(CatalogSet(id: first.id, purpose: first.purpose, set: replacement, validated: validated))
            }
            let updated = Catalog(revision: "updated", species: catalog.species, moves: catalog.moves,
                                  items: catalog.items, abilities: catalog.abilities, natures: catalog.natures,
                                  sets: altered, learnsets: catalog.learnsets, aliases: catalog.aliases)
            XCTAssertThrowsError(try strategy.resolve(in: updated))
        }
        check(nil)
        check(first.set, validated: false)
        check(try XCTUnwrap(catalog.sets.first { $0.id == "primarina-pivot" }?.set))
        var invalid = first.set
        invalid.moves = []
        check(invalid)
    }
}
