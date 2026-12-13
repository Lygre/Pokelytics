import XCTest

extension JourneyTests {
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
