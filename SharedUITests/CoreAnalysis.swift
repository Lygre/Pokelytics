import XCTest

@MainActor
extension SmogonCoreJourneyTests {
    func inspectCore(_ entry: CoreFixture, original: String) throws {
        try inspectReports(entry, export: original, complete: false)
    }

    func reviewSix(_ entry: CoreFixture, final: String) throws {
        try inspectReports(entry, export: final, complete: true)
    }

    private struct ReportMember {
        let name: String
        let moves: Set<String>
        let scarf: Bool
    }

    private func inspectReports(_ entry: CoreFixture, export: String, complete: Bool) throws {
        // Read the actual ordered export. The later slots vary with the planner's live choices.
        let members = try export.components(separatedBy: "\n\n").map { block in
            let lines = block.components(separatedBy: "\n")
            let header = try XCTUnwrap(lines.first)
            let name = header.components(separatedBy: " @ ")[0].components(separatedBy: " (")[0]
            let moves = lines.filter { $0.hasPrefix("- ") }.map { key($0) }
            return ReportMember(name: name, moves: Set(moves), scarf: header.hasSuffix(" @ Choice Scarf"))
        }
        if complete { XCTAssertEqual(members.count, 6) }
        try XCTContext.runActivity(named: "\(entry.id) · Analysis at \(members.count) members") { _ in
            tab("Coverage")
            try checkCoreCoverage(members)
            tab("Weakness")
            try checkCoreDefense(members.count)
            if !complete {
                switch entry.id {
                case "core-garg-moltres-b": previewTera("garganacl", incoming: "water", change: "2× → ½×")
                case "core-weezing-g-fwg-b": previewTera("weezinggalar", incoming: "normal", change: "1× → 0×")
                default: break
                }
            }
            tab("Coverage")
            choose("analysis-speed", .report, up: true)
            let speeds = try analysisRows(members.map { "speed-member-" + key($0.name) })
            for member in members {
                let speed = try XCTUnwrap(speeds["speed-member-" + key(member.name)])
                let raw = try XCTUnwrap(Int(speed.components(separatedBy: " → ")[0]), member.name)
                XCTAssertGreaterThan(raw, 0)
                if member.scarf { XCTAssertEqual(speed, "\(raw) → \(raw * 3 / 2)", member.name) }
            }
            tab("Builder")
            if entry.features.contains("Pinned threat") {
                checkCoreThreat(entry.threat, count: members.count, pin: !complete)
            }
            if !complete && ["core-blissdozo-b", "core-core-utility-b"].contains(entry.id) {
                tab("Coverage")
                choose("analysis-dependencies", .report, up: true)
                choose("bench-" + key(try XCTUnwrap(members.first).name), .report)
                visible("bench-last-provider", .report)
                choose("bench-restore", .report, up: true)
                XCTAssertTrue(find("bench-restore").waitForNonExistence(timeout: 6))
                tab("Builder")
            }
            if complete && entry.features.contains("Swap preview") { cancelCoreSwap() }
            XCTAssertEqual(try exported(), export, "Reports and cancelled previews must leave the roster unchanged.")
        }
    }

    private func checkCoreCoverage(_ members: [ReportMember]) throws {
        // An Electric defender is weak only to Ground. Count providers, even if
        // one member carries two qualifying attacks or supplies several hazards.
        let ground: Set<String> = [
            "bonerush", "bulldoze", "dig", "drillrun", "earthpower", "earthquake", "headlongrush",
            "highhorsepower", "mudshot", "mudslap", "precipiceblades", "sandsearstorm", "sandtomb",
            "scorchingsands", "stompingtantrum"
        ]
        let roles: [String: Set<String>] = [
            "hazards": ["stealthrock", "spikes", "toxicspikes", "stickyweb", "stoneaxe", "ceaselessedge"],
            "hazardRemoval": ["rapidspin", "defog", "mortalspin", "tidyup"],
            "phasing": ["roar", "whirlwind", "dragontail", "circlethrow"],
            "screens": ["reflect", "lightscreen", "auroraveil"],
            "teamStatusRemoval": ["healbell", "aromatherapy"]
        ]
        func providers(_ moves: Set<String>) -> [String] {
            members.filter { !$0.moves.isDisjoint(with: moves) }.map(\.name)
        }
        let coverage = try analysisRows(["coverage-electric"], pane: .table)
        XCTAssertEqual(coverage["coverage-electric"], "\(providers(ground).count) attackers")
        let utility = try analysisRows(roles.keys.map { "utility-" + $0 })
        for (role, moves) in roles {
            let names = providers(moves)
            XCTAssertEqual(utility["utility-" + role], ([String(names.count)] + names).joined(separator: ", "), role)
        }
    }

    private func checkCoreDefense(_ count: Int) throws {
        // Every type must account for the current team, even when no one is weak.
        let types = ["normal", "fire", "water", "electric", "grass", "ice", "fighting", "poison", "ground",
                     "flying", "psychic", "bug", "rock", "ghost", "dragon", "dark", "steel", "fairy"]
        let rows = try analysisRows(types.map { "defense-" + $0 }, pane: .table)
        for (id, summary) in rows {
            let counts = summary.split(separator: " ").compactMap { Int($0) }
            XCTAssertEqual(counts.reduce(0, +), count, "\(id) · \(summary)")
        }
    }

    // Collect each page in one snapshot before scrolling recycles list rows.
    // The Mac type table and utility list scroll independently.
    private func analysisRows(_ identifiers: [String], pane: Pane = .report) throws -> [String: String] {
        let requested = Set(identifiers)
        var rows: [String: String] = [:]
        func collect(_ element: any XCUIElementSnapshot) {
            if requested.contains(element.identifier), let value = element.value as? String {
                rows[element.identifier] = value
            }
            for child in element.children { collect(child) }
        }
        for page in 0...12 {
            collect(try app.snapshot())
            if rows.count == requested.count { return rows }
            move(pane, toTop: page >= 7)
        }
        XCTFail("Missing analysis rows \(requested.subtracting(rows.keys).sorted())")
        return rows
    }

    private func previewTera(_ member: String, incoming: String, change: String) {
        choose("analysis-tera", .report, up: true)
        choose("tera-" + member, .report)
        checkText(visible("tera-effect-" + incoming, .report), change)
        choose("tera-reset", .report, up: true)
        XCTAssertTrue(find("tera-reset").waitForNonExistence(timeout: 6))
    }

    private func checkCoreThreat(_ opponent: String, count: Int, pin: Bool) {
        tab("Coverage")
        choose("analysis-threats", .report, up: true)
        let field = app.textFields["threat-search"].firstMatch
        press(field)
        field.typeText(key(opponent) + "\n")
        choose("threat-species-" + key(opponent), .report)
        checkText(find("threat-attackers"), " of \(count) attackers")
        if pin { choose("threat-pin", .report) }
        checkText(find("threat-pin"), "Unpin")
        tab("Builder")
    }

    private func cancelCoreSwap() {
        checkText(visible("recommendation-status", builderPane, up: true), "Swap · 6/6")
        choose("suggested-build", builderPane)
        visible("recommendation-preview")
        XCTAssertTrue(find("recommendation-apply").waitForExistence(timeout: 8))
        press(app.buttons["Cancel"].firstMatch)
        XCTAssertTrue(find("recommendation-apply").waitForNonExistence(timeout: 8))
    }
}
