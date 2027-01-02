import UIKit
import XCTest

extension JourneyTests {
    private func savedOriginalAndDirtyCopy() throws -> String {
        launch()
        try importFixture("ground-trio")
        let baseline = exportText()
        tap("Save changes", pane: .roster)
        tap("saved-teams", pane: .roster)
        tap("Save a copy")
        let name = app.textFields["Team name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Fault Line copy")
        tap("Save")
        XCTAssertTrue(name.waitForNonExistence(timeout: 8))
        tap("Close")
        waitForLibraryClose()
        XCTAssertEqual(exportText(), baseline)

        // Replace the saved copy's contents only. A stale save target would overwrite the original.
        openImport("Pikachu", mode: "Replace")
        confirmImport()
        XCTAssertEqual(exportText(), "Pikachu")
        return baseline
    }

    private func switchToOriginal(_ choice: String) {
        tap("saved-teams", pane: .roster)
        selectSavedRow("Fault Line")
        let save = app.buttons["Save and switch"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Keep as draft"].firstMatch.exists)
        XCTAssertTrue(app.buttons["Discard edits and switch"].firstMatch.exists)
        if choice == "Cancel" {
            let cancel = app.buttons["Cancel"].firstMatch
            if cancel.exists { cancel.tap() }
            else {
                // Regular-width confirmation popovers dismiss by tapping outside.
                XCTAssertEqual(UIDevice.current.userInterfaceIdiom, .pad)
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.1)).tap()
            }
            XCTAssertTrue(save.waitForNonExistence(timeout: 5))
            tap("Close")
        } else {
            tap(choice, pane: .centered)
        }
        waitForLibraryClose()
    }

    private func reopenCopy(afterRelaunchWith original: String, expecting expected: String) {
        app.terminate()
        launch()
        XCTAssertEqual(exportText(), original)
        tap("saved-teams", pane: .roster)
        XCTAssertTrue(app.buttons["Unfinished teams (0)"].firstMatch.waitForExistence(timeout: 5))
        selectSavedRow("Fault Line copy")
        waitForLibraryClose()
        XCTAssertEqual(exportText(), expected)
    }

    func testSaveAndSwitchWritesOnlyTheEditedCopy() throws {
        let original = try savedOriginalAndDirtyCopy()
        switchToOriginal("Save and switch")
        XCTAssertEqual(exportText(), original)
        reopenCopy(afterRelaunchWith: original, expecting: "Pikachu")
    }

    func testCancelKeepsDirtyCopyAcrossRelaunchThenDiscardPreservesBothSaves() throws {
        let original = try savedOriginalAndDirtyCopy()
        switchToOriginal("Cancel")
        XCTAssertEqual(exportText(), "Pikachu")
        app.terminate()
        launch()
        XCTAssertEqual(exportText(), "Pikachu")
        switchToOriginal("Discard edits and switch")
        XCTAssertEqual(exportText(), original)
        reopenCopy(afterRelaunchWith: original, expecting: original)
    }

    func testKeepDraftAndResumeAsCopyLeavesBothSavedTeamsIntact() throws {
        let original = try savedOriginalAndDirtyCopy()
        switchToOriginal("Keep as draft")
        XCTAssertEqual(exportText(), original)
        app.terminate()
        launch()
        tap("saved-teams", pane: .roster)
        selectSavedRow("Fault Line copy")
        waitForLibraryClose()
        XCTAssertEqual(exportText(), original)
        tap("saved-teams", pane: .roster)
        tap("Unfinished teams (1)", pane: .centered)
        tap("draft-row", pane: .centered)
        tap("Resume as copy", pane: .centered)
        waitForLibraryClose()
        XCTAssertEqual(exportText(), "Pikachu")
        XCTAssertFalse(app.buttons["Undo last edit"].firstMatch.exists)
        tap("Save changes", pane: .roster)
        tap("saved-teams", pane: .roster)
        // The source remains independently resumable, even after saving the resumed copy.
        XCTAssertTrue(app.buttons["Unfinished teams (1)"].firstMatch.waitForExistence(timeout: 5))
        selectSavedRow("Fault Line")
        waitForLibraryClose()
        XCTAssertEqual(exportText(), original)
    }
}
