import Foundation
import CSQLite

struct FormRule: Codable, Hashable, Sendable {
    enum Field: String, Codable, Sendable { case ability, item, move }
    let field: Field
    let value, target: String
}

public struct SpeciesRecord: Codable, Sendable, Hashable, Identifiable {
    private(set) var formRules: [FormRule]?
    public let id, name: String
    public let requiredItems: [String]?
    public let requiredMove, requiredAbility, requiredTeraType, gender: String?
    public let maxHP: Int?
    public let num: Int
    public let types: [PokeType]
    public let baseStats: Stats
    public let abilities: [String]
    public let eligible: Bool

    // Keep browsing separate from legality, persisted sets and the battle-data revision.
    fileprivate static let additionalIDs: Set<String>? = {
        guard let url = Bundle.module.url(forResource: "species-picker", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let groups = try? JSONDecoder().decode([String: [String]].self, from: data),
              Set(groups.keys) == ["cosmetic", "NFE", "LC"] else { return nil }
        return Set(groups.values.joined())
    }()

    public var isRegularChoice: Bool { eligible && Self.additionalIDs?.contains(id) == false }

    public init(id: String, name: String, num: Int, types: [PokeType], baseStats: Stats = .zero,
                abilities: [String] = [], eligible: Bool = true, maxHP: Int? = nil,
                requiredItems: [String]? = nil, requiredMove: String? = nil, requiredAbility: String? = nil,
                requiredTeraType: String? = nil, gender: String? = nil) {
        self.requiredItems = requiredItems; self.requiredMove = requiredMove; self.requiredAbility = requiredAbility
        self.requiredTeraType = requiredTeraType; self.gender = gender
        self.maxHP = maxHP; self.id = id; self.name = name; self.num = num; self.types = types
        self.baseStats = baseStats; self.abilities = abilities; self.eligible = eligible
    }
}
public enum MoveCategory: String, Codable, CaseIterable, Sendable {
    case physical, special, status
}
public struct MoveRecord: Codable, Sendable, Hashable, Identifiable {
    public let id, name: String
    public let type: PokeType
    public let category: MoveCategory
    public let power, accuracy: Int?
    /// Base priority from the pinned move. A missing value is different from priority zero.
    public let priority: Int?
    public let effect: String
    public let ordinaryDamage, eligible: Bool
    public init(id: String, name: String, type: PokeType, category: MoveCategory, power: Int? = nil,
                accuracy: Int? = nil, effect: String = "", ordinaryDamage: Bool = true, eligible: Bool = true,
                priority: Int? = nil) {
        self.priority = priority
        self.id = id; self.name = name; self.type = type; self.category = category; self.power = power
        self.accuracy = accuracy; self.effect = effect; self.ordinaryDamage = ordinaryDamage; self.eligible = eligible
    }
}
public struct EffectRecord: Codable, Sendable, Hashable, Identifiable {
    public let id, name, effect: String
    public let eligible: Bool
    public init(id: String, name: String, effect: String = "", eligible: Bool = true) {
        self.id = id; self.name = name; self.effect = effect; self.eligible = eligible
    }
}
public struct NatureRecord: Codable, Sendable, Hashable, Identifiable {
    public let id, name: String
    public let plus, minus: Stat?
    public init(id: String, name: String, plus: Stat? = nil, minus: Stat? = nil) {
        self.id = id; self.name = name; self.plus = plus; self.minus = minus
    }
}
public struct CatalogSet: Codable, Sendable, Hashable, Identifiable {
    public let id, purpose, source: String
    /// Authored strategic guidance is distinct from mechanical evidence inferred from the build.
    public let role, strategyID, partners, drawback: String
    public let set: PokemonSet
    public let validated: Bool
    public init(id: String, purpose: String, set: PokemonSet, validated: Bool, source: String = "",
                role: String = "", strategyID: String = "", partners: String = "", drawback: String = "") {
        self.role = role; self.strategyID = strategyID; self.partners = partners; self.drawback = drawback
        self.id = id; self.purpose = purpose; self.set = set; self.validated = validated; self.source = source
    }
}

public enum CatalogError: LocalizedError {
    case missing, incompatible, incomplete, corrupt(String)
    public var errorDescription: String? {
        switch self {
        case .missing: "The reference catalog is missing. Reinstall the app to restore it. Saved teams are stored separately."
        case .incompatible: "This catalog uses an incompatible format or schema. Install the matching app and catalog."
        case .incomplete: "The release catalog is incomplete. Regenerate it from the pinned Showdown revision."
        case .corrupt(let detail): "The reference catalog could not be read (\(detail)). Reinstall the app to restore it."
        }
    }
}

public struct Catalog: Sendable {
    public static let pinnedRevision = "24c80eefdadc02bbcac1d3a3e69c9f89dad244f7"
    /// Keys saved-team review and compiled analysis. The generator fingerprint changes with the logical data.
    public let revision: String
    public let sourceRevision: String
    public let complete: Bool
    public let species: [String: SpeciesRecord]
    public let moves: [String: MoveRecord]
    public let items, abilities: [String: EffectRecord]
    public let natures: [String: NatureRecord]
    public let sets: [CatalogSet]
    public let learnsets: [String: Set<String>]
    public let aliases: [String: String]

    public init(revision: String, species: [String: SpeciesRecord] = [:], moves: [String: MoveRecord] = [:],
                items: [String: EffectRecord] = [:], abilities: [String: EffectRecord] = [:],
                natures: [String: NatureRecord] = [:], sets: [CatalogSet] = [],
                learnsets: [String: Set<String>] = [:], aliases: [String: String] = [:], complete: Bool = false, sourceRevision: String? = nil) {
        self.sourceRevision = sourceRevision ?? revision
        self.revision = revision; self.species = species; self.moves = moves; self.items = items
        self.abilities = abilities; self.natures = natures; self.sets = sets; self.learnsets = learnsets
        self.aliases = aliases; self.complete = complete
    }

    public static func canonicalID(_ text: String) -> String {
        String(decoding: text.lowercased().utf8.filter { (97...122).contains($0) || (48...57).contains($0) }, as: UTF8.self)
    }
    public func resolve(_ text: String) -> String {
        let id = Self.canonicalID(text)
        return aliases[id] ?? id
    }

    public func speciesChoices(matching query: String = "", eligibleOnly: Bool = true,
                               includeAdditional: Bool = false) -> [SpeciesRecord] {
        let term = resolve(query)
        return species.values.filter {
            (!eligibleOnly || $0.eligible) &&
            (includeAdditional || SpeciesRecord.additionalIDs?.contains($0.id) == false) &&
            (term.isEmpty || $0.id.contains(term) || $0.name.localizedCaseInsensitiveContains(query))
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    /// The validator determines the starting form before checking typing and eligibility.
    public func effectiveSpecies(for set: PokemonSet) -> SpeciesRecord? {
        guard let selected = species[resolve(set.species)] else { return nil }
        guard let rules = selected.formRules else { return selected }
        for rule in rules {
            let matches = switch rule.field {
            case .item: set.item.map(resolve) == rule.value
            case .ability: set.ability.map(resolve) == rule.value
            case .move: set.moves.contains { resolve($0) == rule.value }
            }
            if matches { return species[rule.target] }
        }
        return selected
    }

    public static func bundled() throws -> Catalog {
        guard let url = Bundle.module.url(forResource: "catalog", withExtension: "sqlite") else { throw CatalogError.missing }
        #if DEBUG
        return try load(from: url, requireComplete: false)
        #else
        return try load(from: url, requireComplete: true)
        #endif
    }
    public static func load(from url: URL, requireComplete: Bool = false) throws -> Catalog {
        let db = try ReadOnlyDatabase(url: url)
        var metadata: [String: String] = [:]
        try db.rows("SELECT key,value FROM metadata", columns: 2) { metadata[$0[0]] = $0[1] }
        guard metadata["schemaVersion"] == "2", metadata["formatID"] == "gen9ou",
              let sourceRevision = metadata["revision"], !sourceRevision.isEmpty,
              let fingerprint = metadata["contentRevision"], !fingerprint.isEmpty else { throw CatalogError.incompatible }
        let complete = metadata["complete"] == "true"
        if requireComplete && !complete { throw CatalogError.incomplete }
        if complete && sourceRevision != pinnedRevision { throw CatalogError.incompatible }
        var species: [String: SpeciesRecord] = [:], moves: [String: MoveRecord] = [:]
        var items: [String: EffectRecord] = [:], abilities: [String: EffectRecord] = [:]
        var natures: [String: NatureRecord] = [:], sets: [CatalogSet] = []
        var aliases: [String: String] = [:], learnsets: [String: Set<String>] = [:]
        let decoder = JSONDecoder()
        try db.rows("SELECT kind,id,payload FROM records ORDER BY kind,id", columns: 3) { row in
            let id = row[1], data = Data(row[2].utf8)
            func decode<T: Decodable & Identifiable>(_ type: T.Type) throws -> T where T.ID == String {
                do {
                    let value = try decoder.decode(type, from: data)
                    guard value.id == id else { throw CatalogError.corrupt(id) }
                    return value
                } catch { throw CatalogError.corrupt("invalid \(row[0]) record \(id)") }
            }
            switch row[0] {
            case "species": species[id] = try decode(SpeciesRecord.self)
            case "move": moves[id] = try decode(MoveRecord.self)
            case "item": items[id] = try decode(EffectRecord.self)
            case "ability": abilities[id] = try decode(EffectRecord.self)
            case "nature": natures[id] = try decode(NatureRecord.self)
            case "set": sets.append(try decode(CatalogSet.self))
            default: throw CatalogError.corrupt("unknown record kind")
            }
        }
        try db.rows("SELECT alias,target FROM aliases", columns: 2) { aliases[$0[0]] = $0[1] }
        try db.rows("SELECT species,move FROM learnsets", columns: 2) { row in
            guard species[row[0]] != nil, moves[row[1]] != nil else { throw CatalogError.corrupt("orphan learnset entry") }
            learnsets[row[0], default: []].insert(row[1])
        }
        if complete {
            guard let additional = SpeciesRecord.additionalIDs, !additional.isEmpty,
                  additional.isSubset(of: species.keys) else { throw CatalogError.corrupt("species picker") }
            guard species.count >= 500, moves.count >= 400, learnsets.count >= 300, sets.count >= 120,
                  moves.values.allSatisfy({ $0.priority != nil }),
                  sets.allSatisfy({ $0.validated && !$0.role.isEmpty && !$0.strategyID.isEmpty &&
                      !$0.partners.isEmpty && !$0.purpose.isEmpty && !$0.drawback.isEmpty }) else {
                throw CatalogError.incomplete
            }
        }
        return Catalog(revision: sourceRevision + "/" + fingerprint, species: species, moves: moves, items: items, abilities: abilities,
                       natures: natures, sets: sets, learnsets: learnsets, aliases: aliases, complete: complete, sourceRevision: sourceRevision)
    }
}

// The handle never escapes the synchronous loader. Search works with a Sendable value snapshot.
private final class ReadOnlyDatabase {
    private let handle: OpaquePointer
    init(url: URL) throws {
        var pointer: OpaquePointer?
        let status = sqlite3_open_v2(url.path, &pointer, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        guard status == SQLITE_OK, let pointer else {
            if let pointer { sqlite3_close(pointer) }
            throw CatalogError.corrupt("SQLite open error \(status)")
        }
        handle = pointer
    }
    deinit { sqlite3_close(handle) }
    func rows(_ sql: String, columns: Int, visit: ([String]) throws -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw CatalogError.corrupt(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return }
            guard status == SQLITE_ROW else { throw CatalogError.corrupt("SQLite read error \(status)") }
            let row = try (0..<columns).map { index in
                guard let bytes = sqlite3_column_text(statement, Int32(index)) else { throw CatalogError.corrupt("unexpected null") }
                return String(cString: bytes)
            }
            try visit(row)
        }
    }
}

/// Build once per collection. The live search runs on canonical strings without
/// reclassifying every move each time the user types a character.
public struct SetLibraryIndex: Sendable {
    public struct Group: Identifiable, Sendable {
        public let id, name: String
        public let variantCount: Int
        public let records: [CatalogSet]
    }

    private struct Entry: Sendable {
        let record: CatalogSet
        let roles: Set<String>
        let terms: [String]
    }

    private let catalog: Catalog
    private let entries: [String: [Entry]]
    public let speciesIDs: [String]
    public let roles: [String]

    /// A non-nil collection, even an empty one, selects the player's local builds.
    /// Never infer upstream validation from a saved team's origin or name.
    public init(catalog: Catalog, localTeams: [Team]? = nil) {
        self.catalog = catalog
        let records = localTeams.map { teams in
            teams.flatMap { team in
                team.members.map { member in
                    CatalogSet(id: "saved/\(team.id.uuidString)/\(member.id.uuidString)", purpose: team.name,
                               set: member.set, validated: false, source: "Saved team")
                }
            }
        } ?? catalog.sets.filter(\.validated)
        var buckets: [String: [Entry]] = [:]
        var labels = Set<String>()
        for record in records {
            let set = record.set
            let species = catalog.effectiveSpecies(for: set)
            let id = species?.id ?? catalog.resolve(set.species)
            var tags = Set(RoleEvidence.collect(set: set, catalog: catalog).keys.map(\.label))
            if !record.role.isEmpty { tags.insert(record.role) }
            labels.formUnion(tags)
            var fields = [id, record.id, record.strategyID, record.purpose, set.nickname ?? "",
                          set.item ?? "", set.ability ?? "", set.nature ?? "", set.teraType?.rawValue ?? ""]
            fields.append(contentsOf: tags)
            fields.append(contentsOf: set.moves)
            let entry = Entry(record: record, roles: tags, terms: fields.map(Catalog.canonicalID))
            buckets[id, default: []].append(entry)
        }
        entries = buckets
        speciesIDs = buckets.keys.sorted()
        roles = labels.sorted()
    }

    public func groups(matching query: String = "", species: String? = nil, role: String? = nil) -> [Group] {
        let term = Catalog.canonicalID(query)
        let selected = species.map(catalog.resolve)
        let alias = catalog.resolve(query)
        return speciesIDs.compactMap { id in
            guard selected == nil || selected == id, let variants = entries[id] else { return nil }
            let records = variants.filter { entry in
                if let role, !entry.roles.contains(role) { return false }
                return term.isEmpty || alias == id || entry.terms.contains { $0.contains(term) || $0 == alias }
            }.map(\.record)
            guard !records.isEmpty else { return nil }
            let name = catalog.species[id]?.name ?? (id.isEmpty ? "Unspecified species" : id)
            return Group(id: id, name: name, variantCount: variants.count, records: records)
        }
    }
}
