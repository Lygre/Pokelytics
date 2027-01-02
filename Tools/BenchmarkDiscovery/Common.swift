import Foundation
import PokelyticsCore

typealias JSON = [String: Any]

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

func check(_ ok: Bool, _ message: @autoclosure () -> String) throws {
    if !ok { throw Failure(message()) }
}

func nullable<T>(_ x: T?) -> Any { x.map { $0 as Any } ?? NSNull() }
func encode(_ obj: Any, to file: URL) throws {
    try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
        .write(to: file, options: .atomic)
}
func read<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T {
    try JSONDecoder().decode(type, from: Data(contentsOf: url))
}
func note(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
func elapsed(_ start: UInt64) -> Double { Double(now() - start) / 1e6 }

struct Manifest: Decodable {
    let catalogDigest, showdownRevision, format: String
    let rows: [Fixture]
}
struct ExpectedSet: Decodable {
    let species, item, ability, nature, teraType: String
    let gender: String?
    let moves: [String]
    let evs, ivs: [String: Int]
}
struct Fixture: Decodable {
    let id, slug, variant, showdownFile: String
    let archived: Bool
    let members: Int
    let moves, resist, features: [String]
    let support: String?
    let sets: [ExpectedSet]
    var finishMoves: [String] {
        switch slug {
        case "trick-room": ["trickroom"]
        case "grassy-terrain-bo": ["grassyglide"]
        case "standard-sun": ["rapidspin"]
        default: moves
        }
    }
}

struct Lab {
    let kit, output: URL
    let catalog: Catalog
    let index: RecommendationIndex
    let builds: [CatalogSet]
    let byID: [String: CatalogSet]
    let fixtures: [Fixture]
    init(kit: URL, output: URL) throws {
        self.kit = kit
        self.output = output
        let m = try read(Manifest.self, kit.appendingPathComponent("reference-cores.json"))
        fixtures = m.rows
        let c = try Catalog.load(from: URL(fileURLWithPath: "Sources/PokelyticsCore/Resources/catalog.sqlite"),
                                 requireComplete: true)
        try check(c.revision == m.showdownRevision + "/" + m.catalogDigest && c.sourceRevision == m.showdownRevision &&
                  m.format == "gen9ou" && ScoringProfile.version == 1, "wrong catalog, format or profile")
        catalog = c
        index = RecommendationIndex(catalog: c)
        builds = c.sets.filter(\.validated).sorted { $0.id < $1.id }
        byID = Dictionary(uniqueKeysWithValues: builds.map { ($0.id, $0) })
        try check(builds.count == 124 && c.sets.count == builds.count, "catalog domain changed")
        try check(builds.allSatisfy { c.effectiveSpecies(for: $0.set)?.eligible == true }, "ineligible build")
    }

    func parse(_ source: String) throws -> Team {
        let empty = Team()
        let preview = ImportPreview(text: source, mode: .newTeam, active: empty, catalog: catalog)
        try check(preview.canConfirm, "import failed \(preview.diagnostics)")
        return try preview.confirmed(against: empty)
    }
    func restore(_ team: Team, label: String, file: URL) throws -> String {
        // Persist the complete model, including identities and locks, before checking the text boundary.
        let saved = TeamVersion(team: team, operation: .saved)
        try JSONEncoder().encode(saved).write(to: file, options: .atomic)
        let version = try read(TeamVersion.self, file)
        try check(version == saved && version.operation == .saved && team.validForStorage, label + " saved version")
        guard let copy = version.team else { throw Failure(label + " missing save") }
        try check(copy == team, "\(label) disk round trip")
        let text = ShowdownCodec.export(copy, catalog: catalog)
        let again = try parse(text)
        try check(ShowdownCodec.semanticallyEqual(copy, again, catalog: catalog) &&
                  ShowdownCodec.export(again, catalog: catalog) == text &&
                  copy.members.map(\.set.moves) == again.members.map(\.set.moves), "\(label) export/reimport")
        return text
    }
    func root(_ r: Fixture, local: Bool = false) throws -> Team {
        let url = local ? URL(fileURLWithPath: "Fixtures/SmogonCores/\(r.id).txt")
                        : kit.appendingPathComponent(r.showdownFile)
        let t = try parse(String(contentsOf: url, encoding: .utf8))
        try check(t.members.count == r.members && t.members.count == r.sets.count, r.id)
        if !local {
            for (i, m) in t.members.enumerated() {
                let s = m.set, e = r.sets[i], key = Catalog.canonicalID
                let form = catalog.effectiveSpecies(for: s)!
                let tag = "\(r.id) member \(i+1)"
                try check(form.id == key(e.species) && s.species == key(e.species), tag + " form \(s.species)")
                try check(s.item == key(e.item) && s.nature == key(e.nature) &&
                          s.ability == key(e.ability) && s.teraType?.rawValue == key(e.teraType) &&
                          s.level == 100 && (s.gender ?? form.gender) == (e.gender ?? form.gender),
                          tag + " fields \(s)")
                try check(s.moves == e.moves.map(key), tag + " ordered moves \(s.moves)")
                for stat in Stat.allCases {
                    try check(s.ivs[stat] == (e.ivs[stat.rawValue] ?? 31) &&
                              s.evs[stat] == (e.evs[stat.rawValue] ?? 0), tag + " \(stat)")
                }
                try check(Set((s.explicitIVStats ?? []).map(\.rawValue)) == Set(e.ivs.keys), tag + " explicit IVs")
                try check(!m.locked, tag + " unexpected lock")
            }
        }
        return t
    }
    func subset(_ builds: [CatalogSet]) -> Catalog {
        let c = catalog
        return Catalog(revision: c.revision, species: c.species, moves: c.moves, items: c.items,
                       abilities: c.abilities, natures: c.natures, sets: builds,
                       learnsets: c.learnsets, aliases: c.aliases, complete: true, sourceRevision: c.sourceRevision)
    }
    func appended(_ team: Team, _ ids: [String]) -> Team {
        var t = team
        t.members += ids.map { Member(set: byID[$0]!.set) }
        return t
    }
    func score(_ root: Team, _ team: Team, _ tier: RecommendationEvidence = .complete) -> Int {
        TeamScorer.compare(before: TeamAnalyzer.analyze(root, catalog: catalog),
                           after: TeamAnalyzer.analyze(team, catalog: catalog), evidence: tier).quarterPoints
    }
    func legal(_ team: Team, preserving root: Team) throws {
        try check(team.members.count == 6 && team.members.prefix(root.members.count).elementsEqual(root.members),
                  "size or fixed prefix changed")
        try check(Set(team.members.map { catalog.effectiveSpecies(for: $0.set)!.num }).count == 6, "Species Clause")
        let issues = TeamValidator.issues(team, catalog: catalog).filter { $0.severity != .warning }
        try check(issues.isEmpty, "roster issues \(issues)")
    }
}
