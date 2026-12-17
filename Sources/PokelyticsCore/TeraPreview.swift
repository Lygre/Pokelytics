import Foundation

public enum TeraError: LocalizedError {
    case missing, unresolved, required(String)
    public var errorDescription: String? {
        switch self {
        case .missing: "Choose a current team member."
        case .unresolved: "This form’s transformation is unresolved."
        case .required(let type): "This form requires \(type.capitalized) Tera."
        }
    }
}

public struct ScenarioDelta: Sendable {
    public let before, after: [PokeType: HitEvidence]
    public let offenseBefore, offenseAfter: [String: HitEvidence]
    public let limitations: [String]
    public let inferred: Bool
}

/// Resolve both sides of a hit before applying type-chart interactions. This prevents an
/// opposing transformation from accidentally using the ability of its starting form.
struct BattleProfile {
    let original: [PokeType]
    let types: [PokeType]
    let ability: String?
    let tera: TeraKind?
    let limits: [String]
    var defender: DefenderInput { DefenderInput(types: types, ability: ability) }

    init(set: PokemonSet?, types: [PokeType], tera: TeraKind?, scenario: AnalysisScenario, catalog: Catalog) {
        self.original = types
        self.tera = tera
        let originalAbility = scenario.withAbilities ? ThreatAnalyzer.knownAbility(set, catalog: catalog) : nil
        guard let tera else {
            self.types = types
            self.ability = originalAbility
            self.limits = []
            return
        }
        guard let set, let species = catalog.effectiveSpecies(for: set), !types.isEmpty,
              species.num != 1024, species.requiredTeraType.map({ $0.lowercased() == tera.label.lowercased() }) ?? true else {
            self.types = []
            ability = nil
            limits = ["Tera requires a known set with a supported transformation and permitted type."]
            return
        }
        // The four pinned Ogerpon forms all replace their former ability with Embody Aspect.
        // No Embody Aspect variant confers a type immunity or bypass.
        ability = species.num == 1017 ? nil : originalAbility
        var warnings: [String] = []
        if species.num == 1017 && scenario.withAbilities {
            warnings.append(species.id == "ogerpon"
                            ? "Embody Aspect (Teal) replaces Defiant and raises Speed one stage."
                            : "Embody Aspect replaces the starting ability. Its non-Speed stat boost is excluded.")
        }
        switch tera {
        case .ordinary(let type): self.types = [type]
        case .stellar:
            self.types = types
            warnings.append("Stellar retains defensive typing. Its per-type offensive boosts are unmodeled.")
        }
        limits = warnings
    }

    func attack(_ move: String) -> AttackInput {
        AttackInput(move: move, ability: ability, types: original, tera: tera)
    }
}

public enum TeraPreview {
    public static func configured(set: PokemonSet, catalog: Catalog) -> TeraKind? {
        let canonical = ShowdownCodec.normalized(set, catalog: catalog)
        return canonical.stellarTera == true ? .stellar : canonical.teraType.map(TeraKind.ordinary)
    }

    public static func compare(team: Team, choice: TeraChoice, target: ThreatTarget? = nil,
                               opposingTera: TeraKind? = nil, withAbilities: Bool = true, catalog: Catalog) throws -> ScenarioDelta {
        guard let member = team.members.first(where: { $0.id == choice.memberID }) else { throw TeraError.missing }
        guard let species = catalog.effectiveSpecies(for: member.set) else { throw TeraError.unresolved }
        if let required = species.requiredTeraType, required.lowercased() != choice.type.label.lowercased() {
            throw TeraError.required(required)
        }
        let scenario = AnalysisScenario(withAbilities: withAbilities, tera: choice, opposingTera: opposingTera, opponent: target)
        let before = BattleProfile(set: member.set, types: species.types, tera: nil, scenario: scenario, catalog: catalog)
        let after = BattleProfile(set: member.set, types: species.types, tera: choice.type, scenario: scenario, catalog: catalog)
        guard !after.types.isEmpty else { throw TeraError.unresolved }
        func defense(_ profile: BattleProfile) -> [PokeType: HitEvidence] {
            Dictionary(uniqueKeysWithValues: PokeType.allCases.map { type in
                (type, MatchupResolver.resolve(attack: AttackInput(type: type), defender: profile.defender, catalog: catalog))
            })
        }
        func offense(_ active: AnalysisScenario) -> [String: HitEvidence] {
            if let target {
                let report = ThreatAnalyzer.report(team: team, target: target, scenario: active, catalog: catalog)
                return report.outgoing[member.id] ?? [:]
            }
            // STAB is independent of the opponent. Never imply a neutral matchup
            // when no opponent has been chosen.
            var moves: [String: HitEvidence] = [:]
            for raw in member.set.moves {
                let id = catalog.resolve(raw)
                let profile = active.tera == nil ? before : after
                moves[id] = MatchupResolver.offensiveBonus(attack: profile.attack(id), catalog: catalog)
            }
            return moves
        }
        let old = AnalysisScenario(withAbilities: withAbilities, opposingTera: opposingTera, opponent: target)
        return ScenarioDelta(before: defense(before), after: defense(after),
                             offenseBefore: offense(old), offenseAfter: offense(scenario),
                             limitations: after.limits,
                             inferred: member.set.teraType == nil && member.set.stellarTera != true)
    }
}
