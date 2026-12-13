import XCTest
@testable import PokelyticsCore

/// Compare the production limits with a full cross product of fourth-move
/// choices. The fixed roles and first three slots leave every member needing
/// to contribute a new super-effective hit against Corviknight.
@MainActor
final class BoundedSearchTests: XCTestCase {
    func testEqualScoresOrderShorterCanonicalMoveBeforeItsExtension() async throws {
        let catalog = try Catalog.bundled()
        let treads = try faultLine(catalog).members[1]
        let team = Team(catalogRevision: catalog.revision, members: [treads])
        let request = EditRequest(team: team, goal: .init(metric: .attackers(.species("corviknight")), desired: 1),
                                  protected: [treads.id: EditField.all.subtracting([.move(3)])],
                                  allowed: [.move], movePool: [treads.id: ["thunderfang", "thunder"]])
        let report = try await EditSearch.quick(request, catalog: catalog)
        XCTAssertFalse(report.limited)
        XCTAssertEqual(Set(report.results.map(\.score.quarterPoints)).count, 1)
        XCTAssertEqual(report.results.map { $0.after.team.members[0].set.moves[3] }, ["thunder", "thunderfang"])
    }

    func testBoundedResultsAgainstExactFourthMovePools() async throws {
        let catalog = try Catalog.bundled()
        let sample = try faultLine(catalog)
        let clefable = sample.members[5], dragon = sample.members[2], treads = sample.members[1]
        let fairyMoves = ["thunderbolt", "firepunch", "flamethrower", "chargebeam", "icebeam",
                          "calmmind", "healingwish", "focusblast", "encore", "lightscreen",
                          "psychic", "shadowball", "protect"]
        let dragonMoves = ["thunderpunch", "firepunch", "flamethrower", "roost", "tailwind",
                           "encore", "dragonclaw", "icepunch", "hurricane", "brickbreak",
                           "dracometeor", "icebeam", "aquajet"]
        let steelMoves = ["voltswitch", "wildcharge", "thunderfang", "thunder", "bodypress",
                          "earthpower", "flashcannon", "gyroball", "icefang", "icespinner",
                          "ironhead", "megahorn", "rockslide", "sandstorm", "stoneedge",
                          "supercellslam", "rest", "protect", "irondefense", "electroball",
                          "electricterrain", "bodyslam", "bulldoze", "heavyslam", "rocktomb"]
        // Each pair exceeds the 12-choice shortlist. The first two trios exceed
        // the 64-roster beam. The third exceeds the 24-build member limit.
        let cases: [[(Member, [String])]] = [
            [(clefable, fairyMoves), (dragon, ["firepunch", "thunderpunch", "stoneedge"])],
            [(dragon, dragonMoves), (treads, ["voltswitch", "wildcharge", "ironhead"])],
            [(treads, steelMoves), (clefable, ["thunderbolt", "firepunch", "icebeam"])],
            [(clefable, fairyMoves), (dragon, ["firepunch", "heatwave", "roost", "icepunch"]),
             (treads, ["voltswitch", "wildcharge"])],
            [(clefable, ["thunderbolt", "fireblast", "knockoff", "healingwish"]), (dragon, dragonMoves),
             (treads, ["thunderfang", "voltswitch"])],
            [(clefable, ["chargebeam", "thunderpunch"]), (dragon, ["flamethrower", "thunder"]),
             (treads, steelMoves)]
        ]

        var best = 0, missedGoals = 0, matched = 0, available = 0
        for (index, pool) in cases.enumerated() {
            let team = Team(catalogRevision: catalog.revision, members: pool.map(\.0))
            let exact = EditSearchOracle.combinations(team: team, catalog: catalog,
                                                      moves: pool.map(\.1), threshold: pool.count)
            let winner = try XCTUnwrap(exact.first)
            let request = EditRequest(team: team, goal: .init(metric: .attackers(.species("corviknight")), desired: pool.count),
                constraints: [.init(metric: .role(.hazards), desired: 1)],
                protected: Dictionary(uniqueKeysWithValues: pool.map { ($0.0.id, EditField.all.subtracting([.move(3)])) }),
                allowed: [.move], movePool: Dictionary(uniqueKeysWithValues: pool.map { ($0.0.id, Set($0.1)) }))
            let report: EditReport
            if pool.count == 2 { report = try await EditSearch.quick(request, catalog: catalog) }
            else { report = try await DeepEditSearch.run(request, catalog: catalog) }
            let name = "Pool \(index + 1)"
            XCTAssertEqual(report.progress.generated, pool.reduce(0) { $0 + $1.1.count }, name)
            XCTAssertTrue(report.limited, name)
            if report.results.isEmpty { missedGoals += 1 }
            if report.results.first?.after.team == winner.0 { best += 1 }
            let top = exact.prefix(5)
            matched += top.filter { candidate in report.results.contains { $0.after.team == candidate.0 } }.count
            available += top.count
            XCTAssertEqual(report.results.map { $0.after.team.members.map { $0.set.moves[3] } },
                           top.map { $0.0.members.map { $0.set.moves[3] } }, name)
            for plan in report.results {
                let actual = try EditSearch.proposedTeam(for: plan, current: request, team: team, catalog: catalog)
                let reference = try XCTUnwrap(exact.first { $0.0 == actual }, name)
                let score = TeamScorer.compare(before: TeamAnalyzer.analyze(team, catalog: catalog),
                                               after: TeamAnalyzer.analyze(reference.0, catalog: catalog))
                XCTAssertEqual(plan.score, score, name)
                XCTAssertEqual(plan.afterCount, pool.count, name)
                XCTAssertTrue(plan.after.roles[.hazards]?.isEmpty == false, name)
            }
        }
        print("Bounded pools · exact winners \(best)/\(cases.count) · missed goals \(missedGoals) · exact top five recovered \(matched)/\(available)")
        XCTAssertEqual(missedGoals, 0)
        XCTAssertEqual(best, cases.count)
        XCTAssertEqual(matched, available)
    }
}
