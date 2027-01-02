import Foundation

public enum SpeedOrder: Sendable {
    case earlier, tie, later, unknown
}

public struct PriorityEvidence: Hashable, Sendable {
    public let value: Int?
    public let condition: String?
}

public struct SpeedLine: Equatable, Sendable {
    public let raw: Int?
    public let effective: Int?
    public let factors: [String]
    public let limitations: [String]
    public let priority: [String: PriorityEvidence]
}

public enum SpeedAnalyzer {
    private static let weather: [String: SpeedWeather] = [
        "swiftswim": .rain, "sandrush": .sand, "chlorophyll": .sun, "slushrush": .snow
    ]
    private static let powerItems: Set<String> = [
        "poweranklet", "powerband", "powerbelt", "powerbracer", "powerlens", "powerweight"
    ]
    private static let conditions = [
        "suckerpunch": "Only against an attacking foe", "thunderclap": "Only against an attacking foe",
        "grassyglide": "+1 on Grassy Terrain while grounded", "firstimpression": "Only on entry",
        "fakeout": "Only on entry", "upperhand": "Requires an opposing priority attack"
    ]

    public static func line(set: PokemonSet, modifiers: SpeedModifiers = .init(), catalog: Catalog) -> SpeedLine {
        line(set: set, modifiers: modifiers, tera: nil, withAbilities: true, catalog: catalog)
    }

    /// Adaptive ranking and strategy review compare unactivated roster
    /// speeds. Held modifiers like Choice Scarf still count in this view.
    public static func defaultLine(set: PokemonSet, catalog: Catalog) -> SpeedLine {
        line(set: set, modifiers: .init(), tera: nil, withAbilities: true,
             activateBoosterEnergy: false, catalog: catalog)
    }

    private static func stagedStat(_ value: Int, stage: Int) -> Int {
        value * (2 + max(0, stage)) / (2 - min(0, stage))
    }

    // Ties go to the first stat in this order. In particular, Speed must win outright.
    static func paradoxStat(_ stats: Stats, boosts: Stats) -> Stat? {
        var highest = Stat.atk, best = -1
        for stat in [Stat.atk, .def, .spa, .spd, .spe] {
            guard (-6...6).contains(boosts[stat]) else { return nil }
            let value = stagedStat(stats[stat], stage: boosts[stat])
            if value > best { highest = stat; best = value }
        }
        return highest
    }

    static func line(set: PokemonSet, modifiers: SpeedModifiers, tera: TeraKind?,
                     withAbilities: Bool, otherStages: Stats = .zero, hasOtherStatus: Bool = false,
                     terrain: String = "", activateBoosterEnergy: Bool = true,
                     opponent: PokemonSet? = nil, catalog: Catalog) -> SpeedLine {
        var priority: [String: PriorityEvidence] = [:]
        let form = catalog.effectiveSpecies(for: set)
        let transformed = tera != nil && form?.num == 1017
        let ability = withAbilities && !transformed ? matchupAbility(set, against: opponent, catalog: catalog) : nil
        let item = set.item.map(catalog.resolve)
        for raw in set.moves {
            let id = catalog.resolve(raw)
            let move = catalog.moves[id]
            var condition = conditions[id]
            if ability == "prankster", move?.category == .status { condition = "+1 from Prankster" }
            if ability == "galewings", move?.type == .flying { condition = "+1 at full HP" }
            priority[id] = PriorityEvidence(value: move?.priority, condition: condition)
        }
        func incomplete(_ message: String, raw: Int? = nil) -> SpeedLine {
            SpeedLine(raw: raw, effective: nil, factors: [], limitations: [message], priority: priority)
        }
        guard let species = form,
              let nature = set.nature.flatMap({ catalog.natures[catalog.resolve($0)] }),
              let stats = StatCalculator.calculate(set: set, species: species, nature: nature),
              set.level == 1 || set.evs.total > 0 else {
            return incomplete("Choose a known form, nature, level and valid EV and IV spread.")
        }
        var stage = modifiers.stage
        guard (-6...6).contains(stage) else { return incomplete("Select a stage from −6 to +6.", raw: stats.spe) }
        var factors: [String] = [], limits: [String] = []
        // The pinned Embody Aspect (Teal) onStart boosts Speed once. Modifiers
        // represent the stage before transformation, capped at the usual +6.
        if withAbilities, species.id == "ogerpon", tera == .ordinary(.grass) {
            stage = min(6, stage + 1)
            factors.append("Embody Aspect (Teal) · +1 Speed stage")
        }
        let staged = stagedStat(stats.spe, stage: stage)
        if stage != 0 { factors.append("Stage \(stage > 0 ? "+" : "")\(stage) → \(staged)") }
        if withAbilities, ability == nil, !transformed { limits.append("No confirmed Speed ability.") }
        if let item, catalog.items[item] == nil { return incomplete("Unknown item.", raw: stats.spe) }

        // Showdown's ModifySpe event chains the fixed-point multipliers first. The
        // final operation rounds exact half points down. Paralysis runs after it.
        var modifier = 4096
        func chain(_ units: Int, _ label: String) {
            modifier = (modifier * units + 2048) >> 12
            factors.append(label)
        }
        // Swift Swim and Chlorophyll check the holder's effective weather.
        // Protosynthesis below checks the field, even under Utility Umbrella.
        let umbrella = item == "utilityumbrella" && (modifiers.weather == .rain || modifiers.weather == .sun)
        if let ability, weather[ability] == modifiers.weather, !umbrella {
            chain(8192, "\(catalog.abilities[ability]?.name ?? ability) in \(modifiers.weather.rawValue) ×2")
        }
        let seed = terrainSeedStat(item: item, terrain: terrain)
        if ability == "unburden", seed != nil {
            chain(8192, "Unburden after \(terrain) Seed ×2")
        }
        // Surge Surfer and Quark Drive check the field even if the user is airborne.
        let electricTerrain = terrain == "Electric"
        if electricTerrain && ability == "surgesurfer" {
            chain(8192, "Surge Surfer in Electric Terrain ×2")
        }
        let explicit = withAbilities && modifiers.speedBoost
        let paradox = ability == "quarkdrive" || ability == "protosynthesis"
        let fromField = (ability == "quarkdrive" && electricTerrain)
            || (ability == "protosynthesis" && modifiers.weather == .sun)
        // A selected trigger can outlast the abilities toggle. Automatic and
        // explicit activation represent one boost, even with a matching field.
        let fromItem = activateBoosterEnergy && item == "boosterenergy"
        if explicit || (paradox && (fromField || fromItem)) {
            var boosts = otherStages
            boosts.spe = stage
            if paradox, paradoxStat(stats, boosts: boosts) == .spe {
                let source = explicit ? "Speed trigger" : fromField
                    ? (ability == "quarkdrive" ? "in Electric Terrain" : "in sun") : "from Booster Energy"
                chain(6144, "\(ability == "quarkdrive" ? "Quark Drive" : "Protosynthesis") \(source) ×1.5")
            } else if explicit {
                return incomplete("For a selected Quark Drive or Protosynthesis trigger, Speed must be the highest stat after stages.", raw: stats.spe)
            }
        }
        if let item, powerItems.contains(item) {
            // These six items have ignoreKlutz in the pinned rules.
            chain(2048, "\(catalog.items[item]?.name ?? item) ×0.5")
        } else if item == "choicescarf" || item == "ironball" {
            let scarf = item == "choicescarf"
            let name = scarf ? "Choice Scarf" : "Iron Ball"
            if ability == "klutz" { factors.append("Klutz suppresses \(name)") }
            else { chain(scarf ? 6144 : 2048, name + (scarf ? " ×1.5" : " ×0.5")) }
        }
        if modifiers.tailwind { chain(8192, "Tailwind ×2") }
        if (modifiers.paralyzed || hasOtherStatus) && ability == "quickfeet" { chain(6144, "Quick Feet ×1.5") }
        var effective = (staged * modifier + 2047) >> 12
        if modifiers.paralyzed && ability != "quickfeet" {
            effective /= 2
            factors.append("Paralysis ×0.5")
        }
        if (ability == "unburden" && seed == nil) || ability == "speedboost" || ability == "slowstart" {
            limits.append("Turn and item-loss ability changes excluded.")
        }
        return SpeedLine(raw: stats.spe, effective: min(effective, 10000), factors: factors, limitations: limits, priority: priority)
    }

    /// Showdown's getActionSpeed() truncates to 13 bits after applying Trick Room.
    /// Keep this ordering key separate from the displayed Speed stat.
    public static func actionSpeed(_ speed: Int, trickRoom: Bool) -> Int {
        (trickRoom ? 10000 - speed : speed) & 0x1fff
    }

    static func compare(_ lhs: Int, _ rhs: Int, trickRoom: Bool) -> SpeedOrder {
        let left = actionSpeed(lhs, trickRoom: trickRoom)
        let right = actionSpeed(rhs, trickRoom: trickRoom)
        if left == right { return .tie }
        return left > right ? .earlier : .later
    }

    /// Only compare moves in an equal priority bracket.
    public static func compare(_ lhs: SpeedLine, _ rhs: SpeedLine, trickRoom: Bool = false) -> SpeedOrder {
        guard let left = lhs.effective, let right = rhs.effective else { return .unknown }
        return compare(left, right, trickRoom: trickRoom)
    }
}
