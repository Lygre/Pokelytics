import UIKit
import XCTest

extension JourneyTests {
    func openImport(_ text: String, mode: String = "New team") {
        UIPasteboard.general.string = text
        tap("exchange", pane: .roster)
        paste(text)
        if mode != "New team" {
            tap("import-mode", pane: .exchange)
            tap(mode)
        }
        tap("import-preview", pane: .exchange)
    }

    func confirmImport() {
        tap("confirm-import", pane: .exchange)
        XCTAssertTrue(app.buttons["confirm-import"].firstMatch.waitForNonExistence(timeout: 8))
    }

    private func assertBlocked(_ reason: String) {
        let message = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", reason)).firstMatch
        scroll(until: message, pane: .exchange)
        let confirm = app.buttons["confirm-import"].firstMatch
        scroll(until: confirm, pane: .exchange)
        XCTAssertFalse(confirm.isEnabled)
    }

    func testMalformedImportMustBePreviewedAgainAfterCorrection() throws {
        launch()
        try importFixture("ground-trio")
        let original = exportText()
        openImport("Dragonite\n- NotARealMove")
        assertBlocked("NotARealMove")
        let pasteButton = app.buttons["import-paste"].firstMatch
        scroll(until: pasteButton, pane: .exchange, upward: false)
        UIPasteboard.general.string = "Dragonite"
        paste("Dragonite")
        XCTAssertTrue(app.buttons["confirm-import"].firstMatch.waitForNonExistence(timeout: 5))
        tap("import-preview", pane: .exchange)
        let confirm = app.buttons["confirm-import"].firstMatch
        scroll(until: confirm, pane: .exchange)
        XCTAssertTrue(confirm.isEnabled, "An incomplete set must remain importable as a draft")
        tap("Close")
        XCTAssertEqual(exportText(), original)
    }

    func testAppendSixRejectOverflowAndReimportClipboard() throws {
        launch()
        try importFixture("ground-trio")
        let six = try fixtureText("ground-six").trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n\n").dropFirst()
        XCTAssertEqual(six.count, 6)
        // Dragapult's EVs may arrive in any order. The export uses SpA, SpD, Spe.
        let incoming = six.suffix(3).joined(separator: "\n\n")
            .replacingOccurrences(of: "EVs: 252 SpA / 4 SpD / 252 Spe", with: "EVs: 4 SpD / 252 SpA / 252 Spe")
        openImport(incoming, mode: "Append")
        confirmImport()
        let full = exportText()
        XCTAssertEqual(full, six.joined(separator: "\n\n"))
        try attachExport(full, scenario: "appendSix")

        openImport("Pikachu", mode: "Append")
        assertBlocked("six or fewer")
        tap("Close")
        XCTAssertEqual(exportText(copy: true), full)
        tap("Save changes", pane: .roster)
        tap("saved-teams", pane: .roster)
        tap("Create team")
        waitForLibraryClose()
        XCTAssertTrue(app.buttons["add-member"].firstMatch.waitForExistence(timeout: 8))
        // Consume the clipboard from Copy team in a fresh exchange, without reseeding it.
        tap("exchange", pane: .roster)
        paste(full)
        tap("import-preview", pane: .exchange)
        confirmImport()
        XCTAssertEqual(exportText(), full)
        tap("Undo last edit", pane: .roster)
        tap("exchange", pane: .roster)
        app.segmentedControls.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(app.staticTexts["Empty roster"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["copy-export"].firstMatch.exists)
    }

    func testChangingModeInvalidatesPreviewAndReplaceUndoesAsOneEdit() throws {
        launch()
        try importFixture("ground-trio")
        let original = exportText()
        openImport("Pikachu")
        let mode = app.buttons["import-mode"].firstMatch
        scroll(until: mode, pane: .exchange, upward: false)
        mode.tap()
        tap("Replace")
        XCTAssertTrue(app.buttons["confirm-import"].firstMatch.waitForNonExistence(timeout: 5))
        tap("import-preview", pane: .exchange)
        let replaced = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Replaces Kingambit, Iron Treads, Dragonite'")).firstMatch
        scroll(until: replaced, pane: .exchange)
        confirmImport()
        XCTAssertEqual(exportText(), "Pikachu")
        tap("Undo last edit", pane: .roster)
        XCTAssertEqual(exportText(), original)
    }
}
