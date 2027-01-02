import PokelyticsCore
import SwiftUI

/// Both preview paths use the exact reports that produced the proposed edit.
/// Compare identities and sources as well as counts, so a role handoff stays visible.
struct TeamImpactEvidence: View {
    let before: TeamReport
    let after: TeamReport
    let catalog: Catalog

    private struct Change: Identifiable {
        let id, title: String
        let lines: [String]
        var typeChanges: [(PokeType, String)] = []
    }

    var body: some View {
        MatchupChanges(before: before.team, after: after.team, catalog: catalog)
        let changes = roleChanges + activeChanges
        ForEach(changes) { change in
            VStack(alignment: .leading, spacing: 4) {
                Text(change.title).font(.subheadline.weight(.semibold))
                ForEach(change.typeChanges.indices, id: \.self) { index in
                    let (type, detail) = change.typeChanges[index]
                    HStack(spacing: 6) {
                        TypeBadge(type)
                        Text(detail).font(.footnote)
                    }
                }
                ForEach(change.lines.indices, id: \.self) { index in
                    Text(change.lines[index]).font(.footnote)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("impact-" + change.id)
        }
    }

    private var roleChanges: [Change] {
        var rows: [Change] = []
        for role in TeamRole.allCases {
            let old = before.roles[role] ?? [:]
            let new = after.roles[role] ?? [:]
            guard old != new else { continue }
            var lines: [String] = []
            for member in before.team.members {
                guard let sources = old[member.id] else { continue }
                let removed = sources.filter { !(new[member.id] ?? []).contains($0) }
                if !removed.isEmpty {
                    let name = before.base.names[member.id] ?? member.set.species
                    lines.append("Lost · \(name) · " + describe(removed))
                }
            }
            for member in after.team.members {
                guard let sources = new[member.id] else { continue }
                let added = sources.filter { !(old[member.id] ?? []).contains($0) }
                let name = after.base.names[member.id] ?? member.set.species
                if !added.isEmpty {
                    lines.append("Gained · \(name) · " + describe(added))
                } else if new.count == 1 {
                    lines.append("Remaining · \(name) · " + describe(sources))
                }
            }
            guard !lines.isEmpty else { continue }
            let counts = "\(old.count) → \(new.count)"
            let title = new.isEmpty ? "\(role.label) · No confirmed provider" : "\(role.label) · Providers \(counts)"
            rows.append(Change(id: role.rawValue, title: title, lines: lines))
        }
        return rows
    }

    private func describe(_ sources: [RoleEvidence]) -> String {
        sources.map { evidence in
            let name = evidence.isAbility ? catalog.abilities[evidence.source]?.name : catalog.moves[evidence.source]?.name
            return (name ?? evidence.source) + (evidence.condition.map { " (\($0))" } ?? "")
        }.joined(separator: ", ")
    }

    private var activeChanges: [Change] {
        var rows: [Change] = []
        for member in after.team.members {
            let id = member.id
            guard before.base.names[id] != nil else { continue }
            let name = after.base.names[id] ?? member.set.species
            var lines: [String] = []
            var typeChanges: [(PokeType, String)] = []
            for type in PokeType.allCases {
                guard let old = before.hits[type]?[id], let new = after.hits[type]?[id], old != new else { continue }
                typeChanges.append((type, hit(old) + " → " + hit(new)))
            }
            if let old = before.speeds[id], let new = after.speeds[id] {
                if old.factors != new.factors || old.limitations != new.limitations {
                    lines.append("Speed · " + speed(old) + " → " + speed(new))
                }
                let ids = Set(old.priority.keys).union(new.priority.keys)
                for move in ids.sorted() where old.priority[move] != new.priority[move] {
                    let first = old.priority[move], second = new.priority[move]
                    guard first?.condition != nil || second?.condition != nil ||
                            (first?.value ?? 0) != 0 || (second?.value ?? 0) != 0 else { continue }
                    let label = catalog.moves[move]?.name ?? move
                    lines.append("\(label) priority · " + priority(first) + " → " + priority(second))
                }
            }
            guard !lines.isEmpty || !typeChanges.isEmpty else { continue }
            rows.append(Change(id: id.uuidString, title: "\(name) · Active effects", lines: lines, typeChanges: typeChanges))
        }
        return rows
    }

    private func hit(_ evidence: HitEvidence) -> String {
        let value = multiplierText(evidence.effective)
        guard let id = evidence.ability else { return value }
        let ability = catalog.abilities[id]?.name ?? id
        return "\(value) (\(ability), base \(multiplierText(evidence.base)))"
    }

    private func speed(_ line: SpeedLine) -> String {
        let notes = line.factors + line.limitations
        let value = line.effective.map(String.init) ?? "Unknown"
        return notes.isEmpty ? value : "\(value) (\(notes.joined(separator: ", ")))"
    }

    private func priority(_ effect: PriorityEvidence?) -> String {
        guard let effect else { return "Not equipped" }
        let value = effect.value.map(String.init) ?? "Unknown"
        return value + (effect.condition.map { " (\($0))" } ?? "")
    }
}
