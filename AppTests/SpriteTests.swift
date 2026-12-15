import PokelyticsCore
import UIKit
import XCTest
@testable import Pokelytics

final class SpriteTests: XCTestCase {
    @MainActor
    func testEveryBundledFormDecodesInBothPalettes() async throws {
        let catalog = try Catalog.bundled()
        for form in catalog.species.values {
            for shiny in [false, true] {
                let set = PokemonSet(species: form.id, shiny: shiny)
                let image = await SpriteStore.shared.image(for: SpriteKey(form, set: set))
                let size = try XCTUnwrap(image?.cgImage, "\(form.id), shiny \(shiny)")
                XCTAssertTrue((1...192).contains(size.width) && (1...192).contains(size.height), form.id)
            }
        }
    }

    @MainActor
    func testDistinctFormsAndVariantsResolveWithoutChangingTheSet() async throws {
        let catalog = try Catalog.bundled()
        let set = PokemonSet(species: "ogerpon", item: "wellspringmask")
        let form = try XCTUnwrap(catalog.effectiveSpecies(for: set))
        let key = SpriteKey(form, set: set)
        XCTAssertEqual(key.id, "ogerponwellspring")
        XCTAssertEqual(set.species, "ogerpon")
        let mask = await SpriteStore.shared.image(for: key)
        let base = try XCTUnwrap(catalog.species["ogerpon"])
        let unmasked = await SpriteStore.shared.image(for: SpriteKey(base))
        XCTAssertNotEqual(mask?.pngData(), unmasked?.pngData())

        let pikachu = try XCTUnwrap(catalog.species["pikachu"])
        var variants = Set<Data>()
        for gender in ["M", "F"] {
            for shiny in [false, true] {
                let variant = PokemonSet(species: pikachu.id, gender: gender, shiny: shiny)
                let image = await SpriteStore.shared.image(for: SpriteKey(pikachu, set: variant))
                variants.insert(try XCTUnwrap(image?.pngData()))
            }
        }
        XCTAssertEqual(variants.count, 4)
        // A species without a separate female image keeps its shiny palette.
        let dragon = try XCTUnwrap(catalog.species["dragonite"])
        let shiny = PokemonSet(species: dragon.id, shiny: true)
        var female = shiny
        female.gender = "F"
        let first = await SpriteStore.shared.image(for: SpriteKey(dragon, set: shiny))
        let second = await SpriteStore.shared.image(for: SpriteKey(dragon, set: female))
        XCTAssertEqual(try XCTUnwrap(first?.pngData()), second?.pngData())
    }
}
