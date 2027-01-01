import Foundation

public enum Stat: String, CaseIterable, Codable, Sendable {
    case hp, atk, def, spa, spd, spe
}

public struct Stats: Codable, Equatable, Hashable, Sendable {
    public var hp, atk, def, spa, spd, spe: Int
    public init(hp: Int = 0, atk: Int = 0, def: Int = 0, spa: Int = 0, spd: Int = 0, spe: Int = 0) {
        self.hp = hp; self.atk = atk; self.def = def
        self.spa = spa; self.spd = spd; self.spe = spe
    }
    public static let zero = Stats()
    public static let perfect = Stats(hp: 31, atk: 31, def: 31, spa: 31, spd: 31, spe: 31)
    public subscript(_ stat: Stat) -> Int {
        get {
            switch stat {
            case .hp: hp
            case .atk: atk
            case .def: def
            case .spa: spa
            case .spd: spd
            case .spe: spe
            }
        }
        set {
            switch stat {
            case .hp: hp = newValue
            case .atk: atk = newValue
            case .def: def = newValue
            case .spa: spa = newValue
            case .spd: spd = newValue
            case .spe: spe = newValue
            }
        }
    }
    public var total: Int { Stat.allCases.reduce(0) { $0 + self[$1] } }
}

public enum PokeType: String, CaseIterable, Codable, Hashable, Sendable {
    case normal, fire, water, electric, grass, ice, fighting, poison, ground
    case flying, psychic, bug, rock, ghost, dragon, dark, steel, fairy

    public func effectiveness(against types: [PokeType]) -> Double {
        types.reduce(1) { $0 * effectiveness(against: $1) }
    }
    public func effectiveness(against type: PokeType) -> Double {
        let (strong, resisted, immune) = matchups
        if immune.contains(type) { return 0 }
        if strong.contains(type) { return 2 }
        return resisted.contains(type) ? 0.5 : 1
    }
    private var matchups: ([PokeType], [PokeType], [PokeType]) {
        switch self {
        case .normal: ([], [.rock,.steel], [.ghost])
        case .fire: ([.grass,.ice,.bug,.steel], [.fire,.water,.rock,.dragon], [])
        case .water: ([.fire,.ground,.rock], [.water,.grass,.dragon], [])
        case .electric: ([.water,.flying], [.electric,.grass,.dragon], [.ground])
        case .grass: ([.water,.ground,.rock], [.fire,.grass,.poison,.flying,.bug,.dragon,.steel], [])
        case .ice: ([.grass,.ground,.flying,.dragon], [.fire,.water,.ice,.steel], [])
        case .fighting: ([.normal,.ice,.rock,.dark,.steel], [.poison,.flying,.psychic,.bug,.fairy], [.ghost])
        case .poison: ([.grass,.fairy], [.poison,.ground,.rock,.ghost], [.steel])
        case .ground: ([.fire,.electric,.poison,.rock,.steel], [.grass,.bug], [.flying])
        case .flying: ([.grass,.fighting,.bug], [.electric,.rock,.steel], [])
        case .psychic: ([.fighting,.poison], [.psychic,.steel], [.dark])
        case .bug: ([.grass,.psychic,.dark], [.fire,.fighting,.poison,.flying,.ghost,.steel,.fairy], [])
        case .rock: ([.fire,.ice,.flying,.bug], [.fighting,.ground,.steel], [])
        case .ghost: ([.psychic,.ghost], [.dark], [.normal])
        case .dragon: ([.dragon], [.steel], [.fairy])
        case .dark: ([.psychic,.ghost], [.fighting,.dark,.fairy], [])
        case .steel: ([.ice,.rock,.fairy], [.fire,.water,.electric,.steel], [])
        case .fairy: ([.fighting,.dragon,.dark], [.fire,.poison,.steel], [])
        }
    }
}

public struct PokemonSet: Codable, Hashable, Sendable {
    public var species: String
    public var nickname, gender: String?
    public var level: Int
    public var item, ability, nature: String?
    public var evs, ivs: Stats
    public var teraType: PokeType?
    public var moves: [String]
    public var shiny: Bool?
    public var happiness: Int?
    public var pokeball: String?
    public var explicitEVStats, explicitIVStats: Set<Stat>?
    public var explicitLevel, stellarTera: Bool?
    public var extraLines: [String]
    public init(species: String, nickname: String? = nil, gender: String? = nil, level: Int = 100,
                item: String? = nil, ability: String? = nil, nature: String? = nil, evs: Stats = .zero,
                ivs: Stats = .perfect, teraType: PokeType? = nil, moves: [String] = [], shiny: Bool? = nil,
                happiness: Int? = nil, pokeball: String? = nil, extraLines: [String] = []) {
        self.species = species; self.nickname = nickname; self.gender = gender; self.level = level
        self.item = item; self.ability = ability; self.nature = nature; self.evs = evs; self.ivs = ivs
        self.teraType = teraType; self.moves = moves; self.shiny = shiny; self.happiness = happiness
        self.pokeball = pokeball; self.extraLines = extraLines
    }
}

public struct Member: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var set: PokemonSet
    public var locked: Bool
    public init(id: UUID = UUID(), set: PokemonSet, locked: Bool = false) {
        self.id = id; self.set = set; self.locked = locked
    }
}

public struct Team: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name, formatID, catalogRevision: String
    public var editRevision: Int
    public var members: [Member]
    public var matchupTests: [MatchupTest]
    public var matchupSuites: [MatchupSuite]

    public var allMatchupTests: [MatchupTest] {
        matchupTests + matchupSuites.flatMap(\.tests)
    }

    public init(id: UUID = UUID(), name: String = "Untitled team", formatID: String = "gen9ou",
                catalogRevision: String = "", editRevision: Int = 0, members: [Member] = [],
                matchupTests: [MatchupTest] = [], matchupSuites: [MatchupSuite] = []) {
        self.id = id; self.name = name; self.formatID = formatID
        self.catalogRevision = catalogRevision; self.editRevision = editRevision; self.members = members
        self.matchupTests = matchupTests
        self.matchupSuites = matchupSuites
    }

    // Earlier saves, unfinished drafts and queued sync records predate matchup tests.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        formatID = try values.decode(String.self, forKey: .formatID)
        catalogRevision = try values.decode(String.self, forKey: .catalogRevision)
        editRevision = try values.decode(Int.self, forKey: .editRevision)
        members = try values.decode([Member].self, forKey: .members)
        matchupTests = try values.decodeIfPresent([MatchupTest].self, forKey: .matchupTests) ?? []
        matchupSuites = try values.decodeIfPresent([MatchupSuite].self, forKey: .matchupSuites) ?? []
    }
}
