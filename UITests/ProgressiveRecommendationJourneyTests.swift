import UIKit
import XCTest

extension JourneyTests {
    private func chooseKingambit() {
        tap("Add member", pane: .roster)
        let search = app.searchFields.firstMatch
        if !search.waitForExistence(timeout: 2), app.buttons["Search"].firstMatch.exists {
            app.buttons["Search"].firstMatch.tap()
        }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Kingambit\n")
        tap("species-kingambit")
        tap("Choose Kingambit")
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

        for count in 1...5 {
            let suggestion = suggestedBuild.label
            suggestedBuild.tap()
            XCTAssertTrue(previewHeading.waitForExistence(timeout: 8))
            let name = try XCTUnwrap(previewHeading.label.components(separatedBy: ",").first)
            XCTAssertFalse(name.isEmpty)
            XCTAssertTrue(suggestion.contains(name), "\(suggestion) vs \(name)")
            tap("recommendation-apply")
            checkSuggestion(count + 1, moves)
            XCTAssertTrue(app.navigationBars[name].firstMatch.waitForExistence(timeout: 5), name)
        }
        capture("Six members with Kingambit unfinished")
        tap("editor-undo", pane: .editor)
        checkSuggestion(5, moves)
        let next = suggestedBuild.label
        if app.frame.width <= 700 {
            returnToPreviousScreen()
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
        tap("Add move", pane: .editor)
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

    func testCompleteStarterFromLibrary() {
        launch()
        tap("browse-sets", pane: .roster)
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
