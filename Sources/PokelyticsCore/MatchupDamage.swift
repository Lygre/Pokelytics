import Foundation
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif

extension MatchupSide {
    // Resolve a matching seed once, before the move. Its stage survives
    // terrain removal, but a later stat reset cannot consume it again.
    @discardableResult
    mutating func consumeSeed(item: inout String?, terrain: String, ability: String?, catalog: Catalog) -> String? {
        guard !terrain.isEmpty, let id = item.map(catalog.resolve), ability != "klutz",
              let stat = terrainSeedStat(item: id, terrain: terrain),
              let seed = catalog.items[id]?.name else { return nil }
        let amount = ability == "contrary" ? -1 : ability == "simple" ? 2 : 1
        boosts[stat] = min(6, max(-6, boosts[stat] + amount))
        item = nil
        return seed
    }
}

public struct DamageRequest: Encodable, Hashable, Sendable {
    public struct Combatant: Encodable, Hashable, Sendable {
        public let species, nature, ability: String
        public let item, gender, tera: String?
        public let maxHP, level: Int
        public let evs, ivs: Stats
        public let side: MatchupSide
        let consumedSeed: String?
        let quarkStat: Stat?

        init(_ set: PokemonSet, against opponent: PokemonSet, side: MatchupSide, terrain: String,
             prior: Combatant?, catalog: Catalog) throws {
            guard let form = catalog.effectiveSpecies(for: set), form.eligible,
                  let abilityID = matchupAbility(set, against: opponent, catalog: catalog),
                  let ability = catalog.abilities[abilityID]?.name,
                  let nature = set.nature.flatMap({ catalog.natures[catalog.resolve($0)] }),
                  let stats = StatCalculator.calculate(set: set, species: form, nature: nature),
                  set.level == 1 || set.evs.total > 0 else {
                throw DamageIssue("Review \(set.species)’s form, ability and training.")
            }
            guard (1...stats.hp).contains(side.hp ?? stats.hp),
                  Stat.allCases.allSatisfy({ (-6...6).contains(side.boosts[$0]) }),
                  (0...5).contains(side.alliesFainted), side.hasValidStatus else {
                throw DamageIssue("Check \(form.name)’s HP, stages and status.")
            }
            var held = set.item.flatMap { catalog.items[catalog.resolve($0)]?.name }
            if set.item != nil && held == nil { throw DamageIssue("Unknown held item.") }
            let active = orderAbilityActive(set, against: opponent, catalog: catalog)
            // Quark Drive selects its stat before Electric Seed raises Defense.
            // Keep that selection while the same terrain is in effect.
            if active, abilityID == "quarkdrive", terrain == "Electric" {
                quarkStat = prior?.quarkStat ?? SpeedAnalyzer.paradoxStat(stats, boosts: side.boosts)
            } else { quarkStat = nil }
            if side.speedBoost && (!["quarkdrive", "protosynthesis"].contains(abilityID)
                                   || (quarkStat ?? SpeedAnalyzer.paradoxStat(stats, boosts: side.boosts)) != .spe) {
                throw DamageIssue("The selected Speed trigger no longer applies.")
            }
            var side = side
            consumedSeed = side.consumeSeed(item: &held, terrain: terrain,
                                            ability: active ? abilityID : nil, catalog: catalog)
            item = held
            if side.tera {
                guard case .ordinary(let type) = TeraPreview.configured(set: set, catalog: catalog),
                      form.requiredTeraType.map({ $0.lowercased() == type.rawValue }) ?? true else {
                    throw DamageIssue("Review \(form.name)’s Tera type.")
                }
                tera = type.rawValue.capitalized
            } else { tera = nil }
            self.species = form.name
            self.nature = nature.name
            self.ability = ability
            self.gender = set.gender
            self.side = side
            self.maxHP = stats.hp
            self.level = set.level
            self.evs = set.evs
            self.ivs = set.ivs
        }
    }
    public let attacker, defender: Combatant
    public let move, weather, terrain: String
    // Transient type for a return hit. The saved opponent stays unchanged.
    var defenderType: String?
    var defenderAbility: String?
    var forReply = false
    var hpDependentReply = false
    var damagedEarlier = false
    var actedAfterOpponent: Bool?
    var statLoweredEarlier = false
    var opponentDamagedEarlier = false
    var attackerAbilityOn = false
    var defenderAbilityOn = false
    var attackerCharged = false
    var attackerGrounded = false
    let priority: Int?
    public let hits: Int?

    public init(attacker: PokemonSet, defender: PokemonSet, move: String, conditions: MatchupConditions,
                incoming: Bool, catalog: Catalog) throws {
        try self.init(attacker: attacker, defender: defender, move: move, conditions: conditions,
                      incoming: incoming, after: nil, catalog: catalog)
    }

    init(attacker: PokemonSet, defender: PokemonSet, move: String, conditions: MatchupConditions,
         incoming: Bool, after prior: DamageRequest?, catalog: Catalog) throws {
        let id = catalog.resolve(move)
        guard let record = catalog.moves[id], record.eligible, record.category != .status,
              attacker.moves.contains(where: { catalog.resolve($0) == id }) else {
            throw DamageIssue("Choose an equipped damaging move.")
        }
        guard !["ragefist", "lastrespects", "beatup", "fling", "bide", "present", "rollout",
                "counter", "mirrorcoat", "metalburst", "comeuppance", "endeavor", "finalgambit",
                "fissure", "guillotine", "horndrill", "sheercold"].contains(id) else {
            throw DamageIssue("\(record.name) requires additional battle state.")
        }
        let own = conditions.own, foe = conditions.opponent
        self.attacker = try Combatant(attacker, against: defender, side: incoming ? foe : own,
                                      terrain: conditions.terrain, prior: prior?.defender, catalog: catalog)
        self.defender = try Combatant(defender, against: attacker, side: incoming ? own : foe,
                                      terrain: conditions.terrain, prior: prior?.attacker, catalog: catalog)
        attackerAbilityOn = self.attacker.consumedSeed != nil && self.attacker.ability == "Unburden"
        defenderAbilityOn = self.defender.consumedSeed != nil && self.defender.ability == "Unburden"
        self.move = record.name
        let bonus = triageBonus(user: attacker, target: defender, moveID: id, catalog: catalog)
        priority = record.priority.map { $0 + bonus }
        hits = incoming ? conditions.hits : conditions.outgoingHits
        guard ["", "Misty", "Grassy", "Electric", "Psychic"].contains(conditions.terrain) else {
            throw DamageIssue("Unknown terrain.")
        }
        terrain = conditions.terrain
        weather = conditions.weather == .clear ? "" : conditions.weather.rawValue.capitalized
    }
}

public struct DamageRange: Codable, Equatable, Sendable {
    enum FieldChange: String, Codable, Sendable { case grassyTerrain, sand }

    struct StageChange: Codable, Equatable, Sendable {
        let stat: Stat
        let stages: Int

        func apply(to boosts: inout Stats) {
            boosts[stat] = max(-6, min(6, boosts[stat] + stages))
        }
    }

    enum HalfHPAbility: String, Codable, Sendable {
        case angerShell = "Anger Shell", berserk = "Berserk"

        func apply(to boosts: inout Stats) {
            boosts.spa = min(6, boosts.spa + 1)
            if self == .angerShell {
                boosts.atk = min(6, boosts.atk + 1)
                boosts.spe = min(6, boosts.spe + 1)
                boosts.def = max(-6, boosts.def - 1)
                boosts.spd = max(-6, boosts.spd - 1)
            }
        }
    }

    struct Outcome: Codable, Equatable, Sendable {
        let hp: Int
        let consumed: Bool
        var attackerHP: Int?
        var attackerConsumed: Bool?
        var transferred: Bool?
        var halfHPAbility: HalfHPAbility?
    }

    public let minimum, maximum, hp, maxHP: Int
    public let protected: Bool
    let rolls: [Int]?
    let limitedHits: Int?
    let outcomes: [Outcome]?
    let consumedItem: String?
    let itemBoost, attackerItemBoost, abilityBoost: StageChange?
    let charged: Bool?
    let grounded: Bool?
    let statusAfterHit: String?
    let fieldChange: FieldChange?
    let attackerType: String?
    let attackerAbility: String?
    let attackerSpeedChange: Int?
    let absorbedBy: String?
    let attackerHurt: Bool?

    public init(minimum: Int, maximum: Int, hp: Int, maxHP: Int, protected: Bool = false) {
        self.minimum = minimum
        self.maximum = maximum
        self.hp = hp
        self.maxHP = maxHP
        self.protected = protected
        rolls = nil
        limitedHits = nil
        outcomes = nil
        consumedItem = nil
        itemBoost = nil
        attackerItemBoost = nil
        abilityBoost = nil
        charged = nil
        grounded = nil
        statusAfterHit = nil
        fieldChange = nil
        attackerType = nil
        attackerAbility = nil
        attackerSpeedChange = nil
        absorbedBy = nil
        attackerHurt = nil
    }
    public var survives: Bool { outcomes?.allSatisfy { $0.hp > 0 } ?? (maximum < hp) }
    public var guaranteesKO: Bool { outcomes?.allSatisfy { $0.hp == 0 } ?? (minimum >= hp) }
    var display: String {
        let percent = String(format: "%.1f–%.1f%%", Double(minimum) * 100 / Double(maxHP), Double(maximum) * 100 / Double(maxHP))
        let finalHP = outcomes?.map(\.hp)
        let remaining = "\(finalHP?.min() ?? max(0, hp - maximum))–\(finalHP?.max() ?? max(0, hp - minimum))"
        let sometimes = outcomes?.contains { !$0.consumed } == true ? " on some rolls" : ""
        return "\(minimum)–\(maximum) damage (\(percent)) · \(hp)/\(maxHP) HP → \(remaining) HP" +
            (consumedItem.map { " · \($0) consumed\(sometimes)" } ?? "") +
            (protected ? " · Single-hit protection" : "") +
            (limitedHits.map { " · Damage to the attacker limits the move to \($0) " + ($0 == 1 ? "hit" : "hits") } ?? "")
    }
}

struct DamageIssue: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

public protocol DamageCalculating: Sendable {
    func range(_ request: DamageRequest) throws -> DamageRange
}

/// All access to the JS VM and bounded cache is serialized. Neither JSValues
/// nor Swift objects are exposed to a script supplied by a player.
public final class OfflineDamageCalculator: DamageCalculating, @unchecked Sendable {
    public static let shared = OfflineDamageCalculator()
    private let lock = NSLock()
    private var cache: [DamageRequest: DamageRange] = [:]
    #if canImport(JavaScriptCore)
    private var context: JSContext?

    private func load() throws -> JSContext {
        if let context { return context }
        guard let vm = JSContext() else { throw DamageIssue("Cannot start the offline calculator.") }
        vm.evaluateScript("var window = {};")
        for resource in ["SmogonData", "SmogonCalc", "SmogonBridge"] {
            guard let url = Bundle.module.url(forResource: resource, withExtension: "js") else {
                throw DamageIssue("Missing offline resource \(resource).")
            }
            vm.evaluateScript(try String(contentsOf: url, encoding: .utf8))
            if let error = vm.exception { throw DamageIssue(error.toString()) }
        }
        context = vm
        return vm
    }
    #endif

    public func range(_ request: DamageRequest) throws -> DamageRange {
        #if canImport(JavaScriptCore)
        return try lock.withLock {
            if let cached = cache[request] { return cached }
            let vm = try load()
            vm.exception = nil
            let json = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
            let response = vm.objectForKeyedSubscript("matchupRange")?.call(withArguments: [json])
            if let error = vm.exception {
                let why = error.toString() ?? "Check this damage calculation."
                vm.exception = nil
                throw DamageIssue(why)
            }
            guard let string = response?.toString() else { throw DamageIssue("No damage calculation available.") }
            let value = try JSONDecoder().decode(DamageRange.self, from: Data(string.utf8))
            guard value.minimum >= 0, value.maximum >= value.minimum, value.maxHP == request.defender.maxHP,
                  value.hp == (request.defender.side.hp ?? request.defender.maxHP) else {
                throw DamageIssue("Invalid damage calculation.")
            }
            if let rolls = value.rolls, rolls.min() != value.minimum || rolls.max() != value.maximum {
                throw DamageIssue("Inconsistent damage rolls.")
            }
            if let outcomes = value.outcomes, outcomes.isEmpty || outcomes.contains(where: { !(0...value.maxHP).contains($0.hp) }) {
                throw DamageIssue("Invalid HP after the hit.")
            }
            if cache.count >= 4096 { cache.removeAll(keepingCapacity: true) }
            cache[request] = value
            return value
        }
        #else
        throw DamageIssue("Provide a damage calculator on this platform.")
        #endif
    }
}
