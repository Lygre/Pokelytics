import XCTest

extension JourneyTests {
    private var plannerPane: Pane { app.frame.width > 700 ? .editor : .roster }

    private func chooseDragonite() {
        tap("Add member", pane: .roster)
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2), app.buttons["Search"].firstMatch.exists {
            app.buttons["Search"].firstMatch.tap()
        }
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("Dragonite\n")
        tap("species-dragonite")
        tap("Choose Dragonite")
        XCTAssertTrue(app.buttons["suggested-build"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["recommendation-status"].firstMatch.label.contains("Types only"))
        tap("build-around", pane: .editor)
    }

    private func openCopy(_ strategy: String, keepingDraft: Bool) {
        tap("saved-teams", pane: .roster)
        let target = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Dragonite · " + strategy)).firstMatch
        scroll(until: target, pane: .centered)
        target.tap()
        if keepingDraft { tap("Keep as draft", pane: .centered) }
        XCTAssertTrue(app.buttons["Builder"].firstMatch.waitForExistence(timeout: 12))
    }

    func testSaveTwoDragonitePlansAndReopenUnfinishedFavorite() throws {
        launch()
        chooseDragonite()
        tap("strategy-band", pane: .centered)
        tap("core-cancel")
        for strategy in ["band", "encore"] {
            tap("strategy-" + strategy, pane: .centered)
            tap("core-save-copy", pane: .centered)
            XCTAssertTrue(app.descendants(matching: .any)["core-saved"].firstMatch.waitForExistence(timeout: 8))
            tap("core-cancel")
        }
        tap("build-around-done")
        app.terminate()
        launch()
        XCTAssertTrue(app.staticTexts["recommendation-status"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["recommendation-status"].firstMatch.label.contains("Types only"))
        openCopy("Choice Band", keepingDraft: true)
        XCTAssertTrue(exportText().contains("Dragonite @ Choice Band"))
        openCopy("Encore", keepingDraft: false)
        XCTAssertTrue(exportText().contains("- Encore"))
        tap("saved-teams", pane: .roster)
        tap("Unfinished teams (1)", pane: .centered)
        let draft = app.buttons.matching(NSPredicate(format: "label CONTAINS '1 members'")).firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 8))
        draft.tap()
        tap("Resume as copy", pane: .centered)
        XCTAssertTrue(app.buttons["member-dragonite"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["recommendation-status"].firstMatch.label.contains("Types only"))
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
