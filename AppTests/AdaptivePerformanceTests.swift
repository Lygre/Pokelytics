import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

/// One initial measurement and 30 warm repetitions of the complete planner.
/// This clock ends at main-actor publication. The first rendered frame, touch
/// dispatch and Foundation Models latency are separate measurements.
@MainActor
final class AdaptivePerformanceTests: XCTestCase {
    func testPublicationAndCachedQuestion() async throws {
        let container = try ModelContainer(for: LocalTeamRecord.self, configurations:
            ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let catalog = try Catalog.bundled()
        let work = try Workspace(catalog: catalog, context: container.mainContext)
        for id in ["dragonite-dance", "primarina-pivot", "kingambit-endgame", "dragapult-specs"] {
            work.add(try XCTUnwrap(catalog.sets.first { $0.id == id }).set)
        }
        var solve = [Double](), question = [Double]()
        for _ in 0...30 {
            let learning = PreferenceSession(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
            let planner = AdaptivePlanner(workspace: work, client: ManualPlannerClient(), preferences: learning)
            let start = ContinuousClock.now
            await planner.search()
            let published = ContinuousClock.now
            planner.ask()
            let first = try XCTUnwrap(learning.question)
            planner.respond(first, prefer: first.b)
            planner.ask(next: true)
            let end = ContinuousClock.now
            XCTAssertEqual(planner.pool?.rows.count, 6510)
            XCTAssertEqual(planner.front?.count, 77)
            XCTAssertEqual(learning.count, 1)
            XCTAssertNotNil(learning.question)
            solve.append(milliseconds(start.duration(to: published)))
            question.append(milliseconds(published.duration(to: end)))
        }
        for (label, trials) in [("main actor publication", solve), ("ask + answer + rerank + next", question)] {
            let warm = trials.dropFirst().sorted()
            print("Adaptive \(label) ms · first \(trials[0]) · warm n=30 p50 \(warm[14]) p95 \(warm[28])")
        }
    }

    private func milliseconds(_ duration: Duration) -> Double {
        let value = duration.components
        return Double(value.seconds) * 1_000 + Double(value.attoseconds) / 1e15
    }
}
