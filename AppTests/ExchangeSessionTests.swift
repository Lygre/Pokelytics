import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

@MainActor
final class ExchangeSessionTests: XCTestCase {
    private func workspace(writer: @escaping TeamLibraryStore.Writer = { try $0.save() }) throws -> Workspace {
        let container = try ModelContainer(for: LocalTeamRecord.self, configurations:
            ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let work = try Workspace(catalog: Catalog.bundled(), context: container.mainContext, writer: writer)
        work.add(.init(species: "kingambit"))
        work.add(.init(species: "dragonite"))
        XCTAssertTrue(work.save(name: "Source"))
        return work
    }

    func testWrongFormatMultipleTeamsAndMalformedFieldsCannotReplaceTheCurrentDraft() throws {
        let work = try workspace()
        let before = work.team
        let active = work.store.state.active
        let cases: [(String, String, Int)] = [
            (" \n\t", "Roster", 1),
            ("=== [gen9doublesou] Doubles ===\nRotom-Wash", "Format", 1),
            ("=== [gen9ou Singles ===\nRotom-Wash", "Format", 1),
            ("=== [gen9ou] Unclosed\nRotom-Wash", "Team header", 1),
            ("=== One ===\nRotom-Wash\n\n=== Two ===\nPrimarina", "Team header", 4),
            ("Rotom-Wash\nTrait: Levitate\nAbility: Levitate", "ability", 3),
            ("Rotom-Wash\n- Hydro Pump\n- Hydro Pump", "Move", 3),
            ("Rotom-Wash\n- Hydro Pump\n- Volt Switch\n- Thunderbolt\n- Will-O-Wisp\n- Protect", "Move", 6)
        ]
        for (text, field, line) in cases {
            let preview = ImportPreview(text: text, mode: .replace, active: work.team, catalog: work.catalog)
            XCTAssertTrue(preview.diagnostics.contains {
                $0.severity == .blocking && $0.field == field && $0.line == line && !$0.suggestion.isEmpty
            }, text)
            XCTAssertThrowsError(try preview.confirmed(against: work.team), text)
            XCTAssertEqual(work.team, before)
            XCTAssertEqual(work.store.state.active, active)
        }
    }

    func testAppendingToSixPreservesOriginalSelectionAndOverflowDoesNotConsumeUndo() throws {
        let work = try workspace()
        let before = work.team
        let focus = try XCTUnwrap(work.selection)
        let text = "Primarina\n\nDragapult\n\nIron Treads\n\nClefable"
        let preview = ImportPreview(text: text, mode: .append, active: before, catalog: work.catalog)
        try work.commitAtomically(preview.confirmed(against: before), selecting: focus)
        XCTAssertEqual(work.team.id, before.id)
        XCTAssertEqual(work.team.members.count, 6)
        XCTAssertEqual(work.selection, focus)
        XCTAssertEqual(Array(work.team.members.prefix(2)), before.members)
        let full = work.store.state.active
        let overflow = ImportPreview(text: "Pikachu", mode: .append, active: work.team, catalog: work.catalog)
        XCTAssertTrue(overflow.diagnostics.contains { $0.field == "Team" && $0.severity == .blocking })
        XCTAssertThrowsError(try overflow.confirmed(against: work.team))
        XCTAssertEqual(work.store.state.active, full)
        work.undo()
        XCTAssertEqual(work.team.members, before.members)
        XCTAssertEqual(work.selection, focus)
        XCTAssertThrowsError(try preview.confirmed(against: work.team), "Undo must not revive a stale preview")
    }

    func testUnicodeReplacementRollsBackOnWriteFailureAndReopensWithExactExportAfterRetry() throws {
        final class Writer { var fail = false }
        let writer = Writer()
        let work = try workspace { context in
            if writer.fail { throw CocoaError(.fileWriteOutOfSpace) }
            try context.save()
        }
        let before = work.team
        let active = work.store.state.active
        let text = "Éclair ⚡ (Rotom-Wash)\nAbility: Levitate\nNote: 雨\n- Volt Switch\n\nClefable"
        let preview = ImportPreview(text: text, mode: .replace, active: before, catalog: work.catalog)
        XCTAssertTrue(preview.diagnostics.contains { $0.field == "note" && $0.severity == .warning })
        let next = try preview.confirmed(against: before)
        XCTAssertEqual(next.id, before.id)
        XCTAssertEqual(next.name, "Source")
        XCTAssertEqual(preview.overwritten, before.members)
        writer.fail = true
        XCTAssertThrowsError(try work.commitAtomically(next, selecting: next.members.first?.id))
        XCTAssertEqual(work.team, before)
        XCTAssertEqual(work.selection, active?.selection)
        XCTAssertEqual(work.store.state.active, active)
        writer.fail = false
        try work.commitAtomically(preview.confirmed(against: work.team), selecting: next.members.first?.id)
        let reopened = try Workspace(catalog: work.catalog, context: ModelContext(work.store.container))
        XCTAssertEqual(reopened.selectedMember?.set.nickname, "Éclair ⚡")
        XCTAssertEqual(reopened.savedTeams, [before])
        XCTAssertEqual(Data(ShowdownCodec.export(reopened.team, catalog: work.catalog).utf8), Data(text.utf8))
        work.undo()
        XCTAssertEqual(work.team.members, before.members)
        XCTAssertEqual(work.selection, active?.selection)
    }
}
