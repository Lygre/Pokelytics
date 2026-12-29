import Foundation
import Observation
import PokelyticsCore
import SwiftUI

enum AnalysisRoute: Hashable {
    case threats, threat(ThreatTarget), speed, dependencies(UUID?), tera(UUID?), defense(PokeType), matchupTests
    var weakness: Bool {
        switch self {
        case .defense, .tera: true
        default: false
        }
    }
}

extension Workspace {
    func showAnalysis(_ route: AnalysisRoute) {
        activeEditID = nil
        if case .threat(let target) = route { analysis.select(target) }
        if route.weakness {
            analysis.weaknessPath = [route]
            destination = .weakness
        } else {
            analysis.coveragePath = [route]
            destination = .coverage
        }
    }
}

/// Pins are local preferences. The underlying store never sees an unconfirmed
/// paste, computed report, temporary modifier or active navigation choice.
private struct TargetPreferences {
    let defaults: UserDefaults
    private func key(_ team: UUID) -> String { "opponents-v1-\(team.uuidString)" }
    func load(_ team: UUID) -> [ThreatTarget] {
        guard let data = defaults.data(forKey: key(team)),
              let pins = try? JSONDecoder().decode([ThreatTarget].self, from: data) else { return [] }
        return AnalysisContext(targets: pins).targets
    }
    func save(_ targets: [ThreatTarget], for team: UUID) {
        defaults.set(try? JSONEncoder().encode(targets), forKey: key(team))
    }
}

@MainActor @Observable
final class AnalysisModel {
    typealias Compute = @Sendable (Team, AnalysisContext, Catalog) async -> TeamReport
    private let prefs: TargetPreferences
    private let compute: Compute
    private var saved: [UUID: [ThreatTarget]] = [:]
    private(set) var pinRevision: UInt64 = 0
    private var request: UUID?
    private(set) var report: TeamReport?
    private(set) var target: ThreatTarget?
    var coveragePath: [AnalysisRoute] = []
    var weaknessPath: [AnalysisRoute] = []
    var withAbilities = true
    var tera: TeraChoice?
    var opposingTera: TeraKind?
    var speed: [UUID: SpeedModifiers] = [:]
    var opponentSpeed = SpeedModifiers()
    var trickRoom = false
    var benchmark: Int?

    init(defaults: UserDefaults = .standard, compute: @escaping Compute = { team, context, catalog in
        TeamReport.make(team: team, context: context, catalog: catalog)
    }) {
        self.prefs = TargetPreferences(defaults: defaults)
        self.compute = compute
    }

    func pins(for id: UUID) -> [ThreatTarget] { saved[id] ?? prefs.load(id) }

    @discardableResult
    func pin(_ target: ThreatTarget, for id: UUID) -> Bool {
        let pins = pins(for: id)
        guard pins.count < 6, !pins.contains(target) else { return false }
        pinRevision &+= 1
        saved[id] = pins + [target]
        prefs.save(pins + [target], for: id)
        return true
    }

    func unpin(_ target: ThreatTarget, for id: UUID) {
        let next = pins(for: id).filter { $0 != target }
        pinRevision &+= 1
        saved[id] = next
        prefs.save(next, for: id)
    }

    func select(_ target: ThreatTarget?) {
        if self.target != target {
            opposingTera = nil
            opponentSpeed = .init()
            request = nil
            self.target = target
        }
    }

    func reset() {
        request = nil
        select(nil)
        withAbilities = true
        tera = nil
        opposingTera = nil
        speed = [:]
        opponentSpeed = .init()
        trickRoom = false
        benchmark = nil
    }

    func context(for id: UUID) -> AnalysisContext {
        let scenario = AnalysisScenario(withAbilities: withAbilities, tera: tera, opposingTera: opposingTera,
                                        speed: speed, trickRoom: trickRoom, opponent: target, opponentSpeed: opponentSpeed)
        return AnalysisContext(scenario: scenario, targets: [target].compactMap { $0 } + pins(for: id), benchmark: benchmark)
    }

    func refresh(team: Team, context: AnalysisContext, catalog: Catalog) async {
        let token = UUID()
        request = token
        if report?.team == team, report?.context == context, report?.catalogRevision == catalog.revision,
           report?.analysisVersion == AnalysisContext.version { return }
        let compute = compute
        let worker = Task.detached(priority: .userInitiated) { await compute(team, context, catalog) }
        let next = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, request == token else { return }
        report = next
    }
}

struct AnalysisInput: Hashable {
    let team: Team
    let context: AnalysisContext
    let revision: String

    @MainActor init(_ workspace: Workspace) {
        team = workspace.team
        context = workspace.analysis.context(for: team.id)
        revision = workspace.catalog.revision
    }

    @MainActor func current(_ model: AnalysisModel) -> TeamReport? {
        guard let report = model.report, report.team == team, report.context == context,
              report.catalogRevision == revision else { return nil }
        return report
    }
}

/// The tab's stack owns refresh for every pushed destination. No hidden tab
/// should start a competing request or overwrite a newer visible report.
extension View {
    func refreshingAnalysis(_ workspace: Workspace, input: AnalysisInput) -> some View {
        task(id: input) {
            await workspace.analysis.refresh(team: input.team, context: input.context, catalog: workspace.catalog)
        }
    }
}
