import Foundation
import XCTest
@testable import PokelyticsCore

final class OverviewTests: AnalysisTestCase {

    func testFindingsDeduplicateAndLimitToThree() throws {
        let team = try faultLine()
        let context = AnalysisContext(targets: [.species("corviknight"), .species("Corviknight")])
        let report = TeamReport.make(team: team, context: context, catalog: catalog)
        let findings = OverviewFindings.make(report: report, issues: [])
        XCTAssertEqual(findings.count, 3)
        XCTAssertEqual(Set(findings.map(\.id)).count, 3)
        XCTAssertEqual(findings.filter { $0.intent == .attackers(.species("corviknight")) }.count, 1)
        XCTAssertTrue(findings.contains { $0.intent == .role(.hazardRemoval) })
    }

    func testPartialTeamPrioritizesRepair() throws {
        var team = try faultLine()
        team.members[0].set.moves = []
        let report = TeamReport.make(team: team, context: .init(targets: [.species("corviknight")]), catalog: catalog)
        let issues = TeamValidator.issues(team, catalog: catalog)
        let first = OverviewFindings.make(report: report, issues: issues).first
        XCTAssertEqual(first?.route, .edit(team.members[0].id))
        XCTAssertNil(first?.intent)
        let empty = TeamReport.make(team: Team(), catalog: catalog)
        XCTAssertTrue(OverviewFindings.make(report: empty, issues: []).isEmpty)
    }

    func testPinnedConcernOpensCorrectGoal() throws {
        let team = try faultLine()
        let target = ThreatTarget.species("corviknight")
        let report = TeamReport.make(team: team, context: .init(targets: [target]), catalog: catalog)
        let first = try XCTUnwrap(OverviewFindings.make(report: report, issues: []).first)
        XCTAssertEqual(first.intent, .attackers(target))
        XCTAssertEqual(first.route, .threat(target))
        XCTAssertEqual(first.protecting, [team.members[4].id])
        XCTAssertTrue(first.evidence.contains("Dragapult"))
    }
}
