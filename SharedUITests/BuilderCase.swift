import XCTest
#if os(iOS)
import UIKit
#endif

/// Native controls differ between the Mac split view, compact phones and regular iPads.
/// Keep the user actions and assertions common and confine gestures to the correct pane.
@MainActor
class BuilderCase: XCTestCase {
    enum Pane { case sheet, roster, editor, report, table, exchange }
    let app = XCUIApplication()
    private let store = UUID().uuidString

    func start(paired: Bool = false) {
        continueAfterFailure = false
        app.launchEnvironment["POKELYTICS_UI_STORE"] = store
        if paired { app.launchEnvironment["POKELYTICS_PAIRED_POOL"] = "1" }
        app.launchArguments = ["-offlineCopilot"]
        #if os(iOS)
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        #endif
        app.launch()
        #if os(macOS)
        // Match LaunchTests. Additional defaults arguments can leave the
        // single-window Mac app running with no window to automate.
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
        #endif
        XCTAssertTrue(find("add-member").waitForExistence(timeout: 30))
    }

    func find(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    func move(_ pane: Pane, toTop: Bool = false, fine: Bool = false) {
        #if os(macOS)
        let area: XCUIElement
        switch pane {
        case .roster: area = find("team-roster")
        case .editor: area = app.scrollViews.containing(.any, identifier: "held-item").firstMatch
        case .table:
            let coverage = find("coverage-table")
            area = coverage.exists ? coverage : find("weakness-table")
        case .sheet, .exchange: area = app.sheets.firstMatch
        case .report: area = app.scrollViews.allElementsBoundByIndex.last ?? app.windows.firstMatch
        }
        let target = area.exists ? area : app.windows.firstMatch
        let bounds = target.frame
        guard !bounds.isEmpty, bounds.midX.isFinite, bounds.midY.isFinite else { return }
        target.coordinate(withNormalizedOffset: CGVector(dx: pane == .exchange ? 0.035 : 0.5, dy: 0.65))
            .scroll(byDeltaX: 0, deltaY: toTop ? 280 : -280)
        #else
        var x = app.frame.width > 700 ? (pane == .roster ? 0.18 : pane == .editor ? 0.76 : 0.50) : 0.50
        if pane == .exchange, find("exchange-text").exists {
            x = max(0.06, (find("exchange-text").frame.minX - 12) / app.frame.width)
        }
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: fine ? 0.41 : 0.32))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: fine ? 0.59 : 0.69))
        let start = toTop ? top : bottom, end = toTop ? bottom : top
        if fine {
            start.press(forDuration: 0.04, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
        } else {
            start.press(forDuration: 0.04, thenDragTo: end)
        }
        #endif
    }

    @discardableResult
    func visible(_ id: String, _ pane: Pane = .sheet, up: Bool = false,
                 matching element: XCUIElement? = nil,
                 file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let target = element ?? find(id)
        for i in 0...16 {
            let exists = target.exists || (i == 0 && target.waitForExistence(timeout: 2))
            if exists && target.isHittable {
                #if os(iOS)
                // A row behind a translucent bar can still report a hit point.
                // Scroll until its tap lands in the list.
                // Sheets sit above the underlying tabs, which stay in the accessibility tree.
                if pane == .sheet || pane == .exchange || !coveredByBar(target) { return target }
                #else
                // AppKit can report a hit point on a row clipped by the toolbar.
                guard pane == .report || pane == .editor else { return target }
                let list = app.scrollViews.containing(.any, identifier: id).firstMatch
                let frame = target.frame
                if !list.exists || list.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                    return target
                }
                #endif
            }
            var above = i < 7 ? up : !up
            if exists, !target.frame.isEmpty {
                #if os(macOS)
                // The application frame may span several displays. Use the actual sheet
                // or window to decide which edge clips a control.
                let window = pane == .sheet || pane == .exchange ? app.sheets.firstMatch : app.windows.firstMatch
                if window.exists { above = target.frame.midY < window.frame.midY }
                #else
                above = target.frame.midY < app.frame.midY
                #endif
            }
            // Stop the drag before releasing once the row is laid out. A full
            // flick can jump over a single row on the smaller phones.
            move(pane, toTop: above, fine: exists && pane == .editor)
        }
        XCTFail("Could not reach \(id) in \(pane)", file: file, line: line)
        return target
    }

    #if os(iOS)
    func coveredByBar(_ target: XCUIElement, inSheet: Bool = false) -> Bool {
        let frame = target.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let screen = app.frame
        if center.y < screen.minY || center.y > screen.maxY { return true }
        let nearTop = center.y < screen.midY
        if inSheet {
            guard nearTop, let front = app.navigationBars.allElementsBoundByIndex.last else { return false }
            let bounds = front.frame
            return bounds.minX <= center.x && center.x <= bounds.maxX && center.y < bounds.maxY
        }
        let bars = nearTop ? app.navigationBars : app.tabBars
        return bars.allElementsBoundByIndex.contains { bar in
            let bounds = bar.frame
            guard !bounds.isEmpty, bounds.minX <= center.x, center.x <= bounds.maxX else { return false }
            return nearTop ? center.y < bounds.maxY : bounds.minY >= screen.midY && center.y > bounds.minY
        }
    }
    #endif

    func press(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "Missing \(element)", file: file, line: line)
        activate(element)
    }

    private func activate(_ element: XCUIElement) {
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    func choose(_ id: String, _ pane: Pane = .sheet, up: Bool = false,
                file: StaticString = #filePath, line: UInt = #line) {
        let target = visible(id, pane, up: up, file: file, line: line)
        // Paste availability can lag the pasteboard write by one run-loop turn.
        if id == "import-paste", !target.isEnabled {
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: target)
            XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 8), .completed, id, file: file, line: line)
        }
        activate(target)
    }

    func checkText(_ element: XCUIElement, _ expected: String, timeout: TimeInterval = 12,
                   file: StaticString = #filePath, line: UInt = #line) {
        #if os(macOS)
        let predicate = NSPredicate(format: "exists == true AND (label CONTAINS %@ OR value CONTAINS %@ OR title CONTAINS %@)", expected, expected, expected)
        #else
        let predicate = NSPredicate(format: "exists == true AND (label CONTAINS %@ OR value CONTAINS %@)", expected, expected)
        #endif
        let wait = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: timeout), .completed,
                       "Expected \(expected) in \(element)", file: file, line: line)
    }

    func tab(_ name: String) {
        #if os(macOS)
        let keys = ["Builder": "1", "Coverage": "2", "Weakness": "3", "Insights": "4"]
        app.typeKey(keys[name]!, modifierFlags: .command)
        #else
        press(app.buttons[name].firstMatch)
        #endif
    }

    func roster() {
        #if os(iOS)
        if app.frame.width <= 700 {
            let back = app.buttons["BackButton"].firstMatch
            press(back.exists ? back : app.navigationBars.buttons.firstMatch)
        }
        #endif
    }

    func search(_ value: String) {
        #if os(macOS)
        let field = find("catalog-search")
        #else
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2), app.buttons["Search"].firstMatch.exists {
            press(app.buttons["Search"].firstMatch)
        }
        if !field.exists || !field.isHittable { move(.sheet, toTop: true) }
        #endif
        press(field)
        #if os(macOS)
        field.typeText(value)
        #else
        field.typeText(value + "\n")
        #endif
    }

    func pickMenu(_ id: String, _ name: String, _ pane: Pane = .editor) {
        #if os(macOS)
        choose(id, pane)
        press(app.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@ OR label BEGINSWITH %@", name, name)).firstMatch)
        #else
        // SwiftUI can expose a whole form row as the picker even when only
        // the trailing value opens the menu.
        let picker = visible(id, pane)
        if id.hasPrefix("editor-") {
            picker.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        } else {
            press(picker)
        }
        let option = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        if (id == "editor-nature" || id == "editor-tera"), !option.waitForExistence(timeout: 2) {
            // Long menus create later options only after scrolling. The menu's
            // accessibility frame can extend beyond the bottom of the screen.
            let menu = app.collectionViews.containing(.button, identifier: "Unspecified").firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 5), "Missing \(id) menu")
            let bounds = menu.frame.intersection(app.frame)
            let center = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: bounds.midX, dy: bounds.midY))
            let offset = min(bounds.height / 5, 100)
            for _ in 0..<4 where !option.exists {
                center.withOffset(CGVector(dx: 0, dy: offset)).press(
                    forDuration: 0.05, thenDragTo: center.withOffset(CGVector(dx: 0, dy: -offset)))
            }
        }
        press(option)
        #endif
    }

    func replaceText(_ field: XCUIElement, with text: String) {
        press(field)
        #if os(macOS)
        app.typeKey("a", modifierFlags: .command)
        app.typeText(text)
        #else
        let old = field.value as? String ?? ""
        if old != field.placeholderValue && !old.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.utf16.count))
        }
        field.typeText(text)
        #endif
    }

    func enter(_ id: String, _ value: String, invalid: String? = nil) {
        choose(id, .editor)
        let field = find("editor-value")
        if let invalid {
            replaceText(field, with: invalid)
            XCTAssertTrue(find("editor-value-error").waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["editor-apply"].firstMatch.wait(for: \.isEnabled, toEqual: false, timeout: 5))
        }
        replaceText(field, with: value)
        let apply = app.buttons["editor-apply"].firstMatch
        XCTAssertTrue(apply.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        press(apply)
        XCTAssertTrue(field.waitForNonExistence(timeout: 6))
    }

    func addSpecies(_ name: String) {
        choose("add-member", .roster)
        search(name)
        let species = key(name)
        press(find("species-" + species))
        press(find("choose-species-" + species))
        XCTAssertTrue(find("choose-species-" + species).waitForNonExistence(timeout: 12))
    }

    func key(_ name: String) -> String { name.lowercased().filter { $0.isLetter || $0.isNumber } }

    func setMove(_ name: String, replacing slot: Int? = nil) {
        choose(slot.map { "edit-move-\($0)" } ?? "editor-add-move", .editor)
        search(name)
        let result = find("choose-move-" + key(name))
        press(result)
        XCTAssertTrue(result.waitForNonExistence(timeout: 8))
    }

    func fixture(_ n: Int) throws -> String {
        let url = try XCTUnwrap(Bundle(for: BuilderCase.self).url(forResource: "ground-six", withExtension: "txt"))
        return try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n\n").dropFirst().prefix(n).joined(separator: "\n\n")
    }

    func importRoster(_ text: String) {
        #if os(macOS)
        press(find("start-import"))
        press(find("exchange-text"))
        app.typeText(text)
        #else
        UIPasteboard.general.string = text
        choose("exchange", .roster)
        choose("import-paste", .exchange)
        checkText(find("exchange-text"), text)
        #endif
        choose("import-preview", .exchange)
        #if os(macOS)
        // The last row can report a hit point just outside the clipped form.
        // Scroll the outer form, avoiding the text editor's own scroll view.
        app.sheets.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.035, dy: 0.65))
            .scroll(byDeltaX: 0, deltaY: -3000)
        #endif
        choose("confirm-import", .exchange)
        XCTAssertTrue(find("confirm-import").waitForNonExistence(timeout: 10))
    }

    func exported() throws -> String {
        #if os(macOS)
        app.typeKey("e", modifierFlags: [.command, .shift])
        #else
        choose("exchange", .roster)
        press(app.segmentedControls.buttons.element(boundBy: 1))
        #endif
        let output = find("export-text")
        XCTAssertTrue(output.waitForExistence(timeout: 10))
        #if os(macOS)
        let result = (output.value as? String) ?? (output.label.isEmpty ? output.title : output.label)
        app.typeKey(.escape, modifierFlags: [])
        #else
        let result = output.label
        press(app.buttons["Close"].firstMatch)
        #endif
        XCTAssertFalse(result.isEmpty)
        XCTAssertTrue(output.waitForNonExistence(timeout: 10))
        return result
    }

    func undo() {
        #if os(macOS)
        app.typeKey("z", modifierFlags: .command)
        #else
        // On iPad the editor's toolbar and the roster expose the same label.
        let editorUndo = app.buttons["editor-undo"].firstMatch
        if editorUndo.exists && editorUndo.isHittable {
            editorUndo.tap()
        } else {
            choose("Undo last edit", .roster)
        }
        #endif
    }
}

extension XCTestCase {
    /// Preserve the text read from the exchange screen for the pinned Showdown validator.
    @MainActor
    func attachExport(_ text: String, scenario: String) throws {
        let payload = try JSONEncoder().encode(["contract": "pokelytics-ui-export-v1", "scenario": scenario, "text": text])
        let attachment = XCTAttachment(data: payload, uniformTypeIdentifier: "public.json")
        attachment.name = "Showdown-\(scenario).json"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
