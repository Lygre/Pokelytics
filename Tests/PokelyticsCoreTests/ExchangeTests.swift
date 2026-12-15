import Foundation
import XCTest
@testable import PokelyticsCore

final class ExchangeTests: XCTestCase {
    private let catalog: Catalog = {
        let moves = [
            MoveRecord(id: "hydropump", name: "Hydro Pump", type: .water, category: .special),
            MoveRecord(id: "voltswitch", name: "Volt Switch", type: .electric, category: .special),
            MoveRecord(id: "thunderbolt", name: "Thunderbolt", type: .electric, category: .special),
            MoveRecord(id: "willowisp", name: "Will-O-Wisp", type: .fire, category: .status)
        ]
        let species = [
            SpeciesRecord(id: "rotomwash", name: "Rotom-Wash", num: 479, types: [.electric, .water], abilities: ["levitate"]),
            SpeciesRecord(id: "rotomheat", name: "Rotom-Heat", num: 479, types: [.electric, .fire], abilities: ["levitate"])
        ]
        return Catalog(revision: "exchange-test",
                       species: Dictionary(uniqueKeysWithValues: species.map { ($0.id, $0) }),
                       moves: Dictionary(uniqueKeysWithValues: moves.map { ($0.id, $0) }),
                       abilities: ["levitate": EffectRecord(id: "levitate", name: "Levitate")],
                       natures: ["calm": NatureRecord(id: "calm", name: "Calm")],
                       learnsets: ["rotomwash": Set(moves.map(\.id))],
                       aliases: ["washrotom": "rotomwash"])
    }()

    private let form = """
    === [gen9ou] Rinse test ===
    Rinse Cycle (Wash Rotom)
    Ability: Levitate
    Level: 50
    Shiny: Yes
    Happiness: 0
    Pokeball: Poke Ball
    Tera Type: Electric
    EVs: 0 Atk / 149 SpD / 53 Spe
    IVs: 0 Atk / 29 SpD / 17 Spe / 31 HP
    Calm Nature
    - Hydro Pump
    - Volt Switch
    - Thunderbolt
    ~ Will-O-Wisp
    Custom Note: high tide
    """

    func testDetailedFormRoundTripAndLineNumbers() throws {
        let current = Team()
        let preview = ImportPreview(text: form.replacingOccurrences(of: "\n", with: "   \r\n") + "\r\n\r\n",
                                    mode: .newTeam, active: current, catalog: catalog)
        let imported = try preview.confirmed(against: current)
        let set = try XCTUnwrap(imported.members.first?.set)
        XCTAssertEqual(imported.name, "Rinse test")
        XCTAssertNotEqual(imported.id, current.id)
        XCTAssertEqual(set.species, "rotomwash")
        XCTAssertEqual(set.nickname, "Rinse Cycle")
        XCTAssertNil(set.item)
        XCTAssertEqual(set.level, 50)
        XCTAssertEqual(set.happiness, 0)
        XCTAssertEqual(set.shiny, true)
        XCTAssertEqual(set.pokeball, "Poke Ball")
        XCTAssertEqual(set.teraType, .electric)
        XCTAssertEqual(set.evs, Stats(spd: 149, spe: 53))
        XCTAssertEqual(set.ivs, Stats(hp: 31, atk: 0, def: 31, spa: 31, spd: 29, spe: 17))
        XCTAssertEqual(set.moves, ["hydropump", "voltswitch", "thunderbolt", "willowisp"])
        XCTAssertEqual(preview.diagnostics.first(where: { $0.field == "custom note" })?.line, 16)
        let text = ShowdownCodec.export(imported, catalog: catalog)
        XCTAssertTrue(text.contains("EVs: 0 Atk / 149 SpD / 53 Spe"))
        XCTAssertTrue(text.contains("IVs: 31 HP / 0 Atk / 29 SpD / 17 Spe"))
        XCTAssertEqual(ImportPreview(text: text, mode: .newTeam, active: current, catalog: catalog).proposed.members[0].set, set)
    }

    func testPreservesExplicitAndOmittedDefaults() {
        let current = Team()
        let minimal = ImportPreview(text: "Rotom-Wash", mode: .replace, active: current, catalog: catalog)
        XCTAssertTrue(minimal.canConfirm)
        XCTAssertEqual(ShowdownCodec.export(minimal.proposed, catalog: catalog), "Rotom-Wash")
        let rich = ImportPreview(text: "Rotom-Wash\nLevel: 100\nTera Type: Stellar\nEVs: 0 HP\nShiny: No",
                                 mode: .replace, active: current, catalog: catalog)
        let text = ShowdownCodec.export(rich.proposed, catalog: catalog)
        for field in ["Level: 100", "Tera Type: Stellar", "EVs: 0 HP", "Shiny: No"] {
            XCTAssertTrue(text.contains(field))
        }
    }

    func testMalformedValuesBlockUntilCorrected() throws {
        let active = Team(name: "Keep this team")
        for (bad, field) in [("Level: not-a-level", "level"), ("IVs: 99 SpD", "IVs"), ("EVs: 6 HP / 3 HP", "EVs"),
                             ("EVs: 252 HP / 252 Spe / 252 Def", "EVs"), ("Ability Levitate", "Line"),
                             ("- Unknown Move", "Move"), ("Tera Type: NotAType", "tera type")] {
            let preview = ImportPreview(text: "Rotom-Wash\n" + bad, mode: .replace, active: active, catalog: catalog)
            XCTAssertThrowsError(try preview.confirmed(against: active))
            XCTAssertTrue(preview.diagnostics.contains { $0.severity == .blocking && $0.field == field && $0.line == 2 && !$0.suggestion.isEmpty })
        }
        let corrected = ImportPreview(text: form, mode: .replace, active: active, catalog: catalog)
        XCTAssertTrue(corrected.canConfirm)
        var edited = active
        edited.editRevision += 1
        XCTAssertThrowsError(try corrected.confirmed(against: edited))
        XCTAssertTrue(active.members.isEmpty)
        let adopted = try corrected.confirmed(against: active)
        XCTAssertEqual(adopted.id, active.id)
        XCTAssertEqual(adopted.name, active.name)
    }

    func testAmbiguousMarkersAndMalformedStatsCannotEraseInput() throws {
        let active = Team()
        for (text, field, line) in [
            ("Rotom-Wash (F) (M)", "Gender", 1),
            ("Rotom-Wash (M) (F)", "Gender", 1),
            ("Rinse (Cycle) (Rotom-Wash)", "Nickname", 1),
            ("Rinse @ Cycle (Rotom-Wash)", "Nickname", 1),
            ("Rotom-Wash @@ No Item", "Item", 1),
            ("Rotom-Wash\nEVs: 149 SpD 53", "EVs", 2),
            ("Rotom-Wash\nIVs: 0 Atk / 29 SpD / 17 Spe + 31", "IVs", 2)
        ] {
            let preview = ImportPreview(text: text, mode: .replace, active: active, catalog: catalog)
            XCTAssertThrowsError(try preview.confirmed(against: active), text)
            XCTAssertTrue(preview.diagnostics.contains {
                $0.severity == .blocking && $0.field == field && $0.line == line
            }, text)
        }
        let valid = ImportPreview(text: "Rotom-Wash\nEVs: 149 Sp. Def / 53 Speed", mode: .newTeam,
                                  active: active, catalog: catalog)
        XCTAssertEqual(try valid.confirmed(against: active).members.first?.set.evs, Stats(spd: 149, spe: 53))
    }

    func testAtSignInNicknameIsNotAnItemSeparator() throws {
        let catalog = try Catalog.bundled()
        let active = Team()
        for header in ["W@sh (Rotom-Wash)", "W@sh (Rotom-Wash) @ Leftovers"] {
            let preview = ImportPreview(text: header, mode: .newTeam, active: active, catalog: catalog)
            let draft = try preview.confirmed(against: active)
            XCTAssertEqual(draft.members.first?.set.nickname, "W@sh")
            XCTAssertEqual(ShowdownCodec.export(draft, catalog: catalog), header)
        }
    }

    func testLegalityDiagnosticsLocateTheActualFieldInEachSet() throws {
        let catalog = try Catalog.bundled()
        let text = """
        === [gen9ou] Review ===

        Rotom-Wash
        Ability: Torrent
        - Hydro Pump
        - Earthquake

        Dragonite
        - Spore
        """
        let preview = ImportPreview(text: text, mode: .newTeam, active: Team(), catalog: catalog)
        for (field, line) in [("Ability", 4), ("Moves", 6), ("Moves", 9)] {
            XCTAssertTrue(preview.diagnostics.contains {
                $0.severity == .blocking && $0.field == field && $0.line == line
            }, "\(preview.diagnostics)")
        }
    }

    func testShowdownEVSafeguardsPreserveTheOriginalDraft() throws {
        let current = Team()
        for (level, hp, incomplete) in [(1, 0, false), (100, 0, true), (50, 4, true), (50, 5, false), (100, 4, false)] {
            let text = "Rotom-Wash\nLevel: \(level)\nEVs: \(hp) HP\nAbility: Levitate\nCalm Nature\n- Hydro Pump"
            let preview = ImportPreview(text: text, mode: .newTeam, active: current, catalog: catalog)
            let draft = try preview.confirmed(against: current)
            let problems = TeamValidator.issues(draft, catalog: catalog)
            XCTAssertEqual(problems.contains { $0.field == "EVs" && $0.severity == .incomplete }, incomplete)
            XCTAssertEqual(preview.diagnostics.contains { $0.line == 3 && $0.field == "EVs" }, incomplete)
            XCTAssertEqual(draft.members.first?.set.level, level)
            XCTAssertTrue(ShowdownCodec.export(draft, catalog: catalog).contains("EVs: \(hp) HP"))
        }
    }

    func testAppendOverflowAndDuplicateForms() throws {
        let catalog = try Catalog.bundled()
        let empty = Team()
        let text = try fixture("ground-six")
        let imported = try ImportPreview(text: text, mode: .newTeam, active: empty, catalog: catalog).confirmed(against: empty)
        XCTAssertEqual(imported.members.count, 6)
        let overflow = ImportPreview(text: try fixture("itemless-form"), mode: .append, active: imported, catalog: catalog)
        XCTAssertEqual(overflow.proposed.members.count, 7)
        XCTAssertThrowsError(try overflow.confirmed(against: imported))
        XCTAssertEqual(imported.members.count, 6)
        let replaced = ImportPreview(text: try fixture("ground-trio"), mode: .replace, active: imported, catalog: catalog)
        XCTAssertEqual(replaced.overwritten, imported.members)
        XCTAssertEqual(try replaced.confirmed(against: imported).members.count, 3)

        let rotoms = ImportPreview(text: "Rotom-Wash\n\nRotom-Heat", mode: .replace, active: empty, catalog: self.catalog)
        XCTAssertFalse(rotoms.canConfirm)
        XCTAssertTrue(rotoms.diagnostics.contains { $0.message.contains("Species Clause") })
    }

    func testImmediateFourthMoveEditAndPersistenceRoundTrip() throws {
        let catalog = try Catalog.bundled()
        let empty = Team()
        var team = try ImportPreview(text: fixture("ground-six"), mode: .newTeam, active: empty, catalog: catalog).confirmed(against: empty)
        team.members[5].set.moves[3] = "protect"
        team.editRevision += 1
        let text = ShowdownCodec.export(team, catalog: catalog)
        XCTAssertTrue(text.hasSuffix("- Protect"))
        let saved = try JSONDecoder().decode(Team.self, from: JSONEncoder().encode(team))
        XCTAssertEqual(saved, team)
        let reparsed = ImportPreview(text: text, mode: .newTeam, active: empty, catalog: catalog)
        XCTAssertTrue(reparsed.canConfirm)
        XCTAssertEqual(reparsed.proposed.members.map(\.set), team.members.map(\.set))
    }

    func testEveryCuratedSetSemanticallyRoundTrips() throws {
        let catalog = try Catalog.bundled()
        for build in catalog.sets where build.validated {
            let exported = ShowdownCodec.export(build.set, catalog: catalog)
            XCTAssertFalse(exported.contains(" (N)"))
            let preview = ImportPreview(text: exported, mode: .newTeam, active: Team(), catalog: catalog)
            XCTAssertTrue(preview.canConfirm, "\(build.id) \(preview.diagnostics)")
            let reparsed = try XCTUnwrap(preview.proposed.members.first?.set)
            XCTAssertTrue(ShowdownCodec.semanticallyEqual(build.set, reparsed, catalog: catalog), build.id)
        }
    }

    func testStartingFormPreviewAndLegality() throws {
        let catalog = try Catalog.bundled()
        let active = Team()
        let shorthand = "Pika (Ogerpon) @ Wellspring Mask\nAbility: Water Absorb\nJolly Nature\n- Ivy Cudgel"
        let preview = ImportPreview(text: shorthand, mode: .newTeam, active: active, catalog: catalog)
        XCTAssertTrue(preview.diagnostics.contains { $0.line == 1 && $0.field == "Species" && $0.severity == .info })
        let team = try preview.confirmed(against: active)
        let result = try XCTUnwrap(team.members.first?.set)
        XCTAssertEqual(result.nickname, "Pika")
        XCTAssertEqual(result.species, "ogerponwellspring")
        XCTAssertTrue(ShowdownCodec.export(result, catalog: catalog).hasPrefix("Pika (Ogerpon-Wellspring)"))
        var base = result
        base.species = "ogerpon"
        XCTAssertTrue(ShowdownCodec.semanticallyEqual(base, result, catalog: catalog))
        XCTAssertEqual(TeamAnalyzer.compile(base, catalog: catalog).incoming[.fire], 1)
        for (lead, target) in [("Rockruff\nAbility: Own Tempo", "rockruffdusk"),
                               ("Greninja\nAbility: Battle Bond", "greninjabond"),
                               ("Keldeo\n- Secret Sword", "keldeoresolute")] {
            let draft = ImportPreview(text: lead, mode: .newTeam, active: active, catalog: catalog)
            XCTAssertEqual(draft.proposed.members.first?.set.species, target)
        }
        for invalid in ["Hoopa\n- Hyperspace Fury", "Hoopa-Unbound\n- Hyperspace Hole",
                        "Ogerpon @ Hearthflame Mask\nAbility: Mold Breaker", "Pikachu (Kingambit)",
                        "Pika (Kingambit)\n\nPika (Dragonite)"] {
            let blocked = ImportPreview(text: invalid, mode: .newTeam, active: active, catalog: catalog)
            XCTAssertFalse(blocked.canConfirm, invalid)
        }
    }

    private func fixture(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Fixtures/\(name).txt"), encoding: .utf8)
    }
}
