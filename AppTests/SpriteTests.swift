import CoreGraphics
import PokelyticsCore
import XCTest
@testable import Pokelytics

final class SpriteTests: XCTestCase {
    // Compare decoded pixels in the same color space, independent of platform
    // image wrappers, row padding and encoded metadata.
    private func rgba(_ image: CGImage?) throws -> Data {
        let pixels = try XCTUnwrap(image)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8,
            bytesPerRow: pixels.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setBlendMode(.copy)
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
        return Data(bytes: try XCTUnwrap(context.data), count: context.bytesPerRow * context.height)
    }

    @MainActor
    func testEveryBundledFormDecodesInBothPalettes() async throws {
        let catalog = try Catalog.bundled()
        // A valid header can give an image dimensions even when its pixels fail to draw.
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let sample = try XCTUnwrap(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
                                             bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: format))
        let bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
        let rgba = try XCTUnwrap(sample.data).assumingMemoryBound(to: UInt8.self)
        for form in catalog.species.values {
            for shiny in [false, true] {
                for gender in ["M", "F"] {
                    var set = PokemonSet(species: form.id, shiny: shiny)
                    set.gender = gender
                    let image = await SpriteStore.shared.image(for: SpriteKey(form, set: set))
                    let label = "\(form.id), \(gender), shiny \(shiny)"
                    let pixels = try XCTUnwrap(image, label)
                    XCTAssertTrue((1...192).contains(pixels.width) && (1...192).contains(pixels.height), label)
                    sample.clear(bounds)
                    sample.draw(pixels, in: bounds)
                    XCTAssertTrue((0..<256).contains { rgba[4 * $0 + 3] > 0 }, label)
                }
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
        XCTAssertNotEqual(try rgba(mask), try rgba(unmasked))

        let pikachu = try XCTUnwrap(catalog.species["pikachu"])
        var variants = Set<Data>()
        for gender in ["M", "F"] {
            for shiny in [false, true] {
                let variant = PokemonSet(species: pikachu.id, gender: gender, shiny: shiny)
                let image = await SpriteStore.shared.image(for: SpriteKey(pikachu, set: variant))
                variants.insert(try rgba(image))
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
        XCTAssertEqual(try rgba(first), try rgba(second))
    }
}
