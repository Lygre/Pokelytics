import Foundation
import Observation
import PokelyticsCore

enum PlanOrder: String, CaseIterable {
    case explore = "Explore", standard = "Standard", personal = "For you"
}

struct PlannerInput: Equatable {
    let team: Team
    let anchor: UUID
    let saved: UUID?
    let pins: [ThreatTarget]
    let analysis: AnalysisContext
    let catalog: String
}

struct PreviousComparison {
    let labels: [String]
    let requirements: [String]
}

/// The presentation owns this object above its size-class branches. A change
/// to a chart axis is entirely local to the plot. A change to objectives
/// rebuilds dominance from the intact pool. Only reviewed goals start a solve.
@MainActor @Observable
final class AdaptivePlanner {
    let learning = PreferenceSession()
    let workspace: Workspace
    var catalog: Catalog { workspace.catalog }
    private(set) var session: PlanningSession
    private(set) var pairs: TwoPickModel
    var draft: AdaptiveGoals {
        didSet { if draft != oldValue { invalidate() } }
    }
    private(set) var input: PlannerInput?
    private(set) var reviewed: AdaptiveGoals?
    private(set) var pool: AdaptivePool?
    private(set) var front: ParetoFrontier?
    private(set) var suggestions: [PlanRow] = []
    private(set) var selected: [PlanRow] = []
    private(set) var previous: PreviousComparison?
    private(set) var pending = false
    var notice: String?
    var order = PlanOrder.explore
    var sheet: PlannerSheet?
    private(set) var generation = UUID()
    @ObservationIgnored private var stop: (() -> Void)?
    @ObservationIgnored private var job: Task<Void, Never>?

    init(workspace: Workspace, existing: TwoPickModel? = nil) {
        self.workspace = workspace
        session = PlanningSession(team: workspace.team)
        let goals = existing?.goals ?? workspace.finishGoals ?? .init()
        pairs = existing ?? TwoPickModel(goals: goals)
        draft = AdaptiveGoals(completion: goals)
    }

    var live: PlannerInput {
        let team = workspace.team
        return PlannerInput(team: team, anchor: workspace.anchorToken,
            saved: draft.completion.scope == .catalog ? nil : workspace.savedTeamsToken,
            pins: workspace.analysis.pins(for: team.id), analysis: workspace.analysis.context(for: team.id),
            catalog: catalog.revision)
    }

    var current: Bool { input == live && reviewed == draft && pool != nil }
    var axes: [PlanAxis] { front?.axes ?? [] }
    var visible: [PlanRow] {
        switch order {
        case .standard: Array((pool?.rows ?? []).prefix(3))
        case .explore: suggestions
        case .personal: personal
        }
    }

    func title(_ row: PlanRow) -> String {
        if row.isCurrent { return "Keep current team" }
        let names = row.incoming.map(catalog.finishName).joined(separator: " + ")
        if let id = row.outgoingID, let member = session.original.members.first(where: { $0.id == id }) {
            return (catalog.effectiveSpecies(for: member.set)?.name ?? member.set.species) + " → " + names
        }
        return names
    }

    func select(_ rows: [PlanRow]) {
        guard current, rows.count <= 2, Set(rows.map(\.id)).count == rows.count,
              rows.allSatisfy(isMember) else { return }
        selected = rows
    }

    func toggle(_ row: PlanRow) {
        if selected.contains(where: { $0.id == row.id }) {
            select(selected.filter { $0.id != row.id })
        } else { select(Array((selected + [row]).suffix(2))) }
    }

    func invalidate() {
        if !selected.isEmpty, let reviewed {
            previous = PreviousComparison(labels: selected.map(title), requirements: reviewed.labels(catalog))
        }
        generation = UUID()
        stop?()
        stop = nil
        job?.cancel()
        job = nil
        learning.invalidate()
        pending = false
        input = nil
        front = nil
        pool = nil
        selected = []
        suggestions = []
        notice = nil
    }

    func cancel() {
        invalidate()
        notice = "Search cancelled. Review the requirements and search again."
    }

    func start() {
        invalidate()
        job = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.search()
        }
    }

    func search() async {
        guard !Task.isCancelled else { return }
        let token = UUID()
        generation = token
        let frozen = live, goals = draft
        input = frozen
        reviewed = goals
        session = PlanningSession(team: frozen.team)
        pending = true
        notice = nil
        defer {
            if generation == token {
                pending = false
                stop = nil
                if frozen != live { notice = "The team or settings changed. Refresh to continue." }
            }
        }
        do {
            let result = try await solve(frozen, goals)
            try Task.checkCancellation()
            guard generation == token, live == frozen else { return }
            pool = result
            try await publish(result, axes: result.supported.filter { $0 != .threats }, token: token)
        } catch {
            guard token == generation, !Task.isCancelled else { return }
            notice = error.localizedDescription
        }
    }

    /// Never mutate the underlying Finish the Six screen's controls. Its
    /// current report can be reused verbatim until its solver inputs change.
    private func solve(_ frozen: PlannerInput, _ goals: AdaptiveGoals) async throws -> AdaptivePool {
        if pairs.goals != goals.completion { pairs = TwoPickModel(goals: goals.completion) }
        let model = pairs, original = session
        if model.currentReport(original, in: workspace) == nil {
            await model.refresh(original, in: workspace)
        }
        try Task.checkCancellation()
        guard let report = model.currentReport(original, in: workspace) else {
            throw RecommendationFailure.stale
        }
        return try await background {
            try AdaptiveEngine.finishes(report, goals: goals, pins: frozen.pins)
        }
    }

    func background<T: Sendable>(_ operation: @Sendable @escaping () async throws -> T) async throws -> T {
        let task = Task.detached(priority: .userInitiated, operation: operation)
        stop = { task.cancel() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func project(_ requested: [PlanAxis]) async {
        guard current, let pool, !requested.isEmpty, requested != axes else { return }
        stop?()
        generation = UUID()
        let token = generation
        pending = true
        defer { if generation == token { pending = false; stop = nil } }
        do { try await publish(pool, axes: requested, token: token) }
        catch { if token == generation && !Task.isCancelled { notice = error.localizedDescription } }
    }

    private func publish(_ result: AdaptivePool, axes: [PlanAxis], token: UUID) async throws {
        guard !axes.isEmpty else { front = nil; return }
        let (next, cards) = try await background {
            let frontier = try result.frontier(axes: axes)
            return (frontier, frontier.explore())
        }
        guard !Task.isCancelled, generation == token, current else { return }
        front = next
        suggestions = cards
        let choices = next.vectors.flatMap { vector in
            next.groups[vector, default: []].map { PreferenceCandidate(key: $0.key, vector: vector) }
        }
        learning.configure(requestID: result.requestID, axes: axes, pinCount: result.pins.count,
                           complete: result.readiness.evidence == .complete, candidates: choices)
        if !learning.eligible && order == .personal { order = .explore }
    }

    func isMember(_ row: PlanRow) -> Bool {
        pool?.contains(row) == true
    }

    func pair(_ row: PlanRow) throws -> (CompletionReport, CompletionPair) {
        guard current, isMember(row), let report = pairs.currentReport(session, in: workspace),
              report.ranked.indices.contains(row.index) else { throw RecommendationFailure.stale }
        let pair = report.ranked[row.index]
        _ = try report.preview(pair)
        return (report, pair)
    }

    func checked(_ row: PlanRow) throws -> Team {
        guard current, let pool, isMember(row) else { throw RecommendationFailure.stale }
        return try pool.proposed(row, team: workspace.team, catalog: catalog)
    }

    func apply(_ row: PlanRow, firstOnly: Bool = false) throws {
        _ = try checked(row)
        let (_, choice) = try pair(row)
        try pairs.apply(choice, firstOnly: firstOnly, session: session, in: workspace)
        invalidate()
    }
}

enum PlannerSheet: Identifiable {
    case preview(PlanRow), compare, goals, question(PreferenceQuestion)
    var id: String {
        switch self {
        case .preview(let row): "preview-" + row.key
        case .compare: "compare"
        case .goals: "goals"
        case .question(let question): question.id.uuidString
        }
    }
}
