import XCTest

@MainActor
final class MatchupJourneyTests: XCTestCase {
    func testUnmetRoleAndIndependentSuiteCopyPersist() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["POKELYTICS_UI_STORE"] = UUID().uuidString
        app.launchArguments = ["-offlineCopilot"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
        func control(_ id: String) -> XCUIElement {
            let element = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(element.waitForExistence(timeout: 15), "Missing \(id)")
            return element
        }
        control("matchup-summary").click()
        control("matchup-add").click()
        control("matchup-kind").click()
        let resilience = app.menuItems["Role resilience"].firstMatch
        XCTAssertTrue(resilience.waitForExistence(timeout: 5))
        resilience.click()
        control("matchup-save").click()
        XCTAssertTrue(app.staticTexts["Failing"].firstMatch.waitForExistence(timeout: 8))

        control("matchup-library").click()
        control("matchup-suite-new").click()
        control("matchup-suite-name").click()
        app.typeText("League checks")
        control("matchup-suite-all").click()
        control("matchup-suite-save").click()
        control("matchup-suite-copy").click()
        control("matchup-suite-apply").click()
        control("matchup-library-done").click()
        app.terminate()
        app.launch()
        let summary = control("matchup-summary")
        let count = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@ OR title CONTAINS %@",
                                "0 of 2 passing", "0 of 2 passing", "0 of 2 passing")
        let updated = XCTNSPredicateExpectation(predicate: count, object: summary)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 10), .completed)
    }
}
