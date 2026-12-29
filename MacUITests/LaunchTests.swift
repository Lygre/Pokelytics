import XCTest

@MainActor
final class LaunchTests: XCTestCase {
    func testOpensOfflineCatalog() {
        let app = XCUIApplication()
        app.launchEnvironment["POKELYTICS_UI_STORE"] = UUID().uuidString
        app.launchArguments = ["-offlineCopilot"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["browse-sets"].waitForExistence(timeout: 15))
    }
}
