import XCTest

@MainActor
final class LaunchTests: XCTestCase {
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["POKELYTICS_UI_STORE"] = UUID().uuidString
        app.launchArguments = ["-offlineCopilot"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["start-import"].firstMatch.waitForExistence(timeout: 15))
        return app
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testOpensOfflineCatalog() {
        let app = launch()
        capture(app, "Builder")
        let roster = app.descendants(matching: .any)["team-roster"].firstMatch
        XCTAssertGreaterThan(roster.frame.height, app.windows.firstMatch.frame.height * 0.7)
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@",
            "Your roster is empty", "Your roster is empty")).firstMatch.waitForExistence(timeout: 5))
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(app.buttons["start-import"].firstMatch.waitForExistence(timeout: 5))
    }

    func testReviewImportSaveExportAndRelaunch() {
        let app = launch()
        app.buttons["start-import"].firstMatch.click()
        let editor = app.descendants(matching: .any)["exchange-text"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.click()
        app.typeText("Dragonite")
        app.buttons["import-preview"].firstMatch.click()
        let confirm = app.buttons["confirm-import"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        if !confirm.isHittable { editor.scroll(byDeltaX: 0, deltaY: -700) }
        confirm.click()
        let field = app.descendants(matching: .any)["held-item"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        capture(app, "Set editor")
        app.typeKey("s", modifierFlags: .command)
        let window = app.windows.firstMatch
        let frame = window.frame
        // macOS may restore the narrower frame from the previous test run.
        if frame.width > 1000 {
            let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
                .withOffset(CGVector(dx: -3, dy: -3))
            corner.click(forDuration: 0.2, thenDragTo: corner.withOffset(CGVector(dx: -270, dy: -105)))
            XCTAssertLessThan(window.frame.width, frame.width)
        }
        capture(app, "Narrow editor")
        XCTAssertTrue(field.isHittable)
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(app.descendants(matching: .any)["coverage-table"].firstMatch.waitForExistence(timeout: 12))
        capture(app, "Coverage")
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.descendants(matching: .any)["weakness-table"].firstMatch.waitForExistence(timeout: 12))
        capture(app, "Weakness")
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        app.typeKey("e", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["save-export-file"].firstMatch.waitForExistence(timeout: 8))
        app.typeKey(.escape, modifierFlags: [])
        app.terminate()
        app.launch()
        XCTAssertTrue(field.waitForExistence(timeout: 15))
    }
}
