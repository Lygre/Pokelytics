import XCTest

extension JourneyTests {
    func testMoveMemberPreservesSetsAndRestoreAsCopyKeepsTheReorderedSave() throws {
        launch()
        try importFixture("ground-trio")
        let original = exportText()
        let rows = original.components(separatedBy: "\n\n")
        XCTAssertEqual(rows.count, 3)
        let moved = [rows[1], rows[0], rows[2]].joined(separator: "\n\n")
        tap("Save changes", pane: .roster)
        let first = app.buttons["member-kingambit"].firstMatch
        let second = app.buttons["member-irontreads"].firstMatch
        scroll(until: first, pane: .roster, upward: false)
        scroll(until: second, pane: .roster)
        XCTAssertTrue(first.isHittable)
        // Use the native reorder handles. A long press on the member button
        // can lift the row and drop it back in its original position.
        tap("Edit")
        let source = app.buttons["Reorder Iron Treads"].firstMatch
        let target = app.buttons["Reorder Kingambit"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 5) && target.isHittable)
        source.press(forDuration: 0.4, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.6)
        tap("Done")
        XCTAssertLessThan(second.frame.midY, first.frame.midY, "Iron Treads must precede Kingambit")
        XCTAssertEqual(exportText(), moved)
        tap("Save changes", pane: .roster)
        tap("saved-teams", pane: .roster)
        tap("Version history")
        tap("history-root")
        tap("Restore as copy", pane: .centered)
        tap("Restore")
        waitForLibraryClose()
        XCTAssertEqual(exportText(), original)
        app.terminate()
        launch()
        tap("saved-teams", pane: .roster)
        selectSavedRow("Fault Line")
        waitForLibraryClose()
        XCTAssertEqual(exportText(), moved)
        tap("saved-teams", pane: .roster)
        selectSavedRow("Fault Line copy")
        waitForLibraryClose()
        XCTAssertEqual(exportText(), original)
    }

    func testSaveCompareRestoreAndRelaunch() throws {
        launch()
        try importFixture("ground-six")
        tap("Save changes", pane: .roster)
        let original = exportText()
        let member = app.buttons["member-clefable"].firstMatch
        scroll(until: member, pane: .roster, upward: false)
        member.tap()
        tap("edit-move-4", pane: .editor)
        let search = app.searchFields.firstMatch
        if !search.waitForExistence(timeout: 2), app.buttons["Search"].firstMatch.exists {
            app.buttons["Search"].firstMatch.tap()
        }
        scroll(until: search, upward: false)
        search.tap()
        search.typeText("Protect")
        let protect = app.buttons["choose-move-protect"]
        XCTAssertTrue(protect.waitForExistence(timeout: 5))
        protect.tap()
        XCTAssertTrue(protect.waitForNonExistence(timeout: 5))
        if app.frame.width <= 700 { returnToPreviousScreen() }
        tap("Save changes", pane: .roster)
        let edited = exportText()
        XCTAssertNotEqual(edited, original)
        XCTAssertTrue(edited.contains("- Protect"))
        tap("saved-teams", pane: .roster)
        tap("Version history")
        tap("history-root")
        tap("Compare")
        let change = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@ AND label CONTAINS[c] %@",
                                                        "protect", "thunderwave")).firstMatch
        scroll(until: change)
        XCTAssertTrue(change.exists)
        capture("Version comparison")
        returnToPreviousScreen()
        tap("Restore as new version")
        tap("Restore")
        XCTAssertTrue(app.buttons["Builder"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(exportText(), original)
        app.terminate()
        launch()
        XCTAssertEqual(exportText(), original)
    }
}
