import Foundation

public struct AttackInput: Hashable, Sendable {
    let type: PokeType?
    let move, ability: String?
    let types: [PokeType]
    let tera: TeraKind?

    public init(type: PokeType, ability: String? = nil) {
        self.type = type
        self.ability = ability
        move = nil
        types = []
        tera = nil
    }

    public init(move: String, ability: String? = nil, types: [PokeType] = [], tera: TeraKind? = nil) {
        self.tera = tera
        self.move = move
        self.ability = ability
        self.types = types
        type = nil
    }
}

public struct DefenderInput: Hashable, Sendable {
    public let types: [PokeType]
    public let ability: String?
    public init(types: [PokeType], ability: String? = nil) {
        self.types = types
        self.ability = ability
    }
}

public struct HitEvidence: Hashable, Sendable {
    /// nil means unmodeled. Zero always means an actual immunity.
    public let base, effective: Double?
    public let components: [PokeType: Double]
    public let ability, bypass: String?
    public let stab: Double?
    public let stabSource: String?
    public let limitations: [String]

    static func unknown(_ reason: String) -> Self {
        Self(base: nil, effective: nil, components: [:], ability: nil, bypass: nil, stab: nil, stabSource: nil, limitations: [reason])
    }
}

public enum MatchupResolver {
    public static let assumptions = "Ordinary hits only. Field effects, items, suppression, damage reduction and secondary effects are excluded. A type advantage does not guarantee a knockout or safe switch."
    private static let immunities: [String: PokeType] = [
        "levitate": .ground, "eartheater": .ground, "flashfire": .fire, "wellbakedbody": .fire,
        "waterabsorb": .water, "stormdrain": .water, "dryskin": .water, "voltabsorb": .electric,
        "motordrive": .electric, "lightningrod": .electric, "sapsipper": .grass
    ]
    private static let bypasses: Set<String> = ["moldbreaker", "teravolt", "turboblaze"]
    private static let conversions: Set<String> = ["aerilate", "refrigerate", "galvanize", "pixilate", "normalize"]

    public static func resolve(attack: AttackInput, defender: DefenderInput, catalog: Catalog) -> HitEvidence {
        resolveHit(attack: attack, defender: defender, catalog: catalog)
    }

    static func offensiveBonus(attack: AttackInput, catalog: Catalog) -> HitEvidence {
        resolveHit(attack: attack, defender: nil, catalog: catalog)
    }

    private static func resolveHit(attack: AttackInput, defender: DefenderInput?, catalog: Catalog) -> HitEvidence {
        let source = attack.ability.map(catalog.resolve)
        let moveID = attack.move.map(catalog.resolve)
        let type: PokeType
        if let moveID {
            guard let move = catalog.moves[moveID] else { return .unknown("Move unavailable.") }
            // Fling must pass the held item's TakeItem test at execution time.
            // For instance, a Paradox holder cannot throw Booster Energy.
            if moveID == "fling" {
                return .unknown("Fling needs an available, throwable item. Item state is unconfirmed.")
            }
            guard move.eligible, move.category != .status, move.ordinaryDamage else {
                return .unknown("\(move.name) is outside ordinary Gen 9 OU coverage.")
            }
            if let source, conversions.contains(source), move.type == .normal || source == "normalize" {
                return .unknown("Ability-dependent move typing is excluded.")
            }
            type = move.type
        } else if let attackType = attack.type {
            type = attackType
        } else { return .unknown("Unknown attack.") }

        let original = attack.types.contains(type)
        // Adaptability applies to the current type. An original type that is
        // lost on transformation retains only its ordinary offensive bonus.
        let matchingTera = attack.tera == .ordinary(type)
        let currentType = attack.tera == nil ? original : matchingTera
        let adapted = source == "adaptability" && currentType && !attack.types.isEmpty
        let stabSource = adapted ? source : nil
        let stab: Double?
        if attack.types.isEmpty || attack.tera == .stellar {
            stab = nil
        } else if matchingTera && original {
            stab = adapted ? 2.25 : 2
        } else if adapted { stab = 2 }
        else { stab = original || matchingTera ? 1.5 : 1 }
        guard let defender else {
            return HitEvidence(base: nil, effective: nil, components: [:], ability: nil, bypass: nil, stab: stab, stabSource: stabSource, limitations: [])
        }
        guard (1...2).contains(defender.types.count), Set(defender.types).count == defender.types.count else {
            return .unknown("Unresolved defensive typing.")
        }
        var components: [PokeType: Double] = [:]
        var base = 1.0, adjusted = 1.0
        var bypass: String?
        for component in defender.types {
            var value = type.effectiveness(against: component)
            if moveID == "freezedry", component == .water { value = 2 }
            if moveID == "flyingpress" { value *= PokeType.flying.effectiveness(against: component) }
            base *= value
            if component == .ghost, type == .normal || type == .fighting,
               source == "scrappy" || source == "mindseye" {
                bypass = source
                value = 1
            }
            components[component] = value
            adjusted *= value
        }
        let defenderID = defender.ability.map(catalog.resolve)
        var ability: String?
        var limits: [String] = []
        if let defenderID, immunities[defenderID] == type {
            ability = defenderID
            if let source, bypasses.contains(source) {
                bypass = source
            } else { adjusted = 0 }
        } else if let defenderID, catalog.abilities[defenderID] == nil {
            limits.append("Unrecognized ability. Only typing is known.")
        }
        return HitEvidence(base: base, effective: adjusted, components: components, ability: ability,
                           bypass: bypass, stab: stab, stabSource: stabSource, limitations: limits)
    }
}
