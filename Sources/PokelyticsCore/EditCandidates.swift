import Foundation

public enum EditCandidates {
    public static func generate(for member: Member, request: EditRequest, catalog: Catalog) throws -> [MemberEdit] {
        try generate(for: member, request: request, catalog: catalog, visit: {})
    }

    /// Charge attempted projections (including duplicates) before validating or
    /// retaining them so a bounded reference run can stop inside generation.
    package static func generate(for member: Member, request: EditRequest, catalog: Catalog,
                                 visit: () throws -> Void) throws -> [MemberEdit] {
        try request.validate(catalog: catalog)
        guard request.team.members.contains(member) else { throw EditError.stale }
        guard !member.locked, let species = catalog.effectiveSpecies(for: member.set) else { return [] }
        let original = member.set
        let templates = catalog.sets.filter {
            $0.validated && catalog.effectiveSpecies(for: $0.set)?.id == species.id
        }.sorted { $0.id < $1.id }
        let permitted = EditField.all.subtracting(request.protected[member.id] ?? []).filter {
            request.allowed.contains($0.kind)
        }.sorted { $0.index < $1.index }
        var unique = [PokemonSet: MemberEdit]()
        func add(_ set: PokemonSet, template: CatalogSet? = nil) throws {
            try Task.checkCancellation()
            try visit()
            guard unique[set] == nil, let edit = MemberEdit(member: member, proposed: set, catalog: catalog, template: template),
                  request.permits(edit, catalog: catalog) else { return }
            // The effective form and identity cannot change, so eligibility for this
            // one member can be checked independently. Completed plans check the team.
            let one = Team(members: [Member(id: member.id, set: set)])
            guard TeamValidator.issues(one, catalog: catalog).allSatisfy({ $0.severity == .warning }) else { return }
            unique[set] = edit
        }
        for template in templates {
            var set = original
            // Keep shared moves in their old slots, even if the template orders them differently.
            let desired = template.set.moves.map(catalog.resolve)
            var missing = desired.filter { !original.moves.map(catalog.resolve).contains($0) }.makeIterator()
            for field in permitted {
                if case let .move(i) = field {
                    if i < original.moves.count && desired.contains(catalog.resolve(original.moves[i])) { continue }
                    guard let move = missing.next() else { continue }
                    if i < set.moves.count { set.moves[i] = move }
                    else if i == set.moves.count { set.moves.append(move) }
                } else { field.project(template.set, onto: &set) }
            }
            try add(set, template: template)
        }
        let speed = request.objectives.contains { if case .speed = $0.metric { true } else { false } }
        let available = (catalog.learnsets[species.id] ?? []).subtracting(original.moves.map(catalog.resolve))
        let preferred = request.movePool[member.id].map { Set($0.map(catalog.resolve)) } ?? available
        for field in permitted {
            var set = original
            switch field {
            case .move(let i):
                guard i <= original.moves.count else { continue }
                if i == original.moves.count { set.moves.append("") }
                for move in available.intersection(preferred).sorted() where catalog.moves[move]?.eligible == true {
                    set.moves[i] = move
                    try add(set)
                }
            case .ability:
                for ability in species.abilities { set.ability = ability; try add(set) }
            case .item:
                for item in templates.map({ $0.set.item }) + ["choicescarf", nil] {
                    set.item = item
                    try add(set)
                }
            case .nature:
                for nature in speed ? catalog.natures.keys.sorted() : templates.compactMap({ $0.set.nature }) {
                    set.nature = nature
                    try add(set)
                }
            case .evs:
                for template in templates {
                    set = original
                    field.project(template.set, onto: &set)
                    try add(set)
                }
            }
        }
        return unique.values.sorted { $0.key < $1.key }
    }
}
