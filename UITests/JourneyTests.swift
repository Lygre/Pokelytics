import UIKit
import XCTest

/// Run each journey against its own disk store, reusing it only across that journey's relaunches.
@MainActor
final class JourneyTests: XCTestCase {
    let app = XCUIApplication()
    private let storeID = UUID().uuidString

    override func tearDown() {
        if let testRun, testRun.failureCount > 0 {
            MainActor.assumeIsolated { print(XCUIApplication().debugDescription) }
        }
        super.tearDown()
    }

    func launch(style: String = "Light", largeText: Bool = false, plannerArguments: [String] = []) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        #if targetEnvironment(simulator)
        // The launch argument alone leaves the newer runtime in light mode.
        // Restore the simulator's previous appearance even on a failed test.
        let previous = XCUIDevice.shared.appearance
        let dark = style == "Dark"
        if previous != (dark ? .dark : .light) {
            addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = previous }
            XCUIDevice.shared.appearance = dark ? .dark : .light
        }
        XCTAssertEqual(XCUIDevice.shared.appearance, dark ? .dark : .light)
        #endif
        app.launchEnvironment["POKELYTICS_UI_STORE"] = storeID
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-AppleInterfaceStyle", style]
        // Keep the two layouts reproducible even on a simulator previously
        // used for accessibility checks. Do not change its system preference.
        let category = largeText ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", category]
        app.launchArguments += plannerArguments
        app.launch()
        XCTAssertTrue(app.buttons["Builder"].firstMatch.waitForExistence(timeout: 30))
    }

    func tab(_ name: String) {
        let tab = app.buttons[name].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
    }

    /// Capture only fixture-based screens. The full display remains correctly
    /// oriented when the app's own screenshot bounds lag a rotation.
    func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    // A split view has independently scrolling sidebar and detail panes.
    enum Pane { case sheet, roster, editor, exchange, proposal, centered }
    func scroll(until element: XCUIElement, pane: Pane = .sheet, upward: Bool = true, fullyVisible: Bool = false,
                        file: StaticString = #filePath, line: UInt = #line) {
        let isWide = app.frame.width > 700
        var x: CGFloat = isWide && pane == .roster ? 0.18 : isWide && pane == .editor ? 0.75 : 0.50
        var startY: CGFloat = isWide && pane == .centered ? 0.64 : 0.77
        if pane == .exchange {
            // At the largest text size a center swipe scrolls inside the text
            // editor. Drag the margin of its enclosing form on either device.
            let editor = app.textViews["exchange-text"].firstMatch
            if editor.exists { x = max(0.06, (editor.frame.minX - 12) / app.frame.width) }
            // A centered iPad form can end above the usual swipe origin.
            if isWide {
                let form = app.collectionViews.containing(.button, identifier: "import-preview").firstMatch
                if form.exists { startY = min(startY, (form.frame.maxY - 48) / app.frame.height) }
            }
        } else if pane == .proposal {
            // Keep the gesture above the pinned decision bar.
            startY = min(startY, (app.buttons["Apply"].firstMatch.frame.minY - 48) / app.frame.height)
        }
        let low = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: startY))
        let high = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.40))
        for step in 0..<16 {
            // Import can restore the old scroll offset or return to the top.
            // On short screens the first member isn't loaded until we move
            // past the suggestion. Sweep back down if searching up missed it.
            var swipeUp = upward || (pane == .roster && step >= 8)
            if element.exists {
                if element.isHittable && (!fullyVisible || app.frame.contains(element.frame)) { return }
                // Builder's recommendation and planner controls can leave the
                // first roster cell underneath the tab bar, even at the top.
                // Follow the cell once it is laid out instead of overscrolling.
                if pane == .roster, !element.frame.isEmpty {
                    swipeUp = element.frame.midY > app.frame.midY
                }
            }
            if swipeUp { low.press(forDuration: 0.03, thenDragTo: high) }
            else { high.press(forDuration: 0.03, thenDragTo: low) }
        }
        XCTFail("Expected a visible control: \(element)", file: file, line: line)
    }

    func tap(_ identifier: String, pane: Pane = .sheet, fullyVisible: Bool = false) {
        let element = app.buttons[identifier].firstMatch
        scroll(until: element, pane: pane, fullyVisible: fullyVisible)
        if !element.isEnabled {
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: element)
            wait(for: [enabled], timeout: 5)
        }
        element.tap()
    }

    private func paste(_ expected: String) {
        tap("import-paste")
        let editor = app.textViews["exchange-text"].firstMatch
        let pasted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: editor)
        wait(for: [pasted], timeout: 10)
        XCTAssertEqual(editor.value as? String, expected)
    }

    func importFixture(_ resource: String, bulkyDragonite: Bool = false, firstMembers: Int? = nil) throws {
        let url = try XCTUnwrap(Bundle(for: JourneyTests.self).url(forResource: resource, withExtension: "txt"))
        var text = try String(contentsOf: url, encoding: .utf8)
        if let firstMembers {
            // The fixture has one Showdown header, then one paragraph per set.
            text = text.components(separatedBy: "\n\n").prefix(firstMembers + 1).joined(separator: "\n\n") + "\n"
        }
        if bulkyDragonite {
            text = text.replacingOccurrences(of: "252 Atk / 4 SpD / 252 Spe\nAdamant Nature\n- Earthquake",
                                             with: "252 HP / 252 Atk / 4 SpD\nAdamant Nature\n- Earthquake")
        }
        UIPasteboard.general.string = text
        tap("exchange", pane: .roster)
        paste(text)
        tap("import-preview", pane: .exchange)
        tap("confirm-import", pane: .exchange)
        XCTAssertTrue(app.buttons["Builder"].firstMatch.waitForExistence(timeout: 10))
    }

    @discardableResult func exportText(copy: Bool = false) -> String {
        tap("exchange", pane: .roster)
        app.segmentedControls.buttons.element(boundBy: 1).tap()
        let exported = app.staticTexts["export-text"]
        XCTAssertTrue(exported.waitForExistence(timeout: 10))
        let output = exported.label
        if copy {
            tap("copy-export")
            XCTAssertTrue(app.buttons["copy-export"].label.contains("Copied"))
            // Read the clipboard back through the app's own explicit Paste action.
            let importMode = app.segmentedControls.buttons.element(boundBy: 0)
            scroll(until: importMode, upward: false)
            importMode.tap()
            paste(output)
        }
        app.buttons["Close"].tap()
        return output
    }

    func attachExport(_ text: String, scenario: String) throws {
        let payload = try JSONEncoder().encode(["contract": "pokelytics-ui-export-v1", "scenario": scenario, "text": text])
        let attachment = XCTAttachment(data: payload, uniformTypeIdentifier: "public.json")
        attachment.name = "Showdown-\(scenario).json"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // Compact runtimes can place Back outside the navigation bar.
    func returnToPreviousScreen() {
        let floating = app.buttons["BackButton"].firstMatch
        let back = floating.waitForExistence(timeout: 1) ? floating : app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
    }

    // A navigation-link picker may leave its choices on screen with a
    // checkmark. Return through the visible back button on those runtimes.
    private func returnToOptions(from title: String) {
        let picker = app.navigationBars[title].firstMatch
        if !app.navigationBars["Search options"].waitForExistence(timeout: 1),
           picker.exists {
            returnToPreviousScreen()
        }
        XCTAssertTrue(app.navigationBars["Search options"].firstMatch.waitForExistence(timeout: 5))
    }

    private func pinSwap() {
        tab("Insights")
        let additions = NSPredicate(format: "identifier BEGINSWITH 'recommend-' AND identifier ENDSWITH '-add'")
        let addition = app.buttons.matching(additions).firstMatch
        XCTAssertTrue(addition.waitForExistence(timeout: 15))
        XCTAssertTrue(addition.label.contains("Defense") && addition.label.contains("Coverage"), addition.label)
        capture("Ranked additions")
        let swap = app.segmentedControls.buttons["Swap"]
        XCTAssertTrue(swap.waitForExistence(timeout: 10))
        swap.tap()
        tap("Constraints and preferences")
        tap("pin-incoming")
        let search = app.textFields["filter-incoming"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("rillaboom\n")
        let band = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Rillaboom · Use terrain-boosted priority")).firstMatch
        scroll(until: band)
        band.tap()
        returnToOptions(from: "Pin incoming set")
        tap("pin-outgoing")
        let outgoing = app.buttons.matching(NSPredicate(format: "label == %@", "Kingambit")).firstMatch
        XCTAssertTrue(outgoing.waitForExistence(timeout: 5))
        outgoing.tap()
        returnToOptions(from: "Replace only")
        app.buttons["Done"].tap()
    }

    private func openSwap(captureScores: Bool = false) {
        let choice = app.buttons["recommend-rillaboom-band-kingambit"]
        XCTAssertTrue(choice.waitForExistence(timeout: 15))
        scroll(until: choice)
        if captureScores { capture("Ranked swap") }
        choice.tap()
        XCTAssertTrue(app.navigationBars["Preview change"].waitForExistence(timeout: 10))
        if captureScores {
            capture("Proposed held item")
            // The bottom action bar can cover a row that XCTest considers hittable.
            // Bring the signed totals and their supporting explanations into view.
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.69))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.34))
            start.press(forDuration: 0.05, thenDragTo: end)
            assertSummary("Defense", at: "score-defense")
            assertSummary("Coverage", at: "score-coverage")
            capture("Swap score breakdown")
        }
    }

    private func assertSummary(_ summary: String, at identifier: String) {
        let line = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        let proposal = identifier.hasPrefix("change-") || identifier.hasPrefix("score-")
        scroll(until: line, pane: proposal ? .proposal : .sheet)
        let labels = line.staticTexts.allElementsBoundByIndex.map(\.label)
        let content = ([line.label, line.value as? String ?? ""] + labels).joined(separator: " ")
        XCTAssertTrue(content.contains(summary), content)
    }

    // Cover both color schemes during the two device runs, without changing
    // the tester’s persistent appearance preferences.
    var artworkStyle: String { UIDevice.current.userInterfaceIdiom == .pad ? "Dark" : "Light" }

    func testPartialRosterSwapCancelUndoAndRelaunch() throws {
        launch(style: artworkStyle)
        try importFixture("ground-trio")
        let original = exportText()
        tab("Weakness")
        assertSummary("2 weak, 1 immune", at: "defense-ground")

        pinSwap()
        openSwap(captureScores: true)
        assertSummary("1 weak, 1 resistant, 1 immune", at: "change-defense-ground")
        XCTAssertTrue(app.buttons["Cancel"].isHittable)
        XCTAssertTrue(app.buttons["Apply"].isHittable)
        capture("Swap evidence")
        app.buttons["Cancel"].tap()
        tab("Builder")
        XCTAssertEqual(exportText(), original)

        tab("Insights")
        openSwap()
        app.buttons["Apply"].tap()
        tab("Weakness")
        assertSummary("1 weak, 1 resistant, 1 immune", at: "defense-ground")
        tab("Builder")
        tap("Undo last edit", pane: .roster)
        XCTAssertEqual(exportText(), original)
        tab("Insights")
        openSwap()
        app.buttons["Apply"].tap()
        tab("Builder")
        tap("Save changes", pane: .roster)
        let applied = exportText(copy: true)
        XCTAssertFalse(applied.contains("Kingambit"))
        XCTAssertTrue(applied.contains("Rillaboom @ Choice Band"))
        app.terminate()
        launch()
        XCTAssertEqual(exportText(), applied)
        try attachExport(applied, scenario: "swap")
    }

    func testBrowseAnotherBuildFromAnOpenSlot() throws {
        launch()
        try importFixture("ground-trio")
        // On compact devices the asynchronous recommendation replaces a
        // progress row above the roster. Let it settle before scrolling.
        if app.frame.width <= 700 {
            scroll(until: app.buttons["suggested-build"].firstMatch, pane: .roster, upward: false)
        }
        tap("browse-sets", pane: .roster)
        XCTAssertTrue(app.navigationBars["Set library"].firstMatch.waitForExistence(timeout: 10))
        let search = app.searchFields.firstMatch
        if !search.waitForExistence(timeout: 2), app.buttons["Search"].firstMatch.exists {
            app.buttons["Search"].firstMatch.tap()
        }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("rotomwash\n")
        // Wait for the filtered collection to finish replacing its rows before
        // asking XCTest for a hit point on the second result.
        let scarf = app.buttons["library-set-rotomwash-scarf"].firstMatch
        XCTAssertTrue(scarf.waitForExistence(timeout: 8))
        XCTAssertTrue(scarf.label.contains("Choice Scarf"))
        tap("library-set-rotomwash-scarf")
        tap("library-apply")
        XCTAssertTrue(app.buttons["Builder"].firstMatch.waitForExistence(timeout: 8))
        let text = exportText()
        XCTAssertTrue(text.contains("Rotom-Wash @ Choice Scarf"))
        XCTAssertTrue(text.contains("Kingambit"))
    }

    private func openKeepMySix() {
        tab("Insights")
        let quick = app.buttons["run-quick"].firstMatch
        if quick.waitForExistence(timeout: 2), quick.isHittable { return }
        // Insights can restore an earlier scroll position. Confirm that the
        // goal controls replaced swap results before searching down the list.
        let keep = app.segmentedControls.buttons["Keep My Six"].firstMatch
        scroll(until: keep, upward: false)
        if !keep.isSelected { keep.tap() }
        let target = app.steppers.firstMatch
        if !target.waitForExistence(timeout: 4), keep.exists, !keep.isSelected {
            keep.tap()
        }
        XCTAssertTrue(target.waitForExistence(timeout: 8))
    }

    func testDeepSpeedPreviewThenCancel() throws {
        app.launchEnvironment["POKELYTICS_DRAGON_POOL"] = "1"
        launch()
        try importFixture("ground-six", bulkyDragonite: true)
        let original = exportText()
        openKeepMySix()
        tap("run-deep")
        tap("deep-plan-0")
        let speed = app.descendants(matching: .any).matching(identifier: "active-speed-dragonite").firstMatch
        scroll(until: speed)
        let text = speed.label + (speed.value as? String ?? "")
        XCTAssertTrue(text.contains("196") && text.contains("284"), text)
        capture("Dragonite Speed preview")
        app.buttons["Cancel"].firstMatch.tap()
        tab("Builder")
        XCTAssertEqual(exportText(), original)
    }

    func testPairedEditUndoAndExport() throws {
        app.launchEnvironment["POKELYTICS_PAIRED_POOL"] = "1"
        launch()
        try importFixture("ground-six")
        let original = exportText()
        func applyPair(capturePreview: Bool = false) {
            openKeepMySix()
            tap("run-quick")
            let plan = app.buttons["quick-plan-0"].firstMatch
            scroll(until: plan)
            plan.tap()
            XCTAssertTrue(app.staticTexts["plan-outcome"].waitForExistence(timeout: 6))
            XCTAssertTrue(app.staticTexts["plan-outcome"].label.contains("1 → 3"))
            if capturePreview { capture("Coordinated move preview") }
            tap("apply-plan")
            tab("Builder")
        }
        applyPair(capturePreview: true)
        tap("Undo last edit", pane: .roster)
        XCTAssertEqual(exportText(), original)
        applyPair()
        let text = exportText()
        XCTAssertTrue(text.contains("- Fire Punch"))
        XCTAssertTrue(text.contains("- Thunderbolt"))
        app.terminate()
        launch()
        XCTAssertEqual(exportText(), text)
        try attachExport(text, scenario: "paired")
    }

    func testReviewManualMoveAndUndo() throws {
        launch()
        try importFixture("ground-six")
        let original = exportText()
        tap("member-clefable", pane: .roster)
        tap("edit-move-3", pane: .editor)
        let toggle = app.switches["preview-impact"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        // SwiftUI exposes the full row and the switch thumb separately.
        // Tapping the middle of a wide row can hit empty space.
        let thumb = toggle.switches.firstMatch
        if thumb.exists { thumb.tap() }
        else {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: -26, dy: 0)).tap()
        }
        let search = app.searchFields.firstMatch
        if !search.waitForExistence(timeout: 2), app.buttons["Search"].firstMatch.exists {
            app.buttons["Search"].firstMatch.tap()
        }
        scroll(until: search, upward: false)
        search.tap()
        search.typeText("Thunderbolt\n")
        tap("choose-move-thunderbolt")
        let effect = app.descendants(matching: .any).matching(identifier: "impact-hazards").firstMatch
        XCTAssertTrue(effect.waitForExistence(timeout: 5))
        XCTAssertTrue(effect.label.contains("Stealth Rock"), effect.label)
        capture("Manual move impact")
        tap("Apply move")
        XCTAssertTrue(effect.waitForNonExistence(timeout: 5))
        if app.frame.width <= 700 { returnToPreviousScreen() }
        XCTAssertTrue(exportText().contains("- Thunderbolt"))
        tap("Undo last edit", pane: .roster)
        XCTAssertEqual(exportText(), original)
    }

    func testFourthMoveOnSixthMemberPersistsAndCopiesImmediately() throws {
        launch(style: "Dark")
        try importFixture("ground-six")
        tab("Insights")
        XCTAssertTrue(app.segmentedControls.buttons["Swap"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.segmentedControls.buttons["Add"].exists)
        tab("Builder")
        tap("member-clefable", pane: .roster)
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
        if app.frame.width <= 700 {
            returnToPreviousScreen()
        }
        let edited = exportText(copy: true)
        let lastSet = try XCTUnwrap(edited.components(separatedBy: "\n\n").last { $0.contains("Clefable") })
        XCTAssertTrue(lastSet.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("- Protect"), lastSet)
        tap("Save changes", pane: .roster)
        app.terminate()
        launch(style: "Dark")
        XCTAssertEqual(exportText(), edited)
        try attachExport(edited, scenario: "six")
    }

    func testLargeTypeAndRotationExposeMatchupLabels() throws {
        launch(style: "Dark", largeText: true)
        try importFixture("ground-trio")
        XCUIDevice.shared.orientation = .landscapeLeft
        tab("Weakness")
        let matchup = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "ground against Kingambit, 2×")).firstMatch
        scroll(until: matchup)
        XCTAssertTrue(matchup.isHittable)
        capture("Accessible text, landscape matrix")
        XCUIDevice.shared.orientation = .portrait
    }
}
