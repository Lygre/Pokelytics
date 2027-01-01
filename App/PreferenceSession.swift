import Foundation
import Observation
import PokelyticsCore

struct PreferenceChange {
    /// These identities and the unrounded explanation stay in memory. Only
    /// PreferenceEvent's scaled answer delta can enter the opt-in archive.
    let question: PreferenceQuestion
    let previousLeaders: [PreferenceCandidate]
    let winner, loser, oldLeader, newLeader, reference: PreferenceCandidate
    let scales, previousWeights, currentWeights: [Double]
    let before, after: [Double]

    var baseline: String { winner == question.a ? "A" : "B" }
    var alreadyFirst: Bool { previousLeaders.contains(newLeader) }
    var signedDifference: [Int] {
        zip(newLeader.vector.values, reference.vector.values).map { $0 - $1 }
    }
}

@MainActor @Observable
final class PreferenceSession {
    private(set) var ranking = [PreferenceCandidate]()
    private(set) var leaders = [PreferenceCandidate]()
    private(set) var count = 0
    private(set) var weights = [Double]()
    private(set) var axes = [PlanAxis]()
    private(set) var paused = false
    private(set) var remembering = false
    private(set) var question: PreferenceQuestion?
    private(set) var lastDisplayed: PreferenceQuestion?
    var lastDisplayedID: UUID? { lastDisplayed?.id }
    private(set) var lastChange: PreferenceChange?
    private(set) var message: String?
    private(set) var revision: UInt64 = 0

    /// A reset applies to the whole device store. Keep weak references so a
    /// closed planner and its session-only answers are never retained here.
    private static let sessions = NSHashTable<PreferenceSession>.weakObjects()
    private let file: PreferenceFile
    private var saved = PreferenceArchive()
    private var histories = [PreferenceProfile: [PreferenceEvent]]()
    private var seen = [PreferenceProfile: Set<PreferencePair>]()
    private var requestID: UUID?
    private var profile: PreferenceProfile?
    private var pinCount = 0
    private var candidates: [PreferenceCandidate] = []
    private var posterior: PreferencePosterior?
    private var roundCount = 0
    private var issued: (request: UUID, revision: UInt64)?
    private var failure: Action?

    private enum Action {
        case prefer(PreferenceQuestion, PreferenceCandidate)
        case preferences(remember: Bool, includeSession: Bool)
        case undo, reset
    }

    private struct Undo {
        let profile: PreferenceProfile
        let pair: PreferencePair
        let history: [PreferenceEvent]
        var persisted: [PreferenceEvent]
    }
    private var previous: Undo?

    // Keep a journey's answers across its own relaunches without reading a real profile.
    static var defaultDirectory: URL {
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment["POKELYTICS_UI_STORE"],
           let id = UUID(uuidString: value) {
            return URL.applicationSupportDirectory.appending(path: "PokelyticsUITests-\(id.uuidString)-Preferences")
        }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        }
        #endif
        return URL.applicationSupportDirectory.appending(path: "PreferenceProfiles")
    }

    init(directory: URL = PreferenceSession.defaultDirectory) {
        file = PreferenceFile(directory: directory)
        do {
            saved = try file.read()
            histories = saved.profiles
            remembering = saved.remember
        } catch {
            message = "The saved preference file is unreadable or incompatible. Using this session only. Reset to clear it."
        }
        Self.sessions.add(self)
    }

    /// A failed attempt to withdraw consent must not be superseded by a
    /// successful answer or undo when the disk becomes writable again.
    private var privacyChangePending: Bool {
        switch failure {
        case .preferences(false, _), .reset: true
        default: false
        }
    }

    var eligible: Bool { posterior != nil }
    var canAsk: Bool {
        eligible && !paused && !privacyChangePending && question == nil && Set(candidates.map(\.vector)).count > 1
    }
    var canNext: Bool { canAsk && (1...2).contains(roundCount) }
    var canRetry: Bool { failure != nil }
    var canUndo: Bool { !privacyChangePending && previous != nil && previous?.profile == profile }
    var hasSessionAnswers: Bool {
        histories.contains { key, history in
            let ids = Set((saved.profiles[key] ?? []).map(\.id))
            return history.contains { !ids.contains($0.id) }
        }
    }
    var priorLabel: String {
        if count == 0 { return "Balanced starting point" }
        return count == 1 ? "Based on 1 comparison" : "Based on \(count) comparisons"
    }

    func configure(requestID: UUID, axes: [PlanAxis], pinCount: Int, complete: Bool, candidates: [PreferenceCandidate]) {
        invalidate()
        guard complete, let prior = try? PreferencePosterior(axes: axes, pinCount: pinCount),
              candidates.allSatisfy({ $0.vector.values.count == axes.count }),
              Set(candidates.map(\.key)).count == candidates.count else { return }
        self.requestID = requestID
        self.axes = axes
        self.pinCount = axes.contains(.threats) ? pinCount : 0
        self.candidates = candidates
        profile = PreferenceProfile(axes: axes)
        replay(prior)
    }

    func invalidate() {
        invalidateQuestion()
        lastDisplayed = nil
        lastChange = nil
        candidates = []
        ranking = []
        leaders = []
        count = 0
        weights = []
        axes = []
        profile = nil
        posterior = nil
        requestID = nil
    }

    private func invalidateQuestion() {
        revision &+= 1
        done()
        if case .prefer = failure { failure = nil }
    }

    private func replay(_ prior: PreferencePosterior) {
        guard let profile else { return }
        var model = prior
        let events = histories[profile] ?? []
        do {
            for event in events { try model.observe(delta: event.delta) }
        } catch {
            invalidate()
            message = "Couldn’t rebuild this preference profile. Reset learned preferences to start fresh."
            return
        }
        posterior = model
        weights = model.mean
        count = events.count
        ranking = model.ranked(candidates)
        leaders = model.leaders(candidates)
    }

    func contributions(_ a: PlanVector, over b: PlanVector) -> [Double] {
        (try? posterior?.contributions(a, over: b)) ?? []
    }

    func setPaused(_ value: Bool) {
        guard paused != value else { return }
        paused = value
        invalidateQuestion()
    }

    func ask() {
        guard canAsk else { return }
        roundCount = 0
        presentQuestion()
    }

    func next() {
        guard canNext else { return }
        presentQuestion()
    }

    private func presentQuestion() {
        guard let profile, let posterior, let requestID else { return }
        guard let next = QuestionSelector.best(in: candidates, posterior: posterior, excluding: seen[profile] ?? []) else {
            message = "No more informative comparisons in these results."
            done()
            return
        }
        issued = (requestID, revision)
        // Keep the actual A/B order even if B wins or the player skips.
        // The ranked list can change before a review opens.
        lastDisplayed = next
        question = next
        roundCount += 1
    }

    func done() {
        question = nil
        issued = nil
        roundCount = 0
        if case .prefer = failure { failure = nil }
    }

    /// Only the one-use question that is still presented may train. Passing
    /// nil consumes a skip or a neutral response without creating an event.
    func answer(_ presented: PreferenceQuestion, preferred: PreferenceCandidate?) {
        guard !privacyChangePending, question == presented, let issued, issued.request == requestID, issued.revision == revision,
              !paused, let profile, let posterior, let oldLeader = ranking.first else { return }
        if let winner = preferred {
            guard winner == presented.a || winner == presented.b else { return }
            let loser = winner == presented.a ? presented.b : presented.a
            guard let delta = try? posterior.difference(winner.vector, over: loser.vector),
                  let prior = try? PreferencePosterior(axes: axes, pinCount: pinCount) else { return }
            let event = PreferenceEvent(id: presented.id, delta: delta, pinCount: pinCount)
            let history = histories[profile] ?? []
            guard (try? event.validate(for: profile)) != nil, !history.contains(where: { $0.id == event.id }) else { return }
            let snapshot = Undo(profile: profile, pair: presented.pair, history: history, persisted: saved.profiles[profile] ?? [])
            if remembering {
                var proposed = saved
                proposed.profiles[profile] = Array((snapshot.persisted + [event]).suffix(64))
                guard persist(proposed, onFailure: .prefer(presented, winner)) else { return }
            }
            previous = snapshot
            histories[profile] = Array((history + [event]).suffix(64))
            let previousLeaders = leaders
            replay(prior)
            lastChange = nil
            if let newLeader = ranking.first {
                // Compare the same two vectors under both weight vectors.
                // If the leader stayed, prefer a former co-leader as a
                // reference, then the player's choice if it differs.
                let reference = previousLeaders.first { $0 != newLeader } ?? (newLeader == winner ? loser : winner)
                if let updated = self.posterior,
                   let before = try? posterior.contributions(newLeader.vector, over: reference.vector),
                   let after = try? updated.contributions(newLeader.vector, over: reference.vector) {
                    lastChange = PreferenceChange(question: presented, previousLeaders: previousLeaders,
                                                  winner: winner, loser: loser, oldLeader: oldLeader,
                                                  newLeader: newLeader, reference: reference,
                                                  scales: axes.map { $0.scale(pinCount: pinCount) },
                                                  previousWeights: posterior.mean, currentWeights: updated.mean,
                                                  before: before, after: after)
                }
            }
            revision &+= 1
        }
        seen[profile, default: []].insert(presented.pair)
        question = nil
        self.issued = nil
        failure = nil
    }

    func undo() {
        guard canUndo, let previous,
              let prior = try? PreferencePosterior(axes: axes, pinCount: pinCount) else { return }
        let key = previous.profile
        if (saved.profiles[key] ?? []) != previous.persisted {
            var proposed = saved
            proposed.profiles[key] = previous.persisted
            guard persist(proposed, onFailure: .undo) else { return }
        }
        histories[key] = previous.history
        self.previous = nil
        lastDisplayed = nil
        lastChange = nil
        seen[key]?.remove(previous.pair)
        invalidateQuestion()
        replay(prior)
    }

    func setRemembering(_ value: Bool, includeSession: Bool = false) {
        if case .reset = failure { return }
        guard !value || !privacyChangePending else { return }
        var proposed = saved
        proposed.remember = value
        if value && includeSession { proposed.profiles = histories }
        guard persist(proposed, onFailure: .preferences(remember: value, includeSession: includeSession)) else { return }
        if value && includeSession, var snapshot = previous {
            snapshot.persisted = snapshot.history
            previous = snapshot
        }
        remembering = value
        invalidateQuestion()
    }

    private func persist(_ proposed: PreferenceArchive, onFailure action: Action) -> Bool {
        do {
            try file.replace(saved, with: proposed)
            saved = proposed
            failure = nil
            message = nil
            return true
        } catch {
            failure = action
            if privacyChangePending {
                invalidateQuestion()
                message = "Couldn’t turn off saving on this device. New answers are paused. Retry or use this session only."
            } else {
                message = "Couldn’t update device preferences. Your previous choices are unchanged."
            }
            return false
        }
    }

    func reset() {
        do { try file.purge() }
        catch {
            failure = .reset
            invalidateQuestion()
            message = "Couldn’t delete device preferences. New answers are paused. Retry to clear saved answers."
            return
        }
        for session in Self.sessions.allObjects where session.file.directory.standardizedFileURL == file.directory.standardizedFileURL {
            session.clearAfterReset()
        }
    }

    private func clearAfterReset() {
        saved = PreferenceArchive()
        histories = [:]
        seen = [:]
        remembering = false
        previous = nil
        lastDisplayed = nil
        lastChange = nil
        message = nil
        failure = nil
        invalidateQuestion()
        if let prior = try? PreferencePosterior(axes: axes, pinCount: pinCount) { replay(prior) }
    }

    func retry() {
        switch failure {
        case .prefer(let presented, let winner): answer(presented, preferred: winner)
        case .preferences(let remember, let include): setRemembering(remember, includeSession: include)
        case .undo: undo()
        case .reset: reset()
        case nil: break
        }
    }

    func useSessionOnly() {
        let pending = failure
        remembering = false
        message = "Only this session will use new answers. Saved preferences on this device are unchanged."
        failure = nil
        if case .prefer(let presented, let winner) = pending { answer(presented, preferred: winner) }
    }
}
