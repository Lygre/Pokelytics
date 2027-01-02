import Foundation
import PokelyticsCore

/// Independent integer oracle. No search, shortlist, production scoring helpers, frontier
/// or team deduplication. A leaf represents an unordered, distinct-Dex combination.
struct Goal {
    var moves: [String] = []
    var resist: [PokeType] = []
    var partners: Set<String> = []   // one of these newly added builds
    var distinct = false
    var sixth = false                // only applies to resist
    init() {}
    init(_ row: Fixture, native: Bool = false) {
        moves = native ? row.finishMoves : row.moves
        resist = row.resist.map { PokeType(rawValue: $0.lowercased())! }
        if let support = row.support { partners = [support] }
        sixth = native && !resist.isEmpty
    }
    var needs: Int {
        (1 << moves.count) - 1 | (resist.isEmpty ? 0 : 4) | (partners.isEmpty ? 0 : 8)
    }
    func adaptive() -> AdaptiveGoals {
        precondition(partners.count <= 1)
        var g = AdaptiveGoals()
        g.completion.moves = moves
        g.completion.differentProviders = distinct
        g.completion.sixth.resist = Set(resist)
        g.requiredBuilds = partners
        return g
    }
    func accepts(_ sets: [PokemonSet], additions: [String], catalog: Catalog) -> Bool {
        let providers = moves.map { move in sets.indices.filter { sets[$0].moves.contains(move) } }
        if providers.contains(where: \.isEmpty) { return false }
        if distinct && Set(providers.flatMap { $0 }).count < 2 { return false }
        if !partners.isEmpty && partners.isDisjoint(with: additions) { return false }
        if resist.isEmpty { return true }
        return sets.suffix(sixth ? 1 : additions.count).contains { set in
            let types = catalog.effectiveSpecies(for: set)!.types
            return resist.allSatisfy { $0.effectiveness(against: types) < 1 }
        }
    }
}

private struct Features {
    var weak = 0, answer = 0, coverage = 0, stab = 0, four = 0, roles = 0
    var grants = 0, number = 0
    init(_ s: PokemonSet, added: String?, goal: Goal, catalog c: Catalog) {
        let record = c.effectiveSpecies(for: s)!
        number = record.num
        let types = record.types
        let moves = Set(s.moves)
        for (i, m) in goal.moves.enumerated() where moves.contains(m) { grants |= 1 << i }
        if let id = added {
            if !goal.resist.isEmpty && goal.resist.allSatisfy({ $0.effectiveness(against: types) < 1 }) { grants |= 4 }
            if goal.partners.contains(id) { grants |= 8 }
        }
        if !moves.isDisjoint(with: ["spikes","toxicspikes","stealthrock","stickyweb","stoneaxe","ceaselessedge"]) { roles |= 1 }
        if !moves.isDisjoint(with: ["defog","rapidspin","mortalspin","tidyup"]) { roles |= 2 }
        for (i, t) in PokeType.allCases.enumerated() {
            let bit = 1 << i, damage = t.effectiveness(against: types)
            if damage >= 2 { weak |= bit }
            if damage == 4 { four += 1 }
            if damage < 1 { answer |= bit }
            for id in moves {
                guard let m = c.moves[id], m.ordinaryDamage, m.category != .status else { continue }
                var multiplier = m.type.effectiveness(against: t)
                if id == "freezedry" && t == .water { multiplier = 2 }
                if id == "flyingpress" { multiplier *= PokeType.flying.effectiveness(against: t) }
                if multiplier > 1 {
                    coverage |= bit
                    if types.contains(m.type) { stab |= bit }
                }
            }
        }
    }
}

private struct Counts {
    var w = 0, w2 = 0, a = 0, a2 = 0, hits = 0, hits2 = 0, stab = 0, extra = 0, roles = 0
    var provided = 0, moveUsers = 0, resistUsers = 0
    @inline(__always) mutating func add(_ f: Features) {
        // Each weakness after the first incurs 2 risk. Keep the two answer thresholds separately.
        extra += 2 * (w & f.weak).nonzeroBitCount + f.four
        w2 |= w & f.weak
        w |= f.weak
        a2 |= a & f.answer
        a |= f.answer
        hits2 |= hits & f.coverage
        hits |= f.coverage
        stab |= f.stab
        roles |= f.roles
        provided |= f.grants
        if f.grants & 3 != 0 { moveUsers += 1 }
        if f.grants & 4 != 0 { resistUsers += 1 }
    }
    @inline(__always) func value(_ typesOnly: Bool) -> Int {
        let risk = extra + (w & ~a).nonzeroBitCount + (w2 & ~a2).nonzeroBitCount
        if typesOnly { return -4 * risk }
        return -4 * risk + 4 * hits.nonzeroBitCount + hits2.nonzeroBitCount + stab.nonzeroBitCount
            + (roles & 1) * 12 + (roles & 2) * 8
    }
}

struct Exact {
    var ids: [String]
    var unrestricted = 0, feasible = 0
    var best: Int?
    var winners = [[String]]()
    var immediate = [String: Int]()
    var after = [String: Int]()
    var example = [String: [String]]()
    var providers = [String: [String]]()
    var maxima: [String] { ids.filter { immediate[$0] == immediate.values.max() } }
    func loss(_ id: String) -> Int? { after[id].map { best! - $0 } }
    var summary: JSON {
        ["candidateCount": ids.count, "unrestrictedCount": unrestricted, "feasibleCount": feasible,
         "bestGainQ": nullable(best), "tiedAdditions": winners]
    }
    var detailed: JSON {
        var out = summary
        out["remainingProviders"] = providers
        out["nextPicks"] = ids.map { id -> JSON in
            ["id": id, "immediateQ": immediate[id]!, "bestAfterQ": nullable(after[id]), "regretQ": nullable(loss(id))]
        }
        return out
    }
}

/// Prefix members, including earlier committed additions, are fixed. Gains always
/// use the original root. A resistance slot is satisfiable iff it has an available
/// provider. Forcing that provider earlier is legal only if another can take sixth.
func exhaust(_ root: Team, goal: Goal, catalog: Catalog, choices: [CatalogSet],
             committed: [CatalogSet] = [], tier: RecommendationEvidence = .complete) -> Exact {
    let n = 6 - root.members.count - committed.count
    precondition((0...5).contains(n) && goal.moves.count <= 2 && tier != .starter)
    let typesOnly = tier == .typesOnly
    var start = Counts(), used = Set<Int>()
    for member in root.members {
        let f = Features(member.set, added: nil, goal: goal, catalog: catalog)
        precondition(used.insert(f.number).inserted)
        start.add(f)
    }
    let origin = start.value(typesOnly)
    for (i, build) in committed.enumerated() {
        var f = Features(build.set, added: build.id, goal: goal, catalog: catalog)
        if goal.sixth && root.members.count + i < 5 { f.grants &= ~4 }
        precondition(used.insert(f.number).inserted)
        start.add(f)
    }
    let possible = choices.filter { !used.contains(catalog.effectiveSpecies(for: $0.set)!.num) }
        .sorted { $0.id < $1.id }
    let ids = possible.map(\.id)
    let info = possible.map { Features($0.set, added: $0.id, goal: goal, catalog: catalog) }
    var out = Exact(ids: ids)
    for i in ids.indices {
        var plus = start
        plus.add(info[i])
        out.immediate[ids[i]] = plus.value(typesOnly) - origin
    }
    func supplying(_ mask: Int) -> [String] { ids.indices.filter { info[$0].grants & mask != 0 }.map { ids[$0] } }
    for (i, move) in goal.moves.enumerated() where start.provided & (1 << i) == 0 {
        out.providers[move] = supplying(1 << i)
    }
    if !goal.resist.isEmpty {
        out.providers["same-new-member:" + goal.resist.map { $0.rawValue.capitalized }.joined(separator: "+")] = supplying(4)
    }
    if !goal.partners.isEmpty { out.providers["pin:" + goal.partners.sorted().joined(separator: "|")] = supplying(8) }
    let required = goal.needs
    var best = Int.min, feasible = 0, unrestricted = 0
    var bestFor = Array(repeating: Int.min, count: ids.count)
    typealias Path = SIMD8<Int32>
    var examples = Array(repeating: Path.zero, count: ids.count)
    var ties = [Path]()
    func visit(_ from: Int, _ depth: Int, _ counts: Counts, _ path: Path, _ numbers: Path) {
        if depth == n {
            unrestricted += 1
            guard counts.provided & required == required, !goal.distinct || counts.moveUsers >= 2 else { return }
            feasible += 1
            let q = counts.value(typesOnly) - origin
            if q >= best {
                if q > best { ties.removeAll(keepingCapacity: true); best = q }
                ties.append(path)
            }
            for k in 0..<n {
                let index = Int(path[k])
                if goal.sixth && n > 1 && counts.resistUsers == 1 && info[index].grants & 4 != 0 { continue }
                if q > bestFor[index] { bestFor[index] = q; examples[index] = path }
            }
            return
        }
        let end = info.count - n + depth
        if from > end { return }
        for i in from...end {
            let f = info[i], num = Int32(f.number)
            if any(numbers .== Path(repeating: num)) { continue }
            var next = counts, p = path, nums = numbers
            next.add(f)
            p[depth] = Int32(i)
            nums[depth] = num
            visit(i + 1, depth + 1, next, p, nums)
        }
    }
    visit(0, 0, start, .zero, .zero)
    func decode(_ path: Path) -> [String] { (0..<n).map { ids[Int(path[$0])] } }
    out.feasible = feasible
    out.unrestricted = unrestricted
    out.best = best == Int.min ? nil : best
    out.winners = ties.map(decode)
    for i in ids.indices where bestFor[i] != Int.min {
        out.after[ids[i]] = bestFor[i]
        out.example[ids[i]] = decode(examples[i])
    }
    return out
}
