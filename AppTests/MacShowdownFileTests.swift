#if os(macOS)
import Foundation
import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

final class MacShowdownFileTests: XCTestCase {
    @MainActor
    func testFilePreviewAndUndoUseOriginalDraft() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "team.txt")
        let catalog = try Catalog.bundled()
        let library = LibraryBootstrap(directory: folder)
        let workspace = try Workspace(catalog: catalog, store: library.open())
        workspace.add(PokemonSet(species: "dragonite"))
        let before = workspace.team
        let source = "\u{FEFF}Gliscor @ Toxic Orb\r\nAbility: Poison Heal\r\n- Earthquake\r\n- Protect\r\n"
        try source.write(to: file, atomically: true, encoding: .utf8)
        let text = try MacShowdownFile.read(file)
        XCTAssertTrue(text.hasPrefix("Gliscor"))
        let preview = ImportPreview(text: text, mode: .append, active: before, catalog: catalog)
        XCTAssertEqual(workspace.team, before)
        let next = try preview.confirmed(against: before)
        try workspace.commitAtomically(next)
        XCTAssertThrowsError(try preview.confirmed(against: workspace.team))
        XCTAssertEqual(workspace.team.members.last?.set.moves, ["earthquake", "protect"])
        let export = ShowdownCodec.export(workspace.team, catalog: catalog)
        try export.write(to: file, atomically: true, encoding: .utf8)
        let imported = ImportPreview(text: try MacShowdownFile.read(file), mode: .newTeam, active: next, catalog: catalog)
        XCTAssertTrue(ShowdownCodec.semanticallyEqual(next, try imported.confirmed(against: next), catalog: catalog))
        workspace.undo()
        XCTAssertEqual(workspace.team.members, before.members)
        XCTAssertEqual(try library.open().state.active?.team.members, before.members)
    }

    func testInvalidUTF8ThrowsBeforePreview() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([0xff, 0xfe, 0xff]).write(to: file)
        XCTAssertThrowsError(try MacShowdownFile.read(file))
    }
}
#endif
