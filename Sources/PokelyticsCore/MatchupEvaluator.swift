import Foundation

struct CheckEvidence: Sendable {
    let status: MatchupStatus
    let lines: [String]
    init(_ status: MatchupStatus, _ lines: [String]) { self.status = status; self.lines = lines }
    static func review(_ why: String) -> Self { Self(.review, [why]) }
    static func fail(_ why: String) -> Self { Self(.fail, [why]) }
    static func all(_ results: [Self]) -> Self {
        let status: MatchupStatus = results.contains { $0.status == .fail } ? .fail
            : results.contains { $0.status == .review } ? .review : .pass
        return Self(status, results.flatMap(\.lines))
    }
}

public struct MatchupEvaluator: Sendable {
    let catalog: Catalog
    let damage: any DamageCalculating
    public init(catalog: Catalog, damage: any DamageCalculating = OfflineDamageCalculator.shared) {
        self.catalog = catalog
        self.damage = damage
    }

    public func evaluate(_ test: MatchupTest, in team: Team) -> MatchupResult {
        guard team.formatID == "gen9ou", team.catalogRevision.isEmpty || team.catalogRevision == catalog.revision else {
            return MatchupResult(test, .review, ["Review this team against the current Gen 9 OU catalog."])
        }
        let outcome = check(test.rule, sets: team.members.map(\.set))
        return MatchupResult(test, outcome.status, outcome.lines)
    }

    func check(_ rule: MatchupRule, sets: [PokemonSet]) -> CheckEvidence {
        switch rule.kind {
        case .resilience:
            return providerCount(rule.role, sets, minimum: 2)
        case .answers:
            return answers(rule, sets)
        default: break
        }
        let id = catalog.resolve(rule.subject)
        guard let species = catalog.species[id], species.eligible else {
            return .review("Select a supported teammate form.")
        }
        let matches = sets.filter { catalog.effectiveSpecies(for: $0)?.id == id }
        guard let set = matches.first else {
            return sets.contains { catalog.effectiveSpecies(for: $0) == nil }
                ? .review("Resolve unknown forms before checking \(species.name).")
                : .fail("\(species.name) is missing from this roster.")
        }
        guard matches.count == 1 else { return .review("More than one \(species.name) matches this test.") }
        if rule.kind == .speed { return speed(rule, set) }
        return combat(rule, set, sets)
    }

    func name(_ set: PokemonSet) -> String { catalog.effectiveSpecies(for: set)?.name ?? set.species }

    func unknownMoves(_ set: PokemonSet) -> Bool {
        set.moves.isEmpty || set.moves.contains { catalog.moves[catalog.resolve($0)]?.eligible != true }
    }

    func provider(_ role: TeamRole, _ set: PokemonSet) -> CheckEvidence {
        guard catalog.effectiveSpecies(for: set)?.eligible == true else { return .review("Unresolved provider form.") }
        if let sources = RoleEvidence.collect(set: set, catalog: catalog)[role], !sources.isEmpty {
            let list = sources.map { source in
                let display = catalog.moves[source.source]?.name ?? catalog.abilities[source.source]?.name ?? source.source
                return display + (source.condition.map { " (\($0))" } ?? "")
            }
            return CheckEvidence(.pass, ["\(name(set)) · " + list.joined(separator: ", ")])
        }
        let needsAbility = [.hazards, .weather, .terrain].contains(role) && ThreatAnalyzer.knownAbility(set, catalog: catalog) == nil
        return unknownMoves(set) || needsAbility ? .review("\(name(set)) has incomplete role evidence.") : CheckEvidence(.fail, [])
    }

    func providerCount(_ role: TeamRole, _ sets: [PokemonSet], minimum: Int) -> CheckEvidence {
        let values = sets.map { provider(role, $0) }
        let label = role.label + (minimum == 2 ? " after any one loss" : "")
        return count(values, minimum: minimum, label: label)
    }

    func count(_ values: [CheckEvidence], minimum: Int, label: String) -> CheckEvidence {
        let confirmed = values.filter { $0.status == .pass }
        let unresolved = values.filter { $0.status == .review }
        let status: MatchupStatus = confirmed.count >= minimum ? .pass
            : confirmed.count + unresolved.count < minimum ? .fail : .review
        let first = "\(label) · \(confirmed.count) of \(minimum) required"
        return CheckEvidence(status, [first] + (confirmed + unresolved + values.filter { $0.status == .fail }).flatMap(\.lines))
    }

    func fieldWeather(_ conditions: MatchupConditions, for set: PokemonSet, against opponent: PokemonSet?) -> SpeedWeather {
        guard conditions.weather != .clear else { return .clear }
        func suppresses(_ user: PokemonSet, _ target: PokemonSet?) -> Bool {
            let ability = matchupAbility(user, against: target, catalog: catalog)
            return (ability == "cloudnine" || ability == "airlock")
                && orderAbilityActive(user, against: target, catalog: catalog)
        }
        if suppresses(set, opponent) || opponent.map({ suppresses($0, set) }) == true { return .clear }
        return conditions.weather
    }

    func line(_ set: PokemonSet, _ side: MatchupSide, _ conditions: MatchupConditions,
              against opponent: PokemonSet? = nil, withAbilities: Bool = true) -> SpeedLine? {
        guard side.hasValidStatus, !withAbilities || ThreatAnalyzer.knownAbility(set, catalog: catalog) != nil else { return nil }
        let tera = side.tera ? TeraPreview.configured(set: set, catalog: catalog) : nil
        if side.tera && (tera == nil || tera == .stellar) { return nil }
        let modifiers = SpeedModifiers(stage: side.boosts.spe, paralyzed: side.paralyzed, tailwind: side.tailwind,
                                       weather: fieldWeather(conditions, for: set, against: opponent),
                                       speedBoost: side.speedBoost)
        return SpeedAnalyzer.line(set: set, modifiers: modifiers, tera: tera,
                                  withAbilities: withAbilities && orderAbilityActive(set, against: opponent, catalog: catalog),
                                  otherStages: side.boosts, hasOtherStatus: !side.status.isEmpty,
                                  electricTerrain: conditions.terrain == "Electric", opponent: opponent, catalog: catalog)
    }

    func uncertainOrder(_ set: PokemonSet, against opponent: PokemonSet?, withAbilities: Bool = true) -> Bool {
        let active = withAbilities && orderAbilityActive(set, against: opponent, catalog: catalog)
        let ability = active ? matchupAbility(set, against: opponent, catalog: catalog) : nil
        if ["stall", "quickdraw", "slowstart"].contains(ability ?? "") { return true }
        return ability != "klutz" && ["laggingtail", "fullincense", "quickclaw", "custapberry"]
            .contains(set.item.map(catalog.resolve) ?? "")
    }

    func speed(_ rule: MatchupRule, _ set: PokemonSet) -> CheckEvidence {
        let conditions = rule.conditions
        let abilities = conditions.usesSpeedAbilities
        let opponent = rule.benchmark == nil ? rule.target?.knownSet(catalog: catalog) : nil
        if uncertainOrder(set, against: opponent, withAbilities: abilities) {
            return .review("Check action order for \(name(set)) at equal priority.")
        }
        guard let own = line(set, conditions.own, conditions, against: opponent, withAbilities: abilities),
              let value = own.effective else {
            return .review("Check \(name(set))’s training, ability and Speed conditions.")
        }
        let target: Int, label: String
        var details = own.factors + own.limitations
        if !abilities { details.append("Abilities off for both sides.") }
        if let benchmark = rule.benchmark, (1...10000).contains(benchmark) {
            target = benchmark
            label = "benchmark"
        } else if let foe = opponent,
                  let other = line(foe, conditions.opponent, conditions, against: set, withAbilities: abilities),
                  let speed = other.effective {
            if uncertainOrder(foe, against: set, withAbilities: abilities) {
                return .review("Check action order for \(name(foe)) at equal priority.")
            }
            target = speed
            label = name(foe)
            details += (other.factors + other.limitations).map { "\(label) · \($0)" }
        } else { return .review("Choose a complete opponent set or a valid Speed benchmark.") }
        let result = SpeedAnalyzer.compare(value, target, trickRoom: conditions.trickRoom)
        let order = result == .tie ? "Tie" : result == .earlier ? "Earlier" : "Later"
        let comparison = "\(name(set)) \(value) vs \(label) \(target) · \(order) at equal priority"
        return CheckEvidence(result == .earlier ? .pass : .fail, [comparison + (conditions.trickRoom ? " in Trick Room" : "")] + details)
    }
}
