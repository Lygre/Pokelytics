/// Authored starting points. The last two slots are deliberately open for
/// lookahead, and the strategy text has no influence on numerical scoring.
public enum DragoniteStrategy: String, CaseIterable, Identifiable, Sendable {
    case dance, band, encore

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dance: "Dragon Dance"
        case .band: "Choice Band"
        case .encore: "Encore"
        }
    }

    public var plan: String {
        switch self {
        case .dance:
            "Save Dragonite for a late sweep. Use Grimmsnarl’s screens and Parting Shot to buy a turn for Dragon Dance."
        case .band:
            "Attack immediately. Bring Dragonite in with Chilly Reception or Flip Turn as Galarian Slowking’s Future Sight lands."
        case .encore:
            "Catch a support move with Encore, then bring in Kingambit to use Swords Dance. Heatran’s Stealth Rock punishes switches."
        }
    }

    public var tradeOff: String {
        switch self {
        case .dance:
            "Iron Treads and Gholdengo both fear Fire attacks. Taking those hits with Dragonite early can cost it Multiscale."
        case .band:
            "Stealth Rock breaks Multiscale on entry. Clear it with Great Tusk and watch for Ghost types switching into Extreme Speed."
        case .encore:
            "Earthquake is Dragonite’s only attack. Rotom-Wash can pressure Flying types, but these four lack hazard removal."
        }
    }

    /// Reference the catalog so previews, applied sets and exported builds
    /// all use the same item, moves and stat spread. Dragonite is first.
    public var buildIDs: [String] {
        switch self {
        case .dance: ["dragonite-dance", "grimmsnarl-screens", "irontreads-support", "gholdengo-scarf"]
        case .band: ["dragonite-band", "slowkinggalar-pivot", "greattusk-bulky", "primarina-pivot"]
        case .encore: ["dragonite-encore", "kingambit-endgame", "heatran-trap", "rotomwash-pivot"]
        }
    }

    /// Fail the entire template if any build has been retired or the four
    /// builds can no longer be used together under the current rules.
    public func resolve(in catalog: Catalog) throws -> [CatalogSet] {
        let records = try buildIDs.map { id in
            guard let record = catalog.sets.first(where: { $0.id == id }), record.validated,
                  let species = catalog.effectiveSpecies(for: record.set),
                  id.hasPrefix(species.id + "-") else {
                throw EditError.invalid("The \(title) core needs a verified \(id) build. Choose another strategy.")
            }
            return record
        }
        let team = Team(catalogRevision: catalog.revision, members: records.map { Member(set: $0.set) })
        if let issue = TeamValidator.issues(team, catalog: catalog).first(where: { $0.severity != .warning }) {
            throw EditError.invalid(issue.message)
        }
        return records
    }
}
