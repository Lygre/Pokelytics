import XCTest

@MainActor
final class ManualTeamJourneyTests: BuilderCase {
    /// Inputs are deliberate UI actions. Compare against the independent Showdown text
    /// at every slot so later edits can't mask a field written to the wrong member.
    private struct SetInput {
        let name, item, ability, nature, tera: String
        let evs: [(String, Int)]
        let zeroAttack: Bool
        let moves: [String]

        init(_ name: String, _ item: String, _ ability: String, _ nature: String, _ tera: String,
             _ evs: [(String, Int)], _ moves: [String], zeroAttack: Bool = false) {
            self.name = name
            self.item = item
            self.ability = ability
            self.nature = nature
            self.tera = tera
            self.evs = evs
            self.zeroAttack = zeroAttack
            self.moves = moves
        }
    }

    private var six: [SetInput] { [
        SetInput("Kingambit", "Black Glasses", "Supreme Overlord", "Adamant", "Dark",
                 [("hp",252), ("atk",252), ("spd",4)], ["Kowtow Cleave", "Sucker Punch", "Iron Head", "Swords Dance"]),
        SetInput("Iron Treads", "Leftovers", "Quark Drive", "Jolly", "Water",
                 [("atk",252), ("spd",4), ("spe",252)], ["Rapid Spin", "Stealth Rock", "Earthquake", "Knock Off"]),
        SetInput("Dragonite", "Heavy-Duty Boots", "Multiscale", "Adamant", "Normal",
                 [("atk",252), ("spd",4), ("spe",252)], ["Earthquake", "Extreme Speed", "Dragon Dance", "Ice Spinner"]),
        SetInput("Primarina", "Assault Vest", "Torrent", "Modest", "Water",
                 [("hp",252), ("spa",252), ("spd",4)], ["Moonblast", "Surf", "Flip Turn", "Psychic Noise"], zeroAttack: true),
        SetInput("Dragapult", "Choice Specs", "Infiltrator", "Timid", "Ghost",
                 [("spd",4), ("spa",252), ("spe",252)], ["Shadow Ball", "Draco Meteor", "Flamethrower", "U-turn"]),
        SetInput("Clefable", "Leftovers", "Magic Guard", "Bold", "Steel",
                 [("hp",252), ("def",252), ("spd",4)], ["Moonblast", "Moonlight", "Stealth Rock", "Thunder Wave"], zeroAttack: true)
    ] }

    private func status(_ n: Int, _ tier: String) {
        #if os(macOS)
        let pane = Pane.roster
        #else
        let pane = Pane.editor
        #endif
        let status = visible("recommendation-status", pane, up: true)
        checkText(status, "\(n == 6 ? "Swap" : "Add") · \(n)/6 · \(tier)")
    }

    private func build(_ member: SetInput, slot n: Int) {
        addSpecies(member.name)
        status(n, n == 1 ? "Provisional · Types only" : "Provisional · Known moves")
        choose("editor-ability", .editor)
        press(find("ability-" + key(member.ability)))
        choose("held-item", .editor)
        search(member.item)
        press(find("item-" + key(member.item)))
        pickMenu("editor-nature", member.nature)
        pickMenu("editor-tera", member.tera)
        for (stat, value) in member.evs {
            enter("editor-ev-" + stat, String(value))
        }
        if member.zeroAttack { enter("editor-iv-atk", "0") }
        for (i, move) in member.moves.enumerated() {
            XCTContext.runActivity(named: "Move \(i + 1) · \(move)") { _ in
                if i == 0 { visible("editor-add-move", .editor, up: true) }
                setMove(move)
                if n == 1 && i < 3 { status(n, "Provisional · Known moves") }
            }
        }
        status(n, "Complete sets")
        roster()
    }

    func testEnterAllSixSetsAndTwentyFourMoves() throws {
        start()
        for (index, input) in six.enumerated() {
            try XCTContext.runActivity(named: "Slot \(index + 1) · \(input.name)") { _ in
                build(input, slot: index + 1)
                let text = try exported()
                XCTAssertEqual(text, try fixture(index + 1))
                if index == 5 { try attachExport(text, scenario: "manual") }
            }
        }
        XCTAssertFalse(find("add-member").exists)
        #if os(macOS)
        app.typeKey("s", modifierFlags: .command)
        #else
        choose("Save changes", .roster)
        #endif
        app.terminate()
        app.launch()
        visible("member-kingambit", .roster)
        XCTAssertEqual(try exported(), try fixture(6))
    }

    private func closeSpeciesBrowser() {
        #if os(macOS)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 8))
        #else
        // A focused search can take over the navigation bar and hide Cancel.
        let bar = app.navigationBars["Choose species"].firstMatch
        let cancel = find("species-cancel")
        if !cancel.exists || !cancel.isHittable {
            let closeSearch = app.buttons["Close"].firstMatch
            press(closeSearch.exists ? closeSearch : app.buttons["Cancel"].firstMatch)
        }
        if cancel.waitForExistence(timeout: 3) { press(cancel) }
        XCTAssertTrue(bar.waitForNonExistence(timeout: 8))
        XCTAssertTrue(find("species-eligible").waitForNonExistence(timeout: 8))
        #endif
    }

    private func backInPicker() {
        #if os(macOS)
        press(app.sheets.buttons["chevron.backward"].firstMatch)
        XCTAssertTrue(find("catalog-search").waitForExistence(timeout: 8))
        #else
        let back = app.buttons["BackButton"].firstMatch
        press(back.exists ? back : app.navigationBars.buttons.firstMatch)
        #endif
    }

    func testDuplicateSpeciesAndAlternateFormsAreBlockedUntilTheSlotIsFree() throws {
        start()
        addSpecies("Rotom-Wash")
        roster()
        choose("add-member", .roster)
        search("Rotom")
        for species in ["rotomwash", "rotomheat"] {
            press(find("species-" + species))
            XCTAssertTrue(find("species-conflict-" + species).waitForExistence(timeout: 6))
            XCTAssertFalse(find("choose-species-" + species).isEnabled)
            backInPicker()
        }
        closeSpeciesBrowser()
        XCTAssertEqual(try exported(), "Rotom-Wash")
        choose("member-rotomwash", .roster, up: true)
        choose("editor-species", .editor)
        search("Rotom-Heat")
        press(find("species-rotomheat"))
        press(find("choose-species-rotomheat"))
        press(find("editor-replace"))
        roster()
        XCTAssertEqual(try exported(), "Rotom-Heat")
        undo()
        XCTAssertEqual(try exported(), "Rotom-Wash")

        choose("member-rotomwash", .roster, up: true)
        choose("editor-remove-member", .editor)
        #if os(macOS)
        press(app.sheets.buttons["Remove member"].firstMatch)
        #else
        let remove = find("editor-confirm-remove")
        press(remove.waitForExistence(timeout: 2) ? remove : app.buttons["Remove member"].firstMatch)
        #endif
        XCTAssertTrue(find("member-rotomwash").waitForNonExistence(timeout: 8))
        addSpecies("Rotom-Heat")
        roster()
        XCTAssertEqual(try exported(), "Rotom-Heat")
        undo()
        undo()
        XCTAssertEqual(try exported(), "Rotom-Wash")
    }

    private func changeFilter(_ identifier: String) {
        let control = visible(identifier, .sheet, up: true)
        #if os(iOS)
        // In a list the accessibility frame may include the entire label.
        let value = control.value as? String
        let inset = min(25, control.frame.width / 2)
        control.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -inset, dy: 0)).tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", value ?? ""), object: control)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 6), .completed)
        #else
        press(control)
        #endif
    }

    func testAdditionalSpeciesResetBetweenAddAndReplace() throws {
        start()
        choose("add-member", .roster)
        search("Ivysaur")
        XCTAssertTrue(find("No species match this search.").waitForExistence(timeout: 8))
        XCTAssertFalse(find("species-ivysaur").exists)
        changeFilter("species-additional")
        choose("species-ivysaur")
        choose("choose-species-ivysaur")
        choose("editor-species", .editor)
        search("Gastrodon-East")
        XCTAssertTrue(find("No species match this search.").waitForExistence(timeout: 8))
        XCTAssertFalse(find("species-gastrodoneast").exists)
        changeFilter("species-additional")
        choose("species-gastrodoneast")
        choose("choose-species-gastrodoneast")
        press(find("editor-replace"))
        roster()
        XCTAssertEqual(try exported(), "Gastrodon-East")
        choose("add-member", .roster)
        search("Gastrodon")
        choose("species-gastrodon")
        XCTAssertTrue(find("species-conflict-gastrodon").waitForExistence(timeout: 6))
        XCTAssertFalse(find("choose-species-gastrodon").isEnabled)
    }

    func testRestrictedSpeciesCannotBeChosenAndCancelPreservesCurrentSet() throws {
        start()
        let original = try fixture(1)
        importRoster(original)
        choose("member-kingambit", .roster, up: true)
        choose("editor-species", .editor)
        search("Mewtwo")
        XCTAssertTrue(find("No species match this search.").waitForExistence(timeout: 8))
        changeFilter("species-eligible")
        choose("species-mewtwo")
        let restricted = find("choose-species-mewtwo")
        XCTAssertTrue(restricted.waitForExistence(timeout: 5))
        XCTAssertFalse(restricted.isEnabled)
        backInPicker()
        closeSpeciesBrowser()
        choose("editor-species", .editor)
        search("Dragonite")
        choose("species-dragonite")
        choose("choose-species-dragonite")
        press(find("editor-cancel"))
        roster()
        XCTAssertEqual(try exported(), original)
    }

    func testHeldItemOffersTheEffectiveFormsAbility() throws {
        start()
        addSpecies("Ogerpon")
        choose("held-item", .editor)
        search("Wellspring Mask")
        choose("item-wellspringmask")
        choose("editor-ability", .editor, up: true)
        choose("ability-waterabsorb")
        roster()
        let masked = try exported()
        XCTAssertTrue(masked.contains("@ Wellspring Mask\nAbility: Water Absorb"))
        undo()
        undo()
        XCTAssertEqual(try exported(), "Ogerpon")
    }

    private func fourthMoveAction(_ id: String, title: String) {
        #if os(macOS)
        choose("move-options-4", .editor)
        press(app.menuItems[title].firstMatch)
        #else
        // Scroll by the editable row. The adjacent ellipsis may lack a hit
        // point even when its menu button is fully visible.
        let row = visible("edit-move-4", .editor)
        let menu = app.buttons["move-options-4"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertTrue((row.frame.minY...row.frame.maxY).contains(menu.frame.midY))
        menu.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let action = app.buttons[id].firstMatch
        press(action.waitForExistence(timeout: 2) ? action : app.buttons[title].firstMatch)
        #endif
    }

    func testReorderRemoveAndUndoFourthMoveChangesOnlyTheDisplayTier() throws {
        start()
        importRoster(try fixture(1))
        choose("member-kingambit", .roster, up: true)
        status(1, "Complete sets")
        fourthMoveAction("move-earlier-4", title: "Move earlier")
        roster()
        XCTAssertTrue(try exported().hasSuffix("- Swords Dance\n- Iron Head"))
        choose("member-kingambit", .roster, up: true)
        fourthMoveAction("move-remove-4", title: "Remove move")
        status(1, "Provisional · Known moves")
        #if os(macOS)
        visible("suggested-build", .roster)
        #else
        visible("suggested-build", .editor)
        #endif
        press(find("editor-undo"))
        status(1, "Complete sets")
        press(find("editor-undo"))
        roster()
        XCTAssertEqual(try exported(), try fixture(1))
    }

    func testOptionalFieldsAndInvalidInputRecoveryPersistInExport() throws {
        start()
        addSpecies("Kingambit")
        enter("editor-nickname", "Ace", invalid: "Invalid|Name")
        enter("editor-level", "75", invalid: "101")
        enter("editor-ev-hp", "252", invalid: "253")
        enter("editor-ev-atk", "252")
        enter("editor-ev-def", "6", invalid: "7")
        enter("editor-iv-spe", "0", invalid: "32")
        #if os(macOS)
        // Only the leading chevron expands this grouped form disclosure.
        let disclosure = visible("editor-details", .editor)
        let editor = app.scrollViews.containing(.any, identifier: "editor-details").firstMatch
        editor.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 34, dy: disclosure.frame.midY - editor.frame.minY)).click()
        #else
        choose("editor-details", .editor)
        #endif
        pickMenu("editor-gender", "Female")
        pickMenu("editor-shiny", "Yes")
        enter("editor-ball", "Poke Ball")
        enter("editor-happiness", "0", invalid: "256")
        roster()
        let expected = """
        Ace (Kingambit) (F)
        Level: 75
        Shiny: Yes
        Happiness: 0
        Pokeball: Poke Ball
        EVs: 252 HP / 252 Atk / 6 Def
        IVs: 0 Spe
        """
        XCTAssertEqual(try exported(), expected)
        app.terminate()
        app.launch()
        XCTAssertTrue(find("matchup-summary").waitForExistence(timeout: 45))
        visible("member-kingambit", .roster)
        XCTAssertEqual(try exported(), expected)
    }
}
