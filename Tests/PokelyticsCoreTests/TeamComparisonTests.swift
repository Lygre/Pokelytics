import PokelyticsCore
import XCTest

final class TeamComparisonTests: XCTestCase {
    func testReorderVersusReplacement() throws {
        let left = Team(members: [Member(set: .init(species: "gliscor")), Member(set: .init(species: "dragonite"))])
        var right = left
        right.members.reverse()
        right.members[1].set.moves = ["toxic", "protect"]
        let catalog = try Catalog.bundled()
        let result = TeamComparison.diff(left, right, context: .init(), catalog: catalog)
        XCTAssertEqual(result.members.map(\.kind), [.reordered, .reordered])
        XCTAssertTrue(result.members[0].changes.contains { $0.name == "Moves" })
        right.members[0] = Member(set: .init(species: "clefable"))
        let replaced = TeamComparison.diff(left, right, context: .init(), catalog: catalog)
        XCTAssertEqual(replaced.members.map(\.kind), [.reordered, .removed, .added])
    }

    func testIndependentCopyMatchesByForm() throws {
        let data = try Catalog.bundled()
        let left = Team(members: [Member(set: .init(species: "gliscor", moves: ["toxic", "protect"]))])
        var right = left.independentCopy()
        right.members[0].set.moves.reverse()
        right.members[0].set.explicitLevel = true
        right.members[0].locked = true
        let result = TeamComparison.diff(left, right, context: .init(), catalog: data)
        XCTAssertEqual(result.members.map(\.kind), [.changed])
        XCTAssertEqual(result.members.first?.matchedByForm, true)
        XCTAssertTrue(result.members[0].changes.contains { $0.name == "Moves" })
        XCTAssertTrue(result.members[0].changes.contains { $0.name == "Locked" })
        XCTAssertTrue(result.members[0].changes.contains { $0.name == "Explicit level" })
    }

    func testAmbiguousFormsStayUnmatched() throws {
        let left = Team(members: [Member(set: .init(species: "gliscor")), Member(set: .init(species: "gliscor"))])
        let right = left.independentCopy()
        let result = TeamComparison.diff(left, right, context: .init(), catalog: try Catalog.bundled())
        XCTAssertEqual(result.members.map(\.kind), [.removed, .removed, .added, .added])
        XCTAssertTrue(result.members.allSatisfy(\.ambiguous))
    }
}
