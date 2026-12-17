import Foundation

public enum ThreatTarget: Codable, Hashable, Sendable {
    case types([PokeType]), species(String), set(PokemonSet), template(String)

    /// Both the cache and pins treat reversed type pairs as the same target.
    private var key: [PokeType] {
        if case .types(let types) = self { return types.sorted { $0.rawValue < $1.rawValue } }
        return []
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.types, .types): lhs.key == rhs.key
        case (.species(let a), .species(let b)): Catalog.canonicalID(a) == Catalog.canonicalID(b)
        case (.template(let a), .template(let b)): a == b
        case (.set(let a), .set(let b)): a == b
        default: false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .types: hasher.combine(key)
        case .species(let id): hasher.combine(Catalog.canonicalID(id))
        case .template(let id): hasher.combine(id)
        case .set(let set): hasher.combine(set)
        }
    }

    public static let typeCombinations: [Self] = PokeType.allCases.enumerated().flatMap { index, type in
        [.types([type])] + PokeType.allCases.dropFirst(index + 1).map { .types([type, $0]) }
    }

    public func knownSet(catalog: Catalog) -> PokemonSet? {
        switch self {
        case .set(let set): set
        case .template(let id): catalog.sets.first { $0.id == id && $0.validated }?.set
        default: nil
        }
    }

    public func typing(catalog: Catalog) -> [PokeType] {
        switch self {
        case .types:
            return (1...2).contains(key.count) && Set(key).count == key.count ? key : []
        case .species(let id):
            // A species choice describes this exact form, independent of set defaults.
            return catalog.species[catalog.resolve(id)]?.types ?? []
        default:
            return knownSet(catalog: catalog).flatMap { catalog.effectiveSpecies(for: $0)?.types } ?? []
        }
    }

    public func name(catalog: Catalog) -> String {
        switch self {
        case .types: key.map { $0.rawValue.capitalized }.joined(separator: " / ")
        case .species(let id): catalog.species[catalog.resolve(id)]?.name ?? id
        case .set(let set): (catalog.effectiveSpecies(for: set)?.name ?? set.species) + " · Pasted"
        case .template(let id):
            if let build = catalog.sets.first(where: { $0.id == id }) {
                (catalog.effectiveSpecies(for: build.set)?.name ?? build.set.species) + " · " + build.purpose
            } else { id }
        }
    }
}

public struct OpponentPreview: Sendable {
    public let preview: ImportPreview
    public var target: ThreatTarget? {
        guard preview.canConfirm, preview.proposed.members.count == 1,
              let set = preview.proposed.members.first?.set else { return nil }
        return .set(set)
    }
    public init(text: String, catalog: Catalog) {
        preview = ImportPreview(text: text, mode: .newTeam, active: Team(), catalog: catalog)
    }
}

public struct ThreatReport: Equatable, Sendable {
    public let target: ThreatTarget
    public let name: String
    public let set: PokemonSet?
    public let types: [PokeType]
    public let outgoing: [UUID: [String: HitEvidence]]
    public let incoming: [String: [UUID: HitEvidence]]
    public let attackerIDs, unknownIDs: Set<UUID>
    public let limitations: [String]
    public var available: Bool { !types.isEmpty }
    public func best(_ member: UUID) -> Double? {
        outgoing[member]?.values.compactMap(\.effective).max()
    }
}

public enum ThreatAnalyzer {
    /// Ignore an ability that does not belong to the effective starting form.
    static func knownAbility(_ set: PokemonSet?, catalog: Catalog) -> String? {
        guard let set, let ability = set.ability.map(catalog.resolve),
              catalog.effectiveSpecies(for: set)?.abilities.contains(ability) == true else { return nil }
        return ability
    }

    public static func report(team: Team, target: ThreatTarget, scenario: AnalysisScenario = .base,
                              catalog: Catalog) -> ThreatReport {
        let set = target.knownSet(catalog: catalog)
        let active = set != nil && (scenario.opponent == target || scenario.opponent == nil)
        let opponent = BattleProfile(set: set, types: target.typing(catalog: catalog),
                                     tera: active ? scenario.opposingTera : nil, scenario: scenario, catalog: catalog)
        let types = opponent.types
        var outgoing: [UUID: [String: HitEvidence]] = [:]
        var incoming: [String: [UUID: HitEvidence]] = [:]
        var providers = Set<UUID>(), unknown = Set<UUID>()
        var limits = opponent.limits
        if types.isEmpty { limits.append("Opponent unavailable in this catalog.") }
        if set == nil { limits.append("Typing only. Opposing moves, ability and Speed are unknown.") }
        else if scenario.withAbilities, opponent.ability == nil, opponent.tera == nil { limits.append("Opponent ability is unconfirmed.") }
        if !scenario.withAbilities { limits.append("Ability effects disabled.") }
        for member in team.members {
            let own = member.set
            let profile = BattleProfile(set: own, types: catalog.effectiveSpecies(for: own)?.types ?? [],
                                        tera: scenario.tera?.memberID == member.id ? scenario.tera?.type : nil,
                                        scenario: scenario, catalog: catalog)
            limits += profile.limits
            var unresolved = profile.types.isEmpty || types.isEmpty || own.moves.isEmpty
            for raw in own.moves {
                let id = catalog.resolve(raw)
                let hit = profile.types.isEmpty ? HitEvidence.unknown("Unknown attacker.") :
                    MatchupResolver.resolve(attack: profile.attack(id), defender: opponent.defender, catalog: catalog)
                outgoing[member.id, default: [:]][id] = hit
                if hit.effective == nil, catalog.moves[id]?.category != .status { unresolved = true }
                if let value = hit.effective, value > 1 { providers.insert(member.id) }
            }
            if unresolved, !providers.contains(member.id) { unknown.insert(member.id) }
            for raw in set?.moves ?? [] {
                let id = catalog.resolve(raw)
                let attack = opponent.attack(id)
                let hit = types.isEmpty ? HitEvidence.unknown("Unknown opponent.") :
                    MatchupResolver.resolve(attack: attack, defender: profile.defender, catalog: catalog)
                incoming[id, default: [:]][member.id] = hit
            }
        }
        return ThreatReport(target: target, name: target.name(catalog: catalog), set: set,
                            types: types, outgoing: outgoing, incoming: incoming, attackerIDs: providers,
                            unknownIDs: unknown, limitations: limits)
    }
}
