import XCTest
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The trajectory is fixed. Rankings, the fifth pick and its compatible sixth come from the app.
struct CoreFixture: Decodable {
    let id, slug, name, variant, category, goal, threat: String
    let members: Int
    let moves, resist, features: [String]
    let support, focusedPlatform: String?
    let focusedFeatures: [String]?
    var title: String { "\(name) \(variant)" }
    var hasMatchup: Bool { slug == "screens-ho" || slug == "hazard-stack" }
}

private struct CoreExport: Encodable {
    let contract = "pokelytics-ui-export-v1"
    let scenario, imported, text, reimported: String
    let previews, features: [String]
}

@MainActor
final class SmogonCoreJourneyTests: BuilderCase {
    #if os(iOS)
    // Restrict frequent queries to their control type. Traversing every accessibility
    // node for each exchange becomes expensive on long rosters and suggestion sheets.
    override func find(_ id: String) -> XCUIElement {
        switch id {
        case "add-member", "exchange", "import-paste", "import-preview", "confirm-import",
             "build-around", "suggested-build", "recommendation-apply", "builder-lookahead",
             "builder-adaptive", "analysis-speed", "pair-filters",
             "best-pair", "saved-teams", "browse-sets":
            return app.buttons[id].firstMatch
        case "recommendation-status", "recommendation-set", "export-text", "pair-count":
            return app.staticTexts[id].firstMatch
        case "exchange-text":
            return app.textViews[id].firstMatch
        default:
            return super.find(id)
        }
    }
    #endif

    var builderPane: Pane {
        #if os(macOS)
        return .roster
        #else
        return app.frame.width > 700 ? .editor : .roster
        #endif
    }

    func elementText(_ element: XCUIElement) -> String {
        if let value = element.value as? String, !value.isEmpty { return value }
        #if os(macOS)
        if element.label.isEmpty { return element.title }
        #endif
        return element.label
    }

    private func resource(_ file: String) throws -> Data {
        let bundle = Bundle(for: SmogonCoreJourneyTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: file, withExtension: nil, subdirectory: "SmogonCores"), file)
        return try Data(contentsOf: url)
    }

    private func importTeamText(_ text: String) throws {
        #if os(macOS)
        // Paste through the editor to avoid typing 1,000 characters over UI automation.
        // Never overwrite clipboard contents the user copied while the test was running.
        let board = NSPasteboard.general
        let previous = try (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                let data = try XCTUnwrap(item.data(forType: type))
                XCTAssertTrue(copy.setData(data, forType: type))
            }
            return copy
        }
        // A restored 1220-point window can place the toolbar outside a small CI display.
        // The empty roster has its own import action. A saved six can also open
        // the same sheet via Export and switch the segmented picker to Import.
        let startImport = find("start-import")
        let toolbar = find("exchange")
        if startImport.exists {
            press(startImport)
        } else if toolbar.exists && toolbar.isHittable {
            press(toolbar)
        } else {
            app.typeKey("e", modifierFlags: [.command, .shift])
            press(app.sheets.radioButtons["Import"].firstMatch)
        }
        press(find("exchange-text"))
        board.clearContents()
        XCTAssertTrue(board.setString(text, forType: .string))
        let change = board.changeCount
        defer {
            if board.changeCount == change {
                board.clearContents()
                if !previous.isEmpty { XCTAssertTrue(board.writeObjects(previous)) }
            }
        }
        app.typeKey("v", modifierFlags: .command)
        checkText(find("exchange-text"), text)
        choose("import-preview", .exchange)
        let confirm = find("confirm-import")
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        XCTAssertTrue(confirm.isEnabled)
        app.sheets.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.035, dy: 0.65))
            .scroll(byDeltaX: 0, deltaY: -3000)
        press(confirm)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 10))
        #else
        let board = UIPasteboard.general
        let previous = board.items
        defer { if board.string == text { board.items = previous } }
        importRoster(text)
        #endif
    }

    private func status(_ count: Int) {
        let row = visible("recommendation-status", builderPane, up: true)
        checkText(row, "\(count == 6 ? "Swap" : "Add") · \(count)/6 · Complete sets")
    }

    private func protectImportedSet() {
        choose("build-around", builderPane)
        #if os(macOS)
        // The segmented picker exposes a non-interactive radio group on Mac.
        let exact = find("anchor-policy").radioButtons["Keep exact set"].firstMatch
        #else
        let exact = visible("anchor-policy").buttons["Keep exact set"].firstMatch
        #endif
        XCTAssertTrue(exact.waitForExistence(timeout: 8))
        if !exact.isSelected { press(exact) }
        choose("favorite-current")
        choose("core-cancel")
        choose("build-around-done")
        XCTAssertTrue(find("build-around-done").waitForNonExistence(timeout: 8))
    }

    private func requireSpeed(_ entry: CoreFixture) {
        choose("matchup-summary", .roster, up: true)
        choose("matchup-add", .report)
        let toggle = visible("matchup-manual-speed")
        #if os(macOS)
        press(toggle)
        #else
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.50)).tap()
        #endif
        let field = visible("matchup-benchmark")
        press(field)
        field.typeText(entry.slug == "screens-ho" ? "420" : "100")
        choose("matchup-save")
        XCTAssertTrue(find("matchup-save").waitForNonExistence(timeout: 8))
        tab("Builder")
        checkText(visible("matchup-summary", .roster, up: true), "1 of 1 passing")
    }

    private func previewSuggestion() -> String {
        choose("suggested-build", builderPane, up: true)
        let text = elementText(visible("recommendation-set"))
        XCTAssertTrue(text.contains("Ability:"))
        return text
    }

    private func cancelSuggestion(_ before: String) throws {
        _ = previewSuggestion()
        press(app.buttons["Cancel"].firstMatch)
        XCTAssertTrue(find("recommendation-apply").waitForNonExistence(timeout: 10))
        XCTAssertEqual(try exported(), before)
    }

    private func addSupport(_ id: String) -> String {
        choose("browse-sets", .roster)
        search(String(id.prefix { $0 != "-" }))
        choose("library-set-" + id)
        let set = elementText(visible("library-preview-set"))
        choose("library-apply")
        XCTAssertTrue(find("library-apply").waitForNonExistence(timeout: 10))
        return set
    }

    private func addTeammate(_ entry: CoreFixture, count: Int, before: String?) throws -> String {
        let set: String
        if count == entry.members, let support = entry.support {
            set = addSupport(support)
        } else {
            let suggestion = previewSuggestion()
            // Preserve the only eligible Thunder user if the live ranking prefers bulky Zapdos.
            if entry.slug == "standard-rain", suggestion.hasPrefix("Zapdos @"),
               !suggestion.components(separatedBy: "\n").contains("- Thunder") {
                press(app.buttons["Cancel"].firstMatch)
                XCTAssertTrue(find("recommendation-apply").waitForNonExistence(timeout: 8))
                set = addSupport("zapdos-rain")
            } else {
                set = suggestion
                choose("recommendation-apply")
                XCTAssertTrue(find("recommendation-apply").waitForNonExistence(timeout: 10))
            }
        }
        if let before {
            status(count + 1)
            XCTAssertEqual(try exported(), before + "\n\n" + set, "Addition differs from its preview")
        }
        return set
    }

    private func openLibrary() {
        #if os(macOS)
        press(find("library-teams"))
        #else
        choose("saved-teams", .roster)
        #endif
    }

    private func inspectSavedSet(_ team: String) throws {
        choose("browse-sets", .roster)
        press(find("Saved sets"))
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'library-set-saved/'")).firstMatch
        press(row)
        let saved = elementText(visible("library-preview-set"))
        XCTAssertTrue(team.components(separatedBy: "\n\n").contains(saved))
        #if os(macOS)
        app.typeKey("[", modifierFlags: .command)
        #else
        let back = app.buttons["BackButton"].firstMatch
        press(back.exists ? back : app.navigationBars.buttons.firstMatch)
        #endif
        press(app.buttons["Close"].firstMatch)
        XCTAssertTrue(find("Saved sets").waitForNonExistence(timeout: 8))
        XCTAssertEqual(try exported(), team)
    }

    private func checkEditSearch(_ final: String) throws {
        tab("Insights")
        press(find("Keep My Six"))
        let run = visible("run-quick", .report)
        XCTAssertTrue(run.wait(for: \.isEnabled, toEqual: true, timeout: 12))
        press(run)
        let result = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == 'quick-plan-0' OR identifier == 'quick-no-results'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 60), "Quick search did not finish")
        if find("quick-plan-0").exists {
            choose("quick-plan-0", .report)
            XCTAssertTrue(find("apply-plan").waitForExistence(timeout: 10))
            press(app.buttons["Cancel"].firstMatch)
            XCTAssertTrue(find("apply-plan").waitForNonExistence(timeout: 8))
        }
        tab("Builder")
        XCTAssertEqual(try exported(), final)
    }

    private func reopenNamedSave(_ entry: CoreFixture, team: String) throws -> String {
        #if os(macOS)
        app.typeKey("s", modifierFlags: .command)
        #else
        choose("Save changes", .roster)
        #endif
        openLibrary()
        choose("Create team")
        XCTAssertTrue(find("add-member").waitForExistence(timeout: 10))
        XCTAssertTrue(find("Create team").waitForNonExistence(timeout: 8))
        app.terminate()
        app.launch()
        XCTAssertTrue(find("add-member").waitForExistence(timeout: 30))
        openLibrary()
        let row = "saved-team-" + entry.title
        choose(row)
        XCTAssertTrue(find(row).waitForNonExistence(timeout: 10))
        status(6)
        if entry.hasMatchup {
            checkText(visible("matchup-summary", .roster, up: true), "1 of 1 passing")
        }
        let saved = try exported()
        XCTAssertEqual(saved, team, "The named save differs from the completed roster")
        if entry.slug == "torn-hatt" { try inspectSavedSet(saved) }
        return saved
    }

    private func fixtures() throws -> [CoreFixture] {
        try JSONDecoder().decode([CoreFixture].self, from: resource("index.json"))
    }

    private func buildTeam(_ entry: CoreFixture, focused: Bool) throws {
        let id = entry.id
        let features = focused ? try XCTUnwrap(entry.focusedFeatures) : entry.features
        let input = String(decoding: try resource(id + ".txt"), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(input.hasPrefix("=== [gen9ou] \(entry.title) ===\n\n"))
        start()
        let original = try XCTContext.runActivity(named: "Import \(entry.title) and inspect the core") { _ in
            try importTeamText(input)
            status(entry.members)
            let original = try exported()
            XCTAssertEqual(original.components(separatedBy: "\n\n").count, entry.members)
            if !focused { try inspectCore(entry, original: original) }
            if entry.hasMatchup { requireSpeed(entry) }
            return original
        }
        if !focused {
            try XCTContext.runActivity(named: "Review \(entry.variant == "A" ? "a suggested teammate" : "protected team plans")") { _ in
                if entry.variant == "B" {
                    protectImportedSet()
                    try exploreCore(entry, original: original)
                } else {
                    try cancelSuggestion(original)
                }
            }
        }
        var previews = [String]()
        var before = original
        for size in entry.members..<4 {
            let set = try XCTContext.runActivity(named: "Choose slot \(size + 1)") { _ in
                // The focused journey compares the entire ordered team to all previews
                // at the end, without opening Exchange after each individual addition.
                try addTeammate(entry, count: size, before: focused ? nil : before)
            }
            previews.append(set)
            before += "\n\n" + set
        }
        let pair = try XCTContext.runActivity(named: entry.goal) { _ in
            try finishCore(entry, four: before, focused: focused)
        }
        XCTAssertEqual(pair.count, 2)
        previews.append(contentsOf: pair)
        status(6)
        let final = try exported()
        XCTAssertEqual(final, ([original] + previews).joined(separator: "\n\n"))
        XCTAssertEqual(final.components(separatedBy: "\n\n").count, 6)
        XCTAssertEqual(final.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.count, 24)
        XCTAssertFalse(find("add-member").exists)
        if !focused {
            try XCTContext.runActivity(named: "Review the completed team") { _ in
                try reviewSix(entry, final: final)
                if entry.features.contains("Keep My Six") { try checkEditSearch(final) }
            }
        }
        let saved = try XCTContext.runActivity(named: "Save, switch, relaunch and reopen \(entry.title)") { _ in
            try reopenNamedSave(entry, team: final)
        }
        try XCTContext.runActivity(named: "Reimport the actual export") { _ in
            try importTeamText(saved)
            status(6)
            let reimported = try exported()
            XCTAssertEqual(reimported, saved)
            let payload = CoreExport(scenario: id, imported: original, text: saved, reimported: reimported,
                                     previews: previews, features: features)
            let data = try JSONEncoder().encode(payload)
            let result = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
            result.name = "Showdown-\(id).json"
            result.lifetime = .keepAlways
            add(result)
        }
    }

    #if POKELYTICS_ALL_CORES
    private func journey(_ id: String) throws {
        let entry = try XCTUnwrap(fixtures().first { $0.id == id }, id)
        try buildTeam(entry, focused: false)
    }

    // The opt-in matrix gives every variant a fresh store and its own result.
    func test_core_screens_ho_a() throws { try journey("core-screens-ho-a") }
    func test_core_screens_ho_b() throws { try journey("core-screens-ho-b") }
    func test_core_zama_screens_a() throws { try journey("core-zama-screens-a") }
    func test_core_zama_screens_b() throws { try journey("core-zama-screens-b") }
    func test_core_webs_ho_a() throws { try journey("core-webs-ho-a") }
    func test_core_webs_ho_b() throws { try journey("core-webs-ho-b") }
    func test_core_trick_room_a() throws { try journey("core-trick-room-a") }
    func test_core_trick_room_b() throws { try journey("core-trick-room-b") }
    func test_core_standard_sun_a() throws { try journey("core-standard-sun-a") }
    func test_core_standard_sun_b() throws { try journey("core-standard-sun-b") }
    func test_core_darkrai_offense_a() throws { try journey("core-darkrai-offense-a") }
    func test_core_darkrai_offense_b() throws { try journey("core-darkrai-offense-b") }
    func test_core_voltturn_a() throws { try journey("core-voltturn-a") }
    func test_core_voltturn_b() throws { try journey("core-voltturn-b") }
    func test_core_hydrapple_fwg_a() throws { try journey("core-hydrapple-fwg-a") }
    func test_core_hydrapple_fwg_b() throws { try journey("core-hydrapple-fwg-b") }
    func test_core_hoopa_u_pivot_spam_a() throws { try journey("core-hoopa-u-pivot-spam-a") }
    func test_core_grassy_terrain_bo_a() throws { try journey("core-grassy-terrain-bo-a") }
    func test_core_grassy_terrain_bo_b() throws { try journey("core-grassy-terrain-bo-b") }
    func test_core_garg_moltres_a() throws { try journey("core-garg-moltres-a") }
    func test_core_garg_moltres_b() throws { try journey("core-garg-moltres-b") }
    func test_core_torn_hatt_a() throws { try journey("core-torn-hatt-a") }
    func test_core_standard_sand_a() throws { try journey("core-standard-sand-a") }
    func test_core_standard_sand_b() throws { try journey("core-standard-sand-b") }
    func test_core_hazard_stack_a() throws { try journey("core-hazard-stack-a") }
    func test_core_hazard_stack_b() throws { try journey("core-hazard-stack-b") }
    func test_core_blimax_a() throws { try journey("core-blimax-a") }
    func test_core_blimax_b() throws { try journey("core-blimax-b") }
    func test_core_weezing_g_fwg_a() throws { try journey("core-weezing-g-fwg-a") }
    func test_core_weezing_g_fwg_b() throws { try journey("core-weezing-g-fwg-b") }
    func test_core_blissdozo_a() throws { try journey("core-blissdozo-a") }
    func test_core_blissdozo_b() throws { try journey("core-blissdozo-b") }
    func test_core_core_utility_a() throws { try journey("core-core-utility-a") }
    func test_core_core_utility_b() throws { try journey("core-core-utility-b") }
    func test_core_standard_rain_a() throws { try journey("core-standard-rain-a") }
    func test_core_standard_rain_b() throws { try journey("core-standard-rain-b") }
    #else
    func testFocusedCoreJourney() throws {
        #if os(macOS)
        let family = "Mac"
        #else
        let family = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
        let choices = try fixtures().filter { $0.focusedPlatform == family }
        XCTAssertEqual(choices.count, 1, "Expected one focused fixture for " + family)
        try buildTeam(XCTUnwrap(choices.first), focused: true)
    }
    #endif
}
