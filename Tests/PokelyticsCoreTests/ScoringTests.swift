import Foundation
import XCTest
@testable import PokelyticsCore

// Fresh scoring-only records. These omit battle-legality fields by design.
private struct ScoringFixture {
    let catalog: Catalog
    let team: Team
    let incoming: Member

    init() {
        let builds: [(String, [PokeType], [String])] = [
            ("Kingambit", [.dark, .steel], ["Kowtow Cleave", "Sucker Punch", "Iron Head", "Swords Dance"]),
            ("Iron Treads", [.ground, .steel], ["Rapid Spin", "Stealth Rock", "Earthquake", "Knock Off"]),
            ("Dragonite", [.dragon, .flying], ["Earthquake", "Extreme Speed", "Dragon Dance", "Ice Spinner"]),
            ("Primarina", [.water, .fairy], ["Moonblast", "Surf", "Flip Turn", "Psychic Noise"]),
            ("Dragapult", [.dragon, .ghost], ["Shadow Ball", "Draco Meteor", "Flamethrower", "U-turn"]),
            ("Clefable", [.fairy], ["Moonblast", "Moonlight", "Stealth Rock", "Thunder Wave"]),
            ("Rillaboom", [.grass], ["Grassy Glide", "Wood Hammer", "Knock Off", "U-turn"])
        ]
        let moveTypes: [(PokeType, MoveCategory, [String])] = [
            (.dark, .physical, ["Kowtow Cleave", "Sucker Punch", "Knock Off"]),
            (.steel, .physical, ["Iron Head"]), (.normal, .status, ["Swords Dance"]),
            (.normal, .physical, ["Rapid Spin", "Extreme Speed"]), (.rock, .status, ["Stealth Rock"]),
            (.ground, .physical, ["Earthquake"]), (.dragon, .status, ["Dragon Dance"]),
            (.ice, .physical, ["Ice Spinner"]), (.fairy, .special, ["Moonblast"]),
            (.water, .special, ["Surf"]), (.water, .physical, ["Flip Turn"]),
            (.psychic, .special, ["Psychic Noise"]), (.ghost, .special, ["Shadow Ball"]),
            (.dragon, .special, ["Draco Meteor"]), (.fire, .special, ["Flamethrower"]),
            (.bug, .physical, ["U-turn"]), (.fairy, .status, ["Moonlight"]),
            (.electric, .status, ["Thunder Wave"]), (.grass, .physical, ["Grassy Glide", "Wood Hammer"])
        ]
        var moves: [String: MoveRecord] = [:]
        for (type, category, names) in moveTypes {
            for name in names {
                let id = Catalog.canonicalID(name)
                moves[id] = MoveRecord(id: id, name: name, type: type, category: category)
            }
        }
        var species: [String: SpeciesRecord] = [:], members: [Member] = []
        for (index, build) in builds.enumerated() {
            let (name, types, names) = build, id = Catalog.canonicalID(name)
            species[id] = SpeciesRecord(id: id, name: name, num: index + 1, types: types)
            let memberID = UUID(uuidString: "11111111-1111-4111-8111-11111111111\(index)")!
            members.append(Member(id: memberID, set: PokemonSet(species: id, moves: names.map(Catalog.canonicalID))))
        }
        self.catalog = Catalog(revision: "scoring-only", species: species, moves: moves)
        self.incoming = members.removeLast()
        self.team = Team(members: members)
    }
}

final class ScoringTests: XCTestCase {
    private let fixture = ScoringFixture()
    private let priority = ScoringProfile(typeWeights: [.ground: 2])

    private func comparison(replacing species: String, profile: ScoringProfile) -> (TeamSnapshot, ScoreBreakdown) {
        var team = fixture.team
        let slot = team.members.firstIndex { $0.set.species == species }!
        let original = TeamAnalyzer.analyze(team, catalog: fixture.catalog)
        team.members[slot] = fixture.incoming
        let after = TeamAnalyzer.analyze(team, catalog: fixture.catalog)
        return (after, TeamScorer.compare(before: original, after: after, profile: profile))
    }

    func testNumericalFixtureEveryComponentAndTradeoff() throws {
        // Ground weakness count then defense, coverage, roles and total, in integer quarter-points.
        let cases = [
            ("dragapult", 2, 12, 0, 0, 12), ("kingambit", 1, 12, -2, 0, 10),
            ("dragonite", 2, 8, 0, 0, 8), ("irontreads", 1, 12, 1, -16, -3),
            ("clefable", 2, -8, 4, 0, -4), ("primarina", 2, -12, 4, 0, -8)
        ]
        let original = TeamAnalyzer.analyze(fixture.team, catalog: fixture.catalog)
        XCTAssertEqual(original.defense[.ground]?.risk, 3)
        var qualifying: [String] = [], keepingRemoval: [String] = []
        for (name, weak, defense, coverage, role, net) in cases {
            let (after, score) = comparison(replacing: name, profile: priority)
            XCTAssertEqual(after.defense[.ground]?.weak, weak, name)
            XCTAssertEqual(score.quarterPoints(for: .defense), defense, name)
            XCTAssertEqual(score.quarterPoints(for: .coverage), coverage, name)
            XCTAssertEqual(score.quarterPoints(for: .role), role, name)
            XCTAssertEqual(score.quarterPoints, net, name)
            if weak < 2 {
                qualifying.append(name)
                if !(after.roles[.hazardRemoval] ?? [:]).isEmpty { keepingRemoval.append(name) }
                XCTAssertEqual(after.defense[.ground]?.risk, 0)
                let ground = try XCTUnwrap(score.contributions.first { $0.metric == .defense && $0.type == .ground })
                XCTAssertEqual(ground.quarterPoints, 24)
                XCTAssertEqual(defense - ground.quarterPoints, -12)
                let (_, balanced) = comparison(replacing: name, profile: ScoringProfile())
                XCTAssertEqual(balanced.quarterPoints, name == "kingambit" ? -2 : -15)
            }
        }
        XCTAssertEqual(qualifying, ["kingambit", "irontreads"])
        XCTAssertEqual(keepingRemoval, ["kingambit"])

        let (_, dragapult) = comparison(replacing: "dragapult", profile: priority)
        XCTAssertTrue(dragapult.warnings.contains("Loses the only super-effective coverage against Bug."))
        let (kingambitAfter, kingambit) = comparison(replacing: "kingambit", profile: priority)
        XCTAssertEqual(kingambitAfter.defense[.ice]?.weak, 3)
        XCTAssertEqual(kingambit.strongestGain?.type, .ground)
        XCTAssertEqual(kingambit.strongestGain?.quarterPoints, 24)
        XCTAssertTrue(kingambit.gains.contains("Ground weaknesses fall from 2 to 1."))
        XCTAssertTrue(kingambit.gains.contains("Gains super-effective coverage against Water."))
        XCTAssertFalse(dragapult.gains.contains("Ground weaknesses fall from 2 to 1."))
        XCTAssertEqual(original.offense[.water]?.count, 0)
        XCTAssertEqual(kingambitAfter.offense[.water]?.moves[fixture.incoming.id], ["grassyglide", "woodhammer"])
        XCTAssertTrue(kingambit.warnings.contains("Loses the only super-effective coverage against Fairy."))
        XCTAssertTrue(kingambit.warnings.contains("Loses backup coverage against Ice."))
        XCTAssertTrue(kingambit.warnings.contains("Loses super-effective STAB against Ice."))
        XCTAssertEqual(kingambitAfter.roles[.hazardRemoval]?.values.first, ["rapidspin"])
        let (treadsAfter, treads) = comparison(replacing: "irontreads", profile: priority)
        XCTAssertEqual(treadsAfter.roles[.hazards]?.values.first, ["stealthrock"])
        XCTAssertTrue(treads.warnings.contains("Loses the last provider of hazard removal."))
        XCTAssertEqual(treads.strongestLoss?.role, .hazardRemoval)
        XCTAssertEqual(treads.strongestLoss?.quarterPoints, -16)
        XCTAssertTrue(treads.warnings.contains("Entry hazards drops from 2 providers to 1."))
    }

    func testAll720RosterOrdersPreserveIdentityAndRanking() {
        let members = fixture.team.members
        let roster = members.map { ($0.id, TeamAnalyzer.compile($0.set, catalog: fixture.catalog)) }
        let incoming = (fixture.incoming.id, TeamAnalyzer.compile(fixture.incoming.set, catalog: fixture.catalog))
        let target = ["dragapult", "kingambit", "dragonite", "irontreads", "clefable", "primarina"]
        let expected = Dictionary(uniqueKeysWithValues: members.map {
            ($0.id, comparison(replacing: $0.set.species, profile: priority).1)
        })
        let original = TeamAnalyzer.analyze(roster)
        var permutations = 0
        func visit(_ indices: [Int], remaining: Set<Int>) {
            if remaining.isEmpty {
                permutations += 1
                let order = indices.map { roster[$0] }, before = TeamAnalyzer.analyze(order)
                XCTAssertEqual(original, before)
                var ranks: [(String, Int)] = []
                for slot in order.indices {
                    var result = order
                    result[slot] = incoming
                    let score = TeamScorer.compare(before: before, after: TeamAnalyzer.analyze(result), profile: priority)
                    XCTAssertEqual(score, expected[order[slot].0])
                    ranks.append((members[indices[slot]].set.species, score.quarterPoints))
                }
                XCTAssertEqual(ranks.sorted { $0.1 > $1.1 }.map { $0.0 }, target)
            } else {
                for index in remaining.sorted() { visit(indices + [index], remaining: remaining.subtracting([index])) }
            }
        }
        visit([], remaining: Set(roster.indices))
        XCTAssertEqual(permutations, 720)
    }

    func testSuggestionNotesRetainIndividualMetricsAndDirections() {
        let (_, score) = comparison(replacing: "kingambit", profile: priority)
        // One proposal can gain and lose against different types in both metrics.
        let expected: [(ScoreMetric, ScoreNote.Direction, String)] = [
            (.defense, .gain, "Ground weaknesses fall from 2 to 1."),
            (.coverage, .gain, "Gains super-effective coverage against Water."),
            (.defense, .loss, "Ice weaknesses increase from 2 to 3."),
            (.coverage, .loss, "Loses super-effective STAB against Ice.")
        ]
        let notes = score.gainNotes + score.warningNotes
        for (metric, direction, text) in expected {
            XCTAssertTrue(notes.contains(ScoreNote(metric: metric, direction: direction, text: text)), text)
        }
        let (_, removal) = comparison(replacing: "irontreads", profile: priority)
        XCTAssertTrue(removal.warningNotes.contains { $0.metric == .role && $0.direction == .loss })
    }

    func testEquippedMoveEditsPreserveMultipleMoveProviderCredit() {
        let before = TeamAnalyzer.analyze(fixture.team, catalog: fixture.catalog)
        XCTAssertEqual(TeamScorer.compare(before: before, after: before).quarterPoints, 0)
        var team = fixture.team
        team.members[0].set.moves.removeAll { $0 == "suckerpunch" }
        let after = TeamAnalyzer.analyze(team, catalog: fixture.catalog)
        XCTAssertEqual(before.offense[.ghost]?.quarterPoints, after.offense[.ghost]?.quarterPoints)
        XCTAssertEqual(after.offense[.ghost]?.moves[team.members[0].id], ["kowtowcleave"])
        team.members[0].set.moves.removeAll { $0 == "ironhead" }
        let edited = TeamAnalyzer.analyze(team, catalog: fixture.catalog)
        XCTAssertEqual(edited.offense[.fairy]?.count, 0)
        XCTAssertEqual(before.offense[.fairy]?.count, 1)
    }

    func testFourfoldSurchargeAndExactDefensiveMultipliers() {
        let member = fixture.team.members[2]
        let snapshot = TeamAnalyzer.analyze(Team(members: [member]), catalog: fixture.catalog)
        XCTAssertEqual(snapshot.defense[.ice]?.multipliers[member.id], 4)
        XCTAssertEqual(snapshot.defense[.ice]?.risk, 2) // One unanswered weak member, plus one fourfold surcharge.
        XCTAssertEqual(snapshot.defense[.grass]?.multipliers[member.id], 0.25)
        XCTAssertEqual(snapshot.defense[.ground]?.immune, 1)
        XCTAssertEqual(snapshot.defense[.normal]?.neutral, 1)
    }

    func testSinglesClericsOnlyReceiveCreditForEntirePartyCures() throws {
        let catalog = try Catalog.bundled()
        // The pinned moves target allyTeam for the first pair and active allies for the second.
        for (move, curesParty) in [("healbell", true), ("aromatherapy", true),
                                   ("junglehealing", false), ("lunarblessing", false)] {
            XCTAssertNotNil(catalog.moves[move], move)
            let member = Member(set: PokemonSet(species: "clefable", moves: [move]))
            let team = Team(members: [member])
            let roles = TeamAnalyzer.analyze(team, catalog: catalog).roles
            XCTAssertEqual(roles[.teamStatusRemoval]?[member.id], curesParty ? [move] : nil, move)
        }
    }

    func testRoleLossAtZeroWeightAndNonOrdinaryMovePolicy() {
        var moves = fixture.catalog.moves
        moves["reflect"] = MoveRecord(id: "reflect", name: "Reflect", type: .psychic, category: .status)
        moves["nightshade"] = MoveRecord(id: "nightshade", name: "Night Shade", type: .ghost,
                                         category: .special, ordinaryDamage: false)
        let catalog = Catalog(revision: "scoring-only", species: fixture.catalog.species, moves: moves)
        var team = Team(members: [Member(set: PokemonSet(species: "kingambit", moves: ["reflect", "nightshade"]))])
        let before = TeamAnalyzer.analyze(team, catalog: catalog)
        team.members[0].set.moves = ["stealthrock", "unknownmove"]
        let after = TeamAnalyzer.analyze(team, catalog: catalog)
        XCTAssertEqual(before.offense[.ghost]?.count, 0)
        XCTAssertEqual(before.excludedMoves.count, 1)
        XCTAssertEqual(after.roles[.hazards]?.values.first, ["stealthrock"])
        XCTAssertEqual(after.offense[.fire]?.count, 0)
        XCTAssertFalse(after.missing.isEmpty)
        team.members[0].set.moves = ["stealthrock"]
        let complete = TeamAnalyzer.analyze(team, catalog: catalog)
        let result = TeamScorer.compare(before: before, after: complete)
        XCTAssertTrue(result.warnings.contains("Loses the last provider of screens."))
        XCTAssertEqual(result.contributions.first { $0.role == .screens }?.quarterPoints, 0)
        XCTAssertEqual(result.lostSoleProviders, 1)
        let reversed = TeamScorer.compare(before: complete, after: before)
        XCTAssertTrue(reversed.gains.contains("Gains screens."))
        XCTAssertNil(reversed.strongestGain)
        XCTAssertTrue(TeamScorer.compare(before: before, after: before).gains.isEmpty)
    }
}
