import Foundation

public struct TeamDiff: Sendable {
    public struct Field: Equatable, Sendable {
        public let name, left, right: String
        init(_ name: String, _ left: String, _ right: String) {
            self.name = name
            self.left = left
            self.right = right
        }
    }

    public struct Row: Sendable {
        public enum Kind: String, Sendable { case added, removed, reordered, changed, unchanged }
        public let left, right: Int?
        public let kind: Kind
        public let matchedByForm, ambiguous: Bool
        public let changes, metrics: [Field]
    }

    public let members: [Row]
    public let metadata, metrics: [Field]
    public let limitations: [String]
}

public enum TeamComparison {
    private typealias Field = TeamDiff.Field

    public static func diff(_ left: Team, _ right: Team, context: AnalysisContext, catalog: Catalog) -> TeamDiff {
        let before = TeamReport.make(team: left, context: context, catalog: catalog)
        let after = TeamReport.make(team: right, context: context, catalog: catalog)
        var matches: [Int: Int] = [:]
        for (index, member) in left.members.enumerated() {
            matches[index] = right.members.firstIndex { $0.id == member.id }
        }
        func forms(_ team: Team, excluding matched: Set<Int>) -> [String: [Int]] {
            var byForm: [String: [Int]] = [:]
            for (index, member) in team.members.enumerated() where !matched.contains(index) {
                if let id = catalog.effectiveSpecies(for: member.set)?.id {
                    byForm[id, default: []].append(index)
                }
            }
            return byForm
        }
        let old = forms(left, excluding: Set(matches.keys))
        let new = forms(right, excluding: Set(matches.values))
        var ambiguousLeft: Set<Int> = [], ambiguousRight: Set<Int> = []
        for (form, indices) in old {
            guard let candidates = new[form] else { continue }
            if indices.count == 1, candidates.count == 1 {
                matches[indices[0]] = candidates[0]
            } else {
                ambiguousLeft.formUnion(indices)
                ambiguousRight.formUnion(candidates)
            }
        }
        var rows: [TeamDiff.Row] = []
        for (i, source) in left.members.enumerated() {
            guard let j = matches[i] else {
                rows.append(.init(left: i, right: nil, kind: .removed, matchedByForm: false,
                                  ambiguous: ambiguousLeft.contains(i), changes: [], metrics: []))
                continue
            }
            let target = right.members[j]
            let fields = changes(source, target)
            let kind: TeamDiff.Row.Kind = i != j ? .reordered : fields.isEmpty ? .unchanged : .changed
            let speeds = Field("Effective Speed", value(before.speeds[source.id]?.effective),
                               value(after.speeds[target.id]?.effective))
            var metrics = [speeds]
            let oldStats = stats(source.set, catalog: catalog)
            let newStats = stats(target.set, catalog: catalog)
            for stat in Stat.allCases {
                metrics.append(Field(stat.rawValue.uppercased(), value(oldStats?[stat]), value(newStats?[stat])))
            }
            rows.append(.init(left: i, right: j, kind: kind, matchedByForm: source.id != target.id,
                              ambiguous: false, changes: fields, metrics: metrics.filter { $0.left != $0.right }))
        }
        for j in right.members.indices where !matches.values.contains(j) {
            rows.append(.init(left: nil, right: j, kind: .added, matchedByForm: false,
                              ambiguous: ambiguousRight.contains(j), changes: [], metrics: []))
        }
        let metadata = [Field("Name", left.name, right.name), Field("Format", left.formatID, right.formatID),
                        Field("Catalog", left.catalogRevision, right.catalogRevision)]
        var metrics: [Field] = []
        func compare(_ name: String, _ a: Int?, _ b: Int?) {
            if a != b { metrics.append(Field(name, value(a), value(b))) }
        }
        for type in PokeType.allCases {
            let name = type.rawValue.capitalized
            compare("\(name) weaknesses", before.defense[type]?.weak, after.defense[type]?.weak)
            compare("\(name) resistances", before.defense[type]?.resistant, after.defense[type]?.resistant)
            compare("\(name) immunities", before.defense[type]?.immune, after.defense[type]?.immune)
            compare("\(name) attackers · base", before.base.offense[type]?.count, after.base.offense[type]?.count)
        }
        for role in TeamRole.allCases {
            compare(role.label, before.roles[role]?.count ?? 0, after.roles[role]?.count ?? 0)
        }
        for target in context.targets {
            let name = target.name(catalog: catalog)
            compare("\(name) attackers", before.threats[target]?.attackerIDs.count, after.threats[target]?.attackerIDs.count)
            compare("\(name) unknown", before.threats[target]?.unknownIDs.count, after.threats[target]?.unknownIDs.count)
        }
        if let benchmark = context.benchmark {
            compare("Act before \(benchmark)", before.earlier.count, after.earlier.count)
        }
        var limits = Set(before.limitations + after.limitations)
        if left.catalogRevision != catalog.revision || right.catalogRevision != catalog.revision {
            limits.insert("Older catalog data. Both teams are recalculated using the current catalog.")
        }
        return TeamDiff(members: rows, metadata: metadata.filter { $0.left != $0.right },
                        metrics: metrics, limitations: limits.sorted())
    }

    private static func value<T>(_ value: T?) -> String { value.map { String(describing: $0) } ?? "—" }

    private static func stats(_ set: PokemonSet, catalog: Catalog) -> Stats? {
        guard let species = catalog.effectiveSpecies(for: set),
              let nature = set.nature.flatMap({ catalog.natures[catalog.resolve($0)] }) else { return nil }
        return StatCalculator.calculate(set: set, species: species, nature: nature)
    }

    static func changes(_ lhs: Member, _ rhs: Member) -> [TeamDiff.Field] {
        let a = lhs.set, b = rhs.set
        var fields: [Field] = []
        func compare<T: Equatable>(_ name: String, _ left: T?, _ right: T?) {
            if left != right { fields.append(Field(name, value(left), value(right))) }
        }
        compare("Locked", lhs.locked, rhs.locked)
        compare("Species", a.species, b.species)
        compare("Nickname", a.nickname, b.nickname)
        compare("Item", a.item, b.item)
        compare("Ability", a.ability, b.ability)
        compare("Nature", a.nature, b.nature)
        compare("Tera", a.teraType?.rawValue, b.teraType?.rawValue)
        compare("Stellar", a.stellarTera, b.stellarTera)
        compare("Moves", a.moves.joined(separator: " · "), b.moves.joined(separator: " · "))
        compare("Level", a.level, b.level)
        compare("Explicit level", a.explicitLevel, b.explicitLevel)
        for stat in Stat.allCases {
            let name = stat.rawValue.uppercased()
            compare("\(name) EVs", a.evs[stat], b.evs[stat])
            compare("\(name) IVs", a.ivs[stat], b.ivs[stat])
        }
        func flags(_ values: Set<Stat>?) -> String? {
            values?.map(\.rawValue).sorted().joined(separator: " · ")
        }
        compare("Explicit EVs", flags(a.explicitEVStats), flags(b.explicitEVStats))
        compare("Explicit IVs", flags(a.explicitIVStats), flags(b.explicitIVStats))
        compare("Gender", a.gender, b.gender)
        compare("Shiny", a.shiny, b.shiny)
        compare("Happiness", a.happiness, b.happiness)
        compare("Poké Ball", a.pokeball, b.pokeball)
        compare("Preserved lines", a.extraLines.joined(separator: "\n"), b.extraLines.joined(separator: "\n"))
        return fields
    }
}
