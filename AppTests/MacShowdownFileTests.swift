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
        let document = MacShowdownFile(text: export)
        try document.plainTextFile.write(to: file, options: .atomic, originalContentsURL: nil)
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
        XCTAssertThrowsError(try MacShowdownFile.read(file)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadInapplicableStringEncoding)
        }
    }

    func testFileDocumentWritesExactUTF8AndReadsUnicodeWithoutAddingSeparators() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".txt")
        defer { try? FileManager.default.removeItem(at: file) }
        let set = PokemonSet(species: "dragonite", nickname: "龍 Éclair", moves: ["roost", "dragonclaw"])
        let document = MacShowdownFile(text: ShowdownCodec.export(set, catalog: try Catalog.bundled()))
        let expected = Data("龍 Éclair (Dragonite)\n- Roost\n- Dragon Claw".utf8)
        let wrapper = document.plainTextFile
        XCTAssertTrue(wrapper.isRegularFile)
        XCTAssertEqual(wrapper.regularFileContents, expected)
        try wrapper.write(to: file, options: .atomic, originalContentsURL: nil)
        XCTAssertEqual(try Data(contentsOf: file), expected)
        XCTAssertEqual(try Data(MacShowdownFile.read(file).utf8), expected)
    }

    func testMissingFileThrowsAndEmptyTextCannotReplaceAnExistingMember() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".txt")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertThrowsError(try MacShowdownFile.read(file)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadNoSuchFile)
        }
        let catalog = try Catalog.bundled()
        let draft = Team(catalogRevision: catalog.revision, members: [Member(set: .init(species: "kingambit"))])
        for content in ["", "\u{FEFF}", "=== [gen9doublesou] Doubles ===\nKingambit"] {
            try Data(content.utf8).write(to: file)
            let preview = ImportPreview(text: try MacShowdownFile.read(file), mode: .replace, active: draft, catalog: catalog)
            XCTAssertFalse(preview.canConfirm)
            XCTAssertThrowsError(try preview.confirmed(against: draft))
        }
    }
}
#endif
