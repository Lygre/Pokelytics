import XCTest
@testable import PokelyticsCore

final class EditCandidateTests: XCTestCase {
    private let goal = EditGoal(metric: .speed(270), desired: 3)

    func testProtectedMoveAndLockedSlot() throws {
        let c = try Catalog.bundled()
        var team = try faultLine(c)
        team.members[1].locked = true
        let dragon = team.members[2]
        let request = EditRequest(team: team, goal: goal, protected: [dragon.id: [.move(3), .item]])
        XCTAssertTrue(try EditCandidates.generate(for: team.members[1], request: request, catalog: c).isEmpty)
        let edits = try EditCandidates.generate(for: dragon, request: request, catalog: c)
        XCTAssertTrue(edits.allSatisfy { $0.proposed.moves[3] == "icespinner" && $0.proposed.item == dragon.set.item })
        XCTAssertTrue(edits.contains { $0.proposed.nature == "jolly" })
    }

    func testLocalVersusProven() throws {
        let c = try Catalog.bundled()
        var team = try faultLine(c)
        team.members[5].set.extraLines = ["Notes: carry"]
        let request = EditRequest(team: team, goal: goal)
        let edits = try EditCandidates.generate(for: team.members[5], request: request, catalog: c)
        XCTAssertTrue(edits.contains { $0.fields == [.ability] })
        XCTAssertTrue(edits.contains { $0.fields == [.item] })
        XCTAssertTrue(edits.allSatisfy { $0.exactTemplateID == nil && $0.proposed.extraLines == ["Notes: carry"] })
    }

    func testEmptyMoveSlot() throws {
        let c = try Catalog.bundled()
        var team = try faultLine(c)
        team.members[2].set.moves.removeLast()
        team.members[2].set.evs = Stats(hp: 252, atk: 252, spd: 4)
        let request = EditRequest(team: team, goal: goal)
        let edits = try EditCandidates.generate(for: team.members[2], request: request, catalog: c)
        XCTAssertTrue(edits.contains { $0.fields == [.move(3)] && $0.proposed.moves.last == "firepunch" })
        XCTAssertTrue(edits.contains { $0.fields == [.evs] && $0.proposed.evs.spe == 252 })
        XCTAssertTrue(edits.contains { $0.fields.contains(.evs) && $0.fields.contains(.move(3)) })
    }
}
