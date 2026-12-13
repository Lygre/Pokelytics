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
