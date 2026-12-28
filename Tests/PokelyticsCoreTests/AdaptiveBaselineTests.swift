import Foundation
import XCTest
@testable import PokelyticsCore

/// The independent reference lives only in the test bundle. These checks also
/// guard the existing Standard order, including which build occupies slot five.
@MainActor
final class AdaptiveBaselineTests: XCTestCase {
    struct Reference: Decodable {
        struct Source: Decodable {
            let catalog_content_revision: String
            let fixed_core: [String]
            let pool_size, evaluated_unordered_pairs: Int
        }
        struct Scenario: Decodable {
            struct Group: Decodable {
                let vector: [Int]
                let unordered_pairs: [[String]]
            }
            let eligible_pairs, frontier_vectors, frontier_pairs: Int
            let frontier: [Group]
        }
        let source: Source
        struct Checks: Decodable {
            let rock_spin_move_access_after_any_one_loss: Int
            let pivot_rotom_wash_as_fifth: [String: [String]]
        }
        let checks: Checks
        let cases: [String: Scenario]
    }

    func testReferenceAndStandardOrder() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Adaptive", withExtension: "json", subdirectory: "Fixtures"))
        let reference = try JSONDecoder().decode(Reference.self, from: Data(contentsOf: url))
        let catalog = try Catalog.bundled()
        XCTAssertTrue(catalog.revision.hasSuffix(reference.source.catalog_content_revision))
        let team = Team(catalogRevision: catalog.revision, members: try reference.source.fixed_core.map { id in
            Member(set: try XCTUnwrap(catalog.sets.first { $0.id == id }).set)
        })
        let index = RecommendationIndex(catalog: catalog)
        XCTAssertEqual(reference.cases.count, 4)
        for (key, scenario) in reference.cases.sorted(by: { $0.key < $1.key }) {
            XCTAssertEqual(scenario.frontier.count, scenario.frontier_vectors)
            XCTAssertEqual(scenario.frontier.flatMap(\.unordered_pairs).count, scenario.frontier_pairs)
            guard !key.contains("max_two_ground") else { continue }
            var goals = CompletionConstraints()
            if key != "unrestricted" { goals.moves = ["stealthrock", "rapidspin"] }
            goals.differentProviders = key == "rock_spin_distinct"
            let report = try await CompletionEngine.search(.init(team: team, constraints: goals), catalog: catalog, index: index)
            XCTAssertEqual(report.ranked.count, scenario.eligible_pairs)
            XCTAssertEqual(report.fifths.count, reference.source.pool_size)
            if let expected = reference.checks.pivot_rotom_wash_as_fifth[key] {
                XCTAssertEqual(report.partners(for: "rotomwash-pivot").map(\.second.id).sorted(), expected.sorted())
            }
            if key == "rock_spin" {
                // The two exact moves need two distinct providers each for
                // single-loss resilience. Utility role depth alone cannot prove this.
                let resilient = report.ranked.filter { pair in
                    let moves = (team.members.map(\.set) + [pair.first, pair.second].compactMap { $0?.set }).map(\.moves)
                    return moves.indices.allSatisfy { removed in
                        goals.moves.allSatisfy { move in
                            moves.indices.contains { $0 != removed && moves[$0].contains(move) }
                        }
                    }
                }
                XCTAssertEqual(resilient.count, reference.checks.rock_spin_move_access_after_any_one_loss)
            }
            let keys = Set(report.ranked.map { [$0.first?.id ?? "", $0.second.id].sorted() })
            XCTAssertTrue(Set(scenario.frontier.flatMap(\.unordered_pairs)).isSubset(of: keys))
            let partners = report.fifths.sorted { $0.id < $1.id }.flatMap { report.partners(for: $0.id) }
            // A platform-independent checksum for the original ranked and
            // oriented partner tables, captured before the planner was added.
            var fingerprint: UInt64 = 14695981039346656037
            for pair in report.ranked + partners {
                for byte in "\(pair.id)@\(pair.quarterPoints)\n".utf8 {
                    fingerprint = (fingerprint ^ UInt64(byte)) &* 1099511628211
                }
            }
            let original: [String: UInt64] = ["rock_spin": 11292044051451993742,
                                              "rock_spin_distinct": 4140623622820346349,
                                              "unrestricted": 2975732615761654085]
            XCTAssertEqual(fingerprint, original[key], key)
        }
    }
}
