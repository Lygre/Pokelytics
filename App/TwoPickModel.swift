import Foundation
import Observation
import PokelyticsCore

/// Retain both the draft the player started with and the preview being scored.
/// A Build Around preview can include several members not yet in the editor.
struct PlanningSession: Identifiable {
    let id = UUID()
    let original: Team
    let core: BuildAroundPlan?
    var baseline: Team { core?.proposed ?? original }

    init(team: Team) {
        original = team
        core = nil
    }

    init(core: BuildAroundPlan) {
        original = core.original
        self.core = core
    }

    @MainActor
    func checkedTeam(in workspace: Workspace) throws -> Team {
        guard original == workspace.team else { throw RecommendationFailure.stale }
        return try core?.checkedTeam(current: original, catalog: workspace.catalog) ?? original
    }
}

@Observable @MainActor
final class TwoPickModel {
    typealias Search = @Sendable (RecommendationRequest, Catalog, RecommendationIndex) async throws -> TwoPickReport
    private let search: Search
    private(set) var request: RecommendationRequest?
    private(set) var report: TwoPickReport?
    private(set) var failure: String?
    private(set) var token = UUID()
    var options: SearchOptions { didSet { invalidate() } }

    init(options: SearchOptions = .init(), search: @escaping Search = {
        try await RecommendationEngine.lookahead($0, catalog: $1, index: $2)
    }) {
        var effective = options
        effective.mode = .add
        effective.pinnedOutgoing = nil
        self.options = effective
        self.search = search
    }

    func invalidate() {
        request = nil
        report = nil
        failure = nil
        token = UUID()
    }

    func refresh(_ session: PlanningSession, in workspace: Workspace) async {
        guard !Task.isCancelled, workspace.team == session.original else { return }
        let current = RecommendationRequest(team: session.baseline, options: options, savedTeams: workspace.savedTeams)
        request = current
        report = nil
        failure = nil
        do {
            let index = try await workspace.recommendationIndex.value()
            try Task.checkCancellation()
            let result = try await search(current, workspace.catalog, index)
            try Task.checkCancellation()
            guard request?.id == current.id, result.requestID == current.id,
                  session.original == workspace.team, current.savedTeams == workspace.savedTeams else { return }
            report = result
        } catch {
            guard !Task.isCancelled, request?.id == current.id else { return }
            failure = error.localizedDescription
        }
    }

    func currentReport(_ session: PlanningSession, in workspace: Workspace) -> TwoPickReport? {
        guard let request, request.id == report?.requestID, request.team == session.baseline,
              session.original == workspace.team, request.savedTeams == workspace.savedTeams else { return nil }
        return report
    }

    /// Resolve the exact search again before writing. Even a core and its two
    /// additions are one persistence transaction, revision and Undo entry.
    func apply(_ plan: TwoPickPlan, firstOnly: Bool = false, session: PlanningSession,
               in workspace: Workspace) throws {
        guard let request, let report = currentReport(session, in: workspace),
              plan.requestID == request.id, report.ranked.contains(plan) || report.greedy == plan else {
            throw RecommendationFailure.stale
        }
        var next = try session.checkedTeam(in: workspace)
        let edit: UndoChange
        if firstOnly {
            guard let choice = plan.firstChoice else { throw RecommendationFailure.noLongerEligible }
            edit = try RecommendationEngine.apply(choice, currentRequest: request, team: &next, catalog: workspace.catalog)
        } else {
            edit = try RecommendationEngine.apply(plan, currentRequest: request, team: &next, catalog: workspace.catalog)
        }
        try workspace.commitAtomically(next, selecting: edit.incomingID)
        invalidate()
    }
}

extension Workspace {
    func apply(_ plan: BuildAroundPlan) throws {
        let next = try plan.checkedTeam(current: team, catalog: catalog)
        try commitAtomically(next, selecting: plan.favoriteID)
    }
}
