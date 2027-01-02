import XCTest

@MainActor
extension SmogonCoreJourneyTests {
    /// This exploration is deliberately read-only. The final decisions still go through
    /// Builder and the independent fifth/sixth previews, using the real catalog.
    func exploreCore(_ entry: CoreFixture, original: String) throws {
        XCTAssertEqual(try exported(), original, "Protecting the favorite changed the imported sets")
        choose("builder-adaptive", builderPane, up: true)
        pickMenu("adaptive-mode", "Plan the remaining slots", .sheet)
        choose("adaptive-search")
        checkText(find("adaptive-count"), "eligible plans", timeout: 120)
        press(plannerControl("adaptive-first-plan"))
        XCTAssertTrue(find("adaptive-apply").waitForExistence(timeout: 15))
        #if os(macOS)
        app.typeKey(.escape, modifierFlags: [])
        #else
        press(app.navigationBars["Preview changes"].buttons["Close"].firstMatch)
        #endif
        XCTAssertTrue(find("adaptive-apply").waitForNonExistence(timeout: 10))

        let strategyReview = ["grassy-terrain-bo", "standard-rain"].contains(entry.slug)
        if strategyReview || ["darkrai-offense", "hydrapple-fwg"].contains(entry.slug) {
            comparePlans(review: strategyReview)
        }
        press(find("adaptive-close"))
        XCTAssertTrue(find("adaptive-close").waitForNonExistence(timeout: 10))
        XCTAssertEqual(try exported(), original, "Exploring a plan changed the imported core")
    }

    private func comparePlans(review: Bool) {
        press(plannerControl("adaptive-help", up: true))
        press(plannerControl("prefer-b"))
        XCTAssertTrue(find("prefer-b").waitForNonExistence(timeout: 10))
        let leader = elementText(plannerControl("adaptive-leader"))
        XCTAssertFalse(leader.isEmpty)
        if review {
            press(plannerControl("adaptive-strategy-review"))
            // The three-plan example requires retaining Heal Bell and matching a
            // Speed benchmark. These live plans need not have either property.
            #if os(macOS)
            // Use the two-plan example without leaving a Mac field edit in flight.
            let question = find("review-question")
            XCTAssertTrue(question.waitForExistence(timeout: 10))
            let third = app.buttons["Remove plan C"].firstMatch
            if third.exists {
                press(plannerControl(third))
                XCTAssertTrue(third.waitForNonExistence(timeout: 8))
            }
            press(plannerControl("review-example"))
            checkText(question, "Compare A on risk and Ground weaknesses.")
            #else
            let question = plannerControl("review-question")
            press(question)
            question.typeText("Compare A on risk and Ground weaknesses.")
            let hideKeyboard = app.buttons["Hide keyboard"].firstMatch
            if hideKeyboard.exists && hideKeyboard.isHittable { press(hideKeyboard) }
            #endif
            press(plannerControl("review-preview"))
            checkText(find("review-packet"), "Reference B")
            press(plannerControl("review-local"))
            XCTAssertTrue(find("review-result").waitForExistence(timeout: 10))
            let answer = elementText(find("review-result"))
            XCTAssertTrue(answer.hasPrefix("Plan A compared with B") || answer.hasPrefix("A reaches "), answer)
            XCTAssertTrue(find("Local review").exists)
            press(find("review-close"))
            XCTAssertTrue(find("review-close").waitForNonExistence(timeout: 10))
            XCTAssertEqual(elementText(plannerControl("adaptive-leader", up: true)), leader)
        }
        press(plannerControl("Undo answer"))
        _ = plannerControl("Balanced starting point", up: true)
    }

    /// Capture the actual text shown for each applied slot. The caller also compares
    /// the exported six against these strings and sends them to the external validator.
    func finishCore(_ entry: CoreFixture, four: String, focused: Bool) throws -> [String] {
        XCTAssertEqual(four.components(separatedBy: "\n\n").count, 4)
        if entry.variant == "A" {
            let first = applyPair(entry)
            if focused && entry.focusedFeatures?.contains("Undo and reapply") != true { return first }
            XCTAssertEqual(try exported(), ([four] + first).joined(separator: "\n\n"))
            undo()
            XCTAssertEqual(try exported(), four, "One Undo must restore the entire four")
            let reapplied = applyPair(entry)
            XCTAssertEqual(reapplied, first, "Repeating the same search should reproduce its preview")
            return reapplied
        }

        tab("Insights")
        press(find("insights-lookahead"))
        expectCounts()
        if !focused {
            // Absorb is a legal move, absent from these rosters and every authored build.
            // Use the actual single-goal repair offered by the search, then set our goals.
            configureMoves(["absorb"])
            checkText(find("pair-count"), "0 species pairs · 0 build pairs", timeout: 30)
            XCTAssertFalse(find("best-pair").exists)
            let repair = plannerControl("finish-repair-droptheabsorbrequirement")
            checkText(repair, "Restores")
            press(repair)
            XCTAssertTrue(repair.waitForNonExistence(timeout: 10))
            expectCounts()
        }
        setRequirements(entry)
        openPreview()
        let fifth = previewSet("five")
        press(plannerControl("pair-first-only"))
        XCTAssertTrue(find("pair-apply").waitForNonExistence(timeout: 10))
        expectCounts()
        press(find("finish-close"))
        XCTAssertTrue(find("finish-close").waitForNonExistence(timeout: 10))
        tab("Builder")
        XCTAssertEqual(try exported(), four + "\n\n" + fifth)
        // Close and reopen from the other launch point. Do not silently set the goals again.
        choose("builder-lookahead", builderPane, up: true)
        expectCounts()
        checkRequirements(entry)
        openPreview()
        XCTAssertFalse(find("finish-set-five").exists)
        let sixth = previewSet("six")
        applyPreview()
        return [fifth, sixth]
    }

    private func applyPair(_ entry: CoreFixture) -> [String] {
        choose("builder-lookahead", builderPane, up: true)
        expectCounts()
        setRequirements(entry)
        openPreview()
        let sets = [previewSet("five"), previewSet("six")]
        applyPreview()
        return sets
    }

    private func expectCounts() {
        XCTAssertTrue(find("pair-count").waitForExistence(timeout: 45), "Completion search did not finish")
    }

    private func openPreview() {
        press(plannerControl("best-pair"))
        XCTAssertTrue(find("pair-apply").waitForExistence(timeout: 12))
    }

    private func applyPreview() {
        press(find("pair-apply"))
        XCTAssertTrue(find("pair-apply").waitForNonExistence(timeout: 10))
        XCTAssertTrue(find("finish-close").waitForNonExistence(timeout: 10))
    }

    private func previewSet(_ position: String) -> String {
        let text = elementText(plannerControl("finish-set-" + position))
        XCTAssertTrue(text.contains("Ability:"), "Missing set in slot \(position)")
        XCTAssertEqual(text.components(separatedBy: "\n- ").count, 5)
        return text
    }

    /// Three scenarios have already secured their special partner from the set library.
    /// Explicitly retain one support move so the second search still has a goal to carry.
    private func movesForFinish(_ entry: CoreFixture) -> [String] {
        switch entry.slug {
        case "trick-room": ["trickroom"]
        case "grassy-terrain-bo": ["grassyglide"]
        case "standard-sun": ["rapidspin"]
        default: entry.moves
        }
    }

    private func moveName(_ id: String) -> String {
        let names = [
            "rapidspin": "Rapid Spin", "stealthrock": "Stealth Rock", "swordsdance": "Swords Dance",
            "suckerpunch": "Sucker Punch", "voltswitch": "Volt Switch", "trickroom": "Trick Room",
            "grassyglide": "Grassy Glide", "knockoff": "Knock Off"
        ]
        return names[id] ?? id.capitalized
    }

    private func setRequirements(_ entry: CoreFixture) {
        let moves = movesForFinish(entry)
        if moves == ["stealthrock", "rapidspin"] {
            press(plannerControl("finish-hazards", up: true))
        } else {
            configureMoves(moves, resist: entry.resist, matchup: entry.features.contains("Required matchup test"))
        }
        expectCounts()
        checkRequirements(entry)
    }

    private func configureMoves(_ moves: [String], resist: [String] = [], matchup: Bool = false) {
        press(find("pair-filters"))
        for id in moves {
            press(plannerControl("require-move"))
            if id != "absorb" { search(moveName(id)) }
            press(find("require-" + id))
            XCTAssertTrue(find("require-" + id).waitForNonExistence(timeout: 8))
        }
        if matchup {
            let goals = expandRequirement("require-matchup-tests")
            let choice = goals.switches.matching(NSPredicate(format: "identifier BEGINSWITH 'require-matchup-'")).firstMatch
            enable(plannerControl(choice))
        }
        if !resist.isEmpty {
            let goals = expandRequirement("sixth-resist")
            for type in resist { enable(resistanceControl(type, in: goals)) }
        }
        press(find("finish-goals-done"))
        XCTAssertTrue(find("finish-goals-done").waitForNonExistence(timeout: 10))
    }

    private func checkRequirements(_ entry: CoreFixture) {
        let summary = plannerControl("finish-goals", up: true)
        for move in movesForFinish(entry) { checkText(summary, moveName(move)) }
        if entry.features.contains("Required matchup test") { checkText(summary, "Required matchup tests · 1") }
        if !entry.resist.isEmpty {
            press(find("pair-filters"))
            let goals = expandRequirement("sixth-resist", count: entry.resist.count)
            for type in entry.resist {
                let toggle = resistanceControl(type, in: goals)
                XCTAssertEqual(String(describing: toggle.value ?? ""), "1", "Lost \(type) resistance")
            }
            press(find("finish-goals-done"))
            XCTAssertTrue(find("finish-goals-done").waitForNonExistence(timeout: 10))
        }
    }

    private func expandRequirement(_ id: String, count: Int? = nil) -> XCUIElement {
        #if os(macOS)
        // On Mac the underlying sheet can expose the same identifiers. Only
        // the chevron in the active grouped form expands the disclosure.
        let goals = app.sheets.allElementsBoundByIndex.last ?? app.sheets.firstMatch
        let disclosure = plannerControl(goals.disclosureTriangles[id].firstMatch)
        if let count { XCTAssertTrue(disclosure.label.contains("(\(count))")) }
        let y = disclosure.frame.midY - goals.frame.minY
        // The chevron is 14 points inside the form's 20-point leading margin.
        goals.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 34, dy: y)).click()
        return goals
        #else
        let disclosure = plannerControl(app.buttons[id].firstMatch)
        if let count { checkText(disclosure, "(\(count))") }
        press(disclosure)
        return app
        #endif
    }

    private func resistanceControl(_ type: String, in goals: XCUIElement) -> XCUIElement {
        let id = "sixth-resist-" + type.lowercased()
        #if os(iOS)
        // The grouped form can propagate the disclosure's identifier and
        // read the badge twice, e.g. "Dragon, Dragon". Scope both to slot six.
        let control = goals.switches.matching(NSPredicate(
            format: "identifier == %@ OR (identifier == 'sixth-resist' AND label IN %@)",
            id, [type, "\(type), \(type)"] as NSArray
        )).firstMatch
        #else
        let control = goals.descendants(matching: .any)[id].firstMatch
        #endif
        return plannerControl(control)
    }

    private func enable(_ toggle: XCUIElement) {
        #if os(macOS)
        press(toggle)
        #else
        let thumb = toggle.switches.firstMatch
        if thumb.exists { thumb.tap() }
        else {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: -26, dy: 0)).tap()
        }
        #endif
        XCTAssertEqual(String(describing: toggle.value ?? ""), "1")
    }

    private func plannerControl(_ id: String, up: Bool = false) -> XCUIElement {
        plannerControl(find(id), up: up, identifier: id)
    }

    /// Scroll the right side of the wide planner and the innermost sheet of a
    /// nested Mac presentation. The outer sheet can still report valid hit points.
    private func plannerControl(_ target: XCUIElement, up: Bool = false, identifier: String? = nil) -> XCUIElement {
        for attempt in 0..<20 {
            let exists = target.exists
            #if os(macOS)
            // AppKit can report a hit on a row behind a fixed footer. Check
            // the list that clips it, including in the nested preference sheet.
            let sheet = app.sheets.allElementsBoundByIndex.last ?? app.windows.firstMatch
            let list = identifier.flatMap { id in
                sheet.scrollViews.containing(.any, identifier: id).allElementsBoundByIndex.last
            }
            let pane = list ?? sheet
            let bounds = pane.frame
            guard !bounds.isEmpty, bounds.midX.isFinite, bounds.midY.isFinite else { continue }
            let frame = exists ? target.frame : .null
            #endif
            if exists && target.isHittable {
                #if os(iOS)
                if !coveredByBar(target, inSheet: true) { return target }
                #else
                if list == nil || bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) { return target }
                #endif
            }
            var above = attempt < 10 ? up : !up
            #if os(macOS)
            if !frame.isEmpty { above = frame.midY < bounds.midY }
            let x = frame.isEmpty ? 0.68 : min(0.90, max(0.1, (frame.midX - bounds.minX) / bounds.width))
            pane.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.6)).scroll(byDeltaX: 0, deltaY: above ? 280 : -280)
            #else
            let screen = app.frame
            let frame = exists ? target.frame : .null
            if !frame.isEmpty { above = frame.midY < screen.midY }
            let x: CGFloat = screen.width > 700 ? 0.62 : 0.50
            let high = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.36))
            let low = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.64))
            (above ? high : low).press(forDuration: 0.04, thenDragTo: above ? low : high)
            #endif
        }
        XCTFail("Cannot reach planner control \(target)")
        return target
    }
}
