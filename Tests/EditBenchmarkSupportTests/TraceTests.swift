import XCTest
import PokelyticsCore
@testable import EditBenchmarkSupport

@MainActor
final class TraceTests: XCTestCase {
    func testCombinationBoundsIncludingSaturation() async {
        let baseline = TraceBound(.init(), members: 6)
        XCTAssertEqual(baseline.within, 15_000)
        XCTAssertEqual(baseline.cross, 7_050)
        XCTAssertEqual(baseline.composed, 22_050)
        for (beam, bound) in [(16, 2025), (32, 3850), (93, 9950), (94, 10050), (128, 13450), (256, 26250)] {
            XCTAssertEqual(TraceBound(.init(beam: beam), members: 6).cross, bound)
        }
        XCTAssertEqual(TraceBound(.init(states: 5), members: 2).within, 3)
        XCTAssertEqual(TraceBound(.init(states: 5), members: 2).composed, 5)
        XCTAssertEqual(TraceBound(.init(), members: 0).cross, 0)
        XCTAssertEqual(TraceBound(.init(), members: 2, final: 2).cross, 12)
        let huge = TraceBound(.init(states: .max, perMember: .max, beam: .max), members: .max)
        XCTAssertEqual(huge.cross, Int.max)
        XCTAssertEqual(huge.composed, Int.max)
    }

    func testRejectMalformedExperimentalLimits() async throws {
        let negative = Data(#"{"speed":0,"satisfying":1,"frontier":-1}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(EditExperiment.self, from: negative))
        let policy = EditExperiment(frontier: 32, final: 24, satisfying: 3, speed: 2)
        let encoded = try JSONEncoder().encode(policy)
        XCTAssertEqual(try JSONDecoder().decode(EditExperiment.self, from: encoded), policy)
    }

    private func check(_ ordinary: EditReport, _ observed: (report: EditReport, trace: Trace)) {
        let traced = observed.report, trace = observed.trace
        XCTAssertEqual(ordinary.requestID, traced.requestID)
        XCTAssertEqual(ordinary.baseline, traced.baseline)
        XCTAssertEqual(ordinary.results.map(\.id), traced.results.map(\.id))
        XCTAssertEqual(ordinary.partials.map(\.id), traced.partials.map(\.id))
        XCTAssertEqual(ordinary.rejected, traced.rejected)
        XCTAssertEqual(ordinary.limits, traced.limits)
        let a = ordinary.progress, b = traced.progress
        XCTAssertEqual(a.phase, b.phase)
        for field in [\SearchProgress.generated, \.shortlisted, \.evaluated, \.composed, \.pruned, \.depth, \.members] {
            XCTAssertEqual(a[keyPath: field], b[keyPath: field])
        }
        XCTAssertEqual(trace.summary.evaluated, b.evaluated)
        XCTAssertEqual(trace.examined.count, b.evaluated)
        XCTAssertEqual(trace.first == nil, b.firstResultSeconds == nil)
        XCTAssertEqual(trace.best == nil, trace.accepted.isEmpty)
        let members = trace.summary.members.values
        let within = members.flatMap { $0.within.values }
        let attempts = within.reduce(0) { $0 + $1.attempts }
        XCTAssertEqual(attempts, within.reduce(0) { $0 + $1.built + $1.invalid + $1.duplicates })
        XCTAssertEqual(attempts + trace.summary.cross.values.reduce(0) { $0 + $1.attempts }, b.composed)
        XCTAssertEqual(members.reduce(0) { $0 + $1.atoms } + within.reduce(0) { $0 + $1.built }, b.generated)
        let keys = trace.complete.isEmpty ? trace.partial : trace.complete
        XCTAssertEqual(trace.returned, trace.accepted.sorted().filter { keys.contains($0.key) }.prefix(5).map(\.key))
    }

    func testObserverParityQuickResidualAndLocalCuts() async throws {
        let base = try Catalog.bundled()
        let stress = ["beam", "quick-pair", "irontreads", "dragonite", "overlap", "already-met", "relay", "mixed"]
        for fixture in try Fixtures.anchors(base) where stress.contains(fixture.id) {
            let request = fixture.request, catalog = fixture.catalog(base)
            let quick = try await Trace.quick(request, catalog: catalog)
            check(try await EditSearch.quick(request, catalog: catalog), quick)
            for budget in [SearchBudget(), SearchBudget(states: 5)] {
                let deep = try await Trace.deep(request, catalog: catalog, budget: budget)
                check(try await DeepEditSearch.run(request, catalog: catalog, budget: budget), deep)
                XCTAssertTrue(quick.trace.examined.isDisjoint(with: deep.trace.examined))
                for (id, member) in deep.trace.summary.members {
                    XCTAssertEqual(member.quickPairs, quick.trace.summary.members[id]?.quickPairs)
                }
                XCTAssertLessThanOrEqual(deep.report.progress.composed,
                                         TraceBound(budget, members: deep.report.progress.members).composed)
                if fixture.id == "quick-pair" {
                    let pair = try XCTUnwrap(quick.report.results.first)
                    XCTAssertEqual(deep.trace.blocker(pair.id, quick: quick.trace), "Quick coverage")
                }
                if fixture.id == "irontreads" && budget.states == 5 {
                    let stats = try XCTUnwrap(deep.trace.summary.members.values.first)
                    XCTAssertEqual(stats.allocation, 3)
                    XCTAssertEqual(stats.localLimitDepth, 2)
                    XCTAssertEqual(deep.trace.summary.globalLimitDepth, 1)
                }
            }
        }
    }

    func testExperimentalTrialsHaveIdenticalUntracedAnswers() async throws {
        let base = try Catalog.bundled()
        let experiment = EditExperiment(frontier: 12, final: 16, satisfying: 5, speed: 5)
        for fixture in try Fixtures.anchors(base) where ["irontreads", "dragonite"].contains(fixture.id) {
            let request = fixture.request, catalog = fixture.catalog(base)
            let observed = try await Trace.deep(request, catalog: catalog, budget: .init(), experiment: experiment)
            check(try await DeepEditSearch.run(request, catalog: catalog, budget: .init(), experiment: experiment), observed)
            let member = try XCTUnwrap(observed.trace.summary.members.values.first)
            XCTAssertLessThanOrEqual(try XCTUnwrap(member.finalList?.kept), 16)
            XCTAssertTrue(member.within.values.allSatisfy { ($0.frontier?.kept ?? 0) <= 12 })
            XCTAssertGreaterThanOrEqual(member.satisfyingRetained, min(5, member.satisfyingBuilt))
        }
    }

    func testForcedCutAttributionAndAlternativeBundleRoute() async throws {
        let base = try Catalog.bundled()
        let anchors = try Fixtures.anchors(base)
        let beam = try XCTUnwrap(anchors.first { $0.id == "beam" })
        let full = try await Trace.deep(beam.request, catalog: base, budget: .init(beam: 128))
        let narrow = try await Trace.deep(beam.request, catalog: base, budget: .init(beam: 1))
        let zero = try await Trace.deep(beam.request, catalog: base, budget: .init(states: 0))
        let cut = try XCTUnwrap(full.trace.complete.subtracting(narrow.trace.complete).sorted().first)
        XCTAssertTrue(narrow.trace.blocker(cut).hasPrefix("beam at member "))
        XCTAssertEqual(zero.trace.blocker(cut), "global allowance")

        let fixture = try XCTUnwrap(anchors.first { $0.id == "overlap" })
        let catalog = fixture.catalog(base), request = fixture.request
        let quick = try await Trace.quick(request, catalog: catalog)
        let deep = try await Trace.deep(request, catalog: catalog, budget: .init(perField: 32, perMember: 256))
        let id = try XCTUnwrap(request.team.members.first?.id)
        let prefix = "dragonite#3=icespinner#4=heavydutyboots"
        XCTAssertTrue(quick.trace.examined.contains("\(prefix)#\(id)"))
        // A future heuristic may extend this bundle. If it doesn't, it must
        // attribute the collision separately from losing a frontier slot.
        let extended = "\(prefix)#6=hasty#\(id)"
        if !deep.trace.complete.contains(extended) {
            XCTAssertEqual(deep.trace.blocker(extended), "bundle duplicate prefix")
        }
    }

    func testQuickExaminesBeyondDisplayAndCancellationFollowsRealWork() async throws {
        let catalog = try Catalog.bundled()
        let fixture = try XCTUnwrap(Fixtures.anchors(catalog).first { $0.id == "beam" })
        let input = fixture.request
        let request = EditRequest(team: input.team, goal: .init(metric: input.goal.metric, desired: 1),
            protected: input.protected, allowed: input.allowed, movePool: input.movePool)
        let quick = try await Trace.quick(request, catalog: catalog)
        XCTAssertEqual(quick.trace.returned.count, 5)
        let hidden = try XCTUnwrap(quick.trace.complete.subtracting(quick.trace.returned).sorted().first)
        XCTAssertEqual(quick.trace.blocker(hidden), "display limit")
        let deep = try await Trace.deep(request, catalog: catalog, budget: .init())
        XCTAssertEqual(deep.trace.blocker(hidden, quick: quick.trace), "Quick display limit")
        XCTAssertFalse(deep.trace.examined.contains(hidden))

        let task = Task {
            try await DeepEditSearch.run(input, catalog: catalog) { progress in
                if progress.composed > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await task.value; XCTFail("Cancelled after composition") }
        catch is CancellationError {}
    }
}
