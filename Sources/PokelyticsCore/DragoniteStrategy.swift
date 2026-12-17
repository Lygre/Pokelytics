/// Curated examples reference the current catalog. The order defines a core of
/// four, followed by two optional teammates. Nothing here changes the ranker.
public enum DragoniteStrategy: String, CaseIterable, Identifiable, Sendable {
    case dance, band, encore

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dance: "Dragon Dance · Clean up late"
        case .band: "Choice Band · Attack immediately"
        case .encore: "Encore · Create a setup turn"
        }
    }

    public var plan: String {
        switch self {
        case .dance:
            "Bring Dragonite in with Primarina’s Flip Turn. Kingambit pressures the Ghost types that can block Extreme Speed."
        case .band:
            "Bring Dragonite in with Slowking-Galar’s Chilly Reception or Meowscarada’s U-turn. Iron Treads can both set Stealth Rock and clear hazards with Rapid Spin."
        case .encore:
            "Use Encore on a support move to give Gholdengo a turn for Nasty Plot. Samurott-Hisui and Heatran can punish switches with Spikes and Stealth Rock."
        }
    }

    public var tradeOff: String {
        switch self {
        case .dance:
            "Chip damage breaks Multiscale. This Dragonite has no Roost to heal itself."
        case .band:
            "Choice Band gives immediate power but locks Dragonite into an attack. Without Heavy-Duty Boots, Stealth Rock can break Multiscale on entry."
        case .encore:
            "Earthquake is Dragonite’s only attack. It misses ordinary Flying targets."
        }
    }

    public var buildIDs: [String] {
        switch self {
        case .dance: ["dragonite-dance", "primarina-pivot", "kingambit-endgame", "dragapult-specs",
                      "greattusk-offensive", "clefable-rocks"]
        case .band: ["dragonite-band", "slowkinggalar-pivot", "meowscarada-scarf", "gholdengo-setup",
                     "irontreads-support", "rotomwash-pivot"]
        case .encore: ["dragonite-encore", "gholdengo-setup", "samurotthisui-lead", "ironvaliant-mixed",
                       "heatran-trap", "greattusk-offensive"]
        }
    }

    public func resolve(in catalog: Catalog) throws -> [CatalogSet] {
        let records = try buildIDs.map { id in
            guard let record = catalog.sets.first(where: { $0.id == id }), record.validated,
                  let species = catalog.effectiveSpecies(for: record.set), species.eligible,
                  id.hasPrefix(species.id + "-") else {
                throw BuildAroundError.invalid("This example needs the verified \(id) build.")
            }
            return record
        }
        let team = Team(catalogRevision: catalog.revision, members: records.map { Member(set: $0.set) })
        if let issue = TeamValidator.issues(team, catalog: catalog).first(where: { $0.severity != .warning }) {
            throw BuildAroundError.invalid("\(issue.field) · \(issue.message)")
        }

        // Guard the facts in the copy, even if a later catalog reuses an ID.
        let dragon = records[0].set
        let moves = records.map { Set($0.set.moves.map(catalog.resolve)) }
        let supported = switch self {
        case .dance:
            dragon.ability == "multiscale" && moves[0].isSuperset(of: ["dragondance", "extremespeed"])
                && !moves[0].contains("roost") && moves[1].contains("flipturn") && moves[2].contains("kowtowcleave")
                && moves[4].contains("rapidspin") && moves[5].contains("stealthrock")
        case .band:
            dragon.item == "choiceband" && dragon.ability == "multiscale" && moves[1].contains("chillyreception")
                && moves[2].contains("uturn") && moves[4].isSuperset(of: ["stealthrock", "rapidspin"])
        case .encore:
            moves[0].contains("encore") && moves[0].filter { catalog.moves[$0]?.category != .status } == ["earthquake"]
                && moves[1].contains("nastyplot") && moves[2].contains("ceaselessedge") && moves[4].contains("stealthrock")
        }
        guard supported else {
            throw BuildAroundError.invalid("The current builds no longer support this strategy.")
        }
        return records
    }
}
