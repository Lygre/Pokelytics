import Foundation
import XCTest
@testable import PokelyticsCore

final class DomainTests: XCTestCase {
    func testReleaseBuildsAreUsableAndSupplyAllSupportedRoles() throws {
        let catalog = try Catalog.bundled()
        var counts: [TeamRole: Int] = [:]
        for record in catalog.sets {
            let team = Team(catalogRevision: catalog.revision, members: [Member(set: record.set)])
            XCTAssertEqual(TeamValidator.issues(team, catalog: catalog).map(\.message), [], record.id)
            let evidence = RoleEvidence.collect(set: record.set, catalog: catalog)
            for role in evidence.keys { counts[role, default: 0] += 1 }
            let required: [String: TeamRole] = ["Removal": .hazardRemoval, "Weather": .weather, "Screens": .screens]
            if let role = required[record.role] { XCTAssertNotNil(evidence[role], record.id) }
        }
        for role in TeamRole.allCases {
            XCTAssertGreaterThan(counts[role, default: 0], 0, role.label)
            print("Library role · \(role.label) · \(counts[role, default: 0])")
        }
    }

    func testLibrarySearchSeparatesSavedSetsAndKeepsVariantCounts() throws {
        let catalog = try Catalog.bundled()
        let library = SetLibraryIndex(catalog: catalog)
        let result = library.groups(matching: "Rotom W")
        XCTAssertEqual(result.map(\.id), ["rotomwash"])
        XCTAssertTrue(Set(["rotomwash-pivot", "rotomwash-scarf"]).isSubset(of: Set(result.flatMap(\.records).map(\.id))))
        let filtered = library.groups(matching: "Choice Scarf", species: "Rotom-W", role: "Fast offense")
        XCTAssertEqual(filtered.first?.variantCount, result.first?.records.count)
        XCTAssertEqual(filtered.first?.records.map(\.id), ["rotomwash-scarf"])
        XCTAssertEqual(library.groups(matching: "Pain Split", species: "rotomwash", role: TeamRole.status.label)
            .first?.records.map(\.id), ["rotomwash-pivot"])
        let custom = Team(name: "Rebuild", members: [Member(set: PokemonSet(species: "Rotom-W", nickname: "Rinse"))])
        let local = SetLibraryIndex(catalog: catalog, localTeams: [custom])
        let saved = try XCTUnwrap(local.groups(matching: "Rinse").first)
        XCTAssertEqual(saved.id, "rotomwash")
        XCTAssertEqual(saved.variantCount, 1)
        XCTAssertFalse(try XCTUnwrap(saved.records.first).validated)
    }

    func testSetDetailsAndPriority() throws {
        let catalog = try Catalog.bundled()
        let scarf = try XCTUnwrap(catalog.sets.first { $0.id == "rotomwash-scarf" })
        XCTAssertEqual(scarf.set.ivs.atk, 0)
        XCTAssertEqual(scarf.set.ivs.spe, 31)
        XCTAssertEqual(scarf.set.moves, ["hydropump", "voltswitch", "thunderbolt", "trick"])
        XCTAssertTrue(scarf.validated)
        XCTAssertFalse(scarf.partners.isEmpty || scarf.drawback.isEmpty || scarf.role.isEmpty)
        XCTAssertNotEqual(scarf.strategyID, catalog.sets.first { $0.id == "rotomwash-pivot" }?.strategyID)
        XCTAssertEqual(catalog.moves["extremespeed"]?.priority, 2)
        XCTAssertEqual(catalog.moves["suckerpunch"]?.priority, 1)
        XCTAssertEqual(catalog.moves["rapidspin"]?.priority, 0)
    }

    private struct StatCase: Decodable {
        let species: SpeciesRecord
        let nature: NatureRecord
        let level: Int
        let evs, ivs, expected: Stats
    }
    private func file(_ name: String, _ ext: String) throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
    }
    func testStatsAgainstPinnedSimulator() throws {
        let data = try Data(contentsOf: file("stat-references", "json"))
        let cases = try JSONDecoder().decode([StatCase].self, from: data)
        XCTAssertEqual(cases.count, 60)
        for sample in cases {
            let set = PokemonSet(species: sample.species.id, level: sample.level, evs: sample.evs, ivs: sample.ivs)
            XCTAssertEqual(StatCalculator.calculate(set: set, species: sample.species, nature: sample.nature),
                           sample.expected, "\(sample.species.name), level \(sample.level), \(sample.nature.name)")
        }
    }
    func testRejectsInvalidNumericInputs() {
        let species = SpeciesRecord(id: "example", name: "Example", num: 1, types: [.normal], baseStats: .perfect)
        var set = PokemonSet(species: species.id)
        for key in Stat.allCases {
            set.evs[key] = 253
            XCTAssertNil(StatCalculator.calculate(set: set, species: species, nature: nil))
            set.evs[key] = 0
            set.ivs[key] = -1
            XCTAssertNil(StatCalculator.calculate(set: set, species: species, nature: nil))
            set.ivs[key] = 31
        }
        for level in [0, 101] {
            set.level = level
            XCTAssertNil(StatCalculator.calculate(set: set, species: species, nature: nil))
        }
        set.level = 100
        set.evs = Stats(hp: 252, atk: 252, def: 7)
        XCTAssertNil(StatCalculator.calculate(set: set, species: species, nature: nil))
        set.evs.def = 6
        XCTAssertNotNil(StatCalculator.calculate(set: set, species: species, nature: nil))
    }
    func testChartAgainstPinnedDex() throws {
        let data = try Data(contentsOf: file("type-chart", "json"))
        let chart = try JSONDecoder().decode([String: [String: Double]].self, from: data)
        for attack in PokeType.allCases {
            for defense in PokeType.allCases {
                XCTAssertEqual(attack.effectiveness(against: defense), chart[attack.rawValue]?[defense.rawValue])
            }
        }
        XCTAssertEqual(PokeType.ice.effectiveness(against: [.ground,.flying]), 4)
        XCTAssertEqual(PokeType.grass.effectiveness(against: [.grass,.steel]), 0.25)
        XCTAssertEqual([[.dark,.steel], [.ground,.steel], [.dragon,.flying]].map(PokeType.ground.effectiveness), [2,2,0])
    }
    func testCatalogAndReleaseGate() throws {
        let url = try file("fixture", "sqlite")
        let catalog = try Catalog.load(from: url)
        XCTAssertFalse(catalog.complete)
        let live = try Catalog.bundled()
        XCTAssertEqual(live.sourceRevision, Catalog.pinnedRevision)
        XCTAssertTrue(live.revision.hasPrefix(live.sourceRevision + "/"))
        // A regenerated catalog can keep exactly the same Showdown revision.
        let old = Team(catalogRevision: live.sourceRevision + "/old-content")
        XCTAssertTrue(TeamValidator.issues(old, catalog: live).contains { $0.field == "Catalog" && $0.severity == .warning })
        XCTAssertEqual(catalog.resolve("Rotom W"), "rotomwash")
        XCTAssertNotNil(catalog.species[catalog.resolve("Rotom-Wash")])
        XCTAssertThrowsError(try Catalog.load(from: url, requireComplete: true))
        XCTAssertThrowsError(try Catalog.load(from: file("type-chart", "json")))
        XCTAssertThrowsError(try Catalog.load(from: url.appendingPathExtension("missing")))
    }
    func testFormRequirementsSurviveSpeciesEdits() {
        let form = SpeciesRecord(id: "form", name: "Form", num: 2, types: [.rock], requiredItems: ["mask"],
                                 requiredMove: "signature", requiredAbility: "sturdy", requiredTeraType: "Rock")
        let catalog = Catalog(revision: "test", species: [form.id:form])
        let team = Team(members: [Member(set: PokemonSet(species: form.id, ability: "runaway", teraType: .flying))])
        let issues = TeamValidator.issues(team, catalog: catalog)
        for field in ["Ability", "Item", "Moves", "Tera type"] {
            XCTAssertTrue(issues.contains { $0.field == field && $0.severity == .error })
        }
    }
    func testKnownRulesAndDraftClassification() throws {
        let form = SpeciesRecord(id: "rotomwash", name: "Rotom-Wash", num: 479, types: [.water,.electric])
        let base = SpeciesRecord(id: "rotom", name: "Rotom", num: 479, types: [.ghost,.electric])
        let catalog = Catalog(revision: "test", species: [form.id:form, base.id:base], aliases: ["wash":form.id])
        let team = Team(members: [Member(set: PokemonSet(species: "wash", moves: ["surf","surf"])),
                                  Member(set: PokemonSet(species: "rotom"))])
        let issues = TeamValidator.issues(team, catalog: catalog)
        XCTAssertTrue(issues.contains { $0.memberID == team.members[1].id && $0.field == "Species" && $0.severity == .error })
        XCTAssertTrue(issues.contains { $0.memberID == team.members[0].id && $0.message.contains("distinct") })
        XCTAssertTrue(issues.contains { $0.field == "Ability" && $0.severity == .incomplete })
        XCTAssertEqual(catalog.resolve("Wash"), form.id)
        XCTAssertEqual(try JSONDecoder().decode(Team.self, from: JSONEncoder().encode(team)), team)
    }
}
