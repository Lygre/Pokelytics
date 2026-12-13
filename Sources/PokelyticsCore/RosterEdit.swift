import Foundation

public enum EditKind: String, CaseIterable, Sendable {
    case move, item, ability, nature, evs
}

public enum EditField: Hashable, Sendable {
    case move(Int), item, ability, nature, evs
    public static let all: Set<Self> = [.move(0), .move(1), .move(2), .move(3), .item, .ability, .nature, .evs]
    public var kind: EditKind {
        switch self {
        case .move: .move
        case .item: .item
        case .ability: .ability
        case .nature: .nature
        case .evs: .evs
        }
    }
    public var index: Int {
        switch self {
        case .move(let i): i
        case .item: 4
        case .ability: 5
        case .nature: 6
        case .evs: 7
        }
    }
    public func value(in set: PokemonSet, catalog: Catalog) -> String {
        switch self {
        case .move(let i):
            guard set.moves.indices.contains(i) else { return "Empty" }
            return catalog.moves[catalog.resolve(set.moves[i])]?.name ?? set.moves[i]
        case .item: return set.item.flatMap { catalog.items[catalog.resolve($0)]?.name } ?? "None"
        case .nature: return set.nature.flatMap { catalog.natures[catalog.resolve($0)]?.name } ?? "None"
        case .ability: return set.ability.flatMap { catalog.abilities[catalog.resolve($0)]?.name } ?? "None"
        case .evs: return Stat.allCases.filter { set.evs[$0] > 0 }.map {
            "\(set.evs[$0]) \($0.rawValue.uppercased())"
        }.joined(separator: " / ")
        }
    }
    func project(_ source: PokemonSet, onto result: inout PokemonSet) {
        switch self {
        case .move(let i):
            guard source.moves.indices.contains(i) else { return }
            if result.moves.indices.contains(i) { result.moves[i] = source.moves[i] }
            else if i == result.moves.count { result.moves.append(source.moves[i]) }
        case .item: result.item = source.item
        case .ability: result.ability = source.ability
        case .nature: result.nature = source.nature
        case .evs:
            result.evs = source.evs
            if let original = result.explicitEVStats {
                result.explicitEVStats = original.union(Stat.allCases.filter { source.evs[$0] != 0 })
            }
        }
    }
}

public struct MemberEdit: Sendable, Hashable {
    public let memberID: UUID
    public let original, proposed: PokemonSet
    public let fields: Set<EditField>
    public let exactTemplateID: String?
    public let projectedTemplateID: String?
    let key: String

    /// Reconstruct from the permitted fields. This also rejects accidental replacement
    /// of unknown import lines, cosmetic fields, explicit defaults and starting forms.
    init?(member: Member, proposed: PokemonSet, catalog: Catalog, template: CatalogSet? = nil) {
        let old = member.set
        guard !member.locked, old.moves.count <= proposed.moves.count, proposed.moves.count <= 4,
              let species = catalog.effectiveSpecies(for: old),
              species.id == catalog.effectiveSpecies(for: proposed)?.id else { return nil }
        var changes = Set<EditField>()
        if old.item.map(catalog.resolve) != proposed.item.map(catalog.resolve) { changes.insert(.item) }
        if old.ability.map(catalog.resolve) != proposed.ability.map(catalog.resolve) { changes.insert(.ability) }
        if old.nature.map(catalog.resolve) != proposed.nature.map(catalog.resolve) { changes.insert(.nature) }
        if old.evs != proposed.evs { changes.insert(.evs) }
        let previous = old.moves.map(catalog.resolve)
        for (i, move) in proposed.moves.map(catalog.resolve).enumerated() where i >= previous.count || move != previous[i] {
            guard !previous.contains(move) else { return nil }
            changes.insert(.move(i))
        }
        guard !changes.isEmpty else { return nil }
        var reconstructed = old
        let sorted = changes.sorted { $0.index < $1.index }
        for field in sorted { field.project(proposed, onto: &reconstructed) }
        guard reconstructed == proposed else { return nil }
        memberID = member.id
        original = old
        self.proposed = proposed
        fields = changes
        exactTemplateID = template?.validated == true && template?.set == proposed ? template?.id : nil
        projectedTemplateID = exactTemplateID == nil ? template?.id : nil
        // Canonical IDs only. The separator precedes digits and letters, so
        // a prefix such as "thunder" sorts before "thunderfang" in a tie.
        func canonical(_ field: EditField) -> String {
            switch field {
            case .move(let i): catalog.resolve(proposed.moves[i])
            case .item: proposed.item.map(catalog.resolve) ?? ""
            case .ability: proposed.ability.map(catalog.resolve) ?? ""
            case .nature: proposed.nature.map(catalog.resolve) ?? ""
            case .evs: Stat.allCases.map { String(format: "%03d", proposed.evs[$0]) }.joined()
            }
        }
        key = species.id + sorted.map { "#\($0.index)=\(canonical($0))" }.joined() + "#\(member.id)"
    }
}
