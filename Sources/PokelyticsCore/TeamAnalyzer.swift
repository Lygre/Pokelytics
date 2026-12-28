import Foundation

public enum UtilityRole: String, CaseIterable, Codable, Hashable, Sendable {
    case hazards, hazardRemoval, phasing, screens, teamStatusRemoval

    public var label: String {
        switch self {
        case .hazards: "Entry hazards"
        case .hazardRemoval: "Hazard removal"
        case .phasing: "Phasing"
        case .screens: "Screens"
        case .teamStatusRemoval: "Team status removal"
        }
    }

    // Only equipped moves with a team-level effect are tagged. Rest and Refresh cure their user.
    fileprivate static let supplyingMoves: [String: UtilityRole] = [
        "stealthrock": .hazards, "spikes": .hazards, "toxicspikes": .hazards,
        "stickyweb": .hazards, "stoneaxe": .hazards, "ceaselessedge": .hazards,
        "rapidspin": .hazardRemoval, "defog": .hazardRemoval,
        "mortalspin": .hazardRemoval, "tidyup": .hazardRemoval,
        "roar": .phasing, "whirlwind": .phasing, "dragontail": .phasing, "circlethrow": .phasing,
        "reflect": .screens, "lightscreen": .screens, "auroraveil": .screens,
        "healbell": .teamStatusRemoval, "aromatherapy": .teamStatusRemoval
    ]
}

public struct DefenseEvidence: Equatable, Sendable {
    public let multipliers: [UUID: Double]
    public var weak: Int { multipliers.values.lazy.filter { $0 >= 2 }.count }
    public var fourfold: Int { multipliers.values.lazy.filter { $0 == 4 }.count }
    public var resistant: Int { multipliers.values.lazy.filter { $0 > 0 && $0 < 1 }.count }
    public var immune: Int { multipliers.values.lazy.filter { $0 == 0 }.count }
    public var neutral: Int { multipliers.values.lazy.filter { $0 == 1 }.count }
    public var risk: Int {
        Self.risk(weak: weak, fourfold: fourfold, answers: resistant + immune)
    }
    /// The pair search counts providers before constructing detailed evidence for finalists.
    static func risk(weak: Int, fourfold: Int, answers: Int) -> Int {
        2 * max(0, weak - 1) + fourfold + max(0, min(weak, 2) - answers)
    }
    public func providers(taking multiplier: Double) -> [UUID] {
        multipliers.keys.filter { multipliers[$0] == multiplier }.sorted { $0.uuidString < $1.uuidString }
    }
}

public struct OffenseEvidence: Equatable, Sendable {
    public let moves: [UUID: [String]]
    public let stabMoves: [UUID: [String]]
    public var count: Int { moves.count }
    public var quarterPoints: Int {
        Self.quarterPoints(count: count, hasSTAB: !stabMoves.isEmpty)
    }
    static func quarterPoints(count: Int, hasSTAB: Bool) -> Int {
        (count > 0 ? 4 : 0) + (count > 1 ? 1 : 0) + (hasSTAB ? 1 : 0)
    }
}

/// A small in-memory index for the 18 types or five roles. Bit positions depend
/// only on enum declaration order and are never persisted across revisions.
struct FeatureMask<Feature: CaseIterable & Equatable & Sendable>: Equatable, Sendable where Feature.AllCases == [Feature] {
    private var bits: UInt32 = 0

    init(_ features: some Sequence<Feature>) {
        for feature in features { bits |= Self.bit(for: feature) }
    }

    private static func bit(for feature: Feature) -> UInt32 {
        guard let index = Feature.allCases.firstIndex(of: feature), index < UInt32.bitWidth else {
            preconditionFailure("Feature does not fit the catalog mask")
        }
        return 1 << index
    }

    func contains(_ feature: Feature) -> Bool { bits & Self.bit(for: feature) != 0 }
    mutating func formUnion(_ other: Self) { bits |= other.bits }
}

public struct MemberFeatures: Equatable, Sendable {
    public let name: String
    public let incoming: [PokeType: Double]
    public let coverage: [PokeType: [String]]
    public let stab: [PokeType: [String]]
    public let utility: [UtilityRole: [String]]
    public let missing: [String]
    public let excludedMoves: [String]
    let coverageMask, stabMask: FeatureMask<PokeType>
    let roleMask: FeatureMask<UtilityRole>
}

public struct TeamSnapshot: Equatable, Sendable {
    public let defense: [PokeType: DefenseEvidence]
    public let offense: [PokeType: OffenseEvidence]
    public let roles: [UtilityRole: [UUID: [String]]]
    public let names: [UUID: String]
    /// Unresolved fields make the snapshot partial. In particular, absence of a role is unconfirmed.
    public let missing: [String]
    public let excludedMoves: [String]
}

public enum TeamAnalyzer {
    public static let assumptions = "Uses base typing and equipped ordinary damaging moves against single types. Field effects, conditional abilities, items, Terastallization, fixed damage and variable typing are excluded. Matchups alone cannot predict a safe switch or a knockout."

    public static func compile(_ set: PokemonSet, catalog: Catalog) -> MemberFeatures {
        let species = catalog.effectiveSpecies(for: set)
        let name = set.nickname ?? species?.name ?? set.species
        var missing: [String] = []
        var excluded: [String] = []
        var incoming: [PokeType: Double] = [:]
        var coverage: [PokeType: [String]] = [:]
        var stab: [PokeType: [String]] = [:]
        var roles: [UtilityRole: [String]] = [:]
        if let types = species?.types, !types.isEmpty {
            for attack in PokeType.allCases { incoming[attack] = attack.effectiveness(against: types) }
        } else {
            missing.append("\(name) needs a recognized species and base typing.")
        }
        if set.moves.isEmpty { missing.append("\(name) has no equipped moves.") }
        var seen: Set<String> = []
        for raw in set.moves {
            let id = catalog.resolve(raw)
            guard seen.insert(id).inserted else { continue }
            guard let move = catalog.moves[id] else {
                missing.append("\(name) has an unresolved move (\(raw)).")
                continue
            }
            if let role = UtilityRole.supplyingMoves[id] { roles[role, default: []].append(id) }
            guard move.category != .status else { continue }
            guard move.ordinaryDamage else {
                excluded.append("\(name) · \(move.name)")
                continue
            }
            for target in PokeType.allCases {
                var multiplier = move.type.effectiveness(against: [target])
                if id == "freezedry" && target == .water { multiplier = 2 }
                if id == "flyingpress" { multiplier *= PokeType.flying.effectiveness(against: [target]) }
                if multiplier > 1 {
                    coverage[target, default: []].append(id)
                    if species?.types.contains(move.type) == true { stab[target, default: []].append(id) }
                }
            }
        }
        return MemberFeatures(name: name, incoming: incoming, coverage: coverage, stab: stab,
                              utility: roles, missing: missing, excludedMoves: excluded,
                              coverageMask: FeatureMask(coverage.keys), stabMask: FeatureMask(stab.keys),
                              roleMask: FeatureMask(roles.keys))
    }

    public static func analyze(_ team: Team, catalog: Catalog) -> TeamSnapshot {
        analyze(team.members.map { ($0.id, compile($0.set, catalog: catalog)) })
    }

    /// Identical aggregation for editing and for searches with precompiled set features.
    public static func analyze(_ roster: [(UUID, MemberFeatures)]) -> TeamSnapshot {
        var incoming: [PokeType: [UUID: Double]] = [:], coverage: [PokeType: [UUID: [String]]] = [:]
        var stab: [PokeType: [UUID: [String]]] = [:], utility: [UtilityRole: [UUID: [String]]] = [:]
        var names: [UUID: String] = [:], missing: [String] = [], excluded: [String] = []
        for (id, features) in roster {
            names[id] = features.name
            for (type, value) in features.incoming { incoming[type, default: [:]][id] = value }
            for (type, moves) in features.coverage { coverage[type, default: [:]][id] = moves }
            for (type, moves) in features.stab { stab[type, default: [:]][id] = moves }
            for (role, moves) in features.utility { utility[role, default: [:]][id] = moves }
            missing += features.missing
            excluded += features.excludedMoves
        }
        var defense: [PokeType: DefenseEvidence] = [:], offense: [PokeType: OffenseEvidence] = [:]
        for type in PokeType.allCases {
            defense[type] = DefenseEvidence(multipliers: incoming[type] ?? [:])
            offense[type] = OffenseEvidence(moves: coverage[type] ?? [:], stabMoves: stab[type] ?? [:])
        }
        return TeamSnapshot(defense: defense, offense: offense, roles: utility, names: names,
                            missing: missing.sorted(), excludedMoves: excluded.sorted())
    }
}
