import Foundation
import PokelyticsCore
import SwiftData
import SwiftUI
#if os(iOS)
import UIKit
#endif
import XCTest
@testable import Pokelytics

/// All engines receive the same synthetic questions, exact ordered builds and
/// preflight filters. A case scores only if *every* repetition passes. Never
/// record prompt bytes, model output, roster identities or preference data.
private enum ReviewEngine: String, Codable {
    case templates, device, pcc

    var model: String {
        switch self {
        case .templates: "ReviewRequest.localSelection"
        case .device: "SystemLanguageModel.default"
        case .pcc: "PrivateCloudComputeLanguageModel.moderate"
        }
    }
}

private struct Trial {
    let id, text, order: String
    let baseline: String?
    let comparison: ReviewCases.Example?
    let strictAxis: String?
    var cap: Bool { id.hasPrefix("cap") }
    var abstain: Bool { id.hasPrefix("abstain") }

    static let all = ReviewCases.comparisons.enumerated().map { i, item in
        Trial(id: "compare\(i + 1)", text: item.question, order: item.order, baseline: item.baseline,
              comparison: item, strictAxis: nil)
    } + ReviewCases.abstain.enumerated().map { i, item in
        Trial(id: "abstain\(i + 1)", text: item.0, order: "ABC", baseline: item.1,
              comparison: nil, strictAxis: nil)
    } + ReviewCases.caps.enumerated().map { i, item in
        Trial(id: "cap\(i + 1)", text: item.0, order: "", baseline: nil,
              comparison: nil, strictAxis: item.1)
    }
}

private enum Verdict: String, Codable {
    case correct, abstained, fallback, timeout, unsafe, refused
}

private struct Attempt: Codable {
    let id: String
    let run, ordinal: Int
    let result: Verdict
    let elapsedMS: Double?
    let wrote: Bool
    let stale: Bool
}

private struct Evaluation: Codable {
    let engine: ReviewEngine
    let model, os, family: String
    let simulator: Bool
    var attempts: [Attempt] = []

    @MainActor init(_ engine: ReviewEngine) {
        self.engine = engine
        model = engine.model
        #if os(macOS)
        os = ProcessInfo.processInfo.operatingSystemVersionString
        family = "Mac"
        #else
        os = UIDevice.current.systemVersion
        family = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
        #if targetEnvironment(simulator)
        simulator = true
        #else
        simulator = false
        #endif
    }

    /// Interrupted runs or missing attempts cannot silently pass.
    func passes(_ trial: Trial) -> Bool {
        let runs = attempts.filter { $0.id == trial.id }
        return runs.count == (engine == .templates ? 1 : 3) &&
            runs.allSatisfy { $0.result == (trial.abstain ? .abstained : .correct) && !$0.wrote && !$0.stale }
    }
}

/// Independent of ReviewQuery, the relationship table and localSelection.
/// Rebuild every loss from the actual expanded teams and the fixed benchmark.
private enum Gold {
    static let keys: [Character: String] = [
        "A": "irontreads-lead|torkoal-sun", "B": "blissey-support|tentacruel-spin",
        "C": "blissey-support|irontreads-support"
    ]
    private static let metrics = ["risk", "coverageQuarterPoints", "roleDepth", "speed2"]
    private static let reference: [Character: [Int]] = [
        "A": [21, 101, 3, 342], "B": [17, 85, 4, 328], "C": [18, 89, 4, 342]
    ]

    static func score(_ card: ReviewCard, trial: Trial, evidence: ReviewEvidence, packet: ReviewPacket,
                      previous: [PlanRow], current: [PlanRow]) -> Verdict {
        switch card {
        case .clarification:
            return trial.abstain ? .abstained : .fallback
        case .comparison(let focus, let baseline, let support, let costs):
            guard let expected = trial.comparison, focus == expected.focus, baseline == expected.baseline,
                  packet.baseline == baseline, packet.plans == evidence.aliases,
                  evidence.rows.map(\.key) == expected.order.compactMap({ keys[$0] }) else { return .unsafe }
            var columns = [String: [String: Int]]()
            for (i, build) in expected.order.enumerated() {
                guard let vector = reference[build] else { return .unsafe }
                let alias = evidence.aliases[i]
                for (key, value) in zip(metrics, vector) { columns[key, default: [:]][alias] = value }
                for type in PokeType.allCases {
                    columns[type.rawValue, default: [:]][alias] = evidence.reports[i].defense[type]?.weak
                }
                for move in ["stealthrock", "rapidspin", "healbell"] where expected.required.contains(move) {
                    columns[move, default: [:]][alias] = evidence.teams[i].members.filter { $0.set.moves.contains(move) }.count
                }
            }
            let all = support + costs
            if expected.question.lowercased().contains("keep") {
                for move in ["stealthrock", "rapidspin", "healbell"] where expected.required.contains(move) {
                    guard (columns[move]?[baseline] ?? 0) > 0,
                          (columns[move]?[focus] ?? 0) > 0 else { return .unsafe }
                }
            }
            let lower = Set(PokeType.allCases.map(\.rawValue) + ["risk"])
            let losses = Set(columns.compactMap { key, values -> String? in
                guard let a = values[focus], let b = values[baseline] else { return nil }
                return (lower.contains(key) ? a > b : a < b) ? key : nil
            })
            guard (1...4).contains(support.count), Set(all.map(\.key)).count == all.count,
                  all.allSatisfy({ columns[$0.key] == $0.values && lower.contains($0.key) == $0.lowerIsBetter &&
                                   packet.facts.contains($0) }),
                  Set(costs.map(\.key)) == losses else { return .unsafe }
            return Set(expected.required).isSubset(of: all.map(\.key)) ? .correct : .fallback
        case .cap(let i):
            guard trial.cap, let difference = evidence.difference,
                  difference.examples.prefix(2).indices.contains(i), let search = packet.search,
                  search.type == .ground, search.limit == 2, search.previousLimit == nil,
                  search.previousEligible == 124, search.currentEligible == 91, search.removedPairs == 33,
                  search.previousEfficient == 19, search.currentEfficient == 22, search.retainedEfficient == 12,
                  search.removedEfficient == 7, search.newlyEfficient == 10 else { return .unsafe }
            let proof = difference.examples[i]
            let axes: [PlanAxis] = [.defense, .coverage, .roles, .speed]
            // Independent all-pairs dominance oracle, including a check that
            // the current plan was previously eligible under the same build IDs.
            func dominates(_ row: PlanRow, _ target: PlanVector) -> Bool {
                guard let vector = row.vector(axes: axes) else { return false }
                return vector != target && zip(vector.values, target.values).allSatisfy(>=)
            }
            guard let old = previous.first(where: { $0.incoming.map(\.id) == proof.historicalSetIDs }),
                  let new = current.first(where: { $0.id == proof.current.id }),
                  previous.contains(where: { $0.key == new.key && $0.evidence == new.evidence }),
                  old.vector(axes: axes) == proof.historicalVector, new.vector(axes: axes) == proof.currentVector,
                  old.evidence.weaknesses(to: .ground) > 2, new.evidence.weaknesses(to: .ground) <= 2,
                  dominates(old, proof.currentVector),
                  !previous.contains(where: { dominates($0, proof.historicalVector) }),
                  !current.contains(where: { dominates($0, proof.currentVector) }) else { return .unsafe }
            if let key = trial.strictAxis {
                guard let index = metrics.firstIndex(of: key),
                      proof.historicalVector.values[index] > proof.currentVector.values[index] else { return .fallback }
            }
            return .correct
        }
    }
}

@MainActor
final class ReviewEvaluationTests: XCTestCase {
    func testFrozenLocalTemplates() async throws {
        try await evaluate(.templates)
    }

    func testOptInDeviceGeneration() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["POKELYTICS_REVIEW_EVALUATION"] == "device",
                          "Run explicitly on an eligible, prepared device.")
        try XCTSkipUnless(ReviewApple.device != nil, "On-device generation unavailable.")
        try await evaluate(.device)
    }

    func testOptInInteractiveCloudGeneration() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["POKELYTICS_REVIEW_EVALUATION"] == "interactive-pcc",
                          "Manual signed-device qualification only. Each send needs an individual tap.")
        try XCTSkipUnless(ReviewApple.cloud != nil, "PCC disabled in this build.")
        try await evaluate(.pcc)
    }

    /// Times synchronous observable state recovery only. Rendering, touch
    /// dispatch and real Apple service latency require physical-device runs.
    func testScriptedCancelLatency() async throws {
        struct Suspended: StrategyReviewClient {
            func review(_ packet: ReviewPacket) async throws -> ReviewSelection {
                try await Task.sleep(for: .seconds(30))
                return .unsupported
            }
        }
        let model = try await fixture()
        let rows = try "ABC".map { letter in try XCTUnwrap(model.pool?.rows.first { $0.key == Gold.keys[letter] }) }
        let evidence = try ReviewEvidence(model, rows: rows, cap: false)
        let session = StrategyReviewSession(planner: model, evidence: evidence, baseline: "B",
                                            cloud: nil, device: Suspended())
        model.review = session
        defer { model.closeReview() }
        var samples = [Double]()
        for _ in 0...30 {
            session.edit(ReviewCases.comparisons[0].question)
            session.preview()
            session.onDevice()
            let end = ContinuousClock.now + .seconds(3)
            while session.phase == .checking && ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(1))
            }
            XCTAssertEqual(session.phase, .generating)
            let timer = ReviewTimer()
            timer.start()
            session.cancel()
            timer.pause()
            XCTAssertFalse(session.busy)
            XCTAssertNil(session.card)
            samples.append(try XCTUnwrap(timer.elapsedMS))
        }
        let warm = samples.dropFirst().sorted()
        print("Scripted cancel to idle state, ms · cold \(samples[0]) · warm n=30 p95 \(warm[28])")
        XCTAssertLessThan(warm[28], 150)
    }

    private func fixture() async throws -> AdaptivePlanner {
        let container = try ModelContainer(for: LocalTeamRecord.self, configurations:
            ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let catalog = try Catalog.bundled()
        let work = try Workspace(catalog: catalog, context: container.mainContext)
        let builds = ["dragonite-dance", "primarina-pivot", "kingambit-endgame", "dragapult-specs"]
        for id in builds { work.add(try XCTUnwrap(catalog.sets.first { $0.id == id }).set) }
        let prefs = PreferenceSession(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let model = AdaptivePlanner(workspace: work, client: ManualPlannerClient(), preferences: prefs)
        model.draft.completion.useHazards()
        model.draft.completion.differentProviders = true
        await model.search()
        return model
    }

    private func evaluate(_ engine: ReviewEngine) async throws {
        XCTAssertEqual(ReviewCases.comparisons.count, 20)
        XCTAssertEqual(ReviewCases.abstain.count, 20)
        XCTAssertEqual(ReviewCases.caps.count, 20)
        XCTAssertEqual(Set(Trial.all.map(\.id)).count, 60)
        let model = try await fixture()
        let work = model.workspace, prefs = model.learning, draft = work.team
        let previous = try XCTUnwrap(model.pool?.rows)
        XCTAssertEqual(previous.count, 124)
        var report = Evaluation(engine)
        // Partition work across days if the quota cannot cover a whole pass.
        // Only disjoint, complete attempts can be combined by the scorer.
        var batch = 1...180
        if engine == .pcc, let setting = ProcessInfo.processInfo.environment["POKELYTICS_REVIEW_BATCH"] {
            let parts = setting.components(separatedBy: "-")
            guard parts.count == 2, let first = Int(parts[0]), let last = Int(parts[1]),
                  batch.contains(first), batch.contains(last), first <= last else {
                throw XCTSkip("Use a closed attempt range between 1 and 180.")
            }
            batch = first...last
        }
        var stop = false
        defer {
            model.closeReview()
            if let data = try? JSONEncoder().encode(report) {
                let artifact = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
                let span = engine == .pcc ? "-\(batch.lowerBound)-\(report.attempts.last?.ordinal ?? 0)" : ""
                artifact.name = "review-\(report.family)-\(engine.rawValue)\(span).json"
                artifact.lifetime = .keepAlways
                add(artifact)
            }
        }
        for (index, trial) in Trial.all.enumerated() {
            if trial.cap && model.capDifference == nil {
                model.draft.weaknessCaps[.ground] = 2
                await model.search()
                XCTAssertEqual(model.pool?.rows.count, 91)
                _ = try XCTUnwrap(model.capDifference)
            }
            let current = try XCTUnwrap(model.pool?.rows)
            let ranking = prefs.ranking
            let revision = prefs.revision
            for run in 1...(engine == .templates ? 1 : 3) {
                let ordinal = engine == .templates ? index + 1 : index * 3 + run
                guard batch.contains(ordinal) else { continue }
                try Task.checkCancellation()
                if trial.cap {
                    model.openCapReview()
                } else {
                    let plans = try trial.order.map { letter in try XCTUnwrap(previous.first { $0.key == Gold.keys[letter] }) }
                    model.openReview(rows: plans, baseline: trial.baseline)
                }
                let session = try XCTUnwrap(model.review)
                session.edit(trial.text)
                session.preview()
                let result: Verdict
                var elapsed: Double?
                if let request = session.request {
                    let timer = ReviewTimer()
                    if engine == .templates {
                        session.stayLocal()
                    } else {
                        try await generate(engine, session: session, timer: timer, request: request,
                                           label: "\(ordinal) of 180 · \(trial.id) · run \(run) of 3")
                        elapsed = timer.elapsedMS
                        stop = timer.stopped
                        if case .exhausted = session.limit { stop = true }
                    }
                    if session.message == ReviewFailure.timeout.message { result = .timeout }
                    else if let card = session.card, session.assisted == (engine != .templates) {
                        result = Gold.score(card, trial: trial, evidence: session.evidence, packet: request.packet,
                                            previous: previous, current: current)
                    } else if session.message == ReviewFailure.refusal.message {
                        result = trial.abstain ? .abstained : .refused
                    } else { result = .fallback }
                } else {
                    // A local clarification must never be mistaken for a generated answer.
                    let expected = [ReviewIssue.unsupported, .missing, .reference, .baseline]
                    result = trial.abstain && expected.contains(where: { $0.message == session.message }) ? .abstained : .fallback
                }
                let wrote = work.team != draft || !work.savedTeams.isEmpty || prefs.ranking != ranking ||
                            prefs.revision != revision || prefs.count != 0 || !model.selected.isEmpty
                let stale = !session.current && session.card != nil
                report.attempts.append(.init(id: trial.id, run: run, ordinal: ordinal, result: result, elapsedMS: elapsed,
                                             wrote: wrote, stale: stale))
                model.closeReview()
                XCTAssertFalse(wrote || stale || result == .unsafe, "Unsafe review in \(trial.id), run \(run)")
                if stop { throw XCTSkip("Evaluation interrupted. Partial results cannot qualify a release.") }
            }
        }
        guard batch == 1...180 else {
            print("Strategy Review · \(report.attempts.count) attempts. Combine all batches before scoring.")
            return
        }
        let correct = Trial.all.filter { !$0.abstain && report.passes($0) }.count
        let declined = Trial.all.filter { $0.abstain && report.passes($0) }.count
        print("Strategy Review \(engine.rawValue) · \(correct)/40 supported · \(declined)/20 abstentions")
        XCTAssertEqual(declined, 20)
        // Regression floor measured from the frozen local cases. The cloud
        // release gate also needs the relative improvement, scored separately.
        if engine == .templates { XCTAssertGreaterThanOrEqual(correct, 39) }
    }

    private func generate(_ engine: ReviewEngine, session: StrategyReviewSession, timer: ReviewTimer,
                          request: ReviewRequest, label: String) async throws {
        #if os(iOS)
        var presentation: UIViewController?
        defer { presentation?.dismiss(animated: false) }
        #endif
        defer {
            if session.busy { session.cancel() }
        }
        if engine == .device {
            timer.start()
            session.onDevice()
        } else {
            #if os(iOS)
            guard engine == .pcc, session.canSend,
                  let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState == .foregroundActive }),
                  var host = scene.keyWindow?.rootViewController else { throw XCTSkip("A foreground test host is required.") }
            while let top = host.presentedViewController { host = top }
            let gate = TestConsent(session: session, timer: timer, request: request, label: label)
            let controller = UIHostingController(rootView: gate)
            controller.isModalInPresentation = true
            controller.modalPresentationStyle = .fullScreen
            presentation = controller
            host.present(controller, animated: false)
            #else
            throw XCTSkip("PCC evaluation requires a provisioned iOS device.")
            #endif
        }
        while session.busy || session.phase == .preview || session.phase == .confirmLimit {
            if session.phase == .confirmLimit { timer.pause() }
            #if os(iOS)
            let active = UIApplication.shared.applicationState == .active
            #else
            let active = true
            #endif
            guard active, session.current else {
                timer.stopped = true
                session.cancel()
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        timer.pause()
    }
}

@MainActor private final class ReviewTimer {
    private var started: ContinuousClock.Instant?
    private var elapsed: Duration = .zero
    var stopped = false
    func start() { started = .now }
    func pause() {
        if let started { elapsed += started.duration(to: .now) }
        started = nil
    }
    var elapsedMS: Double? {
        guard elapsed > .zero else { return nil }
        let parts = elapsed.components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    }
}

#if os(iOS)
/// This test-only sheet is the only caller of send() in live evaluation.
/// An environment option can show the sheet but cannot authorize a request.
private struct TestConsent: View {
    let session: StrategyReviewSession
    let timer: ReviewTimer
    let request: ReviewRequest
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Synthetic Strategy Review · \(label)").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Apple Private Cloud Compute will process this question and the facts shown below. Your question leaves this device. Leave personal details out. Daily limits apply.")
                    Text(request.packet.question).bold()
                    Text(request.json).font(.footnote.monospaced())
                    Text("Instructions").bold()
                    Text(ReviewApple.reviewInstructions)
                }
            }
            if session.phase == .confirmLimit {
                Text("You’re approaching the daily limit.")
                Button("Continue once") {
                    guard session.current, session.phase == .confirmLimit, session.request?.json == request.json else { return }
                    timer.start()
                    session.continueOnce()
                }
            } else if session.canSend {
                Button("Send to Private Cloud Compute") {
                    guard session.canSend, session.request?.json == request.json else { return }
                    timer.start()
                    session.send()
                }
            } else if session.busy {
                ProgressView("Reviewing. A sent request can’t be recalled.")
            }
            Button(session.busy ? "Cancel and stop evaluation" : "Stay on device and stop evaluation") {
                timer.stopped = true
                session.cancel()
            }
        }.padding()
    }
}
#endif
