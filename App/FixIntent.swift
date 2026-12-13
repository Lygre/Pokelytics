import Foundation
import PokelyticsCore

struct FixIntent: Identifiable {
    let id = UUID()
    let teamID: UUID
    let metric: AnalysisIntent
    let context: AnalysisContext
    let protecting: Set<UUID>
}

extension Workspace {
    func requestFix(_ intent: AnalysisIntent, context: AnalysisContext, protecting: Set<UUID> = []) {
        activeEditID = nil
        fixIntent = FixIntent(teamID: team.id, metric: intent, context: context, protecting: protecting)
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
        try commitAtomically(proposed)
        activeEditID = nil
    }
}
