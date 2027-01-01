import Foundation
import XCTest
@testable import PokelyticsCore

@MainActor
final class SmogonCoreTests: XCTestCase {
    private struct Fixture: Decodable {
        let id, name, slug, variant: String
        let members: Int
        let moves, resist, features: [String]
        let support: String?

        var finishMoves: [String] {
            switch slug {
            case "trick-room": ["trickroom"]
            case "grassy-terrain-bo": ["grassyglide"]
            case "standard-sun": ["rapidspin"]
            default: moves
            }
        }
    }

    func testEveryCoreReachesSixWithLiveRecommendations() async throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/SmogonCores")
        let manifest = try Data(contentsOf: directory.appendingPathComponent("index.json"))
        let entries = try JSONDecoder().decode([Fixture].self, from: manifest)
        XCTAssertEqual(entries.count, 36)
        XCTAssertEqual(Set(entries.map(\.id)).count, 36)
        let catalog = try Catalog.bundled()
        let index = RecommendationIndex(catalog: catalog)
        for entry in entries {
            do {
                let source = try String(contentsOf: directory.appendingPathComponent(entry.id + ".txt"), encoding: .utf8)
                try await journey(entry, source: source, catalog: catalog, index: index)
            } catch {
                XCTFail("\(entry.id) failed with \(error)")
            }
        }
    }

    private func journey(_ entry: Fixture, source: String, catalog: Catalog, index: RecommendationIndex) async throws {
        let id = entry.id
        let empty = Team()
        let preview = ImportPreview(text: source, mode: .newTeam, active: empty, catalog: catalog)
        XCTAssertTrue(preview.canConfirm, "\(id) \(preview.diagnostics)")
        var team = try preview.confirmed(against: empty)
        XCTAssertEqual(team.name, "\(entry.name) \(entry.variant)", id)
        XCTAssertEqual(team.members.count, entry.members, id)
        let core = team.members
        let first = try XCTUnwrap(core.first, id)
        let split = entry.variant == "B"
        let anchor = split ? try BuildAnchor(team: team, memberID: first.id, policy: .exact, catalog: catalog) : nil
        var goals = CompletionConstraints()
        goals.moves = entry.finishMoves
        goals.sixth.resist = Set(try entry.resist.map { try XCTUnwrap(PokeType(rawValue: $0.lowercased()), id) })
        if entry.features.contains("Required matchup test") {
            var speed = MatchupRule(kind: .speed)
            speed.subject = first.set.species
            speed.benchmark = entry.slug == "screens-ho" ? 420 : 100
            let test = MatchupTest(name: "Speed", rule: speed)
            team.matchupTests = [test]
            goals.requiredMatchupTests = [test.id]
            XCTAssertEqual(MatchupEvaluator(catalog: catalog).evaluate(test, in: team).status, .pass, id)
        }

        // Search the full catalog. Only the named support and rain fallback pick a specific build.
        for size in entry.members..<4 {
            let before = team.members
            var protected = team
            if anchor != nil { protected.members[0].locked = true }
            let request = RecommendationRequest(team: protected)
            let report = try await RecommendationEngine.search(request, catalog: catalog, index: index)
            let top = try XCTUnwrap(report.ranked.first, "\(id) \(report.message ?? "no suggestion")")
            var required = size == entry.members ? entry.support : nil
            if entry.slug == "standard-rain", top.speciesID == "zapdos", !top.incoming.set.moves.contains("thunder") {
                required = "zapdos-rain"
            }
            let choice = try XCTUnwrap(report.ranked.first { required == nil || $0.incoming.id == required }, id)
            XCTAssertEqual(choice.displayEvidence, .complete, id)
            _ = try RecommendationEngine.apply(choice, currentRequest: request, team: &protected, catalog: catalog)
            if let anchor { protected.members[0].locked = anchor.locked }
            team = protected
            XCTAssertEqual(Array(team.members.prefix(size)), before, id)
            XCTAssertEqual(team.members.last?.set, choice.incoming.set, id)
            XCTAssertEqual(TeamAnalyzer.analyze(team, catalog: catalog), choice.after, id)
        }

        // Variant B commits only the fifth, then makes a new search with the retained final goals.
        for firstOnly in split ? [true, false] : [false] {
            let request = CompletionRequest(team: team, constraints: goals, anchor: anchor)
            let report = try await CompletionEngine.search(request, catalog: catalog, index: index)
            let pair = try XCTUnwrap(report.ranked.first, "\(id) \(report.message ?? "no finish")")
            let preview = try report.preview(pair)
            XCTAssertEqual(preview.before, TeamAnalyzer.analyze(team, catalog: catalog), id)
            let additions = [pair.first?.set, firstOnly ? nil : pair.second.set].compactMap { $0 }
            let expected = team.members.map(\.set) + additions
            try report.apply(pair, currentRequest: request, team: &team, catalog: catalog, firstOnly: firstOnly)
            XCTAssertEqual(team.members.count, firstOnly ? 5 : 6, id)
            XCTAssertEqual(team.members.map(\.set), expected, id)
            XCTAssertEqual(TeamAnalyzer.analyze(team, catalog: catalog), firstOnly ? preview.intermediate : preview.after, id)
        }

        XCTAssertEqual(Array(team.members.prefix(entry.members)), core, id)
        XCTAssertTrue(team.members.allSatisfy { $0.set.moves.count == 4 }, id)
        XCTAssertEqual(TeamValidator.issues(team, catalog: catalog).filter { $0.severity != .warning }, [], id)
        XCTAssertTrue(Set(goals.moves).isSubset(of: team.members.flatMap(\.set.moves)), id)
        let sixth = try XCTUnwrap(team.members.last.flatMap { catalog.effectiveSpecies(for: $0.set) }, id)
        for type in goals.sixth.resist { XCTAssertLessThan(type.effectiveness(against: sixth.types), 1, id) }
        for test in team.matchupTests {
            XCTAssertEqual(MatchupEvaluator(catalog: catalog).evaluate(test, in: team).status, .pass, id)
        }
        let text = ShowdownCodec.export(team, catalog: catalog)
        let imported = ImportPreview(text: text, mode: .newTeam, active: empty, catalog: catalog)
        let restored = try imported.confirmed(against: empty)
        XCTAssertTrue(ShowdownCodec.semanticallyEqual(team, restored, catalog: catalog), id)
        XCTAssertEqual(ShowdownCodec.export(restored, catalog: catalog), text, id)
    }
}
