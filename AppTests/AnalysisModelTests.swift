import PokelyticsCore
import XCTest
@testable import Pokelytics

final class AnalysisModelTests: XCTestCase {
    @MainActor
    func testSwitchTargetAndClearPreview() async throws {
        let catalog = try Catalog.bundled()
        let team = Team(members: [.init(set: .init(species: "irontreads", moves: ["earthquake"]))])
        let model = AnalysisModel()
        let known = ThreatTarget.set(.init(species: "rotomwash", ability: "levitate", nature: "timid", evs: .init(spe: 252)))
        model.select(known)
        model.opposingTera = .ordinary(.electric)
        await model.refresh(team: team, context: model.context(for: team.id), catalog: catalog)
        XCTAssertEqual(model.report?.threats[known]?.attackerIDs.count, 0)
        model.select(.species("rotomwash"))
        XCTAssertNil(model.opposingTera)
        await model.refresh(team: team, context: model.context(for: team.id), catalog: catalog)
        XCTAssertEqual(model.report?.threats[.species("rotomwash")]?.attackerIDs.count, 1)
        XCTAssertTrue(model.report?.opponentSpeeds.isEmpty == true)
        model.tera = TeraChoice(memberID: team.members[0].id, type: .ordinary(.flying))
        model.reset()
        XCTAssertEqual(model.context(for: team.id), AnalysisContext())
    }

    @MainActor
    func testOlderReportCannotPublish() async throws {
        let catalog = try Catalog.bundled()
        let start = AsyncStream<Void>.makeStream()
        let finish = AsyncStream<Void>.makeStream()
        let model = AnalysisModel { team, context, catalog in
            if team.name == "First" {
                start.continuation.yield()
                start.continuation.finish()
                for await _ in finish.stream { break }
            }
            return TeamReport.make(team: team, context: context, catalog: catalog)
        }
        let first = Team(name: "First"), second = Team(name: "Second")
        let old = Task { await model.refresh(team: first, context: .init(), catalog: catalog) }
        for await _ in start.stream { break }
        await model.refresh(team: second, context: .init(), catalog: catalog)
        finish.continuation.finish()
        await old.value
        XCTAssertEqual(model.report?.team, second)
    }

    @MainActor
    func testTeamSpecificPinLimitAndReload() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let model = AnalysisModel(defaults: defaults)
        for target in ThreatTarget.typeCombinations.prefix(6) { XCTAssertTrue(model.pin(target, for: id)) }
        XCTAssertFalse(model.pin(.template("another"), for: id))
        let restored = AnalysisModel(defaults: defaults)
        XCTAssertEqual(restored.pins(for: id).count, 6)
        XCTAssertEqual(restored.pins(for: UUID()), [])
        restored.unpin(ThreatTarget.typeCombinations[0], for: id)
        XCTAssertTrue(restored.pin(.template("unavailable"), for: id))
    }
}
