import XCTest

extension JourneyTests {
    func testCatalogueSpriteAndShinyPreviewLeaveSetUnchanged() throws {
        launch()
        tap("Add member", pane: .roster)
        let form = app.buttons["species-abomasnow"].firstMatch
        XCTAssertTrue(form.waitForExistence(timeout: 8))
        XCTAssertTrue(form.label.contains("Grass") && form.label.contains("Ice"), form.label)
        capture("Species catalogue")
        form.tap()
        let preview = app.switches["Preview shiny sprite"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(preview.value as? String, "0")
        capture("Species details")
        let thumb = preview.switches.firstMatch
        (thumb.exists ? thumb : preview).tap()
        XCTAssertEqual(preview.value as? String, "1")
        capture("Shiny preview")
        tap("Choose Abomasnow")
        XCTAssertTrue(app.buttons["Change species or form"].firstMatch.waitForExistence(timeout: 8))
        if app.frame.width <= 700 { returnToPreviousScreen() }
        let output = exportText()
        XCTAssertTrue(output.contains("Abomasnow"))
        XCTAssertFalse(output.contains("Shiny: Yes"))
    }

    func testRosterAndWeaknessTypeLabels() throws {
        launch(style: "Dark")
        try importFixture("ground-six")
        let member = app.buttons["member-kingambit"].firstMatch
        scroll(until: member, pane: .roster, upward: false)
        XCTAssertTrue(member.label.contains("Dark") && member.label.contains("Steel"), member.label)
        capture("Team roster")
        tab("Weakness")
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "normal against Kingambit, ½×")).firstMatch
        scroll(until: first)
        capture("Type matchup grid")
    }
}
