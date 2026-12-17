import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

@MainActor
final class ProgressiveComparisonTests: XCTestCase {
    private func fixture() throws -> Workspace {
        let store = try ModelContainer(for: LocalTeamRecord.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let workspace = try Workspace(catalog: Catalog.bundled(), context: store.mainContext)
        workspace.add(PokemonSet(species: "kingambit"))
        return workspace
    }

    func testLibrarySwapRechecksTheExactDraftBeforeApply() async throws {
        let workspace = try fixture()
        workspace.add(PokemonSet(species: "irontreads"))
        let original = workspace.team
        let record = try XCTUnwrap(workspace.catalog.sets.first { $0.id == "dragonite-dance" })
        let selected = LibraryBuildSelection(record, in: workspace)
        let slot = original.members[1].id
        let preview = try await LibrarySwapComparison(selected, replacing: slot, in: workspace)
        XCTAssertEqual(workspace.team, original)
        let choice = try XCTUnwrap(preview.choice)
        XCTAssertEqual(choice.outgoingID, slot)
        XCTAssertEqual(choice.incoming.id, record.id)
        XCTAssertEqual(choice.evidence, .typesOnly)
        XCTAssertNil(choice.score.quarterPoints(for: .coverage))
        XCTAssertEqual(choice.validation, .draft)

        workspace.update(slot) { $0.locked = true }
        let locked = try await LibrarySwapComparison(selected, replacing: slot, in: workspace)
        XCTAssertNil(locked.choice)
        XCTAssertThrowsError(try locked.apply(in: workspace))
        workspace.undo()
        XCTAssertEqual(workspace.team.members, original.members)
        XCTAssertThrowsError(try preview.apply(in: workspace))

        let fresh = try await LibrarySwapComparison(selected, replacing: slot, in: workspace)
        try fresh.apply(in: workspace)
        XCTAssertEqual(workspace.team.members[0], original.members[0])
        XCTAssertEqual(workspace.selectedMember?.set, record.set)
        XCTAssertEqual(workspace.store.state.active?.team, workspace.team)
        workspace.undo()
        XCTAssertEqual(workspace.team.members, original.members)
        XCTAssertEqual(workspace.selection, slot)
    }

    func testLibrarySwapCanFinishDraftWithoutChangingComparisonEvidence() async throws {
        let workspace = try fixture()
        let slot = try XCTUnwrap(workspace.selection)
        let record = try XCTUnwrap(workspace.catalog.sets.first { $0.id == "dragonite-dance" })
        let selected = LibraryBuildSelection(record, in: workspace)
        let preview = try await LibrarySwapComparison(selected, replacing: slot, in: workspace)
        let choice = try XCTUnwrap(preview.choice)
        XCTAssertEqual(choice.evidence, .typesOnly)
        XCTAssertNotEqual(choice.validation, .draft)
        try preview.apply(in: workspace)
        await workspace.refreshBuilder()
        XCTAssertEqual(workspace.builderSearch.currentReport(in: workspace)?.readiness.evidence, .complete)
    }

    func testSummaryOnlyDescribesAssessedChangesAndLinksTheCorrectMember() async throws {
        let workspace = try fixture()
        let slot = try XCTUnwrap(workspace.selection)
        let catalog = workspace.catalog
        var options = SearchOptions()
        options.pinnedSet = "irontreads-support"
        options.profile.roleWeights[.hazardRemoval] = 8
        func report() async throws -> SearchReport {
            let request = RecommendationRequest(team: workspace.team, options: options)
            return try await RecommendationEngine.search(request, catalog: catalog,
                                                         index: try await workspace.recommendationIndex.value())
        }
        let draft = try await report()
        let details = try XCTUnwrap(draft.pendingSummary)
        XCTAssertTrue(details.contains("Kingambit"))
        XCTAssertTrue(details.contains("Moves"))
        XCTAssertNil(draft.firstRepairID)
        let typeReason = try XCTUnwrap(draft.ranked.first).reason(in: catalog)
        XCTAssertFalse(typeReason.contains("Rapid Spin"))
        XCTAssertFalse(typeReason.contains("coverage"))
        options.pinnedSet = "dragonite-dance"
        let dragonite = try await report()
        let dragonReason = try XCTUnwrap(dragonite.ranked.first).reason(in: catalog)
        XCTAssertTrue(dragonReason.contains("Immune to Ground and resists Fighting."), dragonReason)

        options.pinnedSet = "irontreads-support"
        workspace.update(slot) { $0.set.moves = ["kowtowcleave"] }
        let known = try await report()
        let reason = try XCTUnwrap(known.ranked.first).reason(in: catalog)
        XCTAssertTrue(reason.contains("confirmed hazard removal with Rapid Spin"), reason)
        workspace.update(slot) { $0.set.moves = ["unresolved"] }
        let blocked = try await report()
        XCTAssertEqual(blocked.firstRepairID, slot)
        XCTAssertTrue(blocked.ranked.isEmpty)
        XCTAssertEqual(blocked.readiness.blocking.first?.field, "Moves")
    }
}
