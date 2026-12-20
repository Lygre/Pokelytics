import Foundation
import PokelyticsCore

struct BenchmarkError: Error, CustomStringConvertible, LocalizedError {
    let description: String
    var errorDescription: String? { description }
    init(_ description: String) { self.description = description }
}

/// SplitMix64 uses wrapping UInt64 arithmetic. Reject the short interval at
/// the bottom before reducing modulo n. Callers sample sorted, stable arrays.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }

    mutating func index(_ upperBound: Int) -> Int {
        precondition(upperBound > 0)
        let n = UInt64(upperBound), threshold = (0 &- n) % n
        var value = next()
        while value < threshold { value = next() }
        return Int(value % n)
    }

    mutating func shuffle<T>(_ values: inout [T]) {
        for i in values.indices.reversed() where i > 0 { values.swapAt(i, index(i + 1)) }
    }
}

private enum Intent: Codable, Sendable {
    case attackers(ThreatTarget), resistance(PokeType), weakness(PokeType), role(TeamRole), speed(Int)

    init(_ metric: AnalysisIntent) {
        switch metric {
        case .attackers(let target): self = .attackers(target)
        case .resistance(let type): self = .resistance(type)
        case .weakness(let type): self = .weakness(type)
        case .role(let role): self = .role(role)
        case .speed(let value): self = .speed(value)
        }
    }

    var metric: AnalysisIntent {
        switch self {
        case .attackers(let target): .attackers(target)
        case .resistance(let type): .resistance(type)
        case .weakness(let type): .weakness(type)
        case .role(let role): .role(role)
        case .speed(let value): .speed(value)
        }
    }
}

private struct Goal: Codable, Sendable {
    let metric: Intent
    let desired: Int
    let memberID: UUID?
    init(_ goal: EditGoal) {
        metric = Intent(goal.metric)
        desired = goal.desired
        memberID = goal.memberID
    }
    var goal: EditGoal { EditGoal(metric: metric.metric, desired: desired, memberID: memberID) }
}

/// No transient EditRequest.id. UUID-keyed maps use strings so the JSON
/// encoder doesn't turn them into unordered arrays of alternating keys/values.
private struct Inputs: Codable, Sendable {
    let version, depth: Int
    let id, stratum, split: String
    let team: Team
    let goal: Goal
    let constraints: [Goal]
    let context: AnalysisContext
    let allowed: [String]
    let protected: [String: [Int]]
    let movePool: [String: [String]]
    let typeWeights, roleWeights: [String: Int]
    let templates: [String: [String]]
    let cartesian: [String: [PokemonSet]]?

    func restore() throws -> EditRequest {
        func decode<K: Hashable, V>(_ map: [String: V], _ parse: (String) -> K?) throws -> [K: V] {
            var out = [K: V]()
            for (key, value) in map {
                guard let k = parse(key), out.updateValue(value, forKey: k) == nil else {
                    throw BenchmarkError("Invalid or duplicate key \(key)")
                }
            }
            return out
        }
        let fields = EditField.all.sorted { $0.index < $1.index }
        let kinds = allowed.compactMap(EditKind.init(rawValue:))
        guard version == 1, (3...4).contains(depth), kinds.count == allowed.count,
              protected.values.joined().allSatisfy(fields.indices.contains),
              (Array(typeWeights.values) + Array(roleWeights.values)).allSatisfy({ (-1_000_000...1_000_000).contains($0) })
        else { throw BenchmarkError("Invalid fixture inputs for \(id)") }
        let protections = try decode(protected, UUID.init(uuidString:)).mapValues { Set($0.map { fields[$0] }) }
        let profile = try ScoringProfile(typeWeights: decode(typeWeights, PokeType.init(rawValue:)),
                                         roleWeights: decode(roleWeights, UtilityRole.init(rawValue:)))
        let restored = try EditRequest(team: team, goal: goal.goal, context: context, constraints: constraints.map(\.goal),
            protected: protections, allowed: Set(kinds), profile: profile,
            movePool: decode(movePool, UUID.init(uuidString:)).mapValues(Set.init))
        guard restored.context == context else { throw BenchmarkError("Noncanonical request context for \(id)") }
        return restored
    }
}

struct Fixture: Codable, Sendable {
    private let inputs: Inputs
    let request: EditRequest
    let explicit: [UUID: [PokemonSet]]?
    var id: String { inputs.id }
    var stratum: String { inputs.stratum }
    var split: String { inputs.split }
    var depth: Int { inputs.depth }

    init(id: String, stratum: String, split: String = "stress", request: EditRequest, catalog: Catalog,
         templates: [String: [String]] = [:], explicit: [UUID: [PokemonSet]]? = nil, depth: Int = 3) {
        func strings<T>(_ map: [UUID: T]) -> [String: T] {
            Dictionary(uniqueKeysWithValues: map.map { ($0.key.uuidString, $0.value) })
        }
        self.request = request
        self.explicit = explicit
        inputs = Inputs(version: 1, depth: depth, id: id, stratum: stratum, split: split,
            team: request.team, goal: Goal(request.goal), constraints: request.constraints.map(Goal.init),
            context: request.context, allowed: request.allowed.map(\.rawValue).sorted(),
            protected: strings(request.protected.mapValues { $0.map(\.index).sorted() }),
            movePool: strings(request.movePool.mapValues { Set($0.map(catalog.resolve)).sorted() }),
            typeWeights: Dictionary(uniqueKeysWithValues: request.profile.typeWeights.map { ($0.key.rawValue, $0.value) }),
            roleWeights: Dictionary(uniqueKeysWithValues: request.profile.roleWeights.map { ($0.key.rawValue, $0.value) }),
            templates: templates.mapValues { $0.sorted() }, cartesian: explicit.map(strings))
    }

    init(from decoder: Decoder) throws {
        inputs = try Inputs(from: decoder)
        request = try inputs.restore()
        if let rows = inputs.cartesian {
            var sets = [UUID: [PokemonSet]]()
            for (key, values) in rows {
                guard let uuid = UUID(uuidString: key), sets.updateValue(values, forKey: uuid) == nil else {
                    throw BenchmarkError("Invalid Cartesian member \(key)")
                }
            }
            explicit = sets
        } else { explicit = nil }
    }

    func encode(to encoder: Encoder) throws { try inputs.encode(to: encoder) }

    func catalog(_ base: Catalog) -> Catalog {
        if inputs.templates.isEmpty { return base }
        let selected = base.sets.filter { entry in
            let species = base.effectiveSpecies(for: entry.set)?.id ?? entry.set.species
            return inputs.templates[species]?.contains(entry.id) ?? true
        }
        return Catalog(revision: base.revision, species: base.species, moves: base.moves, items: base.items,
            abilities: base.abilities, natures: base.natures, sets: selected, learnsets: base.learnsets,
            aliases: base.aliases, complete: base.complete, sourceRevision: base.sourceRevision)
    }

    /// A restricted catalog retains its parent's revision. Fingerprint the
    /// effective records in addition to the explicit restrictions and revision.
    func candidateBytes(_ base: Catalog) throws -> Data {
        struct Candidates: Encodable {
            let revision: String
            let templates: [CatalogSet]
            let learnsets: [String: [String]]
            let moves: [String: MoveRecord]
            let natures: [String: NatureRecord]
            let species: [String: SpeciesRecord]
            let aliases: [String: String]
            let items, abilities: [String: EffectRecord]
            let fixture: Inputs
        }
        let c = catalog(base)
        let species = Set(request.team.members.compactMap { c.effectiveSpecies(for: $0.set)?.id })
        let sets = c.sets.filter { $0.validated && species.contains(c.effectiveSpecies(for: $0.set)?.id ?? "") }
        let learnsets = c.learnsets.filter { species.contains($0.key) }.mapValues { $0.sorted() }
        let moves = Set(learnsets.values.joined())
        let records = c.species.filter { species.contains($0.key) }
        let abilities = Set(records.values.flatMap(\.abilities))
        let items = Set((sets.map(\.set) + request.team.members.map(\.set)).compactMap { $0.item.map(c.resolve) } + ["choicescarf"])
        let ids = moves.union(abilities).union(items).union(species).union(c.natures.keys)
        let rows = Candidates(revision: c.revision, templates: sets.sorted { $0.id < $1.id },
            learnsets: learnsets, moves: c.moves.filter { moves.contains($0.key) }, natures: c.natures, species: records,
            aliases: c.aliases.filter { ids.contains($0.value) }, items: c.items.filter { items.contains($0.key) },
            abilities: c.abilities.filter { abilities.contains($0.key) },
            fixture: inputs)
        return try StableJSON.normalized(rows)
    }
}
