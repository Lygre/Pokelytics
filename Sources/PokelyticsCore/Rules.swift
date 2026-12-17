import Foundation

public enum StatCalculator {
    public static func calculate(set: PokemonSet, species: SpeciesRecord, nature: NatureRecord?) -> Stats? {
        guard (1...100).contains(set.level),
              Stat.allCases.allSatisfy({ (0...252).contains(set.evs[$0]) && (0...31).contains(set.ivs[$0])
                  && (1...255).contains(species.baseStats[$0]) }), set.evs.total <= 510 else { return nil }
        var result = Stats.zero
        for stat in Stat.allCases {
            let base = (2 * species.baseStats[stat] + set.ivs[stat] + set.evs[stat] / 4) * set.level / 100
            if stat == .hp {
                result[stat] = species.maxHP ?? (base + set.level + 10)
            } else {
                let modifier = nature?.plus == stat ? 110 : nature?.minus == stat ? 90 : 100
                // Showdown truncates nature-modified products to 16 bits before dividing.
                result[stat] = modifier == 100 ? base + 5 : ((base + 5) * modifier & 0xffff) / 100
            }
        }
        return result
    }
}

public enum ValidationSeverity: String, Sendable, Hashable {
    case error, incomplete, warning
}
public struct ValidationIssue: Sendable, Hashable {
    /// Only these explicit omissions can be carried through an Add or Swap.
    /// Other consumers still use the original strict validation severity.
    enum PendingField: Hashable, Sendable { case ability, nature, moves, evInvestment, level50Spread }
    enum Kind: Hashable, Sendable {
        case general, unresolvedSpecies, unresolvedMove, pending(PendingField)
    }
    let kind: Kind
    public let severity: ValidationSeverity
    public let memberID: UUID?
    public let field, message: String
    /// Location within the ordered set, independent of import text or UI position.
    let moveIndex: Int?
}

public enum TeamValidator {
    public static func issues(_ team: Team, catalog: Catalog) -> [ValidationIssue] {
        var result: [ValidationIssue] = []
        func add(_ field: String, _ message: String, _ severity: ValidationSeverity = .error,
                 member: UUID? = nil, moveIndex: Int? = nil, kind: ValidationIssue.Kind = .general) {
            result.append(ValidationIssue(kind: kind, severity: severity, memberID: member, field: field,
                                          message: message, moveIndex: moveIndex))
        }
        if team.formatID != "gen9ou" { add("Format", "Choose Gen 9 OU singles.") }
        if team.members.isEmpty { add("Team", "Add a member to start this team.", .incomplete) }
        if team.members.count > 6 { add("Team", "Use six or fewer members.") }
        if Set(team.members.map(\.id)).count != team.members.count { add("Team", "Each member must have a distinct ID.") }
        if !team.catalogRevision.isEmpty && team.catalogRevision != catalog.revision {
            add("Catalog", "The catalog changed. Review your team against the current rules.", .warning)
        }
        var numbers: Set<Int> = []
        var nicknames: Set<String> = []
        for member in team.members {
            let set = member.set
            func issue(_ field: String, _ message: String, _ severity: ValidationSeverity = .error,
                       moveIndex: Int? = nil, kind: ValidationIssue.Kind = .general) {
                add(field, message, severity, member: member.id, moveIndex: moveIndex, kind: kind)
            }
            let species = catalog.effectiveSpecies(for: set)
            if let species {
                if species.id != catalog.resolve(set.species) {
                    issue("Species", "This build starts as \(species.name). Select that form or change the build.", .warning)
                }
                if !numbers.insert(species.num).inserted { issue("Species", "Species Clause allows only one member with species number \(species.num).") }
                if !species.eligible { issue("Species", "\(species.name) is ineligible in Gen 9 OU.") }
            } else {
                issue("Species", "Choose a species or form from the catalog.", set.species.isEmpty ? .incomplete : .error,
                      kind: .unresolvedSpecies)
            }
            if let species {
                if let required = species.requiredItems, !required.isEmpty,
                   !required.map(catalog.resolve).contains(set.item.map(catalog.resolve) ?? "") {
                    let names = required.map { catalog.items[catalog.resolve($0)]?.name ?? $0 }
                    issue("Item", "\(species.name) requires \(names.joined(separator: " or ")).")
                }
                if let required = species.requiredMove, !set.moves.map(catalog.resolve).contains(catalog.resolve(required)) {
                    issue("Moves", "\(species.name) requires \(catalog.moves[catalog.resolve(required)]?.name ?? required).")
                }
                if let required = species.requiredAbility, let ability = set.ability,
                   catalog.resolve(required) != catalog.resolve(ability) {
                    issue("Ability", "\(species.name) requires \(catalog.abilities[catalog.resolve(required)]?.name ?? required).")
                }
                if let required = species.requiredTeraType, let chosen = set.stellarTera == true ? "stellar" : set.teraType?.rawValue,
                   required.lowercased() != chosen {
                    issue("Tera type", "\(species.name) must use the \(required.capitalized) Tera type.")
                }
                if let fixed = species.gender, !fixed.isEmpty, let gender = set.gender, gender != fixed {
                    issue("Gender", "\(species.name) has a fixed gender (\(fixed)). Showdown normalizes this field.", .warning)
                }
            }
            if let nickname = set.nickname, !nickname.isEmpty {
                if nickname.utf16.count > 18 {
                    issue("Nickname", "Use a nickname of at most 18 UTF-16 code units.")
                } else if !ShowdownCodec.isExportableNickname(nickname) {
                    issue("Nickname", "Use a single-line nickname without Showdown separators such as (, |, a spaced @ or a leading ===.")
                }
                if let other = catalog.species[catalog.resolve(nickname)], other.name.lowercased() == nickname.lowercased() {
                    if other.num != species?.num { issue("Nickname", "A nickname cannot impersonate another species.") }
                } else if !nicknames.insert(nickname).inserted { issue("Nickname", "Each nickname must be unique.") }
            }
            if !(1...100).contains(set.level) { issue("Level", "Enter a level from 1 to 100.") }
            if Stat.allCases.allSatisfy({ (0...252).contains(set.evs[$0]) }) {
                let total = set.evs.total
                if total > 510 {
                    issue("EVs", "Use at most 510 total EVs.")
                } else if set.level > 1 && total == 0 {
                    // Showdown's Gen 9 OU import safeguards reject these otherwise
                    // valid stat spreads. Preserve the exact values as editable drafts.
                    issue("EVs", "Showdown requires at least 1 EV above level 1 in Gen 9 OU.", .incomplete,
                          kind: .pending(.evInvestment))
                } else if set.level == 50 && total.isMultiple(of: 4) {
                    issue("EVs", "Showdown flags level 50 with an EV total divisible by 4. Review the level and EVs for Gen 9 OU.",
                          .incomplete, kind: .pending(.level50Spread))
                }
            } else { issue("EVs", "Each EV must be between 0 and 252.") }
            if !Stat.allCases.allSatisfy({ (0...31).contains(set.ivs[$0]) }) {
                issue("IVs", "Each IV must be between 0 and 31.")
            }
            if let happiness = set.happiness, !(0...255).contains(happiness) { issue("Happiness", "Enter happiness from 0 to 255.") }
            if let gender = set.gender, !["M","F","N"].contains(gender) { issue("Gender", "Choose M, F or genderless.") }
            if let nature = set.nature {
                if catalog.natures[catalog.resolve(nature)] == nil { issue("Nature", "Choose a recognized nature.") }
            } else { issue("Nature", "Choose a nature for this set.", .incomplete, kind: .pending(.nature)) }
            if let item = set.item {
                if catalog.items[catalog.resolve(item)]?.eligible != true { issue("Item", "Choose an eligible item, or clear the item.") }
            }
            if let ability = set.ability {
                let id = catalog.resolve(ability)
                if catalog.abilities[id]?.eligible != true || species?.abilities.contains(id) == false {
                    issue("Ability", "Choose an eligible ability for this form.")
                }
            } else { issue("Ability", "Choose an ability.", .incomplete, kind: .pending(.ability)) }
            let moveIDs = set.moves.map(catalog.resolve)
            if moveIDs.isEmpty { issue("Moves", "Choose at least one move.", .incomplete, kind: .pending(.moves)) }
            if moveIDs.count > 4 || Set(moveIDs).count != moveIDs.count { issue("Moves", "Use at most four distinct moves.") }
            for (index, id) in moveIDs.enumerated() {
                if let move = catalog.moves[id] {
                    if !move.eligible { issue("Moves", "\(move.name) is ineligible in Gen 9 OU.", moveIndex: index) }
                    if let species, catalog.learnsets[species.id]?.contains(id) != true {
                        issue("Moves", "\(move.name) is absent from this form’s learnset.", moveIndex: index)
                    }
                } else { issue("Moves", "Unknown move “\(id)”.", moveIndex: index, kind: .unresolvedMove) }
            }
            if !set.extraLines.isEmpty { issue("Details", "Additional Showdown fields are preserved but unchecked.", .warning) }
        }
        return result
    }
}
