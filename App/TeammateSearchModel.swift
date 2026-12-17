import Foundation
import Observation
import PokelyticsCore

/// One immutable catalogue per workspace. Serializing the first compilation
/// keeps Builder, Insights and pinned library comparisons on the same index.
actor TeammateIndex {
    private let catalog: Catalog
    private var compiled: RecommendationIndex?

    init(catalog: Catalog) { self.catalog = catalog }

    func value() throws -> RecommendationIndex {
        try Task.checkCancellation()
        if let compiled { return compiled }
        let index = RecommendationIndex(catalog: catalog)
        compiled = index
        try Task.checkCancellation()
        return index
    }
}

@Observable @MainActor
final class InsightsModel {
    typealias Search = @Sendable (RecommendationRequest, Catalog, RecommendationIndex) async throws -> SearchReport
    private let search: Search

    init(search: @escaping Search = { try await RecommendationEngine.search($0, catalog: $1, index: $2) }) {
        self.search = search
    }

    var options = SearchOptions() {
        didSet { invalidate() }
    }
    private(set) var token = UUID()
    private var anchorToken: UUID?
    private(set) var request: RecommendationRequest?
    private(set) var report: SearchReport?
    private(set) var failure: String?
    private(set) var cancelled = false

    func invalidate() {
        token = UUID()
        request = nil
        report = nil
        failure = nil
        cancelled = false
    }

    func currentReport(in workspace: Workspace) -> SearchReport? {
        guard let request, request.team == workspace.protectedTeam, request.savedTeams == workspace.savedTeams,
              anchorToken == nil || anchorToken == workspace.anchorToken,
              report?.requestID == request.id else { return nil }
        return report
    }

    func choose(_ change: FilterChange, from source: RecommendationRequest, workspace: Workspace) {
        guard currentReport(in: workspace)?.requestID == source.id else {
            invalidate()
            return
        }
        var next = change.options
        // A full roster forces Swap only while all slots are filled. Keep the
        // player's chosen mode and any dormant outgoing pin on a partial team.
        next.mode = options.mode
        if source.mode == .add { next.pinnedOutgoing = options.pinnedOutgoing }
        options = next
    }

    func refresh(team: Team, catalog: Catalog, savedTeams: [Team], index: TeammateIndex, anchorToken: UUID? = nil) async {
        guard !Task.isCancelled else { return }
        self.anchorToken = anchorToken
        var effective = options
        if team.members.isEmpty { effective.mode = .add }
        if team.members.count == 6 { effective.mode = .swap }
        if effective.mode != .swap { effective.pinnedOutgoing = nil }
        let current = RecommendationRequest(team: team, options: effective, savedTeams: savedTeams)
        request = current
        report = nil
        failure = nil
        cancelled = false
        do {
            let compiled = try await index.value()
            try Task.checkCancellation()
            let result = try await search(current, catalog, compiled)
            try Task.checkCancellation()
            guard request?.id == current.id, result.requestID == current.id else { return }
            report = result
        } catch {
            guard request?.id == current.id else { return }
            if error is CancellationError || Task.isCancelled { cancelled = true }
            else { failure = error.localizedDescription }
        }
    }
}

/// Resolve a tap by the exact request and action. Navigating directly to the
/// comparison leaves the player's separate Insights session and filters alone.
struct TeammateIntent: Identifiable {
    let id = UUID()
    let teamID: UUID
    let revision: Int
    let requestID: UUID
    let mode: ActionMode
    let incoming: String
    let outgoing: UUID?

    init(_ choice: Recommendation, request: RecommendationRequest) {
        teamID = request.team.id
        revision = request.team.editRevision
        requestID = choice.requestID
        mode = request.mode
        incoming = choice.incoming.id
        outgoing = choice.outgoingID
    }

    @MainActor
    func resolve(in workspace: Workspace) -> Recommendation? {
        let model = workspace.builderSearch
        guard teamID == workspace.team.id, revision == workspace.team.editRevision,
              model.request?.id == requestID, model.request?.mode == mode else { return nil }
        return model.currentReport(in: workspace)?.ranked.first {
            $0.incoming.id == incoming && $0.outgoingID == outgoing
        }
    }
}

extension Workspace {
    func refreshBuilder() async {
        guard !team.members.isEmpty else { return }
        await builderSearch.refresh(team: protectedTeam, catalog: catalog, savedTeams: savedTeams,
                                    index: recommendationIndex, anchorToken: anchorToken)
    }

    func apply(_ intent: TeammateIntent) throws {
        guard let choice = intent.resolve(in: self), let request = builderSearch.request else {
            throw RecommendationFailure.stale
        }
        try apply(choice, currentRequest: request)
    }

    func apply(_ choice: Recommendation, currentRequest request: RecommendationRequest) throws {
        guard request.savedTeams == savedTeams else { throw RecommendationFailure.stale }
        var next = protectedTeam
        let edit = try RecommendationEngine.apply(choice, currentRequest: request, team: &next, catalog: catalog)
        if let anchor {
            guard let slot = next.members.firstIndex(where: { $0.id == anchor.memberID }) else {
                throw RecommendationFailure.stale
            }
            next.members[slot].locked = anchor.locked
            guard anchor.matches(next, catalog: catalog) else { throw RecommendationFailure.stale }
        }
        try commitAtomically(next, selecting: edit.incomingID)
    }
}
