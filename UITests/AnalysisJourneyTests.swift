import XCTest

extension JourneyTests {
    private func opponent(_ query: String, id: String, known: Bool = false) {
        tab("Coverage")
        tap("analysis-threats")
        let field = app.textFields["threat-search"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        if known { app.segmentedControls.buttons["Sets"].firstMatch.tap() }
        field.tap()
        field.typeText(query + "\n")
        let result = app.buttons[id].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        tap(id)
    }

    private func checkAttackers(_ count: Int) {
        let row = app.staticTexts["threat-attackers"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertEqual(row.label, "\(count) of 6 attackers")
    }

    func testPinnedConcernOpensCorrectGoal() throws {
        launch()
        try importFixture("ground-six")
        opponent("corviknight", id: "threat-species-corviknight")
        checkAttackers(1)
        tap("threat-pin")
        XCTAssertTrue(app.buttons["threat-pin"].label.contains("Unpin"))
        tap("threat-fix")
        XCTAssertTrue(app.buttons["run-quick"].firstMatch.waitForExistence(timeout: 10))
        tab("Builder")
        let overview = app.buttons["overview-review"].firstMatch
        scroll(until: overview, pane: .roster, upward: false)
        XCTAssertTrue(overview.label.contains("Corviknight"), overview.label)
        overview.tap()
        XCTAssertTrue(app.buttons["overview-fix-pin-species-corviknight"].waitForExistence(timeout: 5))
        capture("Pinned concern overview")
        tap("overview-fix-pin-species-corviknight")
        XCTAssertTrue(app.buttons["run-quick"].firstMatch.waitForExistence(timeout: 10))
    }

    func testSwitchFromLevitateToTypingOnly() throws {
        launch()
        try importFixture("ground-six")
        opponent("rotomwash", id: "threat-set-rotomwash-pivot", known: true)
        checkAttackers(0)
        tab("Builder")
        opponent("rotomwash", id: "threat-species-rotomwash")
        checkAttackers(2)
    }

    func testSpeedTieBenchAndResetTeraLeaveExportUntouched() throws {
        launch()
        try importFixture("ground-six")
        let original = exportText()
        tab("Coverage")
        tap("analysis-speed")
        let tie = app.descendants(matching: .any).matching(identifier: "speed-tie-156").firstMatch
        scroll(until: tie)
        capture("Speed tiers")
        tab("Weakness")
        tap("analysis-tera")
        tap("tera-dragonite")
        let ground = app.descendants(matching: .any).matching(identifier: "tera-effect-ground").firstMatch
        scroll(until: ground)
        capture("Tera preview")
        let reset = app.buttons["tera-reset"]
        scroll(until: reset, upward: false)
        reset.tap()
        XCTAssertTrue(reset.waitForNonExistence(timeout: 5))
        tab("Coverage")
        tap("analysis-dependencies")
        tap("bench-irontreads")
        let loss = app.staticTexts["Last provider lost"].firstMatch
        scroll(until: loss)
        capture("Bench preview")
        tab("Builder")
        XCTAssertEqual(exportText(), original)
    }
}
