import AppKit
import XCTest

@MainActor
final class MacLibraryJourneyTests: MacJourneyCase {
    func testDirtyRelaunchCancelKeepResumeSaveAndDiscard() {
        launch()
        importTeam("Dragonite")
        relaunch()
        XCTAssertEqual(export(), "Dragonite")

        app.typeKey("n", modifierFlags: .command)
        confirm("Cancel")
        XCTAssertEqual(export(), "Dragonite")
        app.typeKey("n", modifierFlags: .command)
        confirm("Keep as draft")
        waitFor("start-import")
        click("library-drafts")
        click("draft-row")
        click("Resume as copy")
        waitFor("held-item")
        XCTAssertEqual(export(), "Dragonite")

        app.typeKey("n", modifierFlags: .command)
        confirm("Save and create team")
        waitFor("start-import")
        importTeam("Clefable")
        app.typeKey("n", modifierFlags: .command)
        confirm("Discard edits and create team")
        waitFor("start-import")
        openSaved("Untitled team")
        XCTAssertEqual(export(), "Dragonite")
    }

    func testInvalidImportPreviewCannotOverwriteRoster() {
        launch()
        importTeam("Dragonite")
        preview("Rotom-Wash\nIVs: 99 SpD", mode: "Replace")
        XCTAssertFalse(element("confirm-import").isEnabled)
        closeSheet()
        XCTAssertEqual(export(), "Dragonite")
        preview("Dragonite", mode: "Append")
        XCTAssertFalse(element("confirm-import").isEnabled)
        closeSheet()
        importTeam("Clefable", mode: "Append")
        XCTAssertEqual(export(), "Dragonite\n\nClefable")
        preview("Kingambit", mode: "Replace")
        XCTAssertTrue(element("confirm-import").isEnabled)
        closeSheet()
        XCTAssertEqual(export(), "Dragonite\n\nClefable")
        importTeam("Kingambit", mode: "Replace")
        XCTAssertEqual(export(), "Kingambit")
        click("editor-undo")
        XCTAssertEqual(export(), "Dragonite\n\nClefable")
    }
}

extension MacLibraryJourneyTests {
    private func moveDown(_ id: String) {
        waitFor(id).rightClick()
        click(app.menuItems["Move down"].firstMatch)
    }

    func testReorderCompareRestoreSaveCopyAndReimport() throws {
        launch()
        let original = "Dragonite\n\nClefable"
        let reversed = "Clefable\n\nDragonite"
        importTeam("=== [gen9ou] Source ===\n\n" + original)
        app.typeKey("s", modifierFlags: .command)
        moveDown("member-dragonite")
        XCTAssertEqual(export(), reversed)
        app.typeKey("s", modifierFlags: .command)
        click("library-history")
        click("history-root")
        click("Compare")
        let change = app.staticTexts.matching(NSPredicate(format:
            "label CONTAINS %@ OR value CONTAINS %@", "2. Dragonite → 1. Dragonite", "2. Dragonite → 1. Dragonite")).firstMatch
        XCTAssertTrue(change.waitForExistence(timeout: 10))
        let back = app.sheets.buttons["chevron.backward"].firstMatch
        click(back)
        waitFor("Compare")
        click(back)
        waitFor("history-root")
        closeSheet()
        XCTAssertEqual(export(), reversed)
        click("library-history")
        click("history-root")
        click("Restore as new version")
        confirm("Restore")
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 8))
        XCTAssertEqual(export(), original)
        relaunch()
        XCTAssertEqual(export(), original)

        app.typeKey("s", modifierFlags: [.command, .shift])
        let saveCopy = app.sheets.buttons["Save a copy"].firstMatch
        XCTAssertTrue(saveCopy.waitForExistence(timeout: 8))
        XCTAssertTrue(saveCopy.isEnabled, "The proposed copy name is already valid.")
        click(saveCopy)
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 8))
        moveDown("member-dragonite")
        app.typeKey("s", modifierFlags: .command)
        app.typeKey("n", modifierFlags: .command)
        waitFor("start-import")
        openSaved("Source")
        XCTAssertEqual(export(), original)
        openSaved("Source copy")
        try copyAndReimport(reversed)
    }

    private func copyAndReimport(_ expected: String) throws {
        app.typeKey("e", modifierFlags: [.command, .shift])
        XCTAssertEqual(text(waitFor("export-text")), expected)

        // Preserve all available clipboard representations in memory. Do not
        // replace a new clipboard the user created while the journey was running.
        let board = NSPasteboard.general
        let previous = try (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                let data = try XCTUnwrap(item.data(forType: type))
                XCTAssertTrue(copy.setData(data, forType: type))
            }
            return copy
        }
        click("copy-export")
        let copied = board.changeCount
        defer {
            if board.changeCount == copied, board.string(forType: .string) == expected {
                board.clearContents()
                if !previous.isEmpty { XCTAssertTrue(board.writeObjects(previous)) }
            }
        }
        XCTAssertTrue(board.string(forType: .string) == expected)
        closeSheet()
        app.typeKey("n", modifierFlags: .command)
        click("start-import")
        click("exchange-text")
        XCTAssertEqual(board.changeCount, copied)
        app.typeKey("v", modifierFlags: .command)
        XCTAssertEqual(text(waitFor("exchange-text")), expected)
        click("import-preview")
        confirmImport()
        XCTAssertEqual(export(), expected)
    }
}
