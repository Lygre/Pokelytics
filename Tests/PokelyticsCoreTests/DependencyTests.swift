import XCTest
@testable import PokelyticsCore

final class DependencyTests: XCTestCase {
    let catalog = AnalysisFixture.catalog

    func testContextKeepsFirstDistinctPins() {
        let opponent = ThreatTarget.species("corviknight")
        XCTAssertEqual(AnalysisContext(targets: [opponent]).targets, [opponent])
        let all = [opponent, opponent] + ThreatTarget.typeCombinations
        XCTAssertEqual(AnalysisContext(targets: all).targets, [opponent] + ThreatTarget.typeCombinations.prefix(5))
    }

    func testSoleRemovalVersusDuplicateRocks() throws {
        let team = try AnalysisFixture.faultLine()
        let benched = team.members[1].id
        let result = DependencyAnalyzer.bench(benched, in: team, context: .init(benchmark: 300), catalog: catalog)
        let role = try XCTUnwrap(result.losses.first { $0.intent == .role(.hazardRemoval) })
        XCTAssertTrue(role.lastProvider)
        XCTAssertEqual(role.original, [benched])
        let rocks = try XCTUnwrap(result.losses.first { $0.intent == .role(.hazards) })
        XCTAssertEqual(rocks.remaining, [team.members[5].id])
        XCTAssertFalse(rocks.lastProvider)
        XCTAssertEqual(result.after.earlier, [team.members[4].id])
        XCTAssertTrue(result.losses.contains { $0.intent == .speed(300) })
    }

    func testTrioLosesGroundImmunity() throws {
        var team = try AnalysisFixture.faultLine()
        team.members = Array(team.members.prefix(3))
        let result = DependencyAnalyzer.bench(team.members[2].id, in: team, context: .init(), catalog: catalog)
        XCTAssertEqual(result.after.defense[.ground]?.weak, 2)
        XCTAssertEqual(result.after.defense[.ground]?.immune, 0)
        XCTAssertTrue(result.losses.contains { $0.intent == .resistance(.ground) && $0.lastProvider })
    }

    func testBenchDoesNotMutate() throws {
        let team = try AnalysisFixture.faultLine()
        let original = team
        let id = team.members[4].id
        let context = AnalysisContext(scenario: .init(tera: .init(memberID: id, type: .ordinary(.ghost))),
                                      targets: [.species("corviknight")])
        let result = DependencyAnalyzer.bench(id, in: team, context: context, catalog: catalog)
        XCTAssertEqual(team, original)
        XCTAssertTrue(result.removedOverrides)
        XCTAssertNil(result.after.context.scenario.tera)
        XCTAssertTrue(result.losses.contains { $0.intent == .attackers(.species("corviknight")) && $0.lastProvider })
        let single = Team(members: [Member(set: .init(species: "missing"))])
        let empty = DependencyAnalyzer.bench(single.members[0].id, in: single, context: .init(), catalog: catalog)
        XCTAssertTrue(empty.after.base.names.isEmpty)
        XCTAssertTrue(empty.losses.isEmpty)
    }

    func testUnknownsAndAbilities() throws {
        let member = Member(set: .init(species: "rotomwash", ability: "levitate", moves: ["surf"]))
        let team = Team(members: [member])
        let report = TeamReport.make(team: team, context: .init(), catalog: catalog)
        XCTAssertEqual(report.base.defense[.ground]?.weak, 1)
        XCTAssertEqual(report.defense[.ground]?.immune, 1)
        XCTAssertEqual(report.hits[.ground]?[member.id]?.ability, "levitate")
        let base = TeamReport.make(team: team, context: .init(scenario: .init(withAbilities: false)), catalog: catalog)
        XCTAssertEqual(base.defense[.ground]?.weak, 1)
        let missing = TeamReport.make(team: team, context: .init(targets: [.template("removed")]), catalog: catalog)
        XCTAssertFalse(missing.canSearch)
    }
}
