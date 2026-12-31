import Foundation
import PokelyticsCore

struct ReferenceChange {
    let fields: [EditField]
    let key: String
}

/// Keep the actual sets for membership checks, and enumerate each canonical
/// option once. Template projections and products may reach the same member.
struct ReferenceDomain {
    var options: [String: PokemonSet] = [:]
    var actual = Set<PokemonSet>()
    var provenance: [String: [String]] = [:]

    mutating func insert(_ set: PokemonSet, change: ReferenceChange, via source: String) {
        if actual.insert(set).inserted, options[change.key] == nil { options[change.key] = set }
        provenance[change.key, default: []].append(source)
    }
}

extension ReferenceEvidence {
    /// Construct the full independent Cartesian domain before considering any
    /// goals. A bad hand-entered option is a fixture error, not a smaller grid.
    func explicitDomain(_ sets: [PokemonSet], for member: Member,
                        charge: () throws -> Void) throws -> ReferenceDomain {
        var domain = ReferenceDomain()
        for set in sets where set != member.set {
            try charge()
            guard let change = change(from: member, to: set), legal(set, for: member) else {
                throw ReferenceError.invalid("illegal explicit alternative for \(member.id)")
            }
            domain.insert(set, change: change, via: "explicit")
        }
        return domain
    }

    /// Rebuild from the original. Unchanged fields, import metadata, move
    /// spelling and slots must survive byte-for-value even when aliases exist.
    func change(from member: Member, to set: PokemonSet) -> ReferenceChange? {
        let old = member.set
        guard !member.locked, (old.moves.count...4).contains(set.moves.count),
              let form = catalog.effectiveSpecies(for: old),
              catalog.effectiveSpecies(for: set)?.id == form.id else { return nil }
        let previous = old.moves.map(catalog.resolve)
        let excluded = request.protected[member.id] ?? []
        var fields: [EditField] = []
        var key = form.id
        var rebuilt = old
        func add(_ field: EditField, value: String) {
            project(field, from: set, onto: &rebuilt)
            fields.append(field)
            key += "#\(field.index)=\(value)"
        }
        for (slot, move) in set.moves.map(catalog.resolve).enumerated() {
            if slot < previous.count && previous[slot] == move { continue }
            guard !previous.contains(move) else { return nil }
            if let pool = request.movePool[member.id], !pool.contains(where: { catalog.resolve($0) == move }) {
                return nil
            }
            add(.move(slot), value: move)
        }
        if set.item.map(catalog.resolve) != old.item.map(catalog.resolve) {
            add(.item, value: set.item.map(catalog.resolve) ?? "")
        }
        if set.ability.map(catalog.resolve) != old.ability.map(catalog.resolve) {
            add(.ability, value: set.ability.map(catalog.resolve) ?? "")
        }
        if set.nature.map(catalog.resolve) != old.nature.map(catalog.resolve) {
            add(.nature, value: set.nature.map(catalog.resolve) ?? "")
        }
        if set.evs != old.evs {
            let evs = Stat.allCases.map { String(format: "%03d", set.evs[$0]) }.joined()
            add(.evs, value: evs)
        }
        guard !fields.isEmpty, fields.allSatisfy({ request.allowed.contains($0.kind) && !excluded.contains($0) }),
              rebuilt == set else { return nil }
        return ReferenceChange(fields: fields, key: key + "#" + member.id.uuidString)
    }

    private func project(_ field: EditField, from source: PokemonSet, onto set: inout PokemonSet) {
        switch field {
        case .move(let slot):
            if slot < set.moves.count { set.moves[slot] = source.moves[slot] }
            else if slot == set.moves.count { set.moves.append(source.moves[slot]) }
        case .item: set.item = source.item
        case .ability: set.ability = source.ability
        case .nature: set.nature = source.nature
        case .evs:
            set.evs = source.evs
            set.explicitEVStats?.formUnion(Stat.allCases.filter { source.evs[$0] != 0 })
        }
    }

    private func legal(_ set: PokemonSet, for member: Member) -> Bool {
        let one = Team(id: request.team.id, members: [Member(id: member.id, set: set)])
        return TeamValidator.issues(one, catalog: catalog).allSatisfy { $0.severity == .warning }
    }

    func replacing(_ index: Int, with set: PokemonSet) -> TeamReport {
        if set == request.team.members[index].set { return before }
        var team = request.team
        team.members[index].set = set
        return TeamReport.make(team: team, context: request.context, catalog: catalog)
    }

    /// The only dependency on the production generator is its complete atom
    /// alphabet. There are no shortlist, per-field, frontier or beam cuts here.
    func generatedDomain(at index: Int, depth: Int, charge: () throws -> Void) throws -> ReferenceDomain {
        let member = request.team.members[index]
        let protected = request.protected[member.id] ?? []
        var domain = ReferenceDomain()
        guard !member.locked, protected != EditField.all else { return domain }
        let atoms = try EditCandidates.generate(for: member, request: request, catalog: catalog, visit: charge)
        var singles: [EditField: [PokemonSet]] = [:]
        for atom in atoms {
            try Task.checkCancellation()
            let set = atom.proposed
            guard atom.memberID == member.id, atom.original == member.set,
                  let change = change(from: member, to: set), Set(change.fields) == atom.fields,
                  legal(set, for: member) else {
                throw ReferenceError.discrepancy("invalid atom for \(member.id)")
            }
            // A configured modifier can become unresolved on one atom. It
            // cannot seed any products. Longer products are checked at leaves.
            if request.context.scenario.speed[member.id] != nil,
               !speedAllowed(member.id, in: replacing(index, with: set)) { continue }
            let template = atom.exactTemplateID ?? atom.projectedTemplateID
            domain.insert(set, change: change, via: template.map { "template:\($0)" } ?? "single")
            if change.fields.count == 1 { singles[change.fields[0], default: []].append(set) }
        }
        let fields = singles.keys.sorted { $0.index < $1.index }
        func extend(_ prefix: PokemonSet, from start: Int, count: Int) throws {
            guard count < depth else { return }
            for i in start..<fields.count {
                let field = fields[i]
                for source in singles[field] ?? [] {
                    try charge()
                    var combined = prefix
                    project(field, from: source, onto: &combined)
                    guard let change = change(from: member, to: combined),
                          change.fields.count == count + 1, legal(combined, for: member) else { continue }
                    domain.insert(combined, change: change, via: "product")
                    // Even a duplicate of an atomic bundle is an extendible
                    // independent prefix, so deduplication cannot stop descent.
                    try extend(combined, from: i + 1, count: count + 1)
                }
            }
        }
        if depth > 1 {
            for (i, field) in fields.enumerated() {
                for source in singles[field] ?? [] {
                    try extend(source, from: i + 1, count: 1)
                }
            }
        }
        return domain
    }
}
