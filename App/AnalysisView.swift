import SwiftUI
import PokelyticsCore

struct AnalysisView: View {
    let workspace: Workspace
    let weakness: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var hideNeutral = false

    // Keep the multiplier readable on white cells as well as dark grouped lists.
    private var weaknessColor: Color {
        scheme == .dark ? Color(red: 1, green: 0.71, blue: 0.34) : Color(red: 0.65, green: 0.23, blue: 0.03)
    }

    var body: some View {
        NavigationStack {
            Group {
                if workspace.team.members.isEmpty {
                    ContentUnavailableView("Your roster is empty", systemImage: "person.3",
                                           description: Text("Add a member in Builder to see its matchups."))
                } else {
                    results(TeamAnalyzer.analyze(workspace.team, catalog: workspace.catalog))
                }
            }
            .navigationTitle(weakness ? "Weakness" : "Coverage")
        }
    }

    private func results(_ snapshot: TeamSnapshot) -> some View {
        List {
            if !snapshot.missing.isEmpty {
                Section("Partial analysis") {
                    ForEach(snapshot.missing.indices, id: \.self) { Text(snapshot.missing[$0]) }
                }
            }
            if weakness {
                Section {
                    Toggle("Hide neutral matchups", isOn: $hideNeutral)
                    ScrollView(.horizontal) {
                        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 12) {
                            GridRow {
                                Text("Incoming")
                                ForEach(workspace.team.members, id: \.id) { member in
                                    Text(snapshot.names[member.id] ?? member.set.species)
                                }
                            }.font(.subheadline.bold())
                            ForEach(PokeType.allCases, id: \.self) { type in
                                GridRow {
                                    Text(type.rawValue.capitalized)
                                    ForEach(workspace.team.members, id: \.id) { member in
                                        let value = snapshot.defense[type]?.multipliers[member.id]
                                        let label = multiplierText(value)
                                        let weak = (value ?? 1) >= 2
                                        let hidden = hideNeutral && value == 1
                                        Text(hidden ? "" : label)
                                            .fontWeight(weak ? .bold : .regular)
                                            .foregroundStyle(weak ? weaknessColor : Color.primary)
                                            .accessibilityLabel("\(type.rawValue) against \(snapshot.names[member.id] ?? member.set.species), \(label)")
                                            .accessibilityHidden(hidden)
                                    }
                                }
                            }
                        }.padding(.vertical, 8)
                    }
                }
                Section("Incoming matchups") {
                    ForEach(PokeType.allCases, id: \.self) { type in
                        if let row = snapshot.defense[type] {
                            DisclosureGroup {
                                ForEach([0.0, 0.25, 0.5, 1, 2, 4], id: \.self) { multiplier in
                                    let ids = row.providers(taking: multiplier)
                                    if !ids.isEmpty {
                                        LabeledContent(multiplierText(multiplier) + " · \(ids.count)",
                                                       value: ids.compactMap { snapshot.names[$0] }.joined(separator: ", "))
                                    }
                                }
                            } label: {
                                LabeledContent(type.rawValue.capitalized, value: defenseSummary(row))
                            }
                            .accessibilityIdentifier("defense-" + type.rawValue)
                        }
                    }
                }
            } else {
                Section("Super-effective coverage") {
                    ForEach(PokeType.allCases, id: \.self) { type in
                        if let row = snapshot.offense[type] {
                            DisclosureGroup {
                                evidence(row.moves, stab: row.stabMoves, snapshot: snapshot)
                            } label: {
                                LabeledContent(type.rawValue.capitalized, value: "\(row.count) attackers")
                            }
                        }
                    }
                }
                Section("Team utility") {
                    ForEach(UtilityRole.allCases, id: \.self) { role in
                        let providers = snapshot.roles[role] ?? [:]
                        DisclosureGroup {
                            evidence(providers, stab: [:], snapshot: snapshot)
                        } label: { LabeledContent(role.label, value: "\(providers.count)") }
                    }
                }
            }
            Section("Model assumptions") {
                Text(TeamAnalyzer.assumptions)
                ForEach(snapshot.excludedMoves.indices, id: \.self) {
                    Text("Excluded move · " + snapshot.excludedMoves[$0])
                }
            }.font(.footnote)
        }
    }

    @ViewBuilder private func evidence(_ moves: [UUID: [String]], stab: [UUID: [String]], snapshot: TeamSnapshot) -> some View {
        if moves.isEmpty { Text(snapshot.missing.isEmpty ? "No providers" : "No confirmed providers").foregroundStyle(.secondary) }
        ForEach(workspace.team.members, id: \.id) { member in
            if let list = moves[member.id] {
                VStack(alignment: .leading, spacing: 4) {
                    Text(snapshot.names[member.id] ?? member.set.species).font(.headline)
                    Text(list.map { id in
                        let name = workspace.catalog.moves[id]?.name ?? id
                        return stab[member.id]?.contains(id) == true ? "\(name) (STAB)" : name
                    }.joined(separator: ", ")).font(.subheadline)
                }
            }
        }
    }
}

func defenseSummary(_ row: DefenseEvidence) -> String {
    [(row.weak, "weak"), (row.resistant, "resistant"), (row.immune, "immune"), (row.neutral, "neutral")]
        .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
}

private func multiplierText(_ value: Double?) -> String {
    switch value {
    case 0: "0×"
    case 0.25: "¼×"
    case 0.5: "½×"
    case 1: "1×"
    case 2: "2×"
    case 4: "4×"
    default: "Unknown"
    }
}
