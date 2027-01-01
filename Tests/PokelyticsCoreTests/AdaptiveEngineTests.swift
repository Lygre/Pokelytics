import Foundation
import XCTest
@testable import PokelyticsCore

@MainActor
final class AdaptiveEngineTests: XCTestCase {
    private struct Reference: Decodable {
        struct Case: Decodable {
            struct Group: Decodable {
                let vector: [Int]
                let unordered_pairs: [[String]]
            }
            let eligible_pairs, frontier_pairs, distinct_vectors, frontier_vectors: Int
            let frontier: [Group]
        }
        let cases: [String: Case]
    }

    let core = ["dragonite-dance", "primarina-pivot", "kingambit-endgame", "dragapult-specs"]

    func roster(_ ids: [String], _ catalog: Catalog) throws -> Team {
        Team(catalogRevision: catalog.revision, members: try ids.map { id in
            Member(set: try XCTUnwrap(catalog.sets.first { $0.id == id }?.set, id))
        })
    }

    func testReferenceMembershipTiesAndRefiltering() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Adaptive", withExtension: "json", subdirectory: "Fixtures"))
        let reference = try JSONDecoder().decode(Reference.self, from: Data(contentsOf: url))
        let c = try Catalog.bundled(), team = try roster(core, c)
        for (name, expected) in reference.cases {
            var goals = AdaptiveGoals()
            if name != "unrestricted" { goals.completion.moves = ["stealthrock", "rapidspin"] }
            goals.completion.differentProviders = name.contains("distinct")
            if name.contains("ground") { goals.weaknessCaps[.ground] = 2 }
            let request = CompletionRequest(team: team, constraints: goals.completion)
            let report = try await CompletionEngine.search(request, catalog: c)
            let pool = try AdaptiveEngine.finishes(report, goals: goals)
            XCTAssertEqual(pool.supported, [.defense, .coverage, .roles, .speed])
            XCTAssertEqual(pool.baseline.vector(axes: pool.supported)?.values, [-10, 85, 0, 259])
            XCTAssertEqual(pool.rows.count, expected.eligible_pairs)
            XCTAssertEqual(Set(pool.rows.map(\.id)).count, expected.eligible_pairs)
            XCTAssertEqual(pool.rows.map(\.index), pool.rows.map(\.index).sorted())
            for row in pool.rows {
                let pair = report.ranked[row.index]
                XCTAssertEqual(row.incoming, [pair.first, pair.second].compactMap { $0 })
                XCTAssertEqual(pair.quarterPoints, row.quarterPoints)
            }
            let front = try pool.frontier(axes: pool.supported)
            XCTAssertEqual(front.groups.count, expected.distinct_vectors)
            XCTAssertEqual(front.vectors.count, expected.frontier_vectors)
            XCTAssertEqual(front.count, expected.frontier_pairs)
            XCTAssertEqual(front.vectors.map(\.values), expected.frontier.map(\.vector))
            for group in expected.frontier {
                let actual = try XCTUnwrap(front.groups[PlanVector(group.vector)])
                XCTAssertEqual(actual.map(\.key), group.unordered_pairs.map { $0.joined(separator: "|") }.sorted())
            }
            for (point, witness) in front.witnesses {
                XCTAssertTrue(front.vectors.contains(witness))
                XCTAssertTrue(witness.dominates(point))
            }
            let choices = front.explore()
            XCTAssertEqual(choices.count, 3)
            XCTAssertEqual(choices.first?.id, pool.rows.first(where: { row in
                row.vector(axes: pool.supported).map(front.vectors.contains) == true
            })?.id)
            XCTAssertEqual(try pool.frontier(axes: [.defense]).vectors.count, 1)
            XCTAssertThrowsError(try pool.frontier(axes: []))
            XCTAssertThrowsError(try pool.frontier(axes: [.speed, .speed]))
        }
    }

    func testNonConvexAndRandomAgainstAllPairs() async throws {
        let triangle = [[0, 4], [1, 1], [4, 0]].map(PlanVector.init)
        XCTAssertEqual(try ParetoFrontier.survivors(triangle).vectors, triangle)
        for dimension in 1...5 {
            var input = [PlanVector]()
            var state = UInt64(19)
            for _ in 0..<150 {
                var sample: [Int] = []
                for _ in 0..<dimension {
                    state = state &* 6364136223846793005 &+ 1
                    sample.append(Int((state >> 32) % 11) - 5)
                }
                input.append(PlanVector(sample + [42]))
            }
            let oracle = Set(input.filter { x in
                !input.contains { y in y != x && zip(y.values, x.values).allSatisfy(>=) }
            })
            let result = try ParetoFrontier.survivors(input)
            XCTAssertEqual(result.vectors, oracle.sorted())
            XCTAssertEqual(try ParetoFrontier.survivors(input.reversed()).witnesses, result.witnesses)
            XCTAssertEqual(result.witnesses.count, Set(input).count - oracle.count)
        }
    }

    func testProvisionalEvidenceCannotImproveByCompletingTeam() async throws {
        let c = try Catalog.bundled()
        var team = try roster(core, c)
        for i in team.members.indices { team.members[i].set = PokemonSet(species: team.members[i].set.species) }
        for tier in [RecommendationEvidence.typesOnly, .knownMoves] {
            let report = try await CompletionEngine.search(.init(team: team), catalog: c)
            let pool = try AdaptiveEngine.finishes(report, goals: .init())
            XCTAssertFalse(pool.rows.isEmpty)
            XCTAssertEqual(pool.readiness.evidence, tier)
            XCTAssertEqual(pool.supported, tier == .typesOnly ? [.defense] : [.defense, .coverage, .roles])
            XCTAssertNil(pool.rows.first?.evidence[.speed])
            XCTAssertThrowsError(try pool.frontier(axes: [.speed]))
            team.members[0].set.moves = ["dragondance"]
        }
    }
}

extension AdaptiveEngineTests {
    func testCompactMetricsMatchExpandedRowsIncludingSpeciesAndSetPins() async throws {
        let c = try Catalog.bundled()
        let pins = [ThreatTarget.species("dragonite"), .template("torkoal-sun"), .types([.steel, .ghost]), .types([.ghost, .steel])]
        let builds = Set(["irontreads-support", "irontreads-lead", "torkoal-sun", "blissey-support",
                          "greattusk-bulky", "tentacruel-spin"])
        var previous: Set<PlanVector>?
        for order in [core, Array(core.reversed())] {
            var goals = AdaptiveGoals()
            goals.completion.excludedSets = Set(c.sets.map(\.id)).subtracting(builds)
            let team = try roster(order, c)
            let report = try await CompletionEngine.search(.init(team: team, constraints: goals.completion), catalog: c)
            let pool = try AdaptiveEngine.finishes(report, goals: goals, pins: pins)
            XCTAssertEqual(pool.pins, Array(pins.prefix(3)))
            XCTAssertEqual(pool.supported, PlanAxis.allCases)
            XCTAssertEqual(pool.rows.count, 14)
            for row in pool.rows {
                let final = try pool.proposed(row, team: team, catalog: c)
                let detailed = TeamAnalyzer.analyze(final, catalog: c)
                let speed = final.members.compactMap { SpeedAnalyzer.defaultLine(set: $0.set, catalog: c).effective }.sorted(by: >)
                let reports = pool.pins.map { ThreatAnalyzer.report(team: final, target: $0, catalog: c) }
                let expected: [Int] = [
                    -detailed.defense.values.map(\.risk).reduce(0, +),
                    detailed.offense.values.map(\.quarterPoints).reduce(0, +),
                    detailed.roles.values.map { min(2, $0.count) }.reduce(0, +),
                    speed[1], reports.map { min(2, $0.attackerIDs.count) }.reduce(0, +)
                ]
                XCTAssertEqual(row.vector(axes: pool.supported)?.values, expected)
                for type in PokeType.allCases {
                    XCTAssertEqual(row.evidence.weaknesses(to: type), detailed.defense[type]?.weak)
                }
            }
            let all = Set(try pool.frontier(axes: pool.supported).vectors)
            if let previous { XCTAssertEqual(all, previous) }
            previous = all
            // Seismic Toss is unresolved. Against Normal some pairs have
            // fewer than two confirmed attackers, so the entire axis drops.
            let uncertain = try AdaptiveEngine.finishes(report, goals: goals, pins: [.species("blissey")])
            XCTAssertFalse(uncertain.supported.contains(.threats))
            XCTAssertEqual(uncertain.rows.map(\.key), pool.rows.map(\.key))
            XCTAssertNotNil(uncertain.threatLimitation)
            let broken = try AdaptiveEngine.finishes(report, goals: goals, pins: [.species("nonexistent")])
            XCTAssertFalse(broken.supported.contains(.threats))
            XCTAssertNotNil(broken.threatLimitation)
            let old = try XCTUnwrap(pool.rows.first)
            XCTAssertFalse(broken.contains(old))
            XCTAssertThrowsError(try broken.proposed(old, team: team, catalog: c))
        }
    }
}
