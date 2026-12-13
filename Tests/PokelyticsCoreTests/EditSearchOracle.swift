import XCTest
@testable import PokelyticsCore

enum EditSearchOracle {
    /// Enumerate all subsets directly, without the proposal generator, ranker or shortlist.
    static func pairDelta(_ request: EditRequest, catalog: Catalog) throws -> Int {
        var deltas = [Int]()
        for mask in 0..<4 {
            var team = request.team
            if mask & 1 != 0 { team.members[2].set.moves[3] = "firepunch" }
            if mask & 2 != 0 { team.members[5].set.moves[2] = "thunderbolt" }
            let report = TeamAnalyzer.analyze(team, catalog: catalog)
            guard ThreatAnalyzer.report(team: team, target: .species("corviknight"), catalog: catalog).attackerIDs.count >= 3,
                  report.roles[.hazards]?.isEmpty == false, report.roles[.hazardRemoval]?.isEmpty == false else { continue }
            deltas.append(TeamScorer.compare(before: TeamAnalyzer.analyze(request.team, catalog: catalog), after: report).quarterPoints)
        }
        XCTAssertEqual(deltas.count, 1)
        return try XCTUnwrap(deltas.first)
    }
}

extension EditSearchOracle {
    /// Cross product of explicit moves, independent of search pruning and contribution caches.
    static func combinations(team: Team, catalog: Catalog, moves: [[String]], threshold: Int) -> [(Team, Int)] {
        var states = [team]
        for (index, pool) in moves.enumerated() {
            let slot = team.members[index].set.moves.count - 1
            states += states.flatMap { current in
                pool.map { move in
                    var changed = current
                    changed.members[index].set.moves[slot] = move
                    return changed
                }
            }
        }
        let before = TeamAnalyzer.analyze(team, catalog: catalog)
        let original = TeamReport.make(team: team, catalog: catalog)
        return states.compactMap { state -> (Team, Int, Int, Int, String)? in
            guard state != team,
                  TeamValidator.issues(state, catalog: catalog).allSatisfy({ $0.severity == .warning }),
                  ThreatAnalyzer.report(team: state, target: .species("corviknight"), catalog: catalog)
                    .attackerIDs.count >= threshold else { return nil }
            let delta = TeamScorer.compare(before: before, after: TeamAnalyzer.analyze(state, catalog: catalog))
            let edits = zip(team.members, state.members).filter { $0 != $1 }
            let tie = edits.map { _, after in after.set.species + (after.set.moves.last ?? "") }.sorted().joined()
            let final = TeamReport.make(team: state, catalog: catalog)
            let lost = original.roles.keys.filter {
                UtilityRole(rawValue: $0.rawValue) == nil && (final.roles[$0] ?? [:]).isEmpty
            }.count
            return (state, delta.quarterPoints, edits.count, delta.lostSoleProviders + lost, tie)
        }.sorted { ($0.2, $0.3, -$0.1, $0.4) < ($1.2, $1.3, -$1.1, $1.4) }.map { ($0.0, $0.1) }
    }
}
