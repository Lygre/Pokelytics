import UIKit
import XCTest

/// Both device-family jobs import through the system PasteButton and exercise the production store.
@MainActor
final class JourneyTests: XCTestCase {
    private var app = XCUIApplication()

    private func launch(style: String = "Light", largeText: Bool = false) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-AppleInterfaceStyle", style]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        }
        app.launch()
        XCTAssertTrue(app.buttons["Builder"].firstMatch.waitForExistence(timeout: 30))
    }

    private func tab(_ name: String) {
        let tab = app.buttons[name].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
    }

    // A split view has independently scrolling sidebar and detail panes.
    private enum Pane { case sheet, roster, editor }
    private func scroll(until element: XCUIElement, pane: Pane = .sheet, upward: Bool = true,
                        file: StaticString = #filePath, line: UInt = #line) {
        let isWide = app.frame.width > 700
        let x = isWide && pane == .roster ? 0.18 : isWide && pane == .editor ? 0.75 : 0.50
        let low = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.77))
        let high = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.40))
        for _ in 0..<32 {
            if element.exists && element.isHittable { return }
            if upward { low.press(forDuration: 0.03, thenDragTo: high) }
            else { high.press(forDuration: 0.03, thenDragTo: low) }
        }
        XCTFail("Expected a visible control: \(element)", file: file, line: line)
    }

    private func tap(_ identifier: String, pane: Pane = .sheet) {
        let element = app.buttons[identifier].firstMatch
        scroll(until: element, pane: pane)
        element.tap()
    }

    private func importFixture(_ resource: String) throws {
        let url = try XCTUnwrap(Bundle(for: JourneyTests.self).url(forResource: resource, withExtension: "txt"))
        let text = try String(contentsOf: url, encoding: .utf8)
        tap("exchange", pane: .roster)
        UIPasteboard.general.string = text
        let paste = app.buttons["import-paste"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        scroll(until: paste)
        paste.tap()
        tap("import-preview")
        tap("confirm-import")
        XCTAssertTrue(app.buttons["Builder"].firstMatch.waitForExistence(timeout: 10))
    }

    @discardableResult private func exportText(copy: Bool = false) -> String {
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
            tap("import-paste")
            XCTAssertEqual(app.textViews["exchange-text"].value as? String, output)
        }
        app.buttons["Close"].tap()
        return output
    }

    private func attachExport(_ text: String, scenario: String) throws {
        let payload = try JSONEncoder().encode(["contract": "pokelytics-ui-export-v1", "scenario": scenario, "text": text])
        let attachment = XCTAttachment(data: payload, uniformTypeIdentifier: "public.json")
        attachment.name = "Showdown-\(scenario).json"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func pinSwap() {
        tab("Insights")
        app.segmentedControls.buttons["Swap"].tap()
        tap("Constraints and preferences")
        tap("pin-incoming")
        let band = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "terrain-boosted priority")).firstMatch
        scroll(until: band)
        band.tap()
        tap("pin-outgoing")
        app.buttons["Kingambit"].firstMatch.tap()
        app.buttons["Done"].tap()
    }

    private func openSwap() {
        let choice = app.buttons["recommend-rillaboom-band-kingambit"]
        XCTAssertTrue(choice.waitForExistence(timeout: 15))
        scroll(until: choice)
        choice.tap()
        XCTAssertTrue(app.navigationBars["Preview change"].waitForExistence(timeout: 10))
    }

    private func assertGround(_ summary: String) {
        tab("Weakness")
        let line = app.descendants(matching: .any).matching(identifier: "defense-ground").firstMatch
        scroll(until: line)
        let content = [line.label, line.value as? String ?? "", line.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")].joined(separator: " ")
        XCTAssertTrue(content.contains(summary), content)
    }

    func testPartialRosterSwapCancelUndoAndRelaunch() throws {
        launch()
        try importFixture("ground-trio")
        let original = exportText()
        assertGround("2 weak, 1 immune")

        pinSwap()
        openSwap()
        let ground = app.descendants(matching: .any).matching(identifier: "change-defense-ground").firstMatch
        scroll(until: ground)
        XCTAssertTrue(ground.label.contains("1 weak, 1 resistant, 1 immune"), ground.label)
        app.buttons["Cancel"].tap()
        tab("Builder")
        XCTAssertEqual(exportText(), original)

        tab("Insights")
        openSwap()
        app.buttons["Apply"].tap()
        assertGround("1 weak, 1 resistant, 1 immune")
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

    func testFourthMoveOnSixthMemberPersistsAndCopiesImmediately() throws {
        launch(style: "Dark")
        try importFixture("ground-six")
        tab("Insights")
        XCTAssertFalse(app.segmentedControls.buttons["Add"].exists)
        XCTAssertTrue(app.segmentedControls.buttons["Swap"].exists)
        tab("Builder")
        tap("member-clefable", pane: .roster)
        tap("edit-move-4", pane: .editor)
        let search = app.searchFields.firstMatch
        if !search.isHittable { app.swipeDown() }
        search.tap()
        search.typeText("Protect")
        let protect = app.buttons["choose-move-protect"]
        XCTAssertTrue(protect.waitForExistence(timeout: 5))
        protect.tap()
        let back = app.navigationBars.buttons["Builder"].firstMatch
        if back.exists && back.isHittable { back.tap() }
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
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Dark appearance, accessible text, landscape matrix"
        shot.lifetime = .keepAlways
        add(shot)
        XCUIDevice.shared.orientation = .portrait
    }
}
