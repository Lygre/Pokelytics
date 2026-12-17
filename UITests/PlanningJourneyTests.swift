import XCTest

extension JourneyTests {
    func testChooseAndLockADraftFavorite() {
        launch()
        tap("build-around", pane: .roster)
        let search = app.searchFields.firstMatch
        if !search.waitForExistence(timeout: 2), app.buttons["Search"].firstMatch.exists {
            app.buttons["Search"].firstMatch.tap()
        }
        XCTAssertTrue(search.waitForExistence(timeout: 6))
        search.tap()
        search.typeText("Kingambit\n")
        tap("favorite-kingambit")
        tap("favorite-draft")
        tap("core-apply")
        let member = app.buttons["member-kingambit"].firstMatch
        XCTAssertTrue(member.waitForExistence(timeout: 10))
        XCTAssertTrue(member.label.contains("Locked"), member.label)
        XCTAssertTrue(app.buttons["builder-lookahead"].firstMatch.waitForExistence(timeout: 6))
    }

    func testDragoniteLookaheadCancelApplyAndUndo() throws {
        launch(style: artworkStyle)
        tap("build-around", pane: .roster)
        tap("strategy-dance")
        XCTAssertTrue(app.buttons["core-lookahead"].firstMatch.waitForExistence(timeout: 6))
        capture("Dragon Dance core")
        tap("core-lookahead")
        let pair = app.buttons["best-pair"].firstMatch
        XCTAssertTrue(pair.waitForExistence(timeout: 20))
        XCTAssertTrue(pair.label.contains("Corviknight"), pair.label)
        XCTAssertTrue(pair.label.contains("Rotom-Wash"), pair.label)
        capture("Lookahead versus first pick")
        tap("best-pair")
        let apply = app.buttons["pair-apply"].firstMatch
        XCTAssertTrue(apply.waitForExistence(timeout: 6))
        capture("Pair score and exact builds")
        tap("pair-cancel")
        XCTAssertTrue(pair.waitForExistence(timeout: 6))
        tap("best-pair")
        tap("pair-apply")
        let dragonite = app.buttons["member-dragonite"].firstMatch
        XCTAssertTrue(dragonite.waitForExistence(timeout: 10))
        XCTAssertTrue(dragonite.label.contains("Locked"), dragonite.label)
        XCTAssertTrue(app.staticTexts["Gen 9 OU singles, 6 / 6"].firstMatch.exists)
        let team = exportText()
        XCTAssertTrue(team.contains("Dragonite @ Heavy-Duty Boots"), team)
        XCTAssertTrue(team.contains("Corviknight"), team)
        XCTAssertTrue(team.contains("Rotom-Wash"), team)
        tap("Undo last edit", pane: .roster)
        XCTAssertTrue(app.staticTexts["Gen 9 OU singles, 0 / 6"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(dragonite.exists)
    }

    func testLookaheadFromInsightsKeepsOriginalMembers() throws {
        launch()
        try importFixture("ground-trio")
        tab("Insights")
        tap("insights-lookahead")
        XCTAssertTrue(app.buttons["best-pair"].firstMatch.waitForExistence(timeout: 20))
        tap("best-pair")
        tap("pair-apply")
        XCTAssertTrue(app.buttons["Builder"].firstMatch.waitForExistence(timeout: 10))
        tab("Builder")
        XCTAssertTrue(app.staticTexts["Gen 9 OU singles, 5 / 6"].firstMatch.waitForExistence(timeout: 8))
        tap("Undo last edit", pane: .roster)
        scroll(until: app.staticTexts["Gen 9 OU singles, 3 / 6"].firstMatch, pane: .roster, upward: false)
    }
}
