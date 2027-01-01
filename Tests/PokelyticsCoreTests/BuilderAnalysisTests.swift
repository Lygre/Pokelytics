import Foundation
import XCTest
@testable import PokelyticsCore

final class BuilderAnalysisTests: AnalysisTestCase {
    private struct Reference: Decodable {
        let coverage, speeds: [String: Int]
        let weakness: [String: String]
        let providers: [String: [String]]
        let corviknight: [String]
    }

    func testAllRosterSizesAndEditsAgainstShowdown() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("SharedUITests/BuilderReferences.json"))
        let expectations = try JSONDecoder().decode([String: Reference].self, from: data)
        let original = try faultLine()
        let target = ThreatTarget.species("corviknight")

        func check(_ team: Team, _ caseName: String) throws {
            let expected = try XCTUnwrap(expectations[caseName])
            let report = TeamReport.make(team: team, context: .init(targets: [target]), catalog: catalog)
            for type in PokeType.allCases {
                let id = type.rawValue
                XCTAssertEqual(report.base.offense[type]?.count, expected.coverage[id], "\(caseName) attacks \(id)")
                let row = try XCTUnwrap(report.defense[type])
                let summary = [(row.weak, "weak"), (row.resistant, "resistant"), (row.immune, "immune"), (row.neutral, "neutral")]
                    .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
                XCTAssertEqual(summary, expected.weakness[id], "\(caseName) defends \(id)")
            }
            for role in UtilityRole.allCases {
                let providers = team.members.filter { report.base.roles[role]?[$0.id] != nil }
                XCTAssertEqual(providers.map(\.set.species), expected.providers[role.rawValue], "\(caseName) \(role)")
            }
            for member in team.members {
                XCTAssertEqual(try XCTUnwrap(report.speeds[member.id]?.effective), expected.speeds[member.set.species],
                               "\(caseName) \(member.set.species)")
            }
            let threat = try XCTUnwrap(report.threats[target])
            XCTAssertEqual(team.members.filter { threat.attackerIDs.contains($0.id) }.map(\.set.species), expected.corviknight, caseName)
        }

        for size in 1...6 {
            var team = original
            team.members = Array(team.members.prefix(size))
            try check(team, "size\(size)")
            team.members[0].set.moves[2] = "brickbreak"
            try check(team, "edit\(size)")
        }
        var swapped = original
        swapped.members[0].set = try XCTUnwrap(catalog.sets.first { $0.id == "rillaboom-band" }?.set)
        try check(swapped, "swap")
        var edited = original
        edited.members[2].set.moves[3] = "firepunch"
        edited.members[5].set.moves[2] = "thunderbolt"
        try check(edited, "paired")
        var dragon = original
        dragon.members[2].set.evs = Stats(hp: 252, atk: 252, spd: 4)
        try check(dragon, "bulky")
        dragon.members[2].set = original.members[2].set
        dragon.members[2].set.nature = "jolly"
        try check(dragon, "fast")
    }
}
