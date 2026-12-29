import XCTest
import PokelyticsCore
@testable import EditBenchmarkSupport

@MainActor
final class FixturesTests: XCTestCase {
    // Avoid reloading the pinned SQLite catalog for every small grid.
    private static let bundled = Result { try Catalog.bundled() }

    /// Establish equality of the admissible sets before looking at the
    /// answers. Compare a full Cartesian traversal with the pruned solver.
    private func compare(_ fixture: Fixture, _ catalog: Catalog) throws -> ReferenceResult {
        let sets = try XCTUnwrap(fixture.explicit)
        let request = fixture.request
        let direct = Reference.solve(request, catalog: catalog, explicit: sets, prune: false)
        let vocabulary = Reference.solve(request, catalog: catalog, depth: fixture.depth)
        XCTAssertEqual(direct.proof.status, "exhausted", fixture.id + " " + direct.proof.stopReason)
        XCTAssertEqual(vocabulary.proof.status, "exhausted", fixture.id + " " + vocabulary.proof.stopReason)
        for member in request.team.members {
            let entered = Set(sets[member.id] ?? [member.set])
            guard direct.domains[member.id] == entered, vocabulary.domains[member.id] == entered else {
                throw BenchmarkError("Incompatible domains on \(fixture.id) / \(member.set.species)")
            }
        }
        XCTAssertEqual(direct.proof.rawCount, direct.proof.leaves + 1, fixture.id)
        XCTAssertEqual(direct.complete, vocabulary.complete, fixture.id)
        XCTAssertEqual(direct.partial, vocabulary.partial, fixture.id)
        return vocabulary
    }

    func testFiniteDomainsAndDepthBoundary() async throws {
        let full = try Self.bundled.get()
        let predicted = ["irontreads": (73, 24), "dragonite": (558, 4), "beam": (210, 84),
                         "firepunch-d3": (252, 0), "firepunch-d4": (300, 4)]
        let anchors = try Fixtures.anchors(full).filter { predicted[$0.id] != nil }
        XCTAssertEqual(Set(anchors.map(\.id)), Set(predicted.keys))
        for fixture in anchors {
            let c = fixture.catalog(full)
            let result = try compare(fixture, c)
            let expected = try XCTUnwrap(predicted[fixture.id])
            XCTAssertEqual(result.proof.rawCount, expected.0, fixture.id)
            XCTAssertEqual(result.complete.count, expected.1, fixture.id)
            let request = fixture.request
            var budgets = [SearchBudget(fields: fixture.depth)]
            switch fixture.id {
            case "irontreads":
                // Keeping Earthquake or Earth Power preserves different
                // coverage and STAB from keeping Iron Head or Heavy Slam.
                XCTAssertTrue(result.complete.allSatisfy { $0.fields == 3 })
                XCTAssertEqual(result.complete.map(\.points), Array(repeating: 31, count: 12) + Array(repeating: 25, count: 12))
                XCTAssertEqual(c.sets.filter { $0.set.species == "irontreads" && $0.validated }.count, 2)
                XCTAssertFalse(result.provenance.values.joined().contains { $0.hasPrefix("template:") })
                budgets += [28, 29, 48].map { SearchBudget(perMember: $0) }
            case "beam":
                XCTAssertEqual(result.complete.first?.points, 32)
                XCTAssertEqual(result.complete.filter { $0.points == 32 }.count, 14)
                budgets = [16, 32, 64, 72, 73, 77, 96, 128].map { SearchBudget(beam: $0) }
            case "dragonite":
                let member = request.team.members[0]
                let natures = ["hasty", "jolly", "naive", "timid"]
                let keys = natures.map { "dragonite#4=choicescarf#6=\($0)#7=000252000000004252#\(member.id)" }
                XCTAssertEqual(result.complete.map(\.key), keys)
                for nature in natures {
                    var value = member.set
                    value.evs = Fixtures.fast
                    value.item = "choicescarf"
                    value.nature = nature
                    XCTAssertEqual(SpeedAnalyzer.line(set: value, catalog: c).effective, 426)
                }
                budgets += [SearchBudget(perField: 2), SearchBudget(perMember: 64)]
            default:
                XCTAssertTrue(result.complete.allSatisfy { $0.fields == 4 && $0.key.contains("#3=firepunch#") })
            }
            // Diagnostic sweeps verify evidence and ordering for every answer,
            // without fixing any current heuristic miss as a passing condition.
            for budget in budgets {
                let report = try await DeepEditSearch.run(request, catalog: c, budget: budget)
                _ = try result.validate(report, request: request, catalog: c)
                if fixture.id == "beam" {
                    XCTAssertEqual(report.progress.generated, 21)
                }
            }
        }
    }

    func testFourthMoveGridsAgainstExistingOracle() async throws {
        let catalog = try Self.bundled.get()
        let grids = try Fixtures.anchors(catalog).filter { $0.stratum == "fourth-move" }
        XCTAssertEqual(grids.count, 10)
        var permutation: [ReferenceRank]?
        for grid in grids {
            let request = grid.request
            let result = try compare(grid, catalog)
            let evidence = try ReferenceEvidence(request, catalog: catalog)
            let pools = try request.team.members.map { member in
                let choices = try XCTUnwrap(request.movePool[member.id]).sorted()
                let sets = Fixtures.moveValues(member, slot: 3, pool: choices)
                guard Set(sets) == result.domains[member.id] else { throw BenchmarkError("Oracle scope drift") }
                return choices
            }
            let oracle = EditSearchOracle.combinations(team: request.team, catalog: catalog, moves: pools,
                                                       threshold: request.goal.desired)
            let ranks = try oracle.map { team, points in
                let rank = try XCTUnwrap(try evidence.evaluate(team))
                XCTAssertEqual(rank.points, points)
                return rank
            }
            XCTAssertFalse(ranks.isEmpty, grid.id)
            XCTAssertEqual(result.complete, ranks, grid.id)
            if grid.id.hasPrefix("permutation") {
                XCTAssertEqual(ranks.count, 7)
                if let permutation { XCTAssertEqual(ranks, permutation) }
                else { permutation = ranks }
            }
            if grid.id == "tie" {
                let member = request.team.members[0]
                XCTAssertEqual(ranks.map(\.key), ["thunder", "thunderfang"].map { "irontreads#3=\($0)#\(member.id)" })
                XCTAssertEqual(Set(ranks.map(\.points)).count, 1)
            }
        }
    }

    func testEffectiveProtectionsAndSections() async throws {
        let full = try Self.bundled.get()
        let fixtures = try Fixtures.anchors(full).filter { $0.explicit == nil }
        for fixture in fixtures {
            let c = fixture.catalog(full)
            let r = fixture.request
            let exact = Reference.solve(r, catalog: c)
            let quick = try await EditSearch.quick(r, catalog: c)
            let deep = try await DeepEditSearch.run(r, catalog: c)
            _ = try exact.validate(quick, request: r, catalog: c)
            _ = try exact.validate(deep, request: r, catalog: c)
            if fixture.id == "already-met" {
                XCTAssertEqual(exact.proof.status, "alreadyMet")
                XCTAssertEqual(exact.proof.unsatisfied, [0])
                XCTAssertEqual(quick.progress.generated + deep.progress.composed, 0)
                continue
            }
            XCTAssertEqual(exact.proof.status, "exhausted", fixture.id + " " + exact.proof.stopReason)
            switch fixture.id {
            case "quick-pair":
                XCTAssertEqual(quick.results.count, 1)
                XCTAssertEqual(exact.complete.map(\.key), quick.results.map(\.id))
                XCTAssertTrue(deep.results.isEmpty && deep.partials.isEmpty)
                XCTAssertEqual(exact.complete.first?.points, try EditSearchOracle.pairDelta(r, catalog: c))
            case "setter-loss", "relay-locked", "conflict":
                XCTAssertTrue(exact.complete.isEmpty)
                XCTAssertEqual(exact.partial.count, fixture.id == "setter-loss" ? 2 : (fixture.id == "relay-locked" ? 1 : 0))
            case "relay":
                XCTAssertEqual(exact.complete.count, 1)
                XCTAssertEqual(exact.complete.first?.members, 3)
                XCTAssertEqual(quick.partials.first?.afterCount, 2)
                XCTAssertEqual(deep.results.first?.afterCount, 3)
            case "favorite":
                let favorite = r.team.members[2]
                let anchor = try BuildAnchor(team: r.team, memberID: favorite.id, catalog: c)
                XCTAssertFalse(favorite.locked)
                XCTAssertEqual(r.protected[favorite.id], EditField.all)
                XCTAssertEqual(exact.domains[favorite.id], [favorite.set])
                XCTAssertFalse(quick.results.isEmpty || deep.results.isEmpty)
                for plan in quick.results + deep.results {
                    XCTAssertTrue(anchor.matches(plan.after.team, catalog: c))
                    XCTAssertTrue(r.constraints.allSatisfy { $0.gap($0.count(in: plan.after)) == 0 })
                }
            case "alias":
                XCTAssertEqual(exact.complete.count, 1)
                XCTAssertTrue(try XCTUnwrap(exact.complete.first).key.contains("#3=thunderbolt#"))
            case "speed270":
                XCTAssertEqual(exact.complete.count, 4)
                XCTAssertEqual(deep.results.first?.after.speeds[r.team.members[2].id]?.effective, 284)
            case "mixed":
                let first = try await DeepEditSearch.run(r, catalog: c, budget: .init(states: 5))
                let next = try await DeepEditSearch.run(r, catalog: c, budget: .init(states: 5))
                XCTAssertTrue(first.limited)
                XCTAssertLessThanOrEqual(first.progress.composed, 5)
                XCTAssertEqual(first.progress.composed, next.progress.composed)
                XCTAssertEqual(first.results.map(\.id), next.results.map(\.id))
            case "kingdra-off": XCTAssertTrue(exact.complete.isEmpty)
            case "kingdra-on":
                let id = r.team.members[0].id
                XCTAssertEqual(quick.baseline.speeds[id]?.effective, 269)
                XCTAssertEqual(quick.results.first?.after.speeds[id]?.effective, 538)
            case "debris-on", "debris-off", "corrosion-on", "corrosion-off":
                let second = try XCTUnwrap(exact.complete.first { $0.fields == 2 })
                XCTAssertEqual(second.lost, ["debris-off", "corrosion-on"].contains(fixture.id) ? 1 : 0)
            case "weakness":
                XCTAssertEqual(quick.results.first?.afterCount, 0)
                XCTAssertEqual(quick.results.first?.edits.first?.proposed.ability, "waterabsorb")
            case "tie-normal", "tie-trick":
                XCTAssertEqual(exact.complete.count, 4)
                let id = r.team.members[0].id
                XCTAssertEqual(quick.baseline.speeds[id]?.effective, 269)
                for plan in quick.results {
                    let value = try XCTUnwrap(plan.after.speeds[id]?.effective)
                    XCTAssertTrue(r.context.scenario.trickRoom ? value < 269 : value > 269)
                }
            case "invalid-trigger":
                let id = r.team.members[1].id
                let raw = try EditCandidates.generate(for: r.team.members[1], request: r, catalog: c)
                let valid = try XCTUnwrap(exact.domains[id])
                XCTAssertTrue(raw.contains { !valid.contains($0.proposed) })
                XCTAssertTrue(valid.contains { $0.item == "choicescarf" })
                for set in valid {
                    XCTAssertNotNil(SpeedAnalyzer.line(set: set, modifiers: .init(speedBoost: true), catalog: c).effective)
                }
            case "overlap":
                XCTAssertTrue(exact.provenance.values.contains { $0.contains("product") && $0.contains("template:dragonite-dance") })
                XCTAssertTrue(exact.complete.contains { $0.key.contains("#3=icespinner#4=heavydutyboots#6=jolly#") })
            case "beyond-d":
                XCTAssertTrue(exact.complete.contains { $0.fields == 4 })
                XCTAssertTrue(quick.results.contains { $0.fieldCount == 4 })
            default:
                let depth = try XCTUnwrap(Int(fixture.id.dropFirst("depth-".count)))
                XCTAssertEqual(exact.complete.count, 1)
                XCTAssertEqual(exact.complete.first?.members, depth)
                XCTAssertEqual(quick.results.isEmpty, depth > 2)
                XCTAssertEqual(deep.results.isEmpty, depth <= 2)
            }
        }
    }

    func testGeneratedRostersAreDisjointAndRepeatable() async throws {
        let c = try Self.bundled.get()
        let first = try Fixtures.generated(c, seed: 19122026, cases: 240)
        let repeatDraw = try Fixtures.generated(c, seed: 19122026, cases: 16)
        XCTAssertEqual(first.prefix(16).map(\.request.team), repeatDraw.map(\.request.team))
        XCTAssertEqual(first.prefix(16).map(\.request.movePool), repeatDraw.map(\.request.movePool))
        XCTAssertEqual(first.count, 240)
        XCTAssertEqual(Set(first.map { Set($0.request.team.members.map(\.set)) }).count, first.count)
        let groups = Dictionary(grouping: first, by: \.stratum)
        XCTAssertEqual(groups.count, 6)
        XCTAssertEqual(groups["broad"]?.count, 2)
        for group in groups.values {
            XCTAssertEqual(Set(group.map(\.split)), ["train", "holdout"])
        }
    }
}
