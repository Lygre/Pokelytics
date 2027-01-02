import PokelyticsCore
import XCTest
@testable import Pokelytics

final class MatchupEditorTests: XCTestCase {
    func testSavingSpeedWithoutAbilitiesMakesTheOverrideVisibleAndReversible() throws {
        var conditions = try XCTUnwrap(MatchupConditions.speedPreview(
            own: SpeedModifiers(), opponent: nil, trickRoom: false, withAbilities: false))
        XCTAssertTrue(conditions.summary.contains("Abilities off"))
        conditions.usesSpeedAbilities = true
        XCTAssertEqual(conditions, MatchupConditions())
        XCTAssertTrue(conditions.summary.isEmpty)
    }

    @MainActor
    func testSummaryPrioritizesNewFailuresAndClearsThemOnUndo() async throws {
        let catalog = try Catalog.bundled()
        let missing = MatchupTest(name: "Already failing", rule: MatchupRule(kind: .resilience))
        var rule = MatchupRule(kind: .answers)
        rule.target = .species("corviknight")
        rule.count = 1
        let broken = MatchupTest(name: "Coverage", rule: rule)
        let team = Team(members: [Member(set: PokemonSet(species: "dragonite", moves: ["Fire Punch"]))],
                        matchupTests: [missing, broken])
        var draft = team
        draft.members[0].set.moves = ["Ice Spinner"]
        let monitor = MatchupMonitor()
        await monitor.refresh(.init(before: team, after: draft, catalog: catalog), catalog: catalog)
        XCTAssertEqual(monitor.regression?.id, broken.id)
        XCTAssertEqual(monitor.changes.count, 1)
        XCTAssertTrue(monitor.changes[0].contains("Passing → Failing"))
        await monitor.refresh(.init(before: team, after: team, catalog: catalog), catalog: catalog)
        XCTAssertNil(monitor.regression)
        XCTAssertTrue(monitor.changes.isEmpty)
        XCTAssertEqual(monitor.summary, "1 of 2 passing")
    }

    @MainActor
    func testSuiteRemappingIsPerTestAndCannotRetargetPresentForms() throws {
        let catalog = try Catalog.bundled()
        let team = Team(members: [Member(set: PokemonSet(species: "dragonite")),
                                  Member(set: PokemonSet(species: "kingambit"))])
        var speed = MatchupRule(kind: .speed)
        speed.subject = "primarina"
        speed.benchmark = 200
        let retained = MatchupTest(name: "Retained", rule: speed)
        let reassigned = MatchupTest(name: "Reassigned", note: "Lost a race", rule: speed)
        let automatic = MatchupTest(name: speed.suggestedName(catalog), rule: speed)
        let skipped = MatchupTest(name: "Skipped", rule: speed)
        speed.subject = "kingambit"
        let present = MatchupTest(name: "Already on team", rule: speed)
        let role = MatchupTest(name: "Any loss", rule: MatchupRule(kind: .resilience))
        let original = MatchupSuite(name: "League", tests: [retained, reassigned, skipped, present, role, automatic])
        let mapped = original.remapped(for: team, assignments: [
            reassigned.id: .use("dragonite"), skipped.id: .skip, present.id: .use("dragonite"), role.id: .skip,
            automatic.id: .use("dragonite")
        ], catalog: catalog)
        XCTAssertEqual(mapped.tests.map(\.id), [retained.id, reassigned.id, present.id, role.id, automatic.id])
        XCTAssertEqual(mapped.tests.map(\.rule.subject), ["primarina", "dragonite", "kingambit", "", "dragonite"])
        XCTAssertEqual(mapped.tests[1].name, "Reassigned")
        XCTAssertEqual(mapped.tests.last?.name, "Dragonite before Speed 200")
        XCTAssertEqual(mapped.tests[1].note, "Lost a race")
        XCTAssertEqual(original.tests[1].rule.subject, "primarina")
        let copy = mapped.independentCopy()
        XCTAssertNotEqual(copy.id, original.id)
        XCTAssertTrue(Set(copy.tests.map(\.id)).isDisjoint(with: original.tests.map(\.id)))
    }

    @MainActor
    func testFreezeKnownSetAndRequireInputsForEveryRule() throws {
        let catalog = try Catalog.bundled()
        let known = ThreatTarget.template("dragapult-specs").frozen(in: catalog)
        guard case .set(let set) = known else { return XCTFail("Expected a saved set") }
        XCTAssertEqual(set.species, "dragapult")
        let species = ThreatTarget.species("dragapult")
        for kind in MatchupKind.allCases {
            var rule = MatchupRule(kind: kind)
            if kind == .resilience {
                XCTAssertNil(rule.issue(catalog))
                continue
            }
            XCTAssertNotNil(rule.issue(catalog))
            rule.subject = "dragonite"
            if kind == .answers {
                rule.target = species
                XCTAssertNil(rule.issue(catalog))
                rule.standard = .surviveKO
                XCTAssertNotNil(rule.issue(catalog))
            }
            rule.target = known
            if kind == .survival || kind == .answers {
                XCTAssertNotNil(rule.issue(catalog))
                rule.incomingMove = "shadowball"
            }
            if kind == .endgame {
                XCTAssertNotNil(rule.issue(catalog))
                rule.finishes = [MatchupFinish(target: known, move: "icespinner", incomingMove: "shadowball")]
            }
            XCTAssertNil(rule.issue(catalog))
        }
    }
}
