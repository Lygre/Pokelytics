import Foundation
import XCTest
@testable import PokelyticsCore

struct MatchupReference: Decodable {
    let revision: String
    let speeds, priority: [String: Int]
    let effects: [String: Double]
    let actors: [String: [String]]
    static func load() throws -> Self {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "matchup-references", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}

final class MatchupReferenceTests: XCTestCase {
    func testPinnedReferenceIdentity() throws {
        let fixture = try MatchupReference.load()
        XCTAssertEqual(fixture.revision, Catalog.pinnedRevision)
        XCTAssertEqual(fixture.actors["original"], ["dragapult"])
        XCTAssertEqual(fixture.actors["paired"], ["dragonite", "dragapult", "clefable"])
        XCTAssertEqual(fixture.actors["punch"]?.count, 2)
        XCTAssertEqual(fixture.actors["bolt"]?.count, 2)
        XCTAssertEqual(fixture.speeds["jollyFast"], 284)
        XCTAssertEqual(fixture.effects["freezeDry"], 4)
        XCTAssertEqual(fixture.priority["extremespeed"], 2)
    }
}
