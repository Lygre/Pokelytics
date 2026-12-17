import PokelyticsCore
import XCTest

final class LibraryMergeTests: XCTestCase {
    func testOfflineSiblingsConverge() throws {
        let team = Team()
        let root = TeamVersion(team: team)
        var changed = team
        changed.name = "Offline"
        let a = TeamVersion(team: changed, parents: [root.id], date: .distantPast)
        let b = TeamVersion(team: team, parents: [root.id], date: .distantFuture)
        let left = try LibraryMerge.reduce(local: LibraryState(), incoming: [.version(root), .version(a), .version(b)])
        let right = try LibraryMerge.reduce(local: LibraryState(), incoming: [.version(b), .version(a), .version(root)])
        XCTAssertEqual(left.state, right.state)
        XCTAssertEqual(left.state.graph.heads(for: team.id), [a.id, b.id])
        XCTAssertNil(left.state.graph.current(team.id))
    }

    func testDeleteAgainstEdit() throws {
        let team = Team()
        let root = TeamVersion(team: team)
        let deletion = TeamVersion(deleting: team.id, parents: [root.id])
        let edit = TeamVersion(team: team, parents: [root.id])
        let merged = try LibraryMerge.reduce(local: LibraryState(), incoming: [.version(deletion), .version(edit), .version(root)])
        XCTAssertEqual(merged.state.graph.heads(for: team.id), [deletion.id, edit.id])
    }

    func testConcurrentResolution() throws {
        let team = Team()
        let a = TeamVersion(team: team), b = TeamVersion(team: team)
        let x = TeamVersion(team: team, parents: [a.id, b.id], operation: .resolved)
        let y = TeamVersion(team: team, parents: [b.id, a.id], operation: .resolved)
        let resolved = try LibraryMerge.reduce(local: LibraryState(), incoming: [x, a, y, b].map(SyncRecord.version))
        XCTAssertEqual(resolved.state.graph.heads(for: team.id), [x.id, y.id])
    }

    func testDuplicateAndOutOfOrderBatches() throws {
        let team = Team()
        let root = TeamVersion(team: team)
        let edit = TeamVersion(team: team, parents: [root.id])
        let first = try LibraryMerge.reduce(local: LibraryState(), incoming: [.version(edit), .version(edit)])
        XCTAssertTrue(first.state.graph.heads(for: team.id).isEmpty)
        let second = try LibraryMerge.reduce(local: first.state, incoming: [.version(root), .version(edit)])
        XCTAssertEqual(second.state.graph.heads(for: team.id), [edit.id])
        XCTAssertThrowsError(try LibraryMerge.reduce(local: second.state, incoming: [.version(.init(id: root.id, team: Team()))]))
        XCTAssertThrowsError(try LibraryMerge.reduce(local: second.state, incoming: [.version(.init(team: Team(), parents: [root.id]))]))
        let id = UUID()
        XCTAssertThrowsError(try LibraryMerge.reduce(local: second.state, incoming: [.version(.init(id: id, team: team, parents: [id]))]))
    }
}
