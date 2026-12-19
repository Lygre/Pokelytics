import Foundation
import Observation
import PokelyticsCore

extension AdaptivePlanner {
    func openReview(rows: [PlanRow], baseline: String?) {
        presentReview(rows: rows, baseline: baseline, cap: false)
    }

    func openCapReview() {
        guard let difference = capDifference else { return }
        presentReview(rows: difference.examples.prefix(2).map(\.current), baseline: nil, cap: true)
    }

    private func presentReview(rows: [PlanRow], baseline: String?, cap: Bool) {
        guard let evidence = try? ReviewEvidence(self, rows: rows, cap: cap) else { return }
        closeReview()
        copilot.cancel()
        review = StrategyReviewSession(planner: self, evidence: evidence, baseline: baseline)
    }

    func closeReview() {
        review?.discard()
        review = nil
    }
}

private struct ReviewSource: Equatable {
    let live: PlannerInput
    let generation, pool, source: UUID
    let goals: AdaptiveGoals
    let axes: [PlanAxis]
    let selection: [PlanHandle]
    let order: PlanOrder
    let mode: PlanningMode
    let revision, pinRevision: UInt64
    let displayed, question: UUID?
    let screen: String?

    @MainActor init?(_ planner: AdaptivePlanner) {
        guard planner.current, !planner.pending, let result = planner.pool, let reviewed = planner.reviewed else { return nil }
        live = planner.live
        generation = planner.generation
        pool = result.requestID
        source = result.sourceRequestID
        goals = reviewed
        axes = planner.axes
        selection = planner.selected.map(\.id)
        order = planner.order
        mode = planner.mode
        revision = planner.learning.revision
        pinRevision = planner.workspace.analysis.pinRevision
        displayed = planner.learning.lastDisplayedID
        question = planner.learning.question?.id
        screen = planner.sheet?.id
    }
}

@MainActor @Observable
final class StrategyReviewSession: Identifiable {
    enum Phase: Equatable { case editing, preview, checking, confirmLimit, generating, complete }
    let id = UUID()
    private weak var planner: AdaptivePlanner?
    private let source: ReviewSource?
    private let cloud, device: (any StrategyReviewClient)?
    private let preflightTimeout, generationTimeout: Duration
    private(set) var evidence: ReviewEvidence
    private(set) var baseline: String?
    private(set) var question = ""
    private(set) var phase = Phase.editing
    private(set) var request: ReviewRequest?
    private(set) var card: ReviewCard?
    private(set) var message: String?
    private(set) var assisted = false
    private(set) var limit: ReviewReadiness = .ready
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var active: UUID?
    @ObservationIgnored private var closed = false

    init(planner: AdaptivePlanner, evidence: ReviewEvidence, baseline: String?,
         cloud: (any StrategyReviewClient)? = ReviewApple.cloud, device: (any StrategyReviewClient)? = ReviewApple.device,
         preflightTimeout: Duration = .seconds(8), generationTimeout: Duration = .seconds(12)) {
        self.planner = planner
        source = ReviewSource(planner)
        self.evidence = evidence
        self.baseline = baseline
        self.cloud = cloud
        self.device = device
        self.preflightTimeout = preflightTimeout
        self.generationTimeout = generationTimeout
    }

    var current: Bool {
        guard !closed, let planner, planner.review === self, source != nil, source == ReviewSource(planner),
              planner.learning.question == nil else { return false }
        return evidence.rows.allSatisfy(planner.isMember)
    }

    var exhausted: Bool {
        if case .exhausted = limit { return true }
        return false
    }
    var canSend: Bool { !exhausted && cloud != nil && phase == .preview && current }
    var hasCloud: Bool { cloud != nil }
    var hasDevice: Bool { device != nil }
    var busy: Bool { phase == .checking || phase == .generating }
    var sanitized: String { ReviewPrivacy.removingNicknames(question, names: evidence.nicknames) }

    /// Changing any part of a preview consumes its authorization, including a
    /// change back to the previous text. Selections outside this sheet stay put.
    func edit(_ value: String) {
        guard current else { return }
        reset()
        question = value
    }

    func reference(_ alias: String?) {
        guard current, alias.map(evidence.aliases.contains) ?? true else { return }
        reset()
        baseline = alias
    }

    func third(_ row: PlanRow?) {
        guard current, evidence.difference == nil, let planner else { return }
        let rows = Array(evidence.rows.prefix(2)) + [row].compactMap { $0 }
        guard let next = try? ReviewEvidence(planner, rows: rows, cap: false) else { return }
        reset()
        if baseline == "C" { baseline = nil }
        evidence = next
    }

    func preview() {
        guard current, !busy, phase != .confirmLimit, let planner else { return }
        reset()
        do {
            request = try evidence.packet(question: question, baseline: baseline, catalog: planner.catalog)
            phase = .preview
        } catch { message = ((error as? ReviewIssue) ?? .missing).message }
    }

    func stayLocal() {
        guard current, phase == .preview, let request else { return }
        do { card = try request.validate(request.localSelection()) }
        catch { message = ReviewFailure.invalid.message }
        self.request = nil
        phase = .complete
    }

    func send() {
        guard canSend, let cloud else { return }
        begin(cloud, remote: true, confirmed: false)
    }

    func onDevice() {
        guard current, phase == .preview, let device else { return }
        begin(device, remote: false, confirmed: false)
    }

    func continueOnce() {
        guard current, phase == .confirmLimit, let cloud else { return }
        begin(cloud, remote: true, confirmed: true)
    }

    func showSuggestion() {
        guard current, case .exhausted(_, true) = limit, let cloud else { return }
        Task { [weak self] in
            guard self?.current == true else { return }
            await cloud.showLimitSuggestion()
        }
    }

    private func valid(_ token: UUID) -> Bool {
        active == token && current && !Task.isCancelled
    }

    /// Each task owns a single immutable request. The UUID binds its exact
    /// bytes to this instance's source, ordered handles and screen. It never
    /// crosses the boundary. A stale error cannot cancel a newer request.
    private func begin(_ client: any StrategyReviewClient, remote: Bool, confirmed: Bool) {
        guard let request else { return }
        let token = UUID()
        active = token
        phase = .checking
        arm(token, after: preflightTimeout)
        work = Task { [weak self] in
            let check: @MainActor @Sendable () -> Bool = { [weak self] in self?.valid(token) == true }
            await ReviewApple.$isCurrent.withValue(check) {
                do {
                    guard check() else { return }
                    let status = try await client.preflight()
                    guard check() else { return }
                    if remote {
                        self?.limit = status
                        switch status {
                        case .exhausted(let reset, let show): throw ReviewFailure.quota(reset, show)
                        case .approaching where !confirmed: throw ReviewFailure.approaching
                        default: break
                        }
                    }
                    guard check() else { return }
                    self?.phase = .generating
                    self?.arm(token, after: self?.generationTimeout ?? .seconds(12))
                    let selection = try await ReviewApple.$allowApproaching.withValue(confirmed) {
                        try await client.review(request.packet)
                    }
                    guard check() else { return }
                    let card = try request.validate(selection)
                    guard check() else { return }
                    self?.finish(card)
                } catch {
                    guard check() else { return }
                    self?.fail((error as? ReviewFailure) ?? .service)
                }
            }
        }
    }

    private func finish(_ result: ReviewCard) {
        stop()
        assisted = true
        card = result
        phase = .complete
        request = nil
    }

    private func fail(_ failure: ReviewFailure) {
        stop()
        if failure == .approaching {
            limit = .approaching
            phase = .confirmLimit
        } else {
            if case .quota(let date, let suggestion) = failure { limit = .exhausted(date, suggestion) }
            request = nil
            phase = .editing
            message = failure.message
        }
    }

    /// A task group would wait for a provider that ignored cancellation.
    private func arm(_ token: UUID, after duration: Duration) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard let self, valid(token) else { return }
            fail(.timeout)
        }
    }

    private func stop() {
        active = nil
        deadline?.cancel()
        work?.cancel()
        deadline = nil
        work = nil
    }

    private func reset() {
        stop()
        request = nil
        message = nil
        card = nil
        assisted = false
        phase = .editing
    }

    func cancel() {
        guard current else { return }
        let sent = phase == .generating
        reset()
        message = sent ? "Review cancelled. A sent request can’t be recalled." : "Review cancelled."
    }

    func discard() {
        closed = true
        reset()
        question = ""
        baseline = nil
    }
}
