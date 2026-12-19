import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

/// A deliberately uncooperative client. Each gate suspends exactly once and
/// only the test can release it, even after the caller cancels its task.
@MainActor
private final class GatedReviewClient: StrategyReviewClient {
    enum Step: Hashable { case checking, generating }
    var pauses: Set<Step> = []
    var readiness = ReviewReadiness.ready
    var preflightError: ReviewFailure?
    var generationError: ReviewFailure?
    var invalidOutput = false
    private(set) var checks = 0
    private(set) var packets = [ReviewPacket]()
    private(set) var confirmations = [Bool]()
    private(set) var suggestions = 0
    private(set) var waiting: Step?
    private(set) var released = 0
    private(set) var token: (@MainActor @Sendable () -> Bool)?
    private var gate: CheckedContinuation<Void, Never>?

    private func suspend(_ step: Step) async {
        guard pauses.remove(step) != nil else { return }
        await withCheckedContinuation { continuation in
            waiting = step
            gate = continuation
        }
        released += 1
    }

    func resume() {
        let continuation = gate
        waiting = nil
        gate = nil
        continuation?.resume()
    }

    func preflight() async throws -> ReviewReadiness {
        checks += 1
        token = ReviewApple.isCurrent
        let error = preflightError
        await suspend(.checking)
        if let error { throw error }
        return readiness
    }

    func review(_ packet: ReviewPacket) async throws -> ReviewSelection {
        packets.append(packet)
        confirmations.append(ReviewApple.allowApproaching)
        token = ReviewApple.isCurrent
        let error = generationError
        await suspend(.generating)
        if let error { throw error }
        if invalidOutput { return .explainCap("w1") }
        guard let speed = packet.facts.first(where: { $0.metric == .speed2 }),
              let risk = packet.facts.first(where: { $0.metric == .risk }) else { throw ReviewFailure.invalid }
        return .compare(focus: "C", baseline: "B", support: [speed.id], cost: [risk.id])
    }

    func showLimitSuggestion() async { suggestions += 1 }
}

@MainActor
final class ReviewSessionTests: XCTestCase {
    private let question = "Can C gain Speed over B?"

    private func planner() async throws -> AdaptivePlanner {
        let store = try ModelContainer(for: LocalTeamRecord.self, configurations:
            ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let catalog = try Catalog.bundled()
        let work = try Workspace(catalog: catalog, context: store.mainContext)
        let ids = ["dragonite-dance", "primarina-pivot", "kingambit-endgame", "dragapult-specs"]
        let members = try ids.map { id in Member(set: try XCTUnwrap(catalog.sets.first { $0.id == id }).set) }
        XCTAssertTrue(work.open(Team(catalogRevision: catalog.revision, members: members)))
        let preferences = PreferenceSession(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let model = AdaptivePlanner(workspace: work, preferences: preferences)
        model.draft.completion.useHazards()
        model.draft.completion.differentProviders = true
        await model.search()
        XCTAssertEqual(model.pool?.rows.count, 124)
        XCTAssertEqual(model.front?.count, 19)
        let rows = try referenceRows(model)
        model.select(Array(rows.prefix(2)))
        return model
    }

    private func referenceRows(_ model: AdaptivePlanner) throws -> [PlanRow] {
        let pool = try XCTUnwrap(model.pool)
        return try ["irontreads-lead|torkoal-sun", "blissey-support|tentacruel-spin",
                    "blissey-support|irontreads-support"].map { key in
            try XCTUnwrap(pool.rows.first { $0.key == key })
        }
    }

    private func open(_ model: AdaptivePlanner, cloud: GatedReviewClient?, device: GatedReviewClient? = nil,
                      timeout: GatedReviewClient.Step? = nil) throws -> StrategyReviewSession {
        model.closeReview()
        let evidence = try ReviewEvidence(model, rows: referenceRows(model), cap: false)
        let session = StrategyReviewSession(planner: model, evidence: evidence, baseline: "B",
            cloud: cloud, device: device, preflightTimeout: timeout == .checking ? .milliseconds(250) : .seconds(8),
            generationTimeout: timeout == .generating ? .milliseconds(250) : .seconds(12))
        model.review = session
        XCTAssertTrue(session.current)
        return session
    }

    @discardableResult
    private func preview(_ session: StrategyReviewSession) throws -> ReviewPacket {
        session.edit(question)
        session.preview()
        XCTAssertEqual(session.phase, .preview, session.message ?? "")
        return try XCTUnwrap(session.request?.packet)
    }

    /// Poll only for observable transitions. The deadlines tested below never
    /// depend on an assumed number of executor turns or a fixed response delay.
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < end else {
                XCTFail("Expected a review state transition", file: file, line: line)
                throw ReviewFailure.timeout
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func release(_ client: GatedReviewClient) async throws {
        let before = client.released
        client.resume()
        try await waitUntil { client.released == before + 1 }
        await Task.yield()
    }

    func testConsentIsSingleUseAndCoalescesAcrossBothStages() async throws {
        let model = try await planner(), cloud = GatedReviewClient(), device = GatedReviewClient()
        let team = model.workspace.team, active = model.workspace.store.state.active
        let selection = model.selected.map(\.id), ranking = model.learning.ranking, goals = model.draft
        let session = try open(model, cloud: cloud, device: device)
        cloud.pauses = [.checking, .generating]
        defer { cloud.resume() }
        XCTAssertEqual(session.question, "")
        session.send()
        session.continueOnce()
        session.showSuggestion()
        session.preview()
        XCTAssertFalse(session.canSend)
        try preview(session)
        session.edit(question)
        session.send()
        XCTAssertNil(session.request)
        try preview(session)
        session.reference("A")
        session.reference("B")
        session.send()
        XCTAssertFalse(session.canSend)
        try preview(session)
        let third = try XCTUnwrap(session.evidence.rows.last)
        session.third(nil)
        session.preview()
        XCTAssertFalse(session.canSend)
        session.third(third)
        session.send()
        try preview(session)
        session.stayLocal()
        XCTAssertNotNil(session.card)
        XCTAssertFalse(session.assisted)
        session.send()
        XCTAssertEqual(cloud.checks, 0)
        XCTAssertEqual(cloud.suggestions, 0)

        let approved = try preview(session)
        XCTAssertTrue(session.canSend)
        session.send()
        session.send()
        try await waitUntil { cloud.waiting == .checking }
        XCTAssertEqual(session.phase, .checking)
        XCTAssertTrue(cloud.packets.isEmpty)
        XCTAssertEqual(cloud.token?(), true)
        session.preview()
        session.send()
        session.onDevice()
        try await release(cloud)
        try await waitUntil { cloud.waiting == .generating }
        XCTAssertEqual(session.phase, .generating)
        XCTAssertEqual(cloud.packets, [approved])
        session.send()
        session.continueOnce()
        session.onDevice()
        try await release(cloud)
        try await waitUntil { session.phase == .complete }
        guard case .comparison(let focus, let baseline, _, _) = session.card else {
            return XCTFail("A valid scripted selection should produce a comparison")
        }
        XCTAssertEqual(focus, "C")
        XCTAssertEqual(baseline, "B")
        XCTAssertTrue(session.assisted)
        XCTAssertNil(session.request)
        XCTAssertEqual(cloud.token?(), false)
        session.send()
        XCTAssertFalse(session.canSend)
        XCTAssertEqual(cloud.checks, 1)
        XCTAssertEqual(cloud.packets, [approved])
        XCTAssertEqual(cloud.confirmations, [false])
        XCTAssertEqual(device.checks, 0)
        XCTAssertEqual(model.selected.map(\.id), selection)
        XCTAssertEqual(model.draft, goals)
        XCTAssertEqual(model.learning.ranking, ranking)
        XCTAssertEqual(model.learning.count, 0)
        XCTAssertEqual(model.workspace.team, team)
        XCTAssertEqual(model.workspace.store.state.active, active)
        XCTAssertFalse(model.workspace.canUndo)
        XCTAssertTrue(model.workspace.savedTeams.isEmpty)
    }

    func testDevicePathSharesPreviewButDoesNotNeedCloud() async throws {
        let model = try await planner(), device = GatedReviewClient()
        let session = try open(model, cloud: nil, device: device)
        let approved = try preview(session)
        XCTAssertFalse(session.hasCloud)
        XCTAssertFalse(session.canSend)
        session.send()
        XCTAssertEqual(device.checks, 0)
        session.onDevice()
        session.onDevice()
        try await waitUntil { session.phase == .complete }
        XCTAssertEqual(device.packets, [approved])
        XCTAssertNotNil(session.card)
        XCTAssertEqual(model.learning.count, 0)
    }

    func testApproachingRequiresContinueOnceAndRepeatsReadinessForEveryTurn() async throws {
        let model = try await planner(), cloud = GatedReviewClient()
        cloud.readiness = .approaching
        let session = try open(model, cloud: cloud)
        let approved = try preview(session)
        session.send()
        try await waitUntil { session.phase == .confirmLimit }
        XCTAssertEqual(session.limit, .approaching)
        XCTAssertEqual(session.request?.packet, approved)
        XCTAssertTrue(cloud.packets.isEmpty)
        session.preview()
        session.send()
        XCTAssertEqual(cloud.checks, 1)
        session.continueOnce()
        session.continueOnce()
        try await waitUntil { session.phase == .complete }
        XCTAssertEqual(cloud.checks, 2)
        XCTAssertEqual(cloud.confirmations, [true])
        XCTAssertEqual(cloud.packets, [approved])

        try preview(session)
        session.send()
        try await waitUntil { session.phase == .confirmLimit }
        cloud.readiness = .exhausted(nil, false)
        session.continueOnce()
        try await waitUntil { !session.busy }
        XCTAssertEqual(session.limit, .exhausted(nil, false))
        XCTAssertEqual(session.message, ReviewFailure.quota(nil, false).message)
        XCTAssertEqual(cloud.checks, 4)
        XCTAssertEqual(cloud.packets.count, 1)
        session.showSuggestion()
        try preview(session)
        session.send()
        XCTAssertFalse(session.canSend)
        XCTAssertEqual(cloud.suggestions, 0)
    }

    func testQuotaCanChangeImmediatelyBeforeOrDuringGeneration() async throws {
        let model = try await planner(), cloud = GatedReviewClient()
        let session = try open(model, cloud: cloud)
        cloud.generationError = .approaching
        try preview(session)
        session.send()
        try await waitUntil { session.phase == .confirmLimit }
        XCTAssertEqual(cloud.confirmations, [false])
        let reset = Date(timeIntervalSince1970: 2_000_000_000)
        cloud.generationError = .quota(reset, true)
        session.continueOnce()
        try await waitUntil { !session.busy }
        XCTAssertEqual(cloud.confirmations, [false, true])
        XCTAssertEqual(session.limit, .exhausted(reset, true))
        XCTAssertEqual(session.message, ReviewFailure.quota(reset, true).message)
        XCTAssertNil(session.card)
        XCTAssertEqual(cloud.suggestions, 0)
        session.showSuggestion()
        try await waitUntil { cloud.suggestions == 1 }
        try preview(session)
        XCTAssertFalse(session.canSend)
        session.send()
        XCTAssertEqual(cloud.checks, 2)
        session.stayLocal()
        XCTAssertNotNil(session.card)
        XCTAssertFalse(session.assisted)
    }

    func testEveryFailurePreservesEvidenceAndNeverRetriesOrReroutes() async throws {
        let model = try await planner(), device = GatedReviewClient()
        let team = model.workspace.team
        let checks: [ReviewFailure] = [.unavailable, .ineligible, .notReady, .locale, .offline, .service, .rateLimited, .timeout]
        let generations: [ReviewFailure] = [.offline, .service, .rateLimited, .timeout, .refusal, .guardrail, .overflow, .invalid]
        for (checking, errors) in [(true, checks), (false, generations)] {
            for error in errors {
                let cloud = GatedReviewClient()
                if checking { cloud.preflightError = error } else { cloud.generationError = error }
                let session = try open(model, cloud: cloud, device: device)
                try preview(session)
                session.send()
                try await waitUntil { !session.busy }
                XCTAssertEqual(session.phase, .editing)
                XCTAssertEqual(session.message, error.message)
                XCTAssertNil(session.card)
                XCTAssertNil(session.request)
                XCTAssertTrue(session.current)
                XCTAssertEqual(session.evidence.rows.count, 3)
                session.send()
                session.onDevice()
                XCTAssertEqual(cloud.checks, 1)
                XCTAssertEqual(cloud.packets.count, checking ? 0 : 1)
                XCTAssertEqual(device.checks, 0)
            }
        }
        let cloud = GatedReviewClient()
        cloud.invalidOutput = true
        let session = try open(model, cloud: cloud, device: device)
        try preview(session)
        session.send()
        try await waitUntil { !session.busy }
        XCTAssertEqual(session.message, ReviewFailure.invalid.message)
        XCTAssertNil(session.card)
        XCTAssertEqual(device.checks, 0)
        XCTAssertEqual(model.workspace.team, team)
        XCTAssertEqual(model.learning.count, 0)
    }

    func testIndependentTimeoutsAndCancelDoNotWaitForUncooperativeProviders() async throws {
        let model = try await planner()
        for step in [GatedReviewClient.Step.checking, .generating] {
            for cancel in [false, true] {
                let cloud = GatedReviewClient()
                cloud.pauses = [step]
                defer { cloud.resume() }
                let session = try open(model, cloud: cloud, timeout: cancel ? nil : step)
                try preview(session)
                session.send()
                try await waitUntil { cloud.waiting == step }
                if cancel {
                    session.cancel()
                    XCTAssertFalse(session.busy)
                    XCTAssertTrue(session.message?.contains("cancelled") == true)
                } else {
                    try await waitUntil { !session.busy }
                    XCTAssertEqual(session.message, ReviewFailure.timeout.message)
                }
                XCTAssertEqual(session.phase, .editing)
                XCTAssertNil(session.request)
                XCTAssertEqual(cloud.waiting, step)
                XCTAssertEqual(cloud.token?(), false)
                let message = session.message
                try await release(cloud)
                XCTAssertEqual(session.message, message)
                XCTAssertNil(session.card)
                XCTAssertEqual(cloud.packets.count, step == .checking ? 0 : 1)
            }
        }
    }

    func testChangedOrDismissedPreviewDuringPreflightNeverSendsQuestion() async throws {
        enum Change: CaseIterable { case question, reference, third, close, report }
        let model = try await planner()
        for change in Change.allCases {
            let cloud = GatedReviewClient()
            cloud.pauses = [.checking]
            defer { cloud.resume() }
            let session = try open(model, cloud: cloud)
            try preview(session)
            session.send()
            try await waitUntil { cloud.waiting == .checking }
            switch change {
            case .question:
                session.edit("A different question")
                session.edit(question)
            case .reference:
                session.reference("A")
                session.reference("B")
            case .third:
                let third = try XCTUnwrap(session.evidence.rows.last)
                session.third(nil)
                session.third(third)
            case .close: model.closeReview()
            case .report: await model.search()
            }
            XCTAssertEqual(cloud.token?(), false)
            try await release(cloud)
            session.send()
            XCTAssertEqual(cloud.checks, 1)
            XCTAssertTrue(cloud.packets.isEmpty)
            XCTAssertNil(session.card)
            XCTAssertNil(session.request)
            XCTAssertFalse(session.canSend)
        }
    }

    func testLateErrorCannotOverwriteFreshAnswerEvenWithIdenticalPacket() async throws {
        let model = try await planner(), cloud = GatedReviewClient()
        cloud.pauses = [.generating]
        cloud.generationError = .refusal
        defer { cloud.resume() }
        let session = try open(model, cloud: cloud)
        let first = try preview(session)
        session.send()
        try await waitUntil { cloud.waiting == .generating }
        session.edit("Changed my mind")
        XCTAssertNil(session.request)
        XCTAssertEqual(cloud.token?(), false)
        cloud.generationError = nil
        XCTAssertEqual(try preview(session), first)
        session.send()
        try await waitUntil { session.phase == .complete }
        let result = try XCTUnwrap(session.card)
        try await release(cloud)
        XCTAssertEqual(session.card, result)
        XCTAssertNil(session.message)
        XCTAssertEqual(cloud.packets, [first, first])
    }

    func testInvalidationDropsDelayedSelectionsAndDisablesStaleActions() async throws {
        enum Change: CaseIterable {
            case lock, editUndo, resetLearning, selection, order, pinUndo, close, screen, report, replace, axes, goals
        }
        for change in Change.allCases {
            let model = try await planner(), work = model.workspace
            let cloud = GatedReviewClient()
            cloud.pauses = [.generating]
            defer { cloud.resume() }
            let session = try open(model, cloud: cloud)
            try preview(session)
            session.send()
            try await waitUntil { cloud.waiting == .generating }
            let original = work.team
            switch change {
            case .lock: work.update(original.members[0].id) { $0.locked.toggle() }
            case .editUndo:
                work.update(original.members[1].id) { $0.set.moves = ["surf"] }
                work.undo()
                XCTAssertEqual(work.team.members, original.members)
                XCTAssertNotEqual(work.team.editRevision, original.editRevision)
            case .resetLearning: model.learning.reset()
            case .selection: model.select(Array(model.selected.reversed()))
            case .order: model.order = .standard
            case .pinUndo:
                let target = ThreatTarget.species("blissey")
                XCTAssertTrue(work.analysis.pin(target, for: original.id))
                work.analysis.unpin(target, for: original.id)
            case .close: model.closeReview()
            case .screen: model.sheet = .goals
            case .report: await model.pairs.refresh(model.session, in: work)
            case .replace: model.openReview(rows: model.selected, baseline: "A")
            case .axes: await model.project([.defense])
            case .goals: model.draft.weaknessCaps[.ground] = 2
            }
            XCTAssertFalse(session.current, "\(change)")
            XCTAssertEqual(cloud.token?(), false, "\(change)")
            let before = work.store.state.active
            try await release(cloud)
            session.preview()
            session.send()
            session.stayLocal()
            XCTAssertFalse(session.canSend)
            XCTAssertNil(session.card, "\(change)")
            XCTAssertNil(model.review?.card)
            XCTAssertEqual(cloud.checks, 1)
            XCTAssertEqual(cloud.packets.count, 1)
            XCTAssertEqual(work.store.state.active, before)
            XCTAssertEqual(model.learning.count, 0)
            model.closeReview()
            XCTAssertNil(session.request)
            XCTAssertEqual(session.question, "")
        }
    }
}
