import Foundation
import XCTest
@testable import PokelyticsCore

@MainActor
final class SmogonCoreTests: XCTestCase {
    private enum Route: String, CaseIterable {
        case pair, protectedFifthThenSixth
    }

    private let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/SmogonCores")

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
        let manifest = try Data(contentsOf: directory.appendingPathComponent("index.json"))
        let entries = try JSONDecoder().decode([Fixture].self, from: manifest)
        XCTAssertEqual(entries.count, 36)
        XCTAssertEqual(Set(entries.map(\.id)).count, 36)
        let catalog = try Catalog.bundled()
        let index = RecommendationIndex(catalog: catalog)
        var completed = Set<String>()
        for entry in entries {
            for route in Route.allCases {
                let id = "\(entry.id) / \(route.rawValue)"
                do {
                    try await journey(entry, route: route, id: id, catalog: catalog, index: index)
                    completed.insert(id)
                } catch {
                    XCTFail("\(id) failed with \(error)")
                }
            }
        }
        XCTAssertEqual(completed.count, 72)
    }

    private func importedTeam(_ fixture: String, catalog: Catalog) throws -> Team {
        let source = try String(contentsOf: directory.appendingPathComponent(fixture + ".txt"), encoding: .utf8)
        let empty = Team()
        let preview = ImportPreview(text: source, mode: .newTeam, active: empty, catalog: catalog)
        XCTAssertTrue(preview.canConfirm, "\(fixture) \(preview.diagnostics)")
        return try preview.confirmed(against: empty)
    }

    // A fixture choice, independent of the production ranking. A bulky Zapdos
    // would block the only Thunder build from joining under Species Clause.
    private func addition(_ ranked: [Recommendation], slug: String, support: String? = nil) -> Recommendation? {
        guard let top = ranked.first else { return nil }
        if slug == "standard-rain", top.speciesID == "zapdos", !top.incoming.set.moves.contains("thunder") {
            return ranked.first { $0.incoming.id == "zapdos-rain" }
        }
        if let support { return ranked.first { $0.incoming.id == support } }
        return top
    }

    private func journey(_ entry: Fixture, route: Route, id: String, catalog: Catalog,
                         index: RecommendationIndex) async throws {
        var team = try importedTeam(entry.id, catalog: catalog)
        XCTAssertEqual(team.name, "\(entry.name) \(entry.variant)", id)
        XCTAssertEqual(team.members.count, entry.members, id)
        let core = team.members
        let first = try XCTUnwrap(core.first, id)
        let split = route == .protectedFifthThenSixth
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
            let support = size == entry.members ? entry.support : nil
            let choice = try XCTUnwrap(addition(report.ranked, slug: entry.slug, support: support),
                                       "\(id) \(report.message ?? "no matching suggestion")")
            XCTAssertEqual(choice.displayEvidence, .complete, id)
            _ = try RecommendationEngine.apply(choice, currentRequest: request, team: &protected, catalog: catalog)
            if let anchor { protected.members[0].locked = anchor.locked }
            team = protected
            XCTAssertEqual(Array(team.members.prefix(size)), before, id)
            XCTAssertEqual(team.members.last?.set, choice.incoming.set, id)
            XCTAssertEqual(TeamAnalyzer.analyze(team, catalog: catalog), choice.after, id)
        }

        // The split route searches again from five, carrying the original goals and favorite.
        for firstOnly in split ? [true, false] : [false] {
            let request = CompletionRequest(team: team, constraints: goals, anchor: anchor)
            let report = try await CompletionEngine.search(request, catalog: catalog, index: index)
            let pair = try XCTUnwrap(report.ranked.first, "\(id) \(report.message ?? "no finish")")
            XCTAssertEqual(pair.first == nil, team.members.count == 5, id)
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
        let empty = Team()
        let imported = ImportPreview(text: text, mode: .newTeam, active: empty, catalog: catalog)
        let restored = try imported.confirmed(against: empty)
        XCTAssertTrue(ShowdownCodec.semanticallyEqual(team, restored, catalog: catalog), id)
        XCTAssertEqual(ShowdownCodec.export(restored, catalog: catalog), text, id)
    }

    func testRainSubstitutesThunderOnlyForANonThunderZapdosSuggestion() async throws {
        let catalog = try Catalog.bundled()
        var team = try importedTeam("core-standard-rain-a", catalog: catalog)
        let request = RecommendationRequest(team: team)
        let report = try await RecommendationEngine.search(request, catalog: catalog)
        // Present real candidates in a fixed order so a ranking change cannot bypass the fallback.
        let bulky = try XCTUnwrap(report.ranked.first { $0.incoming.id == "zapdos-bulky" })
        let rain = try XCTUnwrap(report.ranked.first { $0.incoming.id == "zapdos-rain" })
        let other = try XCTUnwrap(report.ranked.first { $0.speciesID != "zapdos" })
        XCTAssertFalse(bulky.incoming.set.moves.contains("thunder"))
        let choice = try XCTUnwrap(addition([bulky, other, rain], slug: "standard-rain"))
        XCTAssertEqual(choice, rain)
        XCTAssertEqual(addition([rain, bulky], slug: "standard-rain"), rain)
        XCTAssertEqual(addition([other, rain], slug: "standard-rain"), other)
        XCTAssertEqual(addition([bulky, rain], slug: "standard-sand"), bulky)
        _ = try RecommendationEngine.apply(choice, currentRequest: request, team: &team, catalog: catalog)
        XCTAssertTrue(try XCTUnwrap(team.members.last).set.moves.contains("thunder"))
    }

    // Neither additional member supplies Spikes or Knock Off.
    private func four(_ fixture: String, catalog: Catalog) throws -> Team {
        var team = try importedTeam(fixture, catalog: catalog)
        for id in ["kingambit-endgame", "dragonite-dance"] {
            let build = try XCTUnwrap(catalog.sets.first { $0.id == id }, id)
            team.members.append(Member(set: build.set))
        }
        XCTAssertEqual(team.members.count, 4, fixture)
        return team
    }

    func testSandRequiresBothResistancesOnTheSixthBeforeAndAfterApplyingTheFifth() async throws {
        let catalog = try Catalog.bundled()
        var team = try four("core-standard-sand-a", catalog: catalog)
        var goals = CompletionConstraints()
        goals.fifth.pinnedSet = "primarina-pivot"
        goals.sixth.resist = [.water, .ground]
        // Primarina resists Water. Corviknight only covers Ground and Alomomola
        // only covers Water. Rillaboom alone satisfies both requirements.
        goals.excludedSets = Set(catalog.sets.map(\.id)).subtracting([
            "primarina-pivot", "corviknight-pivot", "alomomola-wish", "rillaboom-band"
        ])
        for firstOnly in [true, false] {
            let request = CompletionRequest(team: team, constraints: goals)
            let report = try await CompletionEngine.search(request, catalog: catalog)
            XCTAssertEqual(report.ranked.map(\.second.id), ["rillaboom-band"])
            let pair = try XCTUnwrap(report.ranked.first)
            XCTAssertEqual(pair.first?.id, firstOnly ? "primarina-pivot" : nil)
            try report.apply(pair, currentRequest: request, team: &team, catalog: catalog, firstOnly: firstOnly)
            XCTAssertEqual(team.members.count, firstOnly ? 5 : 6)
        }
        XCTAssertEqual(team.members.last?.set.species, "rillaboom")
    }

    func testHazardStackCreditsExistingSpikesAndRequiresMissingSupport() async throws {
        let catalog = try Catalog.bundled()
        var goals = CompletionConstraints()
        goals.moves = ["spikes", "knockoff"]
        goals.fifth.pinnedSet = "rillaboom-band" // Knock Off
        goals.sixth.pinnedSet = "primarina-pivot"
        let a = try four("core-hazard-stack-a", catalog: catalog)
        let b = try four("core-hazard-stack-b", catalog: catalog)
        let missing = try await CompletionEngine.search(.init(team: a, constraints: goals), catalog: catalog)
        XCTAssertTrue(missing.ranked.isEmpty)
        let existing = CompletionRequest(team: b, constraints: goals)
        let supported = try await CompletionEngine.search(existing, catalog: catalog)
        let preview = try supported.preview(XCTUnwrap(supported.ranked.first))
        XCTAssertEqual(preview.moveProviders["spikes"], [try XCTUnwrap(b.members.first).id])
        XCTAssertEqual(preview.moveProviders["knockoff"], [existing.fifthID])

        goals.sixth.pinnedSet = "gliscor-toxic" // Spikes
        let repaired = CompletionRequest(team: a, constraints: goals)
        let completed = try await CompletionEngine.search(repaired, catalog: catalog)
        let repairedPreview = try completed.preview(XCTUnwrap(completed.ranked.first))
        XCTAssertEqual(repairedPreview.moveProviders["spikes"], [repaired.sixthID])
        XCTAssertEqual(repairedPreview.moveProviders["knockoff"], [repaired.fifthID])
    }
}
