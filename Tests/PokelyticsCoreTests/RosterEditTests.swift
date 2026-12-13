import XCTest
@testable import PokelyticsCore

func faultLine(_ catalog: Catalog) throws -> Team {
    let ids = ["kingambit-endgame", "irontreads-support", "dragonite-dance", "primarina-pivot", "dragapult-specs", "clefable-rocks"]
    return Team(name: "Fault Line", catalogRevision: catalog.revision, members: try ids.map { id in
        Member(set: try XCTUnwrap(catalog.sets.first { $0.id == id }).set)
    })
}

final class RosterEditTests: XCTestCase {
    func testPreserveImportAndIdentity() throws {
        let c = try Catalog.bundled()
        var m = try faultLine(c).members[2]
        m.set.extraLines = ["Special note: Imported"]
        m.set.explicitIVStats = [.atk]
        m.set.nickname = "Scout"
        var proposed = m.set
        proposed.moves[3] = "firepunch"
        let edit = try XCTUnwrap(MemberEdit(member: m, proposed: proposed, catalog: c))
        XCTAssertEqual(edit.memberID, m.id)
        XCTAssertEqual(edit.fields, [.move(3)])
        XCTAssertEqual(edit.proposed.extraLines, m.set.extraLines)
        proposed.extraLines = []
        XCTAssertNil(MemberEdit(member: m, proposed: proposed, catalog: c))
    }

    func testRejectStartingFormChanges() throws {
        let c = try Catalog.bundled()
        let m = Member(set: PokemonSet(species: "ogerpon", ability: "defiant", nature: "jolly",
                                       evs: Stats(atk: 252, spe: 252), moves: ["ivycudgel"]))
        var proposed = m.set
        proposed.item = "wellspringmask"
        proposed.ability = "waterabsorb"
        XCTAssertNotEqual(c.effectiveSpecies(for: m.set), c.effectiveSpecies(for: proposed))
        XCTAssertNil(MemberEdit(member: m, proposed: proposed, catalog: c))
    }
}
