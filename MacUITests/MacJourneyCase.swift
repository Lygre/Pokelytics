import XCTest

/// Each journey owns one on-disk library. A relaunch must reuse its UUID.
@MainActor
class MacJourneyCase: XCTestCase {
    let app = XCUIApplication()
    private let storeID = UUID().uuidString

    override func tearDown() {
        if let testRun, testRun.failureCount > 0 {
            MainActor.assumeIsolated { print(XCUIApplication().windows.firstMatch.debugDescription) }
        }
        super.tearDown()
    }

    func launch() {
        continueAfterFailure = false
        app.launchEnvironment["POKELYTICS_UI_STORE"] = storeID
        app.launchArguments = ["-offlineCopilot"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
        _ = waitFor("start-import")
    }

    func relaunch() {
        app.terminate()
        app.launch()
        _ = waitFor("held-item")
    }

    func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @discardableResult
    func waitFor(_ id: String, timeout: TimeInterval = 12,
                 file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let target = element(id)
        XCTAssertTrue(target.exists || target.waitForExistence(timeout: timeout), "Missing \(id)", file: file, line: line)
        return target
    }

    func text(_ target: XCUIElement) -> String {
        if let value = target.value as? String, !value.isEmpty { return value }
        return target.label.isEmpty ? target.title : target.label
    }

    func expect(_ id: String, contains value: String, timeout: TimeInterval = 15,
                file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: "exists == true AND (value CONTAINS %@ OR label CONTAINS %@ OR title CONTAINS %@)",
                                    value, value, value)
        let target = element(id)
        if target.exists && text(target).contains(value) { return }
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: target)], timeout: timeout)
        XCTAssertEqual(result, .completed, "Expected \(id) to contain \(value)", file: file, line: line)
    }

    func click(_ id: String, in pane: XCUIElement? = nil,
               file: StaticString = #filePath, line: UInt = #line) {
        // A list row under the sheet's fixed footer can still report a hit point.
        // Use its enclosing list as the clip rectangle, including in nested sheets.
        let list = app.sheets.scrollViews.containing(.any, identifier: id).firstMatch
        click(element(id), in: pane ?? (list.exists ? list : nil), file: file, line: line)
    }

    func click(_ target: XCUIElement, in pane: XCUIElement? = nil,
               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(target.exists || target.waitForExistence(timeout: 12), "Missing \(target)", file: file, line: line)
        func reachable() -> Bool {
            guard target.isHittable else { return false }
            guard let pane else { return true }
            let frame = target.frame
            return pane.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        if !reachable() {
            let container = pane ?? app.sheets.allElementsBoundByIndex.last ?? app.sheets.firstMatch
            XCTAssertTrue(container.exists, "No scroll container for \(target)", file: file, line: line)
            // Sheets have no hit point of their own. Scroll over the relevant list.
            let bounds = container.frame
            let x = max(0.10, min(0.90, (target.frame.midX - bounds.minX) / bounds.width))
            let point = container.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.65))
            for _ in 0..<12 {
                let frame = target.frame
                let above = !frame.isEmpty && frame.midY < bounds.midY
                point.scroll(byDeltaX: 0, deltaY: above ? 275 : -275)
                if reachable() { break }
            }
            XCTAssertTrue(reachable(), "Unreachable \(target)", file: file, line: line)
        }
        // AX reports NSTextView as disabled even while it accepts input.
        target.click()
    }

    func confirm(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        // AppKit also publishes these actions on the Touch Bar.
        let button = app.sheets.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
        click(button, file: file, line: line)
        XCTAssertTrue(button.waitForNonExistence(timeout: 8), file: file, line: line)
    }

    func roster(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        click(id, in: element("team-roster"), file: file, line: line)
    }

    func search(_ query: String) {
        let search = element("catalog-search")
        click(search)
        search.typeText(query)
    }

    func closeSheet() {
        let sheet = app.sheets.firstMatch
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8))
    }

    func fixture(_ resource: String, first count: Int = 6) throws -> String {
        let url = try XCTUnwrap(Bundle(for: MacJourneyCase.self).url(forResource: resource, withExtension: "txt"))
        return try String(contentsOf: url, encoding: .utf8)
            .components(separatedBy: "\n\n").prefix(count + 1).joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func preview(_ source: String, mode: String = "New team") {
        click("exchange")
        click("exchange-text")
        app.typeText(source)
        if mode != "New team" {
            click("import-mode")
            click(app.menuItems[mode].firstMatch)
        }
        click("import-preview")
        waitFor("confirm-import")
    }

    func confirmImport() {
        // A six-member preview can report a hittable action just below the
        // form's clip rect. Scroll its margin past the text editor to the end.
        let confirm = waitFor("confirm-import")
        XCTAssertTrue(confirm.isEnabled, "Expected the reviewed import to be valid")
        app.sheets.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.035, dy: 0.65))
            .scroll(byDeltaX: 0, deltaY: -3000)
        click(confirm)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8))
        waitFor("held-item")
    }

    func importTeam(_ source: String, mode: String = "New team") {
        preview(source, mode: mode)
        confirmImport()
    }

    func export() -> String {
        app.typeKey("e", modifierFlags: [.command, .shift])
        let output = text(waitFor("export-text"))
        XCTAssertFalse(output.isEmpty)
        closeSheet()
        return output
    }

    func openSaved(_ name: String, keepingDraft: Bool = false) {
        click("library-teams")
        if name.hasPrefix("Plan ") {
            click(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "saved-team-" + name)).firstMatch)
        } else {
            click("saved-team-" + name)
        }
        if keepingDraft { confirm("Keep as draft") }
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 8))
        waitFor("held-item")
    }
}
