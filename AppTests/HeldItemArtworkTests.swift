import PokelyticsCore
import UIKit
import XCTest
@testable import Pokelytics

final class HeldItemArtworkTests: XCTestCase {
    @MainActor
    func testEveryItemHasVisiblePixelsIncludingRestrictedItems() throws {
        let catalog = try Catalog.bundled()
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let sample = try XCTUnwrap(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
                                             bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: format))
        let bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
        let rgba = try XCTUnwrap(sample.data).assumingMemoryBound(to: UInt8.self)
        for item in catalog.items.values {
            XCTAssertEqual(catalog.heldItem(item.id)?.id, item.id)
            let pixels = try XCTUnwrap(HeldItemArtwork.image(for: item.id)?.cgImage, item.name)
            sample.clear(bounds)
            sample.draw(pixels, in: bounds)
            XCTAssertTrue((0..<1024).contains { rgba[$0 * 4 + 3] > 100 }, item.name)
            XCTAssertTrue((0..<1024).contains { rgba[$0 * 4 + 3] == 0 }, item.name)
        }
        XCTAssertEqual(catalog.heldItem("Heavy-Duty Boots")?.id, "heavydutyboots")
        XCTAssertNil(catalog.heldItem(nil))
        XCTAssertNil(catalog.heldItem("missing-item"))
        XCTAssertNil(HeldItemArtwork.image(for: "missing-item"))
    }
}
