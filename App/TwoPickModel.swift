import Foundation
import Observation
import PokelyticsCore

/// Keep the exact draft used to open the planner. An edit elsewhere requires
/// an explicit refresh, even if it returns the roster to the same six sets.
struct PlanningSession: Identifiable {
    let id = UUID()
    let original: Team

    init(team: Team) { original = team }
}

@Observable @MainActor
final class TwoPickModel {
    typealias Search = @Sendable (CompletionRequest, Catalog, RecommendationIndex) async throws -> CompletionReport
    private let search: Search
    @ObservationIgnored private var work: Task<CompletionReport, Error>?
    private var anchorToken: UUID?
    private var savedTeamsToken: UUID?
    private(set) var request: CompletionRequest?
    private(set) var report: CompletionReport?
    private(set) var failure: String?
    private(set) var cancelled = false
    private(set) var token = UUID()
    var goals: CompletionConstraints { didSet { if goals != oldValue { invalidate() } } }

    init(goals: CompletionConstraints = .init(), search: @escaping Search = {
        try await CompletionEngine.search($0, catalog: $1, index: $2)
    }) {
        self.goals = goals
        self.search = search
    }

    func invalidate() {
        work?.cancel()
        work = nil
        request = nil
        report = nil
        failure = nil
        cancelled = false
        token = UUID()
    }

    func cancel() {
        work?.cancel()
        work = nil
        request = nil
        report = nil
        cancelled = true
    }

    private func matches(_ source: CompletionRequest, in workspace: Workspace) -> Bool {
        source.id == request?.id && source.team == workspace.team && source.constraints == goals
            && source.anchor == workspace.anchor && anchorToken == workspace.anchorToken
            && (goals.scope == .catalog || (savedTeamsToken == workspace.savedTeamsToken
                                            && source.savedTeams == workspace.savedTeams))
    }

    func refresh(_ session: PlanningSession, in workspace: Workspace) async {
        guard !Task.isCancelled, workspace.team == session.original else { return }
        work?.cancel()
        let source = CompletionRequest(team: session.original, constraints: goals,
                                       savedTeams: goals.scope == .catalog ? [] : workspace.savedTeams,
                                       anchor: workspace.anchor)
        anchorToken = workspace.anchorToken
        savedTeamsToken = workspace.savedTeamsToken
        request = source
        report = nil
        failure = nil
        cancelled = false

        // A single cancellable job owns all compilation, ranking and diagnostics.
        // Only value snapshots and the shared index actor cross this boundary.
        let job = Task.detached(priority: .userInitiated) {
            [search, catalog = workspace.catalog, index = workspace.recommendationIndex] in
            let compiled = try await index.value()
            try Task.checkCancellation()
            return try await search(source, catalog, compiled)
        }
        work = job
        defer { if request?.id == source.id { work = nil } }
        do {
            let result = try await withTaskCancellationHandler {
                try await job.value
            } onCancel: {
                job.cancel()
            }
            try Task.checkCancellation()
            guard matches(source, in: workspace), result.requestID == source.id else { return }
            report = result
        } catch {
            guard matches(source, in: workspace) else { return }
            if error is CancellationError || Task.isCancelled { cancelled = true }
            else { failure = error.localizedDescription }
        }
    }

    func currentReport(_ session: PlanningSession, in workspace: Workspace) -> CompletionReport? {
        guard let request, request.id == report?.requestID, session.original == request.team,
              matches(request, in: workspace) else { return nil }
        return report
    }

    /// Revalidate just this assignment. Publish once, after the write succeeds.
    /// Failed writes keep the same report and member IDs so a retry is safe.
    func apply(_ pair: CompletionPair, firstOnly: Bool = false, session: PlanningSession,
               in workspace: Workspace, adaptive: (AdaptivePool, PlanRow)? = nil) throws {
        guard let request, let report = currentReport(session, in: workspace) else {
            throw RecommendationFailure.stale
        }
        if let (pool, row) = adaptive {
            guard pool.sourceRequestID == request.id, report.ranked.indices.contains(row.index),
                  report.ranked[row.index].id == pair.id else { throw RecommendationFailure.stale }
            _ = try pool.proposed(row, team: workspace.team, catalog: workspace.catalog)
        } else if workspace.retainedAdaptive != nil {
            // A previous Add fifth only also carried richer final conditions.
            // Require review in Explore before a sixth can replace that search.
            throw RecommendationFailure.stale
        }
        var next = workspace.team
        let selection = try report.apply(pair, currentRequest: request, team: &next,
                                         catalog: workspace.catalog, firstOnly: firstOnly)
        try workspace.commitAtomically(next, selecting: selection)
        var retained = goals
        retained.fifth = CompletionSlot()
        workspace.finishGoals = firstOnly ? retained : nil
        invalidate()
    }
}
