import XCTest

extension JourneyTests {
    private var plannerPane: Pane { app.frame.width > 700 ? .editor : .roster }

    private func chooseDragonite() {
        tap("add-member", pane: .roster)
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2), app.buttons["Search"].firstMatch.exists {
            app.buttons["Search"].firstMatch.tap()
        }
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("Dragonite\n")
        tap("species-dragonite")
        tap("choose-species-dragonite")
        XCTAssertTrue(app.buttons["suggested-build"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["recommendation-status"].firstMatch.label.contains("Types only"))
        tap("build-around", pane: .editor)
    }

    private func chooseFinish(_ slot: String, _ id: String) {
        let button = app.buttons["pin-" + slot].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 12))
        tap("pin-" + slot)
        let field = app.textFields["finish-search"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText(id)
        tap("try-" + id, pane: .centered)
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
    }

    private func expectOptions(_ species: Int, _ builds: Int) {
        let counter = app.staticTexts["pair-count"].firstMatch
        let label = "\(species) species · \(builds) " + (builds == 1 ? "build" : "builds")
        let predicate = NSPredicate(format: "exists == true AND label CONTAINS %@", label)
        wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: counter)], timeout: 12)
    }

    private func flipProviders() {
        let toggle = app.switches["separate-providers"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    private func previewBest() {
        let pair = app.buttons["best-pair"].firstMatch
        scroll(until: pair, pane: plannerPane)
        pair.tap()
        XCTAssertTrue(app.buttons["pair-apply"].firstMatch.waitForExistence(timeout: 10))
    }

    private func openPlanner() {
        let start = app.buttons["builder-lookahead"].firstMatch
        scroll(until: start, pane: plannerPane, upward: false)
        start.tap()
        XCTAssertTrue(app.staticTexts["pair-count"].firstMatch.waitForExistence(timeout: 12))
    }

    private func openCopy(_ strategy: String, keepingDraft: Bool) {
        tap("saved-teams", pane: .roster)
        selectSavedRow("Dragonite · " + strategy, prefix: true)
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
        try attachExport(exportText(), scenario: "band")
        openCopy("Encore", keepingDraft: false)
        try attachExport(exportText(), scenario: "encore")
        tap("saved-teams", pane: .roster)
        tap("Unfinished teams (1)", pane: .centered)
        let draft = app.buttons.matching(NSPredicate(format: "label CONTAINS '1 members'")).firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 8))
        draft.tap()
        tap("Resume as copy", pane: .centered)
        XCTAssertTrue(app.buttons["member-dragonite"].firstMatch.waitForExistence(timeout: 10))
        // Returning from Saved teams may preserve the roster's scroll position.
        let status = app.staticTexts["recommendation-status"].firstMatch
        scroll(until: status, pane: plannerPane, upward: false)
        XCTAssertTrue(status.label.contains("Types only"))
    }

    func testDragoniteLookaheadCancelApplyAndUndo() throws {
        launch(style: artworkStyle)
        chooseDragonite()
        tap("strategy-dance", pane: .centered)
        capture("Dragon Dance core")
        tap("core-apply")
        XCTAssertTrue(app.buttons["core-apply"].firstMatch.waitForNonExistence(timeout: 10))
        if app.frame.width <= 700 { returnToPreviousScreen() }
        openPlanner()
        tap("finish-hazards")
        let count = app.staticTexts["pair-count"].firstMatch
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label CONTAINS '499'"),
                                             object: count)], timeout: 15)
        chooseFinish("fifth", "rotomwash-pivot")
        expectOptions(4, 4)
        flipProviders()
        expectOptions(0, 0)
        capture("Rotom and separate providers")
        XCTAssertFalse(app.buttons["best-pair"].firstMatch.exists)
        let repair = app.buttons["finish-repair-allowoneteammatetoprovidebothmoves"].firstMatch
        scroll(until: repair, pane: plannerPane)
        XCTAssertTrue(repair.label.contains("4 species · 4 builds"), repair.label)
        repair.tap()
        expectOptions(4, 4)
        let pin = app.buttons["pin-fifth"].firstMatch
        scroll(until: pin, pane: plannerPane, upward: false)
        XCTAssertTrue(pin.label.contains("Rotom-Wash"))
        XCTAssertEqual(app.switches["separate-providers"].firstMatch.value as? String, "0")
        chooseFinish("fifth", "greattusk-bulky")
        expectOptions(69, 113)
        chooseFinish("fifth", "greattusk-offensive")
        expectOptions(15, 16)
        chooseFinish("sixth", "clefable-rocks")
        expectOptions(1, 1)
        previewBest()
        capture("Two-pick preview")
        tap("pair-cancel")
        previewBest()
        tap("pair-apply")
        XCTAssertTrue(app.buttons["pair-apply"].firstMatch.waitForNonExistence(timeout: 10))
        tap("Undo last edit", pane: .roster)
        openPlanner()
        chooseFinish("fifth", "greattusk-offensive")
        chooseFinish("sixth", "clefable-rocks")
        previewBest()
        tap("pair-apply")
        XCTAssertTrue(app.buttons["pair-apply"].firstMatch.waitForNonExistence(timeout: 10))
        tap("Save changes", pane: .roster)
        app.terminate()
        launch()
        let team = exportText()
        XCTAssertTrue(team.contains("Great Tusk"))
        XCTAssertTrue(team.contains("Clefable"))
        try attachExport(team, scenario: "dance")
        tab("Insights")
        XCTAssertTrue(app.buttons["Swap"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Keep My Six"].firstMatch.exists)
        XCTAssertFalse(app.buttons["insights-lookahead"].firstMatch.exists)
    }

    func testLookaheadFromInsightsKeepsOriginalMembers() throws {
        launch()
        try importFixture("ground-six", firstMembers: 4)
        let original = exportText()
        tab("Insights")
        tap("insights-lookahead")
        chooseFinish("fifth", "greattusk-offensive")
        chooseFinish("sixth", "clefable-rocks")
        previewBest()
        tap("pair-first-only", pane: .centered)
        XCTAssertTrue(app.buttons["pair-apply"].firstMatch.waitForNonExistence(timeout: 10))
        expectOptions(1, 1)
        tap("finish-close")
        tab("Builder")
        let five = exportText()
        XCTAssertTrue(five.hasPrefix(original + "\n\nGreat Tusk @ Booster Energy"))
        XCTAssertEqual(five.components(separatedBy: "\n\n").count, 5)
        openPlanner()
        expectOptions(1, 1)
        previewBest()
        tap("pair-apply")
        XCTAssertTrue(app.buttons["pair-apply"].firstMatch.waitForNonExistence(timeout: 10))
        let six = exportText()
        XCTAssertTrue(six.hasPrefix(five + "\n\nClefable @ Leftovers"))
        try attachExport(six, scenario: "nonTemplate")
        tap("Undo last edit", pane: .roster)
        XCTAssertEqual(exportText(), five)
        tap("Undo last edit", pane: .roster)
        XCTAssertEqual(exportText(), original)
    }
}

extension JourneyTests {
    private func searchSplitReference() {
        chooseDragonite()
        tap("strategy-dance", pane: .centered)
        tap("core-apply")
        XCTAssertTrue(app.buttons["core-apply"].firstMatch.waitForNonExistence(timeout: 10))
        if app.frame.width <= 700 { returnToPreviousScreen() }
        openPlanner()
        XCTAssertTrue(app.buttons["explore-finishes"].firstMatch.waitForExistence(timeout: 8))
        tap("explore-finishes", pane: plannerPane)
        tap("adaptive-hazards")
        let providers = app.switches["adaptive-split"].firstMatch
        XCTAssertTrue(providers.waitForExistence(timeout: 5))
        // A fractional tap on the wide iPad row can miss the actual switch.
        let thumb = providers.switches.firstMatch
        if thumb.exists { thumb.tap() }
        else {
            providers.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: -26, dy: 0)).tap()
        }
        XCTAssertEqual(providers.value as? String, "1")
        tap("adaptive-search")
        let count = app.staticTexts["adaptive-count"].firstMatch
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label CONTAINS '124 eligible pairs' AND label CONTAINS '19 efficient pairs'"), object: count)], timeout: 15)
    }

    func testAdaptiveStrategyReviewOfflineSurvivesRotationAndPreservesLeader() throws {
        launch(plannerArguments: ["-offlineCopilot"])
        searchSplitReference()
        tap("adaptive-help")
        XCTAssertTrue(app.buttons["prefer-b"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["adaptive-strategy-review"].firstMatch.exists)
        tap("prefer-b", pane: .centered)
        let leader = app.staticTexts["adaptive-leader"].firstMatch
        scroll(until: leader, pane: plannerPane)
        let before = leader.label
        XCTAssertTrue(before.contains("Blissey + Iron Treads"))
        tap("adaptive-strategy-review", pane: plannerPane)

        let question = app.descendants(matching: .any)["review-question"].firstMatch
        scroll(until: question, pane: plannerPane)
        let initial = question.value as? String ?? ""
        XCTAssertTrue(initial.isEmpty || initial == question.placeholderValue)
        tap("review-example", pane: plannerPane)
        let prompt = try XCTUnwrap(question.value as? String)
        XCTAssertTrue(prompt.contains("Speed") && prompt.contains("Heal Bell") && prompt.contains("Ground"))
        tap("review-preview", pane: plannerPane)
        let packet = app.staticTexts["review-packet"].firstMatch
        XCTAssertTrue(packet.waitForExistence(timeout: 8))
        tap("review-local", pane: plannerPane)
        let result = app.staticTexts["review-result"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Local review"].firstMatch.isHittable)
        let answer = result.label
        XCTAssertTrue(answer.contains("342"))
        capture("Strategy Review verified Speed and costs")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        XCTAssertEqual(result.label, answer)
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        XCTAssertEqual(result.label, answer)
        tap("review-close", pane: plannerPane)
        XCTAssertTrue(result.waitForNonExistence(timeout: 8))
        scroll(until: leader, pane: plannerPane, upward: false)
        XCTAssertEqual(leader.label, before)
        tap("Undo answer", pane: plannerPane)
        let prior = app.staticTexts["Balanced starting point"].firstMatch
        scroll(until: prior, pane: plannerPane, upward: false)
        XCTAssertTrue(app.buttons["2 tied for first"].firstMatch.exists)
    }

    func testReviewSelectedPairAndTighterCapStayIndependent() throws {
        launch(plannerArguments: ["-offlineCopilot"])
        searchSplitReference()
        tap("adaptive-help")
        tap("prefer-b", pane: .centered)
        tap("adaptive-compare-winner", pane: plannerPane)
        tap("review-comparison", pane: .centered)
        tap("Add a third plan", pane: plannerPane)
        tap("review-alternative", pane: .centered)
        tap("Remove plan C", pane: plannerPane)
        XCTAssertTrue(app.buttons["Add a third plan"].firstMatch.waitForExistence(timeout: 5))
        tap("review-close")
        XCTAssertTrue(app.buttons["adaptive-copies"].firstMatch.waitForExistence(timeout: 8))
        tap("Done")
        let goals = app.buttons["Choose goals manually"].firstMatch
        scroll(until: goals, pane: plannerPane, upward: false)
        goals.tap()
        tap("Set Ground cap", pane: .centered)
        tap("Done")
        tap("adaptive-search", pane: plannerPane)
        let changes = app.buttons["compare-searches"].firstMatch
        XCTAssertTrue(changes.waitForExistence(timeout: 12))
        XCTAssertTrue(changes.isHittable, "Replaying the preference should keep the search comparison in view")
        changes.tap()
        let counts = app.staticTexts["review-cap-counts"].firstMatch
        scroll(until: counts, pane: .roster)
        let summary = counts.label
        XCTAssertTrue(summary.contains("33 pairs"))
        XCTAssertTrue(summary.contains("22"))
        capture("Strategy Review cap proof")
        tap("review-example", pane: plannerPane)
        tap("review-preview", pane: plannerPane)
        tap("review-local", pane: plannerPane)
        let result = app.staticTexts["review-result"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertEqual(result.label, summary)
        tap("review-close")
        XCTAssertTrue(app.staticTexts["adaptive-count"].firstMatch.label.contains("91 eligible pairs"))
    }

    func testAdaptiveTradeOffsLearnSaveApplyAndUndo() throws {
        launch(style: "Dark")
        searchSplitReference()
        // A player can compare actual alternatives without first answering a question.
        let compare = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Compare ' AND label CONTAINS ' + '")).firstMatch
        // On a short display the count may be the last visible row.
        scroll(until: compare, pane: plannerPane)
        XCTAssertTrue(compare.waitForExistence(timeout: 8))
        XCTAssertTrue(compare.isHittable)
        capture("Adaptive results")
        tap("adaptive-help")
        XCTAssertTrue(app.buttons["prefer-b"].firstMatch.waitForExistence(timeout: 8))
        capture("Adaptive comparison")
        tap("prefer-b", pane: .centered)
        let leader = app.staticTexts["adaptive-leader"].firstMatch
        scroll(until: leader, pane: plannerPane)
        XCTAssertTrue(leader.label.contains("Blissey + Iron Treads"))
        tap("adaptive-compare-winner")
        tap("adaptive-copies", pane: .centered)
        tap("adaptive-confirm", pane: .centered)
        XCTAssertTrue(app.buttons["adaptive-confirm"].firstMatch.waitForNonExistence(timeout: 10))
        let top = app.buttons["adaptive-top-preview"].firstMatch
        // Match Explore finishes' split threshold. In portrait the iPad mini
        // has a single list, with the saved comparison above the results.
        scroll(until: top, pane: plannerPane, upward: app.frame.width < 790)
        top.tap()
        tap("pair-apply")
        XCTAssertTrue(app.buttons["pair-apply"].firstMatch.waitForNonExistence(timeout: 10))
        let learned = exportText()
        XCTAssertTrue(learned.contains("Blissey") && learned.contains("Iron Treads @ Leftovers"))
        try attachExport(learned, scenario: "learned")
        tap("Undo last edit", pane: .roster)
        let four = exportText()
        XCTAssertEqual(four.components(separatedBy: "\n\n").count, 4)
        XCTAssertTrue(learned.hasPrefix(four + "\n\n"))
        openPlanner()
        tap("finish-close")
        app.terminate()
        launch()
        XCTAssertEqual(exportText(), four)
        tap("saved-teams", pane: .roster)
        selectSavedRow("Plan A · ", prefix: true)
        tap("Keep as draft", pane: .centered)
        waitForLibraryClose()
        let first = exportText()
        XCTAssertTrue(first.hasPrefix(four + "\n\n"))
        XCTAssertEqual(first.components(separatedBy: "\n\n").count, 6)
        XCTAssertNotEqual(first, learned)
        tap("saved-teams", pane: .roster)
        selectSavedRow("Plan B · ", prefix: true)
        waitForLibraryClose()
        XCTAssertEqual(exportText(), learned)
        tap("saved-teams", pane: .roster)
        selectSavedRow("Plan A · ", prefix: true)
        waitForLibraryClose()
        XCTAssertEqual(exportText(), first)
    }
}

extension JourneyTests {
    func testAdaptiveInsightsScriptedRequestAndReviewedGoals() throws {
        launch(plannerArguments: ["-fakeCopilot"])
        chooseDragonite()
        tap("strategy-dance", pane: .centered)
        tap("core-apply")
        XCTAssertTrue(app.buttons["core-apply"].firstMatch.waitForNonExistence(timeout: 10))
        if app.frame.width <= 700 { returnToPreviousScreen() }
        tab("Insights")
        tap("insights-lookahead")
        tap("explore-finishes", pane: plannerPane)
        let prompt = app.textFields["adaptive-prompt"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        prompt.tap()
        prompt.typeText("Keep these four. I need Stealth Rock and Rapid Spin on different teammates.\n")
        XCTAssertTrue(app.staticTexts["adaptive-response"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["adaptive-count"].firstMatch.exists)
        tap("adaptive-search")
        let count = app.staticTexts["adaptive-count"].firstMatch
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label CONTAINS '124 eligible pairs' AND label CONTAINS '19 efficient pairs'"), object: count)], timeout: 15)
        tap("adaptive-help")
        tap("prefer-b", pane: .centered)
        let leader = app.staticTexts["adaptive-leader"].firstMatch
        scroll(until: leader)
        XCTAssertTrue(leader.label.contains("Blissey + Iron Treads"))
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(leader.waitForExistence(timeout: 8))
        XCUIDevice.shared.orientation = .portrait
        tap("Undo answer")
        let prior = app.staticTexts["Balanced starting point"].firstMatch
        scroll(until: prior, pane: plannerPane, upward: false)
        XCTAssertTrue(prior.exists)
        XCTAssertTrue(app.buttons["2 tied for first"].firstMatch.exists)

        // Follow the projection through its accessible list, so a precise
        // touch location on a Swift Charts mark is never required.
        if app.frame.width < 790 { tap("Trade-off chart", pane: plannerPane) }
        tap("Swap axes", pane: .roster)
        let list = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'List all '")).firstMatch
        scroll(until: list, pane: .roster)
        list.tap()
        let point = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'trade-off-point-'")).firstMatch
        scroll(until: point, pane: .roster)
        capture("Adaptive chart and linked list")
        point.tap()
        let preview = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Preview ' AND label CONTAINS ' + '")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
    }

    func testAdaptiveNamedFavoriteOfflineBoundedPreviewAndExport() throws {
        launch(plannerArguments: ["-offlineCopilot"])
        tap("builder-adaptive", pane: .roster)
        let prompt = app.textFields["adaptive-prompt"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        prompt.tap()
        prompt.typeText("Build around pivot Rotom-Wash\n")
        tap("adaptive-use-favorite", pane: .centered)
        tap("adaptive-mode")
        tap("Plan the remaining slots")
        tap("adaptive-search")
        let result = app.staticTexts["adaptive-count"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 70))
        let initial = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Width 12 ·'")).firstMatch
        scroll(until: initial, pane: plannerPane)
        tap("Search wider", pane: plannerPane)
        let wider = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Width 24 ·'")).firstMatch
        XCTAssertTrue(wider.waitForExistence(timeout: 120))
        XCTAssertTrue(wider.label.contains("examined") && wider.label.contains("branches skipped"))
        tap("adaptive-first-plan", pane: plannerPane)
        XCTAssertTrue(app.buttons["adaptive-apply"].firstMatch.waitForExistence(timeout: 15))
        app.navigationBars["Preview changes"].buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["adaptive-apply"].firstMatch.waitForNonExistence(timeout: 10))
        tap("adaptive-first-plan", pane: plannerPane)
        XCTAssertTrue(app.buttons["adaptive-apply"].firstMatch.waitForExistence(timeout: 15))
        capture("Offline bounded preview")
        tap("adaptive-apply")
        XCTAssertTrue(app.buttons["adaptive-apply"].firstMatch.waitForNonExistence(timeout: 15))
        let exported = exportText()
        XCTAssertTrue(exported.contains("Rotom-Wash"))
        XCTAssertEqual(exported.components(separatedBy: "Ability: ").count - 1, 6)
        try attachExport(exported, scenario: "earlyFavorite")
    }
}
