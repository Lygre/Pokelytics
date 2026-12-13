import Foundation

public enum ImportMode: String, CaseIterable, Sendable {
    case newTeam = "New team"
    case append = "Append"
    case replace = "Replace"
}

public struct ImportDiagnostic: Identifiable, Equatable, Sendable {
    public enum Severity: String, Sendable { case blocking, warning, info }

    public let line: Int
    public let field: String
    public let severity: Severity
    public let message: String
    public let suggestion: String
    public var id: String { "\(line)-\(field)-\(severity.rawValue)-\(message)" }
}

public struct ImportPreview: Sendable {
    public let proposed: Team
    public let diagnostics: [ImportDiagnostic]
    public let overwritten: [Member]
    private let original: Team
    public var canConfirm: Bool { !diagnostics.contains { $0.severity == .blocking } }

    public init(text: String, mode: ImportMode, active: Team, catalog: Catalog) {
        var parser = ShowdownParser(catalog: catalog)
        parser.parse(text)
        var team = mode == .newTeam ? Team(catalogRevision: catalog.revision) : active
        if mode == .newTeam, let name = parser.name { team.name = name }
        overwritten = mode == .replace ? active.members : []
        team.members = (mode == .append ? active.members : []) + parser.members
        team.editRevision += 1
        if parser.members.isEmpty {
            parser.issue(1, "Roster", "No sets found.", "Enter a species on the first line.")
        }
        for issue in TeamValidator.issues(team, catalog: catalog) {
            // The roster validator also checks members that existed before an append.
            // Line 0 is reserved for an issue belonging to the team as a whole.
            let line = parser.sourceLine(for: issue)
            let severity: ImportDiagnostic.Severity
            let correction: String
            switch issue.severity {
            case .error: severity = .blocking; correction = "Correct the set or change the import mode."
            case .incomplete: severity = .info; correction = "Keep as a draft and complete the set in Builder."
            case .warning: severity = .warning; correction = "Review before using this team in competition."
            }
            parser.issue(line, issue.field, issue.message, correction, severity)
        }
        original = active
        proposed = team
        diagnostics = parser.diagnostics
    }

    public enum ConfirmationError: Error, LocalizedError {
        case blocked, stale
        public var errorDescription: String? {
            switch self {
            case .blocked: "Correct blocking issues before importing."
            case .stale: "The active team changed. Review a fresh preview."
            }
        }
    }

    public func confirmed(against current: Team) throws -> Team {
        guard canConfirm else { throw ConfirmationError.blocked }
        guard original == current else { throw ConfirmationError.stale }
        return proposed
    }
}

public enum ShowdownCodec {
    /// Showdown splits the header at " @ " and the species at the first "(".
    /// A bare @ within a nickname is safe. Include the space before the species
    /// when testing a nickname that ends with an @.
    public static func isExportableNickname(_ name: String) -> Bool {
        !name.hasPrefix("===") && !name.contains("(") && !name.contains("|")
            && !(name + " ").contains(" @ ")
            && name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
            && name == name.trimmed && name.utf16.count <= 18
    }

    /// Compare interchange content in order. Persistence identity, import spelling
    /// and the presence of an explicitly written default do not affect a battle set.
    public static func semanticallyEqual(_ lhs: Team, _ rhs: Team, catalog: Catalog) -> Bool {
        lhs.formatID == rhs.formatID && lhs.members.count == rhs.members.count
            && zip(lhs.members, rhs.members).allSatisfy { semanticallyEqual($0.set, $1.set, catalog: catalog) }
    }

    public static func semanticallyEqual(_ lhs: PokemonSet, _ rhs: PokemonSet, catalog: Catalog) -> Bool {
        normalized(lhs, catalog: catalog) == normalized(rhs, catalog: catalog)
    }

    public static func normalized(_ original: PokemonSet, catalog: Catalog) -> PokemonSet {
        var set = original
        set.species = catalog.effectiveSpecies(for: set)?.id ?? catalog.resolve(set.species)
        set.item = set.item.map(catalog.resolve)
        set.ability = set.ability.map(catalog.resolve)
        set.nature = set.nature.map(catalog.resolve) ?? "serious"
        set.moves = set.moves.map(catalog.resolve)
        set.nickname = set.nickname == catalog.species[set.species]?.name ? nil : set.nickname
        set.gender = set.gender ?? catalog.species[set.species]?.gender
        set.happiness = set.happiness ?? 255
        set.shiny = set.shiny ?? false
        set.pokeball = set.pokeball.map(Catalog.canonicalID)
        set.explicitEVStats = nil
        set.explicitIVStats = nil
        set.explicitLevel = nil
        if set.stellarTera != true {
            set.stellarTera = nil
            let species = catalog.species[set.species]
            let required = species?.requiredTeraType?.lowercased()
            if set.teraType == nil, required == "stellar" { set.stellarTera = true }
            else { set.teraType = set.teraType ?? required.flatMap(PokeType.init(rawValue:)) ?? species?.types.first }
        }
        return set
    }

    public static func export(_ team: Team, catalog: Catalog) -> String {
        team.members.map { export($0.set, catalog: catalog) }.joined(separator: "\n\n")
    }

    public static func export(_ set: PokemonSet, catalog: Catalog) -> String {
        let species = catalog.species[set.species]?.name ?? set.species
        var header = set.nickname.map { "\($0) (\(species))" } ?? species
        if let gender = set.gender, ["M", "F"].contains(gender) { header += " (\(gender))" }
        if let item = set.item { header += " @ \(catalog.items[item]?.name ?? item)" }
        var lines = [header]
        if let ability = set.ability { lines.append("Ability: \(catalog.abilities[ability]?.name ?? ability)") }
        if set.level != 100 || set.explicitLevel == true { lines.append("Level: \(set.level)") }
        if let shiny = set.shiny { lines.append("Shiny: \(shiny ? "Yes" : "No")") }
        if let happiness = set.happiness { lines.append("Happiness: \(happiness)") }
        if let ball = set.pokeball { lines.append("Pokeball: \(ball)") }
        if let tera = set.teraType { lines.append("Tera Type: \(tera.rawValue.capitalized)") }
        else if set.stellarTera == true { lines.append("Tera Type: Stellar") }
        func statLine(_ label: String, _ stats: Stats, defaultValue: Int, explicit: Set<Stat>?) {
            let entries = Stat.allCases.filter { stats[$0] != defaultValue || explicit?.contains($0) == true }
            if !entries.isEmpty {
                lines.append("\(label): " + entries.map { "\(stats[$0]) \(shortStatName($0))" }.joined(separator: " / "))
            }
        }
        statLine("EVs", set.evs, defaultValue: 0, explicit: set.explicitEVStats)
        if let nature = set.nature { lines.append("\(catalog.natures[nature]?.name ?? nature) Nature") }
        statLine("IVs", set.ivs, defaultValue: 31, explicit: set.explicitIVStats)
        lines += set.extraLines
        lines += set.moves.map { "- \(catalog.moves[$0]?.name ?? $0)" }
        return lines.joined(separator: "\n")
    }

    private static func shortStatName(_ stat: Stat) -> String {
        switch stat {
        case .hp: "HP"
        case .atk: "Atk"
        case .def: "Def"
        case .spa: "SpA"
        case .spd: "SpD"
        case .spe: "Spe"
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

private struct ShowdownParser {
    private struct SourceLines {
        let lead: Int
        var fields: [String: Int] = [:]
        var moves: [Int] = []
    }

    let catalog: Catalog
    var diagnostics: [ImportDiagnostic] = []
    var name: String?
    var members: [Member] = []
    private var sources: [UUID: SourceLines] = [:]

    init(catalog: Catalog) { self.catalog = catalog }

    // Legality runs after form resolution, so it needs the source of each ordered
    // move and field. Missing fields still belong to the set's opening line.
    func sourceLine(for issue: ValidationIssue) -> Int {
        guard let id = issue.memberID, let source = sources[id] else { return 0 }
        if let index = issue.moveIndex, source.moves.indices.contains(index) { return source.moves[index] }
        return source.fields[issue.field.lowercased()] ?? source.lead
    }

    mutating func issue(_ line: Int, _ field: String, _ message: String, _ suggestion: String,
                        _ severity: ImportDiagnostic.Severity = .blocking) {
        diagnostics.append(.init(line: line, field: field, severity: severity, message: message, suggestion: suggestion))
    }

    mutating func parse(_ text: String) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var atStart = true
        var hasHeader = false
        for (index, raw) in normalized.components(separatedBy: "\n").enumerated() {
            let line = raw.trimmed
            let number = index + 1
            if line.isEmpty || line == "---" {
                atStart = true
            } else if line.hasPrefix("===") {
                if hasHeader || !members.isEmpty {
                    issue(number, "Team header", "Multiple teams in one import.", "Import one team at a time.")
                }
                hasHeader = true
                parseHeader(line, at: number)
            } else if atStart {
                let member = Member(set: parseLead(line, at: number))
                sources[member.id] = SourceLines(lead: number)
                members.append(member)
                atStart = false
            } else {
                let last = members.count - 1
                var set = members[last].set
                parseField(line, at: number, memberID: members[last].id, into: &set)
                members[last].set = set
            }
        }
        // Resolve only after the full set has supplied its ability, item and ordered moves.
        for index in members.indices {
            let member = members[index]
            guard let form = catalog.effectiveSpecies(for: member.set), form.id != member.set.species else { continue }
            members[index].set.species = form.id
            issue(sources[member.id]?.lead ?? 0, "Species", "Showdown uses \(form.name) for this build.",
                  "Confirm this starting form or edit the set.", .info)
        }
    }

    mutating func parseHeader(_ line: String, at number: Int) {
        guard line.count >= 6, line.hasSuffix("===") else {
            issue(number, "Team header", "Unclosed team header.", "Use === [gen9ou] Team name ===.")
            return
        }
        var title = String(line.dropFirst(3).dropLast(3)).trimmed
        if title.hasPrefix("[") {
            guard let end = title.firstIndex(of: "]") else {
                issue(number, "Format", "Unclosed format ID.", "Use [gen9ou].")
                return
            }
            let format = String(title[title.index(after: title.startIndex)..<end])
            if catalog.resolve(format) != "gen9ou" {
                issue(number, "Format", "This team declares \(format).", "Import a Gen 9 OU singles team.")
            }
            title = String(title[title.index(after: end)...]).trimmed
        }
        name = title.isEmpty ? nil : title
    }

    mutating func parseLead(_ line: String, at number: Int) -> PokemonSet {
        var lead = line
        var held: String?
        // Retain compact "species@item" input while ignoring @ inside a nickname.
        let itemStart = lead.lastIndex(of: ")") ?? lead.startIndex
        if let at = lead[itemStart...].firstIndex(of: "@") {
            let value = String(lead[lead.index(after: at)...]).trimmed
            lead = String(lead[..<at]).trimmed
            if value.isEmpty {
                issue(number, "Item", "Empty held item after @.", "Remove @ for an itemless set.")
            } else if value.contains("@") {
                issue(number, "Item", "Repeated held item marker.", "Use a single @ before the held item.")
            } else if catalog.resolve(value) != "noitem" {
                held = lookup(value, keys: catalog.items, field: "Item", line: number)
            }
        }
        var gender: String?
        if let marker = ["M", "F"].first(where: { lead.hasSuffix(" (\($0))") }) {
            lead = String(lead.dropLast(4)).trimmed
            gender = marker
            if lead.hasSuffix(" (M)") || lead.hasSuffix(" (F)") {
                issue(number, "Gender", "Repeated gender marker.", "Keep a single (M) or (F) after the species.")
            }
        }
        var nickname: String?
        var species = lead
        if lead.hasSuffix(")"), let open = lead.lastIndex(of: "(") {
            species = String(lead[lead.index(after: open)..<lead.index(before: lead.endIndex)]).trimmed
            let candidate = String(lead[..<open]).trimmed
            nickname = candidate.isEmpty ? nil : candidate
        }
        let id = lookup(species, keys: catalog.species, field: "Species", line: number)
        return PokemonSet(species: id, nickname: nickname, gender: gender, item: held)
    }

    mutating func lookup<T>(_ value: String, keys: [String: T], field: String, line: Int) -> String {
        let id = catalog.resolve(value)
        if keys[id] != nil { return id }
        issue(line, field, "Unrecognized \(field.lowercased()) ‘\(value)’.", "Check the spelling against the catalog.")
        return value
    }

    mutating func parseField(_ line: String, at number: Int, memberID: UUID, into set: inout PokemonSet) {
        if line.hasPrefix("-") || line.hasPrefix("~") {
            sources[memberID]?.moves.append(number)
            let value = String(line.dropFirst()).trimmed
            let move = lookup(value, keys: catalog.moves, field: "Move", line: number)
            if set.moves.contains(move) { issue(number, "Move", "Duplicate move ‘\(value)’.", "Choose a distinct move.") }
            if set.moves.count >= 4 { issue(number, "Move", "Too many moves.", "Keep up to four ordered moves.") }
            set.moves.append(move)
            return
        }

        let key: String
        let value: String
        if !line.contains(":"), line.lowercased().hasSuffix(" nature") {
            key = "nature"
            value = String(line.dropLast(7)).trimmed
        } else if let colon = line.firstIndex(of: ":") {
            let label = String(line[..<colon]).trimmed.lowercased()
            key = label == "trait" ? "ability" : label
            value = String(line[line.index(after: colon)...]).trimmed
        } else {
            issue(number, "Line", "Unrecognized line ‘\(line)’.", "Use Field: value, - Move, or a blank line between sets.")
            return
        }

        guard ["ability", "nature", "level", "happiness", "shiny", "tera type", "pokeball", "poké ball", "pokéball", "evs", "ivs"].contains(key) else {
            set.extraLines.append(line)
            issue(number, key, "Preserved unsupported field ‘\(key)’.", "Check its meaning before export.", .warning)
            return
        }
        let canonicalKey = ["pokéball", "poké ball"].contains(key) ? "pokeball" : key
        if sources[memberID]?.fields.updateValue(number, forKey: canonicalKey) != nil {
            issue(number, key, "Repeated field ‘\(key)’.", "Keep a single value for this field.")
        }
        switch canonicalKey {
        case "ability": set.ability = lookup(value, keys: catalog.abilities, field: "Ability", line: number)
        case "nature": set.nature = lookup(value, keys: catalog.natures, field: "Nature", line: number)
        case "level", "happiness":
            let bounds = key == "level" ? 1...100 : 0...255
            guard let integer = Int(value), bounds.contains(integer) else {
                issue(number, key, "Invalid \(key) ‘\(value)’.", "Enter a whole number from \(bounds.lowerBound) to \(bounds.upperBound).")
                return
            }
            if key == "level" { set.level = integer; set.explicitLevel = true }
            else { set.happiness = integer }
        case "shiny":
            switch value.lowercased() {
            case "yes": set.shiny = true
            case "no": set.shiny = false
            default: issue(number, key, "Invalid shiny state.", "Use Yes or No.")
            }
        case "tera type":
            if value.lowercased() == "stellar" { set.stellarTera = true; set.teraType = nil }
            else if let type = PokeType(rawValue: value.lowercased()) { set.teraType = type; set.stellarTera = nil }
            else { issue(number, key, "Unknown Tera type ‘\(value)’.", "Use a recognized type or Stellar.") }
        case "pokeball":
            if value.isEmpty { issue(number, key, "Missing Poké Ball name.", "Enter a ball or remove the field.") }
            else { set.pokeball = value }
        case "evs", "ivs": parseStats(value, at: number, isEV: key == "evs", into: &set)
        default: break
        }
    }

    mutating func parseStats(_ value: String, at line: Int, isEV: Bool, into set: inout PokemonSet) {
        var supplied: Set<Stat> = []
        var stats: Stats = isEV ? .zero : .perfect
        let bounds = isEV ? 0...252 : 0...31
        let label = isEV ? "EVs" : "IVs"
        for entry in value.components(separatedBy: "/") {
            let pair = entry.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
            guard pair.count == 2, let stat = Self.stat(named: String(pair[1])),
                  let quantity = Int(pair[0]), bounds.contains(quantity) else {
                issue(line, label, "Invalid entry ‘\(entry.trimmed)’.", "Use an integer from 0 to \(bounds.upperBound) and a stat abbreviation.")
                continue
            }
            if !supplied.insert(stat).inserted {
                issue(line, label, "Repeated stat \(stat.rawValue).", "List each stat once.")
            }
            stats[stat] = quantity
        }
        if isEV {
            set.evs = stats
            set.explicitEVStats = supplied
            if stats.total > 510 { issue(line, label, "EVs total \(stats.total).", "Use at most 510 EVs.") }
        } else { set.ivs = stats; set.explicitIVStats = supplied }
    }

    static func stat(named name: String) -> Stat? {
        // Accept "Sp. Def" and full names without discarding stray numbers or signs.
        switch name.lowercased().filter({ !$0.isWhitespace && $0 != "." }) {
        case "hp", "hitpoints": .hp
        case "atk", "attack": .atk
        case "def", "defense": .def
        case "spa", "spatk", "satk", "specialattack": .spa
        case "spd", "spdef", "sdef", "specialdefense": .spd
        case "spe", "speed": .spe
        default: nil
        }
    }
}
