import XCTest

@MainActor
final class MacPlannerJourneyTests: MacJourneyCase {
    private func addSpecies(_ name: String) {
        roster("add-member")
        search(name)
        click("species-" + name.lowercased())
        click("choose-species-" + name.lowercased())
        waitFor("held-item")
    }

    private func checkStatus(_ count: Int, _ evidence: String = "Complete sets") {
        let mode = count == 6 ? "Swap" : "Add"
        expect("recommendation-status", contains: "\(mode) · \(count)/6 · \(evidence)")
        waitFor("suggested-build")
    }

    func testFirstPickMoveAndSuggestionThroughSix() {
        launch()
        addSpecies("Kingambit")
        let types = "Provisional · Types only"
        let moves = "Provisional · Known moves"
        checkStatus(1, types)
        roster("suggested-build")
        expect("recommendation-preview", contains: "Thundurus-Therian")
        click("Cancel")
        XCTAssertEqual(export(), "Kingambit")
        click("editor-add-move", in: app.scrollViews.containing(.button, identifier: "held-item").firstMatch)
        search("Iron Head")
        click("choose-move-ironhead")
        checkStatus(1, moves)
        click("editor-undo")
        checkStatus(1, types)
        var previous = "Kingambit"
        for count in 2...6 {
            roster("suggested-build")
            let reason = text(waitFor("recommendation-reason"))
            XCTAssertFalse(reason.isEmpty)
            if count == 2 { XCTAssertFalse(reason.contains("coverage"), reason) }
            let preview = text(waitFor("recommendation-set"))
            click("recommendation-apply")
            checkStatus(count, moves)
            let current = export()
            let sets = current.components(separatedBy: "\n\n")
            XCTAssertEqual(sets.count, count)
            XCTAssertEqual(sets.dropLast().joined(separator: "\n\n"), previous)
            XCTAssertEqual(sets.last, preview, "The full set and move order must match the preview")
            previous = current
        }
        XCTAssertFalse(element("add-member").exists)
        click("editor-undo")
        checkStatus(5, moves)
        XCTAssertEqual(export(), previous.components(separatedBy: "\n\n").dropLast().joined(separator: "\n\n"))
    }

    func testVerifiedStarterCanBeReusedFromSavedSets() {
        launch()
        roster("browse-sets")
        search("Dragonite")
        click("library-set-dragonite-dance")
        click("library-apply")
        checkStatus(1)
        let set = export()
        XCTAssertTrue(set.contains("Dragonite @") && set.contains("- Dragon Dance"))
        app.typeKey("s", modifierFlags: .command)
        app.typeKey("n", modifierFlags: .command)
        waitFor("start-import")
        roster("browse-sets")
        click("Saved sets")
        click(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'library-set-saved/'")).firstMatch)
        click("library-apply")
        checkStatus(1)
        XCTAssertEqual(export(), set)
    }
}

extension MacPlannerJourneyTests {
    func testPinnedTrioSwapRespectsLockedTeammateAndUndo() throws {
        launch()
        try importTeam(fixture("ground-trio"))
        let original = export()
        roster("member-irontreads")
        click("editor-lock")
        app.typeKey("4", modifierFlags: .command)
        click("Swap")
        click("Constraints and preferences")
        click("pin-incoming")
        click("filter-incoming")
        app.typeText("rillaboom-band")
        click(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Rillaboom' OR title BEGINSWITH 'Rillaboom'")).firstMatch)
        click("pin-outgoing")
        let locked = app.menuItems["Iron Treads (locked)"].firstMatch
        XCTAssertTrue(locked.exists)
        XCTAssertFalse(locked.isEnabled)
        XCTAssertTrue(app.menuItems["Any unlocked member"].firstMatch.isEnabled)
        click(app.menuItems["Kingambit"].firstMatch)
        click("Done")
        let result = "recommend-rillaboom-band-kingambit"
        click(result)
        expect("recommendation-preview", contains: "Rillaboom")
        click("Cancel")
        click(result)
        click("recommendation-apply")
        XCTAssertTrue(element("recommendation-apply").waitForNonExistence(timeout: 8))
        app.typeKey("1", modifierFlags: .command)
        let edited = export()
        XCTAssertTrue(edited.hasPrefix("Rillaboom @ Choice Band"))
        XCTAssertEqual(edited.components(separatedBy: "\n\n").dropFirst(), original.components(separatedBy: "\n\n").dropFirst())
        try attachExport(edited, scenario: "swap")
        click("editor-undo")
        XCTAssertEqual(export(), original)
    }

    private func startDance() {
        addSpecies("Dragonite")
        roster("build-around")
        click("strategy-dance")
        click("core-apply")
        checkStatus(4)
    }

    private func pin(_ slot: String, _ build: String) {
        waitFor("pair-count", timeout: 30)
        click("pin-" + slot)
        click("finish-search")
        app.typeText(build)
        click("try-" + build)
        XCTAssertTrue(element("finish-search").waitForNonExistence(timeout: 8))
    }

    private func chooseFinalTwo() {
        pin("fifth", "greattusk-offensive")
        pin("sixth", "clefable-rocks")
        expect("pair-count", contains: "1 species · 1 build")
        click("best-pair")
    }

    func testFavoritePairedPreviewCancelAndAtomicUndo() throws {
        launch()
        startDance()
        let core = export()
        XCTAssertTrue(core.contains("- Dragon Dance"))
        roster("builder-lookahead")
        click("finish-hazards")
        expect("pair-count", contains: "499", timeout: 30)
        chooseFinalTwo()
        click("pair-cancel")
        click("best-pair")
        click("pair-apply")
        checkStatus(6)
        let complete = export()
        XCTAssertTrue(complete.hasPrefix(core + "\n\nGreat Tusk @"))
        XCTAssertTrue(complete.contains("\n\nClefable @"))
        try attachExport(complete, scenario: "dance")
        click("editor-undo")
        checkStatus(4)
        XCTAssertEqual(export(), core)
    }

    func testFifthOnlyRetainsSixthRequirementWhenReopeningPlanner() throws {
        launch()
        try importTeam(fixture("ground-six", first: 4))
        let core = export()
        app.typeKey("4", modifierFlags: .command)
        click("insights-lookahead")
        chooseFinalTwo()
        click("pair-first-only")
        XCTAssertTrue(element("pair-apply").waitForNonExistence(timeout: 8))
        expect("pair-count", contains: "1 species · 1 build")
        click("finish-close")
        app.typeKey("1", modifierFlags: .command)
        checkStatus(5)
        let fifth = export()
        XCTAssertTrue(fifth.hasPrefix(core + "\n\nGreat Tusk @"))
        roster("builder-lookahead")
        expect("pair-count", contains: "1 species · 1 build")
        click("best-pair")
        click("pair-apply")
        checkStatus(6)
        let complete = export()
        XCTAssertTrue(complete.hasPrefix(fifth + "\n\nClefable @"))
        try attachExport(complete, scenario: "nonTemplate")
    }
}

extension MacPlannerJourneyTests {
    func testAdaptiveCompareLearnReviewCopyAndUndo() throws {
        launch()
        startDance()
        let original = export()
        roster("builder-lookahead")
        click("explore-finishes")
        click("adaptive-hazards")
        click("adaptive-split")
        click("adaptive-search")
        expect("adaptive-count", contains: "124 eligible pairs · 19 efficient pairs", timeout: 45)
        click("adaptive-help")
        click("prefer-b")
        expect("adaptive-leader", contains: "Blissey + Iron Treads")
        let leader = text(element("adaptive-leader"))
        click("adaptive-strategy-review")
        click("review-example")
        expect("review-question", contains: "Heal Bell")
        click("review-preview")
        waitFor("review-packet")
        click("review-local")
        expect("review-result", contains: "342")
        click("review-close")
        XCTAssertEqual(text(waitFor("adaptive-leader")), leader)
        click("Undo answer")
        waitFor("Balanced starting point")
        waitFor("2 tied for first")
        click("adaptive-help")
        click("prefer-b")
        expect("adaptive-leader", contains: leader)
        click("adaptive-compare-winner")
        click("adaptive-copies")
        click("adaptive-confirm")
        XCTAssertTrue(element("adaptive-confirm").waitForNonExistence(timeout: 8))
        click("adaptive-top-preview")
        click("pair-apply")
        checkStatus(6)
        let learned = export()
        XCTAssertTrue(learned.hasPrefix(original))
        XCTAssertTrue(learned.contains("Blissey") && learned.contains("Iron Treads @ Leftovers"))
        try attachExport(learned, scenario: "learned")
        click("editor-undo")
        checkStatus(4)
        XCTAssertEqual(export(), original)
        openSaved("Plan A · ", keepingDraft: true)
        let alternative = export()
        XCTAssertTrue(alternative.hasPrefix(original))
        XCTAssertNotEqual(alternative, learned)
        openSaved("Plan B · ")
        XCTAssertEqual(export(), learned)
    }

    func testOfflineFavoriteBoundedCompletion() throws {
        launch()
        click("builder-adaptive")
        click("adaptive-prompt")
        app.typeText("Build around pivot Rotom-Wash\n")
        click("adaptive-use-favorite")
        click("adaptive-mode")
        click(app.menuItems["Plan the remaining slots"].firstMatch)
        click("adaptive-search")
        waitFor("adaptive-count", timeout: 90)
        click("adaptive-first-plan")
        click("adaptive-apply")
        checkStatus(6)
        let complete = export()
        XCTAssertTrue(complete.hasPrefix("Rotom-Wash @"))
        XCTAssertEqual(complete.components(separatedBy: "\n\n").count, 6)
        try attachExport(complete, scenario: "earlyFavorite")
    }
}

extension MacPlannerJourneyTests {
    func testKeepMySixDeepSpeedPreviewAndCancel() throws {
        app.launchEnvironment["POKELYTICS_DRAGON_POOL"] = "1"
        launch()
        let bulky = try fixture("ground-six").replacingOccurrences(
            of: "252 Atk / 4 SpD / 252 Spe\nAdamant Nature\n- Earthquake",
            with: "252 HP / 252 Atk / 4 SpD\nAdamant Nature\n- Earthquake")
        importTeam(bulky)
        let original = export()
        app.typeKey("4", modifierFlags: .command)
        click("Keep My Six")
        let panel = app.scrollViews.containing(.any, identifier: "run-deep").firstMatch
        click("run-deep", in: panel)
        waitFor("deep-plan-0", timeout: 45)
        click("deep-plan-0", in: panel)
        expect("active-speed-dragonite", contains: "196")
        expect("active-speed-dragonite", contains: "284")
        click("Cancel")
        app.typeKey("1", modifierFlags: .command)
        XCTAssertEqual(export(), original)
    }
}

extension MacPlannerJourneyTests {
    func testAllLockedStopsSwapsAndUnlockingOnlyOneConstrainsReplacement() throws {
        launch()
        try importTeam(fixture("ground-six"))
        let original = export()
        for member in ["kingambit", "irontreads", "dragonite", "primarina", "dragapult", "clefable"] {
            roster("member-" + member)
            click("editor-lock")
        }
        let repair = "Unlock a member in the set editor to compare swaps."
        let guidance = app.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", repair, repair)).firstMatch
        XCTAssertTrue(guidance.waitForExistence(timeout: 15))
        XCTAssertFalse(element("suggested-build").exists)
        XCTAssertEqual(export(), original)

        click("editor-lock")
        checkStatus(6)
        roster("suggested-build")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value == 'Replace Clefable' OR label == 'Replace Clefable'"))
            .firstMatch.waitForExistence(timeout: 8))
        click("recommendation-apply")
        let revised = export().components(separatedBy: "\n\n")
        XCTAssertEqual(revised.count, 6)
        XCTAssertEqual(revised.dropLast(), original.components(separatedBy: "\n\n").dropLast())
        XCTAssertNotEqual(revised.last, original.components(separatedBy: "\n\n").last)
        click("editor-undo")
        XCTAssertEqual(export(), original)
    }
}
