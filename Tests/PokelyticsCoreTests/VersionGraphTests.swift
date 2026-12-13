import PokelyticsCore
import XCTest

final class VersionGraphTests: XCTestCase {
    func testIdenticalReplayAndOutOfOrderParents() throws {
        let team = Team()
        let root = TeamVersion(team: team)
        let child = TeamVersion(team: team, parents: [root.id])
        var graph = VersionGraph()
        try graph.insert([child, child])
        XCTAssertEqual(graph.heads(for: team.id), [])
        try graph.insert([root])
        XCTAssertEqual(graph.heads(for: team.id), [child.id])
        XCTAssertEqual(graph.versions.count, 2)
        XCTAssertThrowsError(try graph.insert([TeamVersion(id: child.id, team: team)]))
        XCTAssertEqual(graph.heads(for: team.id), [child.id])
    }

    func testConflictingSiblingsAndTombstone() throws {
        let team = Team()
        let root = TeamVersion(team: team)
        let edit = TeamVersion(team: team, parents: [root.id])
        let deletion = TeamVersion(deleting: team.id, parents: [root.id])
        var graph = VersionGraph()
        try graph.insert([deletion, root])
        XCTAssertNil(graph.current(team.id)?.team)
        try graph.insert([root, edit])
        XCTAssertEqual(graph.heads(for: team.id), [edit.id, deletion.id])
        XCTAssertNil(graph.current(team.id))
    }
}
