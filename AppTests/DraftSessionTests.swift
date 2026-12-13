import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

final class DraftSessionTests: XCTestCase {
    @MainActor
    private func workspace() throws -> Workspace {
        let schema = Schema([LocalTeamRecord.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        return try Workspace(catalog: Catalog.bundled(), context: container.mainContext)
    }

    @MainActor
    func testIncompleteDraftCanResumeOffline() throws {
        let editor = try workspace()
        editor.add(PokemonSet(species: "dragonite", extraLines: ["Future field"]))
        editor.update(try XCTUnwrap(editor.selection)) { $0.locked = true }
        let source = try XCTUnwrap(editor.drafts.first)
        XCTAssertTrue(editor.open(Team(), keepAsDraft: true))
        try editor.resumeAsCopy(source)
        XCTAssertNotEqual(editor.team.id, source.team?.id)
        XCTAssertNotEqual(editor.team.members.first?.id, source.team?.members.first?.id)
        XCTAssertEqual(editor.team.members.first?.set.extraLines, ["Future field"])
        XCTAssertEqual(editor.team.members.first?.locked, true)
        XCTAssertNil(editor.base)
        XCTAssertTrue(editor.dirty)
        editor.persistDraft()
        XCTAssertEqual(editor.drafts, [source])
        editor.renameDraft("New draft")
        XCTAssertEqual(editor.drafts.count, 2)
    }

    @MainActor
    func testResumeTwicePreservesOriginal() throws {
        let editor = try workspace()
        editor.renameDraft("Draft")
        let source = try XCTUnwrap(editor.drafts.first)
        try editor.resumeAsCopy(source)
        let copy = editor.team
        try editor.resumeAsCopy(source)
        XCTAssertNotEqual(editor.team.id, copy.id)
        XCTAssertEqual(editor.drafts, [source])
        XCTAssertTrue(editor.save(asCopy: true))
        XCTAssertTrue(editor.drafts.contains(source))
    }

    @MainActor
    func testHighestSequenceWins() throws {
        let editor = try workspace()
        editor.add(PokemonSet(species: "dragonite"))
        let first = try XCTUnwrap(editor.drafts.first)
        editor.select(try XCTUnwrap(editor.selection))
        XCTAssertEqual(editor.drafts.first?.sequence, first.sequence)
        editor.renameDraft("Renamed")
        let latest = try XCTUnwrap(editor.drafts.first)
        XCTAssertEqual(latest.id, first.id)
        XCTAssertEqual(latest.sequence, first.sequence + 1)
        XCTAssertThrowsError(try editor.resumeAsCopy(first))
        var ledger = DraftLedger()
        try ledger.receive(latest)
        try ledger.receive(first)
        XCTAssertEqual(ledger.records[first.id], latest)
    }

    @MainActor
    func testRetiredDraftIgnoresOldDelivery() throws {
        let editor = try workspace()
        editor.renameDraft("Draft")
        let first = try XCTUnwrap(editor.drafts.first)
        XCTAssertTrue(editor.save())
        let retired = try XCTUnwrap(editor.store.state.drafts.records[first.id])
        XCTAssertNil(retired.team)
        XCTAssertGreaterThan(retired.sequence, first.sequence)
        var ledger = DraftLedger()
        try ledger.receive(retired)
        try ledger.receive(first)
        XCTAssertEqual(ledger.records[first.id], retired)
        editor.undo()
        let next = try XCTUnwrap(editor.drafts.first)
        XCTAssertNotEqual(next.id, first.id)
        XCTAssertEqual(next.base, editor.store.state.graph.current(editor.team.id)?.id)
        try editor.retireLocalDraft()
        XCTAssertTrue(editor.drafts.isEmpty)
        XCTAssertFalse(editor.dirty)
    }

    @MainActor
    func testOnlySourceCanRetire() throws {
        let editor = try workspace()
        editor.renameDraft("Draft")
        let first = try XCTUnwrap(editor.drafts.first)
        XCTAssertThrowsError(try first.retired(by: UUID()))
        let source = editor.store.state.installation
        XCTAssertNil(try first.retired(by: source).team)
    }

    @MainActor
    func testFailedSaveDoesNotRetireDraft() throws {
        let editor = try workspace()
        editor.renameDraft("Draft")
        let source = try XCTUnwrap(editor.drafts.first)
        let failing = try Workspace(catalog: editor.catalog, context: ModelContext(editor.store.container)) { _ in
            throw LibraryError.invalidRecord
        }
        XCTAssertFalse(failing.save())
        XCTAssertEqual(failing.drafts, [source])
    }
}

extension DraftSessionTests {
    @MainActor
    func testSaveAndResumeCurrentSourceAsIndependentCopy() throws {
        let editor = try workspace()
        editor.renameDraft("Current")
        let source = try XCTUnwrap(editor.drafts.first)
        try editor.resumeAsCopy(source, saveCurrentAsCopy: true)
        XCTAssertEqual(editor.savedTeams.first?.name, "Current copy")
        XCTAssertEqual(editor.team.name, "Current")
        XCTAssertNotEqual(editor.team.id, source.team?.id)
        XCTAssertNotEqual(editor.team.id, editor.savedTeams.first?.id)
        XCTAssertTrue(editor.dirty)
        XCTAssertTrue(editor.drafts.isEmpty)
        editor.persistDraft()
        XCTAssertTrue(editor.drafts.isEmpty)
    }

    @MainActor
    func testDiscardKeptSourceChecksSequenceAndPreservesOtherEditor() throws {
        let editor = try workspace()
        editor.renameDraft("Old")
        let old = try XCTUnwrap(editor.drafts.first)
        editor.renameDraft("Current")
        let latest = try XCTUnwrap(editor.drafts.first)
        XCTAssertThrowsError(try editor.discard(old))
        XCTAssertTrue(editor.open(Team(), keepAsDraft: true))
        editor.renameDraft("Keep this")
        let current = editor.team
        try editor.discard(latest)
        XCTAssertEqual(editor.team, current)
        XCTAssertTrue(editor.dirty)
        XCTAssertEqual(editor.drafts.map(\.team), [current])
        XCTAssertNil(editor.store.state.drafts.records[latest.id]?.team)
        let foreign = DraftSnapshot(id: .init(source: UUID()), sequence: 1, device: "iPad", base: nil, team: Team())
        try editor.store.transaction { try $0.drafts.receive(foreign) }
        XCTAssertThrowsError(try editor.discard(foreign))
        XCTAssertTrue(editor.drafts.contains(foreign))
        try editor.discard(XCTUnwrap(editor.drafts.first { $0.team == current }))
        XCTAssertFalse(editor.dirty)
        XCTAssertEqual(editor.drafts, [foreign])
    }

    @MainActor
    func testRetiredActiveSessionStartsFreshOnNextEdit() throws {
        let editor = try workspace()
        editor.renameDraft("Old")
        let old = try XCTUnwrap(editor.drafts.first)
        try editor.store.transaction { state in
            try state.drafts.receive(old.retired(by: state.installation))
        }
        editor.persistDraft()
        XCTAssertTrue(editor.drafts.isEmpty)
        editor.renameDraft("New")
        XCTAssertNil(editor.message)
        let latest = try XCTUnwrap(editor.drafts.first)
        XCTAssertNotEqual(latest.id, old.id)
        XCTAssertEqual(latest.sequence, 1)
    }
}
