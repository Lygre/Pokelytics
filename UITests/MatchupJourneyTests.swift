import XCTest

extension JourneyTests {
    func testMatchupSurvivesUnpinPairedEditUndoAndRelaunch() throws {
        app.launchEnvironment["POKELYTICS_PAIRED_POOL"] = "1"
        launch()
        try importFixture("ground-six")
        let original = exportText()
        tab("Coverage")
        tap("analysis-threats")
        let search = app.textFields["threat-search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("corviknight\n")
        tap("threat-species-corviknight")
        tap("threat-pin")
        tap("matchup-threat")
        let save = app.buttons["matchup-save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 8))
        tap("threat-pin")
        tab("Builder")

        func check(_ status: String) {
            tab("Coverage")
            tap("analysis-matchup-tests")
            XCTAssertTrue(app.staticTexts["2 attackers against Corviknight"].firstMatch.waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts[status].firstMatch.waitForExistence(timeout: 8))
            tab("Builder")
        }
        check("Failing")
        XCTAssertEqual(exportText(), original)

        tab("Insights")
        tap("Keep My Six")
        tap("run-quick")
        tap("quick-plan-0")
        tap("apply-plan")
        tab("Builder")
        check("Passing")
        tap("Undo last edit", pane: .roster)
        check("Failing")
        XCTAssertEqual(exportText(), original)
        app.terminate()
        launch()
        check("Failing")
    }
}
