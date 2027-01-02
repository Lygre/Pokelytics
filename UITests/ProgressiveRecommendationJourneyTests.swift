import UIKit
import XCTest

extension JourneyTests {
    private func chooseKingambit() {
        tap("add-member", pane: .roster)
        let search = app.searchFields.firstMatch
        if !search.waitForExistence(timeout: 2), app.buttons["Search"].firstMatch.exists {
            app.buttons["Search"].firstMatch.tap()
        }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Kingambit\n")
        tap("species-kingambit")
        tap("choose-species-kingambit")
        XCTAssertTrue(app.navigationBars["Kingambit"].firstMatch.waitForExistence(timeout: 8))
    }

    private var suggestedBuild: XCUIElement { app.buttons["suggested-build"].firstMatch }
    private var previewHeading: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "recommendation-preview").firstMatch
    }

    private func checkSuggestion(_ count: Int, _ evidence: String) {
        let status = app.staticTexts["recommendation-status"].firstMatch
        let mode = count == 6 ? "Swap" : "Add"
        let expected = "\(mode) · \(count)/6 · \(evidence)"
        let updated = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND label == %@", expected), object: status
        )
        wait(for: [updated], timeout: 15)
        XCTAssertTrue(suggestedBuild.waitForExistence(timeout: 5))
        XCTAssertTrue(suggestedBuild.isHittable)
        print("Builder · \(status.label) · \(suggestedBuild.label)")
    }

    func testProgressiveFirstPickThroughSix() throws {
        launch(style: artworkStyle)
        chooseKingambit()
        let types = "Provisional · Types only"
        let moves = "Provisional · Known moves"
        checkSuggestion(1, types)
        let first = suggestedBuild.label
        XCTAssertTrue(first.contains("Thundurus-Therian") && first.contains("Heavy-Duty Boots"), first)
        capture("First teammate for Kingambit")
        suggestedBuild.tap()
        XCTAssertTrue(previewHeading.waitForExistence(timeout: 8))
        XCTAssertTrue(previewHeading.label.contains("Thundurus-Therian"), previewHeading.label)
        app.buttons["Cancel"].firstMatch.tap()
        checkSuggestion(1, types)
        XCTAssertEqual(suggestedBuild.label, first)

        var previews = ["Kingambit"]
        for count in 1...5 {
            let suggestion = suggestedBuild.label
            suggestedBuild.tap()
            XCTAssertTrue(previewHeading.waitForExistence(timeout: 8))
            let name = try XCTUnwrap(previewHeading.label.components(separatedBy: ",").first)
            XCTAssertFalse(name.isEmpty)
            XCTAssertTrue(suggestion.contains(name), "\(suggestion) vs \(name)")
            let reason = app.staticTexts["recommendation-reason"].firstMatch
            scroll(until: reason)
            XCTAssertFalse(reason.label.isEmpty)
            XCTAssertTrue(suggestion.contains(reason.label), suggestion)
            let set = app.descendants(matching: .any)["recommendation-set"].firstMatch
            scroll(until: set)
            previews.append(set.label)
            tap("recommendation-apply")
            checkSuggestion(count + 1, moves)
            XCTAssertTrue(app.navigationBars[name].firstMatch.waitForExistence(timeout: 5), name)
        }
        capture("Six members with Kingambit unfinished")
        if app.frame.width <= 700 { returnToPreviousScreen() }
        XCTAssertEqual(exportText().components(separatedBy: "\n\n"), previews)
        if app.frame.width <= 700 { tap("member-walkingwake", pane: .roster) }
        tap("editor-undo", pane: .editor)
        checkSuggestion(5, moves)
        let next = suggestedBuild.label
        if app.frame.width <= 700 {
            returnToPreviousScreen()
            // The bottom of the pick can be tappable with its header still offscreen.
            scroll(until: app.staticTexts["recommendation-status"].firstMatch, pane: .roster, upward: false)
            checkSuggestion(5, moves)
            XCTAssertEqual(next, suggestedBuild.label)
        }
        let kingambit = app.buttons["member-kingambit"].firstMatch
        scroll(until: kingambit, pane: .roster)
        XCTAssertTrue(kingambit.isHittable)
    }

    func testProgressiveMoveInSameEditor() throws {
        launch(style: artworkStyle)
        chooseKingambit()
        checkSuggestion(1, "Provisional · Types only")
        tap("editor-add-move", pane: .editor)
        let search = app.searchFields.firstMatch
        if !search.waitForExistence(timeout: 2), app.buttons["Search"].firstMatch.exists {
            app.buttons["Search"].firstMatch.tap()
        }
        scroll(until: search, upward: false)
        search.tap()
        search.typeText("Iron Head\n")
        tap("choose-move-ironhead")
        scroll(until: suggestedBuild, pane: .editor, upward: false)
        checkSuggestion(1, "Provisional · Known moves")
        capture("Iron Head updates the suggestion")
        tap("editor-undo", pane: .editor)
        checkSuggestion(1, "Provisional · Types only")
    }

    func testCompleteStarterFromLibrary() throws {
        launch()
        tap("browse-sets", pane: .roster)
        tap("Saved sets")
        XCTAssertTrue(app.staticTexts["No saved teams"].firstMatch.waitForExistence(timeout: 10))
        tap("Verified sets")
        let search = app.searchFields.firstMatch
        if !search.waitForExistence(timeout: 2), app.buttons["Search"].firstMatch.exists {
            app.buttons["Search"].firstMatch.tap()
        }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Dragonite\n")
        tap("library-set-dragonite-dance")
        tap("library-apply")
        checkSuggestion(1, "Complete sets")
        let starter = exportText()
        let fixture = try fixtureText("ground-trio").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(starter, fixture.components(separatedBy: "\n\n").last)
        tap("Save changes", pane: .roster)
        tap("saved-teams", pane: .roster)
        tap("Create team")
        waitForLibraryClose()
        tap("browse-sets", pane: .roster)
        tap("Saved sets")
        let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'library-set-saved/'")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertTrue(saved.label.contains("Dragonite"))
        saved.tap()
        let local = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved locally.'")).firstMatch
        scroll(until: local, pane: .centered)
        tap("library-apply", pane: .centered)
        checkSuggestion(1, "Complete sets")
        XCTAssertEqual(exportText(), starter)
    }

    func testImpossibleIncomingPinCanBeClearedWithoutChangingPartialTeam() {
        launch()
        chooseKingambit()
        checkSuggestion(1, "Provisional · Types only")
        if app.frame.width <= 700 { returnToPreviousScreen() }
        tab("Insights")
        tap("Constraints and preferences")
        tap("pin-incoming")
        let filter = app.textFields["filter-incoming"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        filter.tap()
        filter.typeText("kingambit-vest\n")
        let conflict = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Kingambit · Trade setup'")).firstMatch
        XCTAssertTrue(conflict.waitForExistence(timeout: 5))
        conflict.tap()
        tap("Done")
        let repair = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Unpin the incoming set'")).firstMatch
        scroll(until: repair)
        XCTAssertTrue(repair.label.contains("Restores"))
        XCTAssertFalse(app.buttons["recommend-kingambit-vest-add"].firstMatch.exists)
        repair.tap()
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'recommend-' AND identifier ENDSWITH '-add'"))
        let recovered = choices.firstMatch
        scroll(until: recovered, upward: false)
        XCTAssertTrue(recovered.label.contains("Types only"))
        recovered.tap()
        XCTAssertTrue(previewHeading.waitForExistence(timeout: 8))
        tap("Cancel")
        tab("Builder")
        XCTAssertEqual(exportText(), "Kingambit")
    }

    func testAllLockedSwapGuidanceOpensCorrectEditorAndUnlockRestoresChoices() throws {
        launch()
        try importFixture("ground-trio", firstMembers: 1)
        let original = exportText()
        let member = app.buttons["member-kingambit"].firstMatch
        scroll(until: member, pane: .roster, upward: false)
        member.tap()
        func flipLock(from source: String, to target: String) {
            let toggle = app.switches["editor-lock"].firstMatch
            scroll(until: toggle, pane: .editor)
            XCTAssertEqual(toggle.value as? String, source)
            let thumb = toggle.switches.firstMatch
            if thumb.exists { thumb.tap() }
            else {
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                    .withOffset(CGVector(dx: -26, dy: 0)).tap()
            }
            XCTAssertEqual(toggle.value as? String, target)
            if app.frame.width <= 700 { returnToPreviousScreen() }
        }
        flipLock(from: "0", to: "1")
        tap("Save changes", pane: .roster)
        app.terminate()
        launch()
        tab("Insights")
        tap("Swap")
        let repair = app.buttons["Edit a member to unlock swaps"].firstMatch
        XCTAssertTrue(repair.waitForExistence(timeout: 10))
        let swap = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'recommend-' AND identifier ENDSWITH '-kingambit'")).firstMatch
        XCTAssertFalse(swap.exists)
        repair.tap()
        XCTAssertTrue(app.navigationBars["Kingambit"].firstMatch.waitForExistence(timeout: 8))
        flipLock(from: "1", to: "0")
        tab("Insights")
        XCTAssertTrue(swap.waitForExistence(timeout: 15))
        tab("Builder")
        XCTAssertEqual(exportText(), original)
    }

    func testFirstPickAtLargeTextAndAfterRotation() {
        launch(style: "Dark", largeText: true)
        chooseKingambit()
        checkSuggestion(1, "Provisional · Types only")
        capture("Large text first suggestion")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let pick = suggestedBuild
        scroll(until: pick, pane: .editor, upward: false)
        pick.tap()
        XCTAssertTrue(previewHeading.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["recommendation-apply"].firstMatch.isHittable)
        tap("Cancel")
    }

    func testBuilderComparisonAfterKeepOnImportedTeam() throws {
        launch(style: artworkStyle)
        try importFixture("ground-trio")
        let pane: Pane = app.frame.width > 700 ? .editor : .roster
        scroll(until: suggestedBuild, pane: pane, upward: false)
        checkSuggestion(3, "Complete sets")
        let original = suggestedBuild.label
        tab("Insights")
        tap("Keep my roster")
        tab("Builder")
        XCTAssertEqual(original, suggestedBuild.label)
        suggestedBuild.tap()
        XCTAssertTrue(previewHeading.waitForExistence(timeout: 8))
        let name = try XCTUnwrap(previewHeading.label.components(separatedBy: ",").first)
        XCTAssertTrue(original.contains(name), original)
        tap("Cancel")
        tab("Insights")
        XCTAssertTrue(app.segmentedControls.buttons["Keep my roster"].isSelected)
    }
}
