import PokelyticsCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import XCTest
@testable import Pokelytics

final class TypeArtworkTests: XCTestCase {
    @MainActor
    func testEveryTypeAndStellarHaveDistinctBundledIcons() throws {
        let kinds = PokeType.allCases.map(TeraKind.ordinary) + [.stellar]
        var images = Set<Data>()
        for kind in kinds {
            // Menus use images at their intrinsic size without SwiftUI's frame modifiers.
            #if os(macOS)
            let image = try XCTUnwrap(NSImage(named: kind.typeAssetName), kind.label)
            XCTAssertFalse(image.isTemplate, kind.label)
            let pixels = try XCTUnwrap(image.tiffRepresentation, kind.label)
            #else
            let image = try XCTUnwrap(UIImage(named: kind.typeAssetName), kind.label)
            XCTAssertEqual(image.renderingMode, .alwaysOriginal, kind.label)
            let pixels = try XCTUnwrap(image.pngData(), kind.label)
            #endif
            XCTAssertEqual(image.size, CGSize(width: 20, height: 20), kind.label)
            XCTAssertTrue(images.insert(pixels).inserted, "Duplicate artwork for \(kind.label)")
        }
        XCTAssertEqual(Set(PokeType.allCases.map(\.artColor)).count, PokeType.allCases.count)
    }
}
