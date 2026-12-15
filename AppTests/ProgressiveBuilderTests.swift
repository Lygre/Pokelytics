import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

@MainActor
final class ProgressiveBuilderTests: XCTestCase {
    private func workspace(writer: @escaping TeamLibraryStore.Writer = { try $0.save() }) throws -> Workspace {
        let store = try ModelContainer(for: LocalTeamRecord.self, configurations:
            ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let editor = try Workspace(catalog: Catalog.bundled(), context: store.mainContext, writer: writer)
        editor.add(.init(species: "kingambit"))
        return editor
    }

    private func suggestion(_ workspace: Workspace) throws -> TeammateIntent {
        let model = workspace.builderSearch
        let choice = try XCTUnwrap(model.currentReport(in: workspace)?.ranked.first)
        return TeammateIntent(choice, request: try XCTUnwrap(model.request))
    }

    func testLatestRequestWins() async throws {
        let workspace = try workspace()
        let catalog = workspace.catalog
        let index = workspace.recommendationIndex
        let team = workspace.team
        // Intentionally ignore cancellation to model a late answer from the
        // first team, even after returning to the identical input and filters.
        for fail in [false, true] {
            let started = AsyncStream<Void>.makeStream()
            let release = AsyncStream<Void>.makeStream()
            let gate = FirstSearch()
            let model = InsightsModel { request, catalog, index in
                if await gate.claim() {
                    started.continuation.finish()
                    for await _ in release.stream {}
                    if fail { throw RecommendationFailure.stale }
                }
                return try await RecommendationEngine.search(request, catalog: catalog, index: index)
            }
            func refresh(_ team: Team) async {
                await model.refresh(team: team, catalog: catalog, savedTeams: [], index: index)
            }
            let old = Task { await refresh(team) }
            for await _ in started.stream {}
            let oldID = try XCTUnwrap(model.request?.id)
            var edited = team
            edited.members[0].set.moves = ["ironhead"]
            await refresh(edited)
            XCTAssertEqual(model.report?.readiness.evidence, .knownMoves)
            model.options.query = "Dragonite"
            XCTAssertNil(model.report)
            await refresh(edited.independentCopy())
            XCTAssertEqual(model.report?.ranked.first?.speciesID, "dragonite")
            model.options.query = ""
            await refresh(team)
            let latest = try XCTUnwrap(model.report?.requestID)
            XCTAssertNotEqual(latest, oldID)
            release.continuation.finish()
            await old.value
            XCTAssertNil(model.failure)
            XCTAssertFalse(model.cancelled)
            XCTAssertEqual(model.report?.requestID, latest)
            XCTAssertEqual(model.report?.readiness.evidence, .typesOnly)
        }
    }

    func testBuilderIntentIsIndependentOfKeepAndFilteredSwap() async throws {
        let workspace = try workspace()
        let session = InsightsModel()
        session.options.mode = .swap
        session.options.pinnedSet = "dragonite-dance"
        await session.refresh(team: workspace.team, catalog: workspace.catalog, savedTeams: [],
                              index: workspace.recommendationIndex)
        let filtered = try XCTUnwrap(session.report?.ranked.first)
        XCTAssertNotNil(filtered.outgoingID)
        workspace.requestFix(.role(.recovery), context: .init())
        await workspace.refreshBuilder()
        let fromEditor = try suggestion(workspace)
        let fromRoster = try suggestion(workspace)
        XCTAssertEqual(fromEditor.requestID, fromRoster.requestID)
        let choice = try XCTUnwrap(fromEditor.resolve(in: workspace))
        XCTAssertNil(choice.outgoingID)
        XCTAssertEqual(fromRoster.resolve(in: workspace), choice)
        XCTAssertEqual(session.report?.ranked.first, filtered)
        let id = try XCTUnwrap(workspace.selection)
        workspace.update(id) { $0.set.moves = ["ironhead"] }
        XCTAssertNil(fromEditor.resolve(in: workspace))
        workspace.undo()
        await workspace.refreshBuilder()
        XCTAssertEqual(try suggestion(workspace).incoming, choice.incoming.id)
        XCTAssertThrowsError(try workspace.apply(fromEditor))
        XCTAssertEqual(workspace.team.members.count, 1)
        let beforeSave = try suggestion(workspace)
        XCTAssertTrue(workspace.save())
        XCTAssertNil(beforeSave.resolve(in: workspace))
        XCTAssertThrowsError(try workspace.apply(beforeSave))
    }

    func testDraftPreviewWriteFailureApplyReopenAndUndo() async throws {
        final class Writer { var fails = false; var saves = 0 }
        let writer = Writer()
        let workspace = try workspace { context in
            if writer.fails { throw CocoaError(.fileWriteOutOfSpace) }
            try context.save()
            writer.saves += 1
        }
        let before = workspace.team
        let focus = workspace.selection
        let draft = workspace.store.state.active
        let writes = writer.saves
        await workspace.refreshBuilder()
        let preview = try suggestion(workspace)
        XCTAssertEqual(preview.resolve(in: workspace)?.validation, .draft)
        XCTAssertEqual(workspace.store.state.active, draft)
        XCTAssertEqual(writer.saves, writes)
        writer.fails = true
        XCTAssertThrowsError(try workspace.apply(preview))
        XCTAssertEqual(workspace.team, before)
        XCTAssertEqual(workspace.selection, focus)
        XCTAssertEqual(workspace.store.state.active, draft)
        writer.fails = false
        try workspace.apply(preview)
        XCTAssertEqual(writer.saves, writes + 1)
        XCTAssertEqual(workspace.team.members.first, before.members.first)
        XCTAssertEqual(workspace.selection, workspace.team.members.last?.id)
        XCTAssertNil(workspace.builderSearch.request)
        await workspace.refreshBuilder()
        XCTAssertEqual(workspace.builderSearch.report?.readiness.evidence, .knownMoves)
        let reopened = try Workspace(catalog: workspace.catalog, store: workspace.store)
        XCTAssertEqual(reopened.team, workspace.team)
        XCTAssertEqual(reopened.selection, workspace.selection)
        await reopened.refreshBuilder()
        XCTAssertEqual(try suggestion(reopened).incoming, try suggestion(workspace).incoming)
        let applied = workspace.store.state.active
        let activeRequest = workspace.builderSearch.request?.id
        writer.fails = true
        workspace.undo()
        XCTAssertNotNil(workspace.message)
        XCTAssertEqual(workspace.store.state.active, applied)
        XCTAssertEqual(workspace.team, applied?.team)
        XCTAssertEqual(workspace.selection, applied?.selection)
        XCTAssertEqual(workspace.builderSearch.request?.id, activeRequest)
        XCTAssertTrue(workspace.canUndo)
        writer.fails = false
        workspace.undo()
        XCTAssertEqual(workspace.team.members, before.members)
        XCTAssertEqual(workspace.selection, focus)
        XCTAssertGreaterThan(workspace.team.editRevision, before.editRevision)
        XCTAssertEqual(workspace.store.state.active?.team, workspace.team)
        workspace.undo()
        XCTAssertTrue(workspace.team.members.isEmpty, "A failed write must not add an undo entry.")
        XCTAssertNil(workspace.builderSearch.report)
    }

    private actor FirstSearch {
        var first = true
        func claim() -> Bool {
            defer { first = false }
            return first
        }
    }
}
