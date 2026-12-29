import Foundation
import PokelyticsCore

struct FixIntent: Identifiable {
    let id = UUID()
    let teamID: UUID
    let metric: AnalysisIntent
    let context: AnalysisContext
    let protecting: Set<UUID>
    var desired: Int?
    var requirements: [EditGoal] = []
    var requiredMatchupTests: Set<UUID> = []
}

/// A reorder or ordinary field edit can preserve a player's preferences.
/// A different roster or list of targets requires new member/target controls.
struct SearchScope: Hashable {
    let team: UUID
    let members: Set<UUID>
    let pins: [ThreatTarget]
    let intent: UUID?
    let anchor: UUID?
}

extension Workspace {
    var searchScope: SearchScope {
        SearchScope(team: team.id, members: Set(team.members.map(\.id)),
                    pins: analysis.pins(for: team.id), intent: fixIntent?.id, anchor: anchor?.id)
    }

    func requestFix(_ intent: AnalysisIntent, context: AnalysisContext, protecting: Set<UUID> = [],
                    desired: Int? = nil, requirements: [EditGoal] = [], requiredMatchupTests: Set<UUID> = []) {
        activeEditID = nil
        fixIntent = FixIntent(teamID: team.id, metric: intent, context: context, protecting: protecting,
                              desired: desired, requirements: requirements, requiredMatchupTests: requiredMatchupTests)
        destination = .insights
    }
}

enum InsightAction: Hashable {
    case add, swap, keep
    static func available(count: Int) -> [Self] {
        if count == 0 { return [.add] }
        return count == 6 ? [.swap, .keep] : [.add, .swap, .keep]
    }
}

extension Workspace {
    func applyPlan(_ plan: EditPlan, current: EditRequest) throws {
        guard activeEditID == current.id else { throw EditError.stale }
        let proposed = try EditSearch.proposedTeam(for: plan, current: current, team: team, catalog: catalog)
        if let anchor, !anchor.matches(proposed, catalog: catalog) { throw EditError.stale }
        try commitAtomically(proposed)
        activeEditID = nil
    }
}
