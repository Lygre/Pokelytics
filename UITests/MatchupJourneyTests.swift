import XCTest

extension JourneyTests {
    func testSpeedConditionsIncludeOtherStagesAndQuickFeetStatus() throws {
        launch()
        try importFixture("ground-six")
        tab("Coverage")
        tap("analysis-matchup-tests")
        tap("matchup-add")
        tap("Your side", pane: .centered)
        // Paradox abilities compare all five stats. Quick Feet also works
        // with status conditions other than paralysis.
        let attack = app.descendants(matching: .any)["matchup-stage-atk"].firstMatch
        scroll(until: attack, pane: .centered)
        XCTAssertTrue(attack.isEnabled)
        tap("matchup-status", pane: .centered)
        let burn = app.buttons["Burn"].firstMatch
        XCTAssertTrue(burn.waitForExistence(timeout: 5))
        burn.tap()
        let updated = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Your side' AND label CONTAINS 'BRN'"))
        XCTAssertTrue(updated.firstMatch.waitForExistence(timeout: 5))
    }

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
