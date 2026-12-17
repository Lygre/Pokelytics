import XCTest
@testable import PokelyticsCore

final class DragoniteStrategyTests: XCTestCase {
    func testThreeOrderedCoresAndFinishes() throws {
        let catalog = try Catalog.bundled()
        let expected: [[String]] = [
            ["dragonite-dance", "primarina-pivot", "kingambit-endgame", "dragapult-specs", "greattusk-offensive", "clefable-rocks"],
            ["dragonite-band", "slowkinggalar-pivot", "meowscarada-scarf", "gholdengo-setup", "irontreads-support", "rotomwash-pivot"],
            ["dragonite-encore", "gholdengo-setup", "samurotthisui-lead", "ironvaliant-mixed", "heatran-trap", "greattusk-offensive"]
        ]
        XCTAssertEqual(DragoniteStrategy.allCases.count, expected.count)
        for (strategy, ids) in zip(DragoniteStrategy.allCases, expected) {
            let builds = try strategy.resolve(in: catalog)
            XCTAssertEqual(builds.map(\.id), ids)
            XCTAssertEqual(Set(builds.compactMap { catalog.effectiveSpecies(for: $0.set)?.num }).count, 6)
            XCTAssertTrue(builds.allSatisfy(\.validated))
            let moves = Set(builds.flatMap(\.set.moves))
            switch strategy {
            case .dance:
                XCTAssertTrue(moves.isSuperset(of: ["flipturn", "dragondance", "extremespeed", "kowtowcleave"]))
                XCTAssertFalse(builds[0].set.moves.contains("roost"))
            case .band:
                XCTAssertEqual(builds[0].set.item, "choiceband")
                XCTAssertTrue(moves.isSuperset(of: ["chillyreception", "uturn", "rapidspin", "stealthrock"]))
            case .encore:
                XCTAssertTrue(moves.isSuperset(of: ["encore", "nastyplot", "ceaselessedge", "stealthrock"]))
                XCTAssertEqual(builds[0].set.moves.filter { catalog.moves[$0]?.category != .status }, ["earthquake"])
            }
        }
    }

    func testMissingQuarantinedOrInconsistentPartnerSuppressesOnlyAffectedExample() throws {
        let catalog = try Catalog.bundled()
        let pivot = try XCTUnwrap(catalog.sets.first { $0.id == "primarina-pivot" })
        func check(_ replacement: PokemonSet?, validated: Bool = true) throws {
            var altered = catalog.sets.filter { $0.id != pivot.id }
            if let replacement {
                altered.append(CatalogSet(id: pivot.id, purpose: pivot.purpose, set: replacement, validated: validated))
            }
            let updated = Catalog(revision: "updated", species: catalog.species, moves: catalog.moves,
                                  items: catalog.items, abilities: catalog.abilities, natures: catalog.natures,
                                  sets: altered, learnsets: catalog.learnsets, aliases: catalog.aliases)
            XCTAssertThrowsError(try DragoniteStrategy.dance.resolve(in: updated))
            XCTAssertNoThrow(try DragoniteStrategy.band.resolve(in: updated))
            XCTAssertNoThrow(try DragoniteStrategy.encore.resolve(in: updated))
        }
        try check(nil)
        try check(pivot.set, validated: false)
        var changed = pivot.set
        changed.moves.removeAll { $0 == "flipturn" }
        try check(changed)
    }
}
