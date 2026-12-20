import Foundation
import PokelyticsCore

extension Fixtures {
    /// Draw without looking at either search. Each row has a distinct sampled
    /// base roster, including across strata and regardless of member order.
    /// Conditioning on available moves creates finite test workloads, not an
    /// estimate of the distribution of requests made by players.
    static func generated(_ catalog: Catalog, seed: UInt64, cases: Int) throws -> [Fixture] {
        let builds = catalog.sets.filter(\.validated).sorted { $0.id < $1.id }
        guard cases >= 0, builds.count >= 3 else { throw BenchmarkError("Invalid sample size or catalog") }
        let speedBuilds = builds.filter { start in
            builds.contains { other in
                other.set.species == start.set.species && other.set.evs.spe - start.set.evs.spe >= 100
            }
        }
        let strata = ["wide-single", "wide-pair", "trio", "roles", "speed"]
        var rng = SplitMix64(seed: seed)
        var seen = Set<[String]>()
        var fixtures = [Fixture]()
        for index in 0..<cases {
            let broad = (index + 1).isMultiple(of: 120)
            let kind = broad ? "broad" : strata[index % strata.count]
            let holdout = broad ? ((index + 1) / 120).isMultiple(of: 2) : (index / strata.count) % 5 == 2
            let size = kind == "trio" || broad ? 3 : 2
            let active = kind == "wide-single" || kind == "roles" || kind == "speed" ? 1 : size
            for _ in 0..<1_000 {
                let first = kind == "speed" ? speedBuilds : builds
                guard !first.isEmpty else { throw BenchmarkError("Missing paired Speed templates") }
                var records = [first[rng.index(first.count)]]
                for _ in 1..<size { records.append(builds[rng.index(builds.count)]) }
                let rosterKey = records.map(\.id).sorted()
                guard !seen.contains(rosterKey) else { continue }
                // Put the wider pools first in the engine's species order.
                if kind == "trio" { records.sort { $0.set.species < $1.set.species } }
                var team = roster(records.map(\.set), catalog, sample: index + 1)
                for i in active..<size { team.members[i].locked = true }
                guard TeamValidator.issues(team, catalog: catalog).allSatisfy({ $0.severity == .warning }) else { continue }
                let request: EditRequest?
                switch kind {
                case "roles": request = roleRequest(team, catalog, rng: &rng)
                case "speed": request = speedRequest(team, catalog, rng: &rng)
                default:
                    let widths: [Int]
                    switch kind {
                    case "wide-single": widths = [13 + rng.index(17)]
                    case "wide-pair": widths = [13 + rng.index(6), 3 + rng.index(4)]
                    case "trio": widths = [9 + rng.index(6), 9 + rng.index(6), 1 + rng.index(2)]
                    default: widths = [48, 48, 48]
                    }
                    request = coverageRequest(team, catalog, widths: widths, broad: broad, rng: &rng)
                }
                guard let request else { continue }
                seen.insert(rosterKey)
                fixtures.append(Fixture(id: "generated-\(index + 1)", stratum: kind,
                    split: holdout ? "holdout" : "train", request: request, catalog: catalog))
                break
            }
            guard fixtures.count == index + 1 else { throw BenchmarkError("Exhausted \(kind) sampling at \(index + 1)") }
        }
        return fixtures
    }

    private static func available(_ set: PokemonSet, _ catalog: Catalog) -> [String] {
        let species = catalog.effectiveSpecies(for: set)?.id ?? ""
        return (catalog.learnsets[species] ?? []).subtracting(set.moves.map(catalog.resolve))
            .filter { catalog.moves[$0]?.eligible == true }.sorted()
    }

    /// Select a mono-type target all active members currently lack. Sample a
    /// mixture of ordinary super-effective attacks and other permitted moves.
    /// The broad stratum asks for one additional attacker over much wider pools.
    private static func coverageRequest(_ team: Team, _ catalog: Catalog, widths: [Int], broad: Bool,
                                        rng: inout SplitMix64) -> EditRequest? {
        let members = team.members.prefix(widths.count)
        let alternatives = members.map { available($0.set, catalog) }
        guard zip(members, widths).allSatisfy({ $0.set.moves.count == 4 && $1 > 0 }),
              zip(alternatives, widths).allSatisfy({ $0.count >= $1 }) else { return nil }
        var types = PokeType.allCases.sorted { $0.rawValue < $1.rawValue }
        rng.shuffle(&types)
        for type in types {
            func hits(_ id: String) -> Bool {
                guard let move = catalog.moves[catalog.resolve(id)] else { return false }
                return move.category != .status && move.ordinaryDamage && move.type.effectiveness(against: type) > 1
            }
            guard !members.contains(where: { $0.set.moves.contains(where: hits) }) else { continue }
            let answers = alternatives.map { $0.filter(hits) }
            guard answers.allSatisfy({ !$0.isEmpty }) else { continue }
            var pools = [UUID: Set<String>]()
            for i in members.indices {
                var good = answers[i]
                rng.shuffle(&good)
                let minimum = min(good.count, widths[i], broad ? 8 : 2 + rng.index(6))
                let chosen = Set(good.prefix(minimum))
                var remaining = alternatives[i].filter { !chosen.contains($0) }
                rng.shuffle(&remaining)
                pools[members[i].id] = chosen.union(remaining.prefix(widths[i] - chosen.count))
            }
            let target = ThreatTarget.types([type])
            let goal = EditGoal(metric: .attackers(target), desired: broad ? 1 : members.count,
                                memberID: members.count == 1 ? members[0].id : nil)
            let request = EditRequest(team: team, goal: goal,
                protected: pools.mapValues { _ in EditField.all.subtracting([.move(3)]) }, allowed: [.move],
                profile: ScoringProfile(typeWeights: [type: 1 + rng.index(4)]), movePool: pools)
            let initial = TeamReport.make(team: team, context: request.context, catalog: catalog)
            if goal.count(in: initial) == 0 { return request }
        }
        return nil
    }

    /// Draw two or three missing roles and provider moves. Other team members
    /// are locked and objectives refer to the same selected member.
    private static func roleRequest(_ team: Team, _ catalog: Catalog, rng: inout SplitMix64) -> EditRequest? {
        let member = team.members[0]
        guard member.set.moves.count == 4 else { return nil }
        let present = RoleEvidence.collect(set: member.set, catalog: catalog)
        var providers = [TeamRole: [String]]()
        for move in available(member.set, catalog) {
            var set = member.set
            set.moves = [move]
            let roles = RoleEvidence.collect(set: set, catalog: catalog).keys.filter { present[$0] == nil }
            if roles.count == 1, let role = roles.first { providers[role, default: []].append(move) }
        }
        let count = 2 + rng.index(2)
        var roles = providers.keys.sorted { $0.rawValue < $1.rawValue }
        guard roles.count >= count else { return nil }
        rng.shuffle(&roles)
        let goals = roles.prefix(count).map { EditGoal(metric: .role($0), desired: 1, memberID: member.id) }
        var pool = Set<String>()
        for role in roles.prefix(count) {
            guard var values = providers[role] else { return nil }
            rng.shuffle(&values)
            pool.formUnion(values.prefix(1 + rng.index(2)))
        }
        let slots = count + rng.index(5 - count)
        var fields = (0..<4).map(EditField.move)
        rng.shuffle(&fields)
        return EditRequest(team: team, goal: goals[0], constraints: Array(goals.dropFirst()),
            protected: [member.id: EditField.all.subtracting(fields.prefix(slots))],
            allowed: [.move], profile: ScoringProfile(roleWeights: [.hazards: 1 + rng.index(5)]),
            movePool: [member.id: pool])
    }

    /// The threshold comes from a faster validated spread with Jolly and
    /// Scarf. Include strict ties and leave the fourth move editable to put
    /// pressure on the frontier of two-field products.
    private static func speedRequest(_ team: Team, _ catalog: Catalog, rng: inout SplitMix64) -> EditRequest? {
        let member = team.members[0]
        let alternatives = catalog.sets.filter {
            $0.validated && $0.set.species == member.set.species && $0.set.evs.spe - member.set.evs.spe >= 100
        }.sorted { $0.id < $1.id }
        guard !alternatives.isEmpty else { return nil }
        var fast = member.set
        fast.evs = alternatives[rng.index(alternatives.count)].set.evs
        fast.item = "choicescarf"
        fast.nature = "jolly"
        guard let benchmark = SpeedAnalyzer.line(set: fast, catalog: catalog).effective else { return nil }
        var pool = available(member.set, catalog)
        rng.shuffle(&pool)
        let goal = EditGoal(metric: .speed(benchmark - rng.index(18)), desired: 1, memberID: member.id)
        return EditRequest(team: team, goal: goal,
            protected: [member.id: EditField.all.subtracting([.move(3), .item, .nature, .evs])],
            movePool: [member.id: Set(pool.prefix(1 + rng.index(3)))])
    }
}
