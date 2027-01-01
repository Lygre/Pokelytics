import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

@MainActor
final class PlanningTests: XCTestCase {
    private func workspace(writer: @escaping TeamLibraryStore.Writer = { try $0.save() }) throws -> Workspace {
        let store = try ModelContainer(for: LocalTeamRecord.self, configurations:
            ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let workspace = try Workspace(catalog: Catalog.bundled(), context: store.mainContext, writer: writer)
        workspace.add(.init(species: "dragonite"))
        let member = try XCTUnwrap(workspace.selection)
        try workspace.beginPlan(memberID: member)
        let plan = try BuildAroundPlan(team: workspace.team, anchor: XCTUnwrap(workspace.anchor),
                                       choice: .strategy(.dance), catalog: workspace.catalog)
        try workspace.apply(plan)
        XCTAssertEqual(workspace.team.members.map(\.set.species), ["dragonite", "primarina", "kingambit", "dragapult"])
        XCTAssertFalse(workspace.team.members[0].locked, "Planner protection is independent of manual locks.")
        return workspace
    }

    private var goals: CompletionConstraints {
        var result = CompletionConstraints()
        result.moves = ["stealthrock", "rapidspin"]
        result.fifth.pinnedSet = "greattusk-offensive"
        result.sixth.pinnedSet = "clefable-rocks"
        return result
    }

    func testPairWriteRollbackUndoRetryAndRelaunch() async throws {
        final class Writer { var fails = false; var saves = 0 }
        let writer = Writer()
        let workspace = try workspace { context in
            if writer.fails { throw CocoaError(.fileWriteOutOfSpace) }
            try context.save()
            writer.saves += 1
        }
        workspace.update(workspace.team.members[2].id) { $0.locked = true }
        workspace.select(workspace.team.members[1].id)
        let original = workspace.team
        let draft = try XCTUnwrap(workspace.store.state.active)
        let writes = writer.saves
        let session = PlanningSession(team: original)
        let model = TwoPickModel(goals: goals)
        await model.refresh(session, in: workspace)
        let pair = try XCTUnwrap(model.report?.ranked.first)
        let request = try XCTUnwrap(model.request)
        XCTAssertEqual(workspace.team, original)
        XCTAssertEqual(writer.saves, writes)
        writer.fails = true
        XCTAssertThrowsError(try model.apply(pair, session: session, in: workspace))
        XCTAssertEqual(workspace.team, original)
        XCTAssertEqual(workspace.dirty, draft.dirty)
        XCTAssertEqual(workspace.selection, draft.selection)
        XCTAssertEqual(workspace.store.state.active, draft)
        writer.fails = false
        try model.apply(pair, session: session, in: workspace)
        XCTAssertEqual(writer.saves, writes + 1)
        XCTAssertEqual(workspace.team.editRevision, original.editRevision + 1)
        XCTAssertEqual(Array(workspace.team.members.prefix(4)), original.members)
        XCTAssertEqual(workspace.team.members[4].id, request.fifthID)
        XCTAssertEqual(workspace.selection, request.sixthID)
        XCTAssertEqual(workspace.team.members[5].id, request.sixthID)
        XCTAssertNil(model.report)
        XCTAssertThrowsError(try model.apply(pair, session: session, in: workspace))
        let reopened = try Workspace(catalog: workspace.catalog, store: workspace.store)
        XCTAssertEqual(reopened.team, workspace.team)
        XCTAssertEqual(reopened.selection, request.sixthID)
        let applied = workspace.store.state.active
        writer.fails = true
        workspace.undo()
        XCTAssertEqual(workspace.store.state.active, applied)
        XCTAssertEqual(workspace.team, reopened.team)
        XCTAssertEqual(workspace.selection, request.sixthID)
        XCTAssertTrue(workspace.canUndo)
        writer.fails = false
        workspace.undo()
        XCTAssertEqual(workspace.selection, draft.selection)
        XCTAssertTrue(workspace.team.hasSameContent(as: original))
        XCTAssertEqual(workspace.team.editRevision, original.editRevision + 2)
    }

    func testFifthAloneKeepsGoalsAndRecomputesTheLastSlot() async throws {
        let workspace = try workspace()
        let session = PlanningSession(team: workspace.team)
        let model = TwoPickModel(goals: goals)
        await model.refresh(session, in: workspace)
        let pair = try XCTUnwrap(model.report?.ranked.first)
        let id = try XCTUnwrap(model.request?.fifthID)
        try model.apply(pair, firstOnly: true, session: session, in: workspace)
        XCTAssertEqual(workspace.team.members.count, 5)
        XCTAssertEqual(workspace.selection, id)
        XCTAssertEqual(workspace.team.members.last?.set, pair.first?.set)
        let retained = try XCTUnwrap(workspace.finishGoals)
        XCTAssertEqual(retained.moves, goals.moves)
        XCTAssertNil(retained.fifth.pinnedSet)
        let final = TwoPickModel(goals: retained)
        let five = PlanningSession(team: workspace.team)
        await final.refresh(five, in: workspace)
        let sixth = try XCTUnwrap(final.report?.ranked.first)
        XCTAssertNil(sixth.first)
        XCTAssertEqual(sixth.second.id, "clefable-rocks")
        try final.apply(sixth, session: five, in: workspace)
        XCTAssertEqual(workspace.team.members.count, 6)
        workspace.undo()
        XCTAssertEqual(workspace.team.members, five.original.members)
        workspace.undo()
        XCTAssertEqual(workspace.team.members, session.original.members)
    }

    func testStaleGoalsAnchorSavedPoolAndDraftNeverCommit() async throws {
        let workspace = try workspace()
        let member = workspace.team.members[0].id
        let session = PlanningSession(team: workspace.team)
        var options = goals
        options.scope = .all
        let model = TwoPickModel(goals: options)
        func snapshot() async throws -> CompletionPair {
            await model.refresh(session, in: workspace)
            return try XCTUnwrap(model.report?.ranked.first)
        }
        let prior = try await snapshot()
        model.goals.differentProviders.toggle()
        model.goals.differentProviders.toggle()
        XCTAssertNil(model.currentReport(session, in: workspace))
        let oldPolicy = try await snapshot()
        XCTAssertThrowsError(try model.apply(prior, session: session, in: workspace))
        try workspace.beginPlan(memberID: workspace.team.members[1].id)
        XCTAssertThrowsError(try model.apply(oldPolicy, session: session, in: workspace))
        let oldPool = try await snapshot()
        XCTAssertTrue(workspace.save())
        XCTAssertThrowsError(try model.apply(oldPool, session: session, in: workspace))
        let pair = try await snapshot()
        workspace.update(member) { $0.set.moves = ["roost"] }
        XCTAssertNil(model.currentReport(session, in: workspace))
        XCTAssertThrowsError(try model.apply(pair, session: session, in: workspace))
        XCTAssertEqual(workspace.team.members.count, 4)
        XCTAssertEqual(workspace.team.members[0].set.moves, ["roost"])
    }

    func testDelayedSearchCannotPublishOverNewerGoalsOrRoster() async throws {
        actor Gate {
            private var first = true
            func shouldPause() -> Bool {
                defer { first = false }
                return first
            }
        }
        for changeRoster in [true, false] {
            let gate = Gate()
            let entered = AsyncStream<Void>.makeStream()
            let release = AsyncStream<Void>.makeStream()
            let workspace = try workspace()
            let session = PlanningSession(team: workspace.team)
            let model = TwoPickModel(goals: goals) { request, catalog, index in
                let report = try await CompletionEngine.search(request, catalog: catalog, index: index)
                if await gate.shouldPause() {
                    entered.continuation.finish()
                    for await _ in release.stream {}
                }
                return report
            }
            let old = Task { await model.refresh(session, in: workspace) }
            for await _ in entered.stream {}
            if changeRoster {
                workspace.update(workspace.team.members[1].id) { $0.locked = true }
            } else {
                model.goals.fifth.pinnedSet = "greattusk-bulky"
                await model.refresh(session, in: workspace)
            }
            let latest = model.report?.requestID
            release.continuation.finish()
            await old.value
            XCTAssertEqual(model.report?.requestID, latest)
            if changeRoster {
                XCTAssertNil(model.report)
            } else {
                XCTAssertEqual(model.report?.ranked.first?.first?.id, "greattusk-bulky")
            }
        }
    }
}

extension PlanningTests {
    private func splitPlanner(_ work: Workspace) -> AdaptivePlanner {
        let planner = AdaptivePlanner(workspace: work, preferences: PreferenceSession(directory:
            FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)))
        planner.draft.completion.useHazards()
        planner.draft.completion.differentProviders = true
        return planner
    }

    func testExploreReusesStandardAndRejectsOldHandlesAfterEditUndoAndPins() async throws {
        let work = try workspace()
        let planner = splitPlanner(work)
        let original = work.team
        await planner.search()
        let pool = try XCTUnwrap(planner.pool)
        XCTAssertEqual(pool.rows.count, 124)
        XCTAssertEqual(planner.front?.count, 19)
        let row = try XCTUnwrap(pool.rows.first)
        let preview = try planner.checked(row)
        XCTAssertEqual(Array(preview.members.prefix(4)), original.members)
        let before = planner.pairs.report?.requestID
        await planner.project([.defense])
        XCTAssertEqual(planner.pairs.report?.requestID, before)
        XCTAssertEqual(planner.front?.vectors.count, 1)
        XCTAssertEqual(try planner.checked(row), preview)
        planner.draft.weaknessCaps[.ground] = 2
        XCTAssertThrowsError(try planner.checked(row))
        await planner.search()
        XCTAssertEqual(planner.pairs.report?.requestID, before)
        XCTAssertEqual(planner.pool?.rows.count, 91)
        XCTAssertEqual(planner.axes, [.defense])
        await planner.project([.defense, .coverage, .roles, .speed])
        XCTAssertEqual(planner.front?.count, 22)
        XCTAssertThrowsError(try planner.checked(row))
        let pinned = try XCTUnwrap(planner.pool?.rows.first)
        let target = ThreatTarget.species("blissey")
        XCTAssertTrue(work.analysis.pin(target, for: original.id))
        XCTAssertThrowsError(try planner.checked(pinned))
        await planner.search()
        let refreshed = try XCTUnwrap(planner.pool?.rows.first)
        work.update(original.members[0].id) { $0.locked.toggle() }
        work.undo()
        XCTAssertEqual(work.team.members, original.members)
        XCTAssertThrowsError(try planner.apply(refreshed))
    }
}

extension PlanningTests {
    func testShortMoveSetIsProvisionalButStillSupportsLearningAndSaving() async throws {
        let work = try workspace()
        let member = work.team.members[1]
        work.update(member.id) { $0.set.moves = Array(member.set.moves.prefix(1)) }
        let original = work.team
        let planner = splitPlanner(work)
        await planner.search()
        let pool = try XCTUnwrap(planner.pool)
        XCTAssertEqual(pool.readiness.displayEvidence, .knownMoves)
        XCTAssertEqual(pool.readiness.evidence, .complete)
        planner.ask()
        let question = try XCTUnwrap(planner.learning.question)
        planner.respond(question, prefer: question.a)
        XCTAssertEqual(planner.learning.count, 1)
        let row = try XCTUnwrap(pool.rows.first)
        let receipt = try planner.prepareCopies([row])
        try planner.save(receipt)
        XCTAssertEqual(work.team, original)
        let copy = try XCTUnwrap(work.savedTeams.first)
        XCTAssertEqual(copy.members.count, 6)
        XCTAssertEqual(copy.members[1].set, original.members[1].set)
        XCTAssertNotEqual(copy.members[1].id, member.id)
    }

    func testLearningDoesNotResolveAgainOrOverrideSelectionAndCannotTrainAfterReset() async throws {
        let work = try workspace(), planner = splitPlanner(work)
        await planner.search()
        let pool = try XCTUnwrap(planner.pool)
        let first = try XCTUnwrap(pool.rows.first)
        planner.select([first])
        let frozen = try planner.checked(first)
        planner.ask()
        let question = try XCTUnwrap(planner.learning.question)
        planner.respond(question, prefer: question.b)
        XCTAssertEqual(planner.pool?.requestID, pool.requestID)
        XCTAssertEqual(planner.selected.map(\.id), [first.id])
        XCTAssertEqual(planner.personal.first?.key, "blissey-support|irontreads-support")
        XCTAssertEqual(try planner.checked(first), frozen)
        planner.learning.undo()
        XCTAssertEqual(planner.learning.count, 0)
        XCTAssertEqual(planner.learning.leaders.count, 2)
        planner.ask()
        let late = try XCTUnwrap(planner.learning.question)
        planner.learning.reset()
        planner.respond(late, prefer: late.a)
        XCTAssertEqual(planner.learning.count, 0)
        XCTAssertEqual(work.team.members.count, 4)
    }
}

extension PlanningTests {
    func testSavedVariantsAreAtomicIndependentAndDoNotChangeDraftOrTeach() async throws {
        final class Failure { var fail = false }
        let failure = Failure()
        let work = try workspace { context in
            if failure.fail {
                let records = try context.fetch(FetchDescriptor<LocalTeamRecord>())
                if records.filter({ $0.key.hasPrefix("version/") }).count >= 2 {
                    throw CocoaError(.fileWriteOutOfSpace)
                }
            }
            try context.save()
        }
        let planner = splitPlanner(work)
        let original = work.team, draft = work.store.state.active, anchor = work.anchor
        await planner.search()
        let rows = Array(try XCTUnwrap(planner.pool).rows.prefix(2))
        let answerCount = planner.learning.count
        planner.select(rows)
        let receipt = try planner.prepareCopies(rows)
        failure.fail = true
        XCTAssertThrowsError(try planner.save(receipt))
        XCTAssertTrue(work.savedTeams.isEmpty)
        XCTAssertEqual(work.store.state.active, draft)
        failure.fail = false
        try planner.save(receipt)
        XCTAssertThrowsError(try planner.save(receipt))
        XCTAssertEqual(work.store.state.active, draft)
        XCTAssertEqual(work.anchor, anchor)
        XCTAssertEqual(work.team, original)
        XCTAssertEqual(planner.learning.count, answerCount)
        XCTAssertEqual(work.savedTeams.count, 2)
        XCTAssertEqual(Set((work.savedTeams + [original]).flatMap { $0.members.map(\.id) }).count, 16)
        let restored = try Workspace(catalog: work.catalog, context: work.store.container.mainContext)
        for copy in receipt.teams {
            XCTAssertTrue(restored.savedTeams.contains(copy))
            XCTAssertFalse(ShowdownCodec.export(copy, catalog: work.catalog).isEmpty)
        }
        try planner.apply(rows[0])
        XCTAssertEqual(work.team.members.count, 6)
        work.undo()
        XCTAssertEqual(work.team.members, original.members)
    }

    func testAdaptiveFifthRetainsAdditionalConditionsAndLockedFavorite() async throws {
        let work = try workspace(), planner = splitPlanner(work)
        planner.draft.requiredBuilds = ["blissey-support"]
        planner.draft.weaknessCaps[.ground] = 2
        await planner.search()
        XCTAssertEqual(planner.pool?.rows.count, 8)
        XCTAssertEqual(planner.front?.count, 5)
        XCTAssertTrue(planner.pool?.redundantCaps.contains(.ground) == true)
        let row = try XCTUnwrap(planner.pool?.rows.first)
        try planner.apply(row, firstOnly: true)
        let last = AdaptivePlanner(workspace: work)
        XCTAssertEqual(last.draft.weaknessCaps[.ground], 2)
        XCTAssertEqual(last.draft.requiredBuilds, ["blissey-support"])
        await last.search()
        try last.apply(XCTUnwrap(last.pool?.rows.first))
        XCTAssertTrue(work.team.members.contains { $0.set.species == "blissey" })
        XCTAssertFalse(work.team.members[0].locked)
    }
}

extension PlanningTests {
    func testFavoriteThroughBoundedSixAndSwapsKeepsOnlyRealLocks() async throws {
        let work = try workspace()
        let empty = Team(catalogRevision: work.catalog.revision)
        XCTAssertTrue(work.open(empty))
        let planner = AdaptivePlanner(workspace: work)
        let favorite = try XCTUnwrap(work.catalog.sets.first { $0.id == "rotomwash-pivot" })
        try await planner.startFavorite(favorite, input: planner.live)
        XCTAssertEqual(planner.mode, .add)
        let anchor = try XCTUnwrap(work.anchor)
        XCTAssertEqual(anchor.policy, .exact)
        await work.refreshBuilder()
        await planner.search()
        XCTAssertEqual(planner.singles.request?.id, work.builderSearch.request?.id)
        let choice = try XCTUnwrap(planner.pool?.rows.first)
        try planner.apply(choice)
        XCTAssertFalse(work.team.members[0].locked)
        work.undo()
        planner.changeMode(.bounded)
        planner.draft.completion.useHazards()
        planner.draft.completion.sixth.pinnedSet = "greattusk-bulky"
        await planner.search()
        let plan = try XCTUnwrap(planner.pool?.rows.first, planner.notice ?? "")
        let proposed = try planner.checked(plan)
        let rows = Array(try XCTUnwrap(planner.pool).rows.prefix(2))
        planner.openReview(rows: rows, baseline: "A")
        let review = try XCTUnwrap(planner.review)
        XCTAssertTrue(review.evidence.scope.bounded)
        XCTAssertNil(review.evidence.difference)
        XCTAssertNil(planner.capDifference)
        planner.closeReview()
        XCTAssertEqual(proposed.members.count, 6)
        XCTAssertEqual(proposed.members[0].set, favorite.set)
        try planner.apply(plan)
        XCTAssertEqual(work.team.members, proposed.members)
        let swaps = AdaptivePlanner(workspace: work)
        await swaps.search()
        XCTAssertTrue(swaps.pool?.rows.contains(where: \.isCurrent) == true)
        XCTAssertFalse(swaps.pool?.rows.contains { $0.outgoingID == anchor.memberID } == true)
        let swap = try XCTUnwrap(swaps.pool?.rows.first { !$0.isCurrent })
        try swaps.apply(swap)
        XCTAssertFalse(work.team.members[0].locked)
        XCTAssertEqual(work.anchor, anchor)
        work.undo()
        work.undo()
        XCTAssertEqual(work.team.members.map(\.set), [favorite.set])
    }
}

extension PlanningTests {
    func testCopilotUsesVisibleChoicesWithoutImplicitTrainingOrSaving() async throws {
        let work = try workspace(), p = splitPlanner(work)
        let original = work.team
        await p.search()
        p.ask()
        let question = try XCTUnwrap(p.learning.question)
        let rows = p.discussion
        XCTAssertEqual(rows.map(\.key), [question.a.key, question.b.key])
        let lookup = ["card-left": rows[0], "card-right": rows[1]]
        p.perform(.highlight("card-right"), lookup: lookup)
        XCTAssertEqual(p.highlighted, rows[1].id)
        XCTAssertEqual(p.learning.count, 0)
        p.perform(.proposeCopies("card-left", "card-right"), lookup: lookup)
        guard case .copies(let receipt) = p.sheet else { return XCTFail("Expected a confirmation, never a write") }
        XCTAssertTrue(work.savedTeams.isEmpty)
        XCTAssertEqual(work.team, original)
        p.select(Array(rows.reversed()))
        XCTAssertThrowsError(try p.save(receipt))
        p.draft.weaknessCaps[.ground] = 2
        p.perform(.preview("card-right"), lookup: lookup)
        XCTAssertThrowsError(try p.checked(rows[1]))
        XCTAssertEqual(p.learning.count, 0)
    }
}

extension PlanningTests {
    func testNeverApplyByIndexAfterSharedReportRefresh() async throws {
        let work = try workspace()
        let pairs = TwoPickModel()
        let original = PlanningSession(team: work.team)
        await pairs.refresh(original, in: work)
        let model = AdaptivePlanner(workspace: work, existing: pairs)
        await model.search()
        let pair = try XCTUnwrap(model.pool?.rows.first)
        await pairs.refresh(original, in: work)
        XCTAssertFalse(model.current)
        XCTAssertThrowsError(try model.apply(pair))
        await work.refreshBuilder()
        model.changeMode(.add)
        await model.search()
        let row = try XCTUnwrap(model.pool?.rows.first)
        work.builderSearch.options.excludedSets = Set(row.incoming.map(\.id))
        await work.refreshBuilder()
        XCTAssertFalse(model.current)
        XCTAssertThrowsError(try model.apply(row))
        XCTAssertEqual(work.team, original.original)
    }

    func testFifthOnlyCannotBypassAdvancedGoalsViaStandard() async throws {
        let work = try workspace(), planner = splitPlanner(work)
        planner.draft.requiredBuilds = ["blissey-support"]
        await planner.search()
        let row = try XCTUnwrap(planner.pool?.rows.first)
        try planner.apply(row, firstOnly: true)
        let final = PlanningSession(team: work.team)
        let standard = TwoPickModel(goals: try XCTUnwrap(work.finishGoals))
        await standard.refresh(final, in: work)
        let pick = try XCTUnwrap(standard.report?.ranked.first)
        XCTAssertThrowsError(try standard.apply(pick, session: final, in: work))
        XCTAssertEqual(work.team, final.original)
    }
}

extension PlanningTests {
    func testEveryChartProjectionLinksToAllEfficientBuildsAndTies() async throws {
        let model = AdaptivePlanner(workspace: try workspace())
        await model.search()
        let front = try XCTUnwrap(model.front)
        let all = front.vectors.flatMap { front.groups[$0, default: []] }.map(\.id)
        XCTAssertEqual(all.count, 77)
        for x in front.axes {
            for y in front.axes where x != y {
                let buckets = front.projection(x: x, y: y)
                let linked = buckets.values.flatMap { $0 }.flatMap { front.groups[$0, default: []] }.map(\.id)
                XCTAssertEqual(linked.count, all.count)
                XCTAssertEqual(Set(linked), Set(all))
                for (point, group) in buckets {
                    for vector in group {
                        for row in front.groups[vector, default: []] {
                            XCTAssertEqual(row.evidence.vector(axes: [x, y]), point)
                        }
                    }
                }
            }
        }
        XCTAssertEqual(PlanAxis.coverage.display(101), 25.25)
        XCTAssertEqual(PlanAxis.defense.display(-21), 21)
    }

    func testQuestionFactsUseExactSidesAndFreshHandles() async throws {
        let work = try workspace(), model = splitPlanner(work)
        await model.search()
        model.ask()
        let question = try XCTUnwrap(model.learning.question)
        let a = try XCTUnwrap(model.resolve(question.a)), b = try XCTUnwrap(model.resolve(question.b))
        XCTAssertEqual(a.incoming.map(\.id).sorted(), ["irontreads-lead", "torkoal-sun"])
        XCTAssertEqual(b.incoming.map(\.id).sorted(), ["blissey-support", "tentacruel-spin"])
        let facts = try model.facts(a, b)
        XCTAssertEqual(facts.aOnlyCoverage, [.normal, .water])
        XCTAssertTrue(facts.bOnlyCoverage.isEmpty)
        XCTAssertEqual(facts.aCovered, 18)
        XCTAssertTrue(facts.addedRoles.contains(.teamStatusRemoval))
        XCTAssertTrue(facts.bHighlights.contains(where: { $0.contains("Heal Bell") }))
        XCTAssertTrue(facts.bHighlights.contains(where: { $0.contains("Water weaknesses") }))
        XCTAssertLessThanOrEqual(facts.aHighlights.count, 2)
        XCTAssertLessThanOrEqual(facts.bHighlights.count, 2)
        XCTAssertEqual(a.evidence.weaknesses(to: .water), 2)
        XCTAssertEqual(b.evidence.weaknesses(to: .water), 0)
        model.perform(.highlight("B"), lookup: ["B": b])
        model.respond(question, prefer: nil)
        model.ask(next: true)
        XCTAssertNil(model.highlighted)
        XCTAssertNotEqual(model.learning.question?.id, question.id)
        let next = try XCTUnwrap(model.learning.question)
        model.perform(.highlight("B"), lookup: ["B": try XCTUnwrap(model.resolve(next.b))])
        XCTAssertNotNil(model.highlighted)
        model.dismissQuestion(next)
        XCTAssertNil(model.highlighted)
        XCTAssertNil(model.response)
        XCTAssertNil(model.learning.question)
        XCTAssertEqual(model.learning.count, 0)
    }
}
