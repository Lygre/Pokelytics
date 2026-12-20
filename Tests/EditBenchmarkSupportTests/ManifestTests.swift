import XCTest
import PokelyticsCore
@testable import EditBenchmarkSupport

final class ManifestTests: XCTestCase {
    func testStableDigestsAndReplayInputs() throws {
        let c = try Catalog.bundled()
        var team = try Fixtures.faultLine(c)
        team.members[0].set.explicitEVStats = [.hp, .spe, .def]
        team.members[1].set.explicitIVStats = [.spd, .atk]
        let a = team.members[0].id, b = team.members[1].id
        func fixture(_ reverse: Bool, restrict: Bool = false) -> Fixture {
            let modifiers: [UUID: SpeedModifiers] = reverse
                ? [a: .init(stage: 1), b: .init(weather: .rain)] : [b: .init(weather: .rain), a: .init(stage: 1)]
            let opponent = ThreatTarget.set(team.members[3].set)
            let scenario = AnalysisScenario(withAbilities: false, tera: .init(memberID: b, type: .ordinary(.grass)),
                opposingTera: .ordinary(.fire), speed: modifiers, trickRoom: true, opponent: opponent,
                opponentSpeed: .init(paralyzed: true))
            let context = AnalysisContext(scenario: scenario, targets: [opponent], benchmark: 250)
            let request = EditRequest(team: team, goal: .init(metric: .speed(240), desired: 1, memberID: a),
                context: context, constraints: [Fixtures.hazards, Fixtures.removal],
                protected: [a: EditField.all, b: [.move(0), .item]], allowed: [.nature, .move],
                profile: ScoringProfile(typeWeights: [.water: 3], roleWeights: [.hazards: 2]),
                movePool: [b: ["Thunderbolt", "tbolt", "volt switch"]])
            return Fixture(id: "roundtrip", stratum: "test", request: request, catalog: c,
                           templates: restrict ? Fixtures.dance : [:])
        }
        let left = fixture(false), right = fixture(true)
        XCTAssertNotEqual(left.request.id, right.request.id)
        XCTAssertEqual(try StableJSON.normalized(left), try StableJSON.normalized(right))
        XCTAssertNotEqual(try left.candidateBytes(c), try fixture(true, restrict: true).candidateBytes(c))
        let manifest = try Manifest(suite: "compact", seed: .max, maxLeaves: 100, maxCandidates: 100,
                                    catalog: c, fixtures: [left])
        let bytes = try StableJSON.normalized(manifest)
        let decoded = try JSONDecoder().decode(Manifest.self, from: bytes)
        try decoded.validate(c)
        XCTAssertEqual(try StableJSON.normalized(decoded), bytes)
        let subset = try Manifest(replaying: decoded, only: "roundtrip", leaves: "1000")
        XCTAssertEqual(subset.cases[0].fixtureSHA256, decoded.cases[0].fixtureSHA256)
        XCTAssertEqual(subset.maxLeaves, 1000)
        XCTAssertThrowsError(try Manifest(replaying: decoded, only: "missing", leaves: nil))
        var moves = c.moves
        moves.removeValue(forKey: "voltswitch")
        let removed = Catalog(revision: c.revision, species: c.species, moves: moves,
            items: c.items, abilities: c.abilities, natures: c.natures, sets: c.sets,
            learnsets: c.learnsets, aliases: c.aliases, sourceRevision: c.sourceRevision)
        XCTAssertThrowsError(try decoded.validate(removed))
        let r = try XCTUnwrap(decoded.cases.first?.fixture.request)
        XCTAssertEqual(r.context, left.request.context)
        XCTAssertEqual(r.team, team)
        XCTAssertEqual(r.goal, left.request.goal)
        XCTAssertEqual(r.constraints, left.request.constraints)
        XCTAssertEqual(r.profile, left.request.profile)
        XCTAssertEqual(r.protected, left.request.protected)
        XCTAssertEqual(r.movePool[b], ["thunderbolt", "voltswitch"])
        for pair in [("25000", "25001"), ("roundtrip", "changed-id")] {
            let tampered = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: pair.0, with: pair.1)
            let changed = try JSONDecoder().decode(Manifest.self, from: Data(tampered.utf8))
            XCTAssertThrowsError(try changed.validate(c))
        }
    }

    func testSplitMixSHAAndSummaries() throws {
        var draw = SplitMix64(seed: 0)
        XCTAssertEqual(draw.next(), 0xe220a8397b1dcdaf)
        XCTAssertEqual(draw.next(), 0x6e789e6aa1b965f4)
        XCTAssertEqual(try StableJSON.sha256(Data("abc".utf8)),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(Timing.percentiles([]), ["0", "", ""])
        XCTAssertEqual(Timing.percentiles((1...100).map(Double.init)), ["100", "50.0000", "95.0000"])
        XCTAssertEqual(Summary.paired([1, -1], sampled: false), ["2", "0.000000", "", ""])
        XCTAssertEqual(Summary.paired([1, -1], sampled: true), ["2", "0.000000", "-1.960000", "1.960000"])
    }
}
