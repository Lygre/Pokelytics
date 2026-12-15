import XCTest

extension JourneyTests {
    func testHeldItemSelectionAndClearing() throws {
        launch(style: artworkStyle)
        try importFixture("ground-trio")
        let member = app.buttons["member-kingambit"].firstMatch
        scroll(until: member, pane: .roster, upward: false)
        member.tap()

        // LabeledContent can expose its text as either the button label or its value.
        let held = app.buttons["held-item"].firstMatch
        func currentItem() -> String {
            scroll(until: held, pane: .editor)
            return held.label + " " + (held.value as? String ?? "")
        }
        let original = currentItem()
        XCTAssertTrue(original.contains("Held item") && original.contains("Black Glasses"), original)
        capture("Held item in editor")
        held.tap()
        let clear = app.buttons["item-none"].firstMatch
        let shield = app.buttons["item-abilityshield"].firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        XCTAssertTrue(shield.waitForExistence(timeout: 5))
        XCTAssertTrue(shield.label.contains("Ability Shield"), shield.label)
        capture("Held item choices")
        clear.tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
        let empty = currentItem()
        XCTAssertTrue(empty.contains("None") || empty.contains("No item"), empty)

        held.tap()
        XCTAssertTrue(shield.waitForExistence(timeout: 5))
        shield.tap()
        XCTAssertTrue(shield.waitForNonExistence(timeout: 5))
        let updated = currentItem()
        XCTAssertTrue(updated.contains("Ability Shield"), updated)
        if app.frame.width <= 700 { returnToPreviousScreen() }
        let exported = exportText()
        XCTAssertTrue(exported.contains("Kingambit @ Ability Shield"))
        XCTAssertFalse(exported.contains("Black Glasses"))
    }
}
