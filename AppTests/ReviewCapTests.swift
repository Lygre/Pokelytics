import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

@MainActor
final class ReviewCapTests: XCTestCase {
    private let question = "Why do I have more trade-offs now? Show me one I would have missed."

    private func planner() throws -> AdaptivePlanner {
        let store = try ModelContainer(for: LocalTeamRecord.self, configurations:
            ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let catalog = try Catalog.bundled()
        let work = try Workspace(catalog: catalog, context: store.mainContext)
        let ids = ["dragonite-dance", "primarina-pivot", "kingambit-endgame", "dragapult-specs"]
        let team = Team(name: "PrivateCapDraft", catalogRevision: catalog.revision, members: try ids.map { id in
            Member(set: try XCTUnwrap(catalog.sets.first { $0.id == id }).set)
        })
        XCTAssertTrue(work.open(team))
        let session = PreferenceSession(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let planner = AdaptivePlanner(workspace: work, preferences: session)
        planner.draft.completion.useHazards()
        planner.draft.completion.differentProviders = true
        return planner
    }

    func testExplicitCapRefreshRetainsOnlyProofAndReviewLeavesDraftAlone() async throws {
        let model = try planner(), work = model.workspace
        let original = work.team
        await model.search()
        XCTAssertNil(model.capDifference)
        let old = try XCTUnwrap(model.pool)
        let witness = try XCTUnwrap(old.rows.first { $0.key == "irontreads-lead|torkoal-sun" })
        model.draft.weaknessCaps[.ground] = 2
        XCTAssertNil(model.pool)
        XCTAssertNil(model.capDifference)
        XCTAssertThrowsError(try model.checked(witness))

        // Exercise the same second invalidation as the explicit Refresh button.
        model.start()
        for _ in 0..<1000 {
            if model.current && !model.pending && model.front != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let current = try XCTUnwrap(model.pool, model.notice ?? "")
        XCTAssertEqual(current.sourceRequestID, old.sourceRequestID)
        XCTAssertNotEqual(current.requestID, old.requestID)
        XCTAssertThrowsError(try model.checked(witness))
        let diff = try XCTUnwrap(model.capDifference)
        XCTAssertEqual(diff.newlyEfficient, 10)
        XCTAssertEqual(diff.examples.first?.current.key, "glimmora-lead|greattusk-offensive")
        XCTAssertEqual(diff.examples.first?.historicalSetIDs, witness.incoming.map(\.id))
        let selection = Array(current.rows.prefix(2))
        model.select(selection)
        let ranking = model.learning.ranking
        model.openCapReview()
        let evidence = try XCTUnwrap(model.review?.evidence)
        let request = try evidence.packet(question: question, baseline: nil, catalog: model.catalog)
        let packet = request.packet
        let counts = try XCTUnwrap(packet.search)
        XCTAssertEqual(packet.kind, .explainCap)
        XCTAssertEqual([counts.previousEligible, counts.currentEligible, counts.removedPairs], [124, 91, 33])
        XCTAssertEqual([counts.previousEfficient, counts.currentEfficient, counts.retainedEfficient,
                        counts.removedEfficient, counts.newlyEfficient], [19, 22, 12, 7, 10])
        XCTAssertEqual(counts.type, .ground)
        XCTAssertEqual(counts.limit, 2)
        XCTAssertNil(counts.previousLimit)
        XCTAssertEqual(packet.plans, ["H1", "N1", "H2", "N2"])
        XCTAssertEqual(Set(packet.facts.compactMap(\.example)), ["w1", "w2"])
        let proof = packet.facts.filter { $0.example == "w1" }
        XCTAssertTrue(proof.allSatisfy { $0.historical == "H1" })
        XCTAssertEqual(proof.first { $0.metric == .risk }?.values, ["H1": 21, "N1": 24])
        XCTAssertEqual(proof.first { $0.metric == .coverageQuarterPoints }?.values, ["H1": 101, "N1": 100])
        XCTAssertEqual(proof.first { $0.metric == .roleDepth }?.values, ["H1": 3, "N1": 3])
        XCTAssertEqual(proof.first { $0.metric == .speed2 }?.values, ["H1": 342, "N1": 300])
        XCTAssertEqual(proof.first { $0.metric == .weaknesses }?.values["H1"], 3)
        let serialized = try packet.serialized().lowercased()
        for secret in [original.name, original.id.uuidString, old.requestID.uuidString, current.requestID.uuidString,
                       old.sourceRequestID.uuidString, "Glimmora", "irontreads", "Great Tusk", "Torkoal"] {
            XCTAssertFalse(serialized.contains(secret.lowercased()))
        }

        XCTAssertNoThrow(try request.validate(.explainCap("w1")))
        XCTAssertThrowsError(try request.validate(.explainCap("w3")))
        XCTAssertThrowsError(try request.validate(.explainCap("H1")))
        XCTAssertThrowsError(try request.validate(.compare(focus: "H1", baseline: "N1", support: ["f1"], cost: [])))
        XCTAssertThrowsError(try evidence.packet(question: "What changed with the Water cap?", baseline: nil, catalog: model.catalog))
        XCTAssertThrowsError(try evidence.packet(question: "Why did a Ground cap of 3 change the pairs?", baseline: nil, catalog: model.catalog))
        model.closeReview()
        XCTAssertNil(model.review)
        XCTAssertEqual(model.learning.ranking, ranking)
        XCTAssertEqual(model.learning.count, 0)
        XCTAssertEqual(model.selected.map(\.id), selection.map(\.id))
        XCTAssertEqual(work.team, original)
        XCTAssertFalse(work.canUndo)
        XCTAssertTrue(work.savedTeams.isEmpty)
        await model.project([.defense])
        XCTAssertNil(model.capDifference)
    }

    func testRedundantCapHasLocalCountsAndNoPacket() async throws {
        let model = try planner()
        model.draft.requiredBuilds = ["blissey-support"]
        await model.search()
        model.draft.weaknessCaps[.ground] = 2
        await model.search()
        let diff = try XCTUnwrap(model.capDifference)
        XCTAssertEqual(diff.summary, "The cap removed no pairs.")
        XCTAssertEqual([diff.previousEligible, diff.currentEligible, diff.previousEfficient, diff.currentEfficient], [8, 8, 5, 5])
        XCTAssertTrue(diff.examples.isEmpty)
        let evidence = try ReviewEvidence(model, rows: [], cap: true)
        XCTAssertThrowsError(try evidence.packet(question: question, baseline: nil, catalog: model.catalog))
    }

    func testNoCapAttributionAfterOtherChangesOrInterruption() async throws {
        let model = try planner(), work = model.workspace
        await model.search()
        var compound = model.draft
        compound.weaknessCaps[.ground] = 2
        compound.requiredBuilds = ["blissey-support"]
        model.draft = compound
        await model.search()
        XCTAssertEqual(model.pool?.rows.count, 8)
        XCTAssertNil(model.capDifference)

        model.draft.weaknessCaps[.ground] = 1
        XCTAssertTrue(work.analysis.pin(.species("blissey"), for: work.team.id))
        await model.search()
        XCTAssertNil(model.capDifference)

        model.draft.weaknessCaps[.ground] = 0
        work.update(work.team.members[0].id) { $0.locked.toggle() }
        work.undo()
        await model.search()
        XCTAssertNil(model.capDifference)

        model.draft.weaknessCaps = [:]
        await model.search()
        model.draft.weaknessCaps[.ground] = 2
        model.cancel()
        await model.search()
        XCTAssertNil(model.capDifference)
    }
}
