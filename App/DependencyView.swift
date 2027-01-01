import PokelyticsCore
import SwiftUI

struct DependencyView: View {
    let workspace: Workspace
    let initial: UUID?
    @State private var benched: UUID?
    @State private var delta: DependencyDelta?
    private var catalog: Catalog { workspace.catalog }

    var body: some View {
        let input = AnalysisInput(workspace)
        List {
            Section("Bench temporarily") {
                Text("Try playing without one member. Your roster, locks and saved sets stay unchanged.")
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(workspace.team.members) { member in
                    let species = catalog.effectiveSpecies(for: member.set)
                    let name = member.set.nickname ?? species?.name ?? member.set.species
                    Button { benched = benched == member.id ? nil : member.id } label: {
                        HStack {
                            AnalysisPokemonLabel(species: species, set: member.set, name: name)
                            Spacer()
                            if benched == member.id { Label("Benched", systemImage: "checkmark") }
                        }
                    }.accessibilityIdentifier("bench-" + member.set.species)
                }
                if benched != nil { Button("Restore full team") { benched = nil }.accessibilityIdentifier("bench-restore") }
            }
            if let benched {
                if let delta, delta.before.team == input.team, delta.before.context == input.context,
                   delta.after.base.names[benched] == nil {
                    losses(delta, benched: benched)
                } else { ProgressView("Checking lost roles") }
            }
            if let report = input.current(workspace.analysis) {
                roles(report)
            }
        }
        .navigationTitle("Dependencies")
        .inlineNavigationTitle()
        .onAppear { benched = initial }
        .task(id: BenchInput(id: benched, report: input)) {
            guard let id = benched else { delta = nil; return }
            let catalog = catalog
            let result = await Task.detached {
                DependencyAnalyzer.bench(id, in: input.team, context: input.context, catalog: catalog)
            }.value
            if !Task.isCancelled { delta = result }
        }
    }

    private struct BenchInput: Hashable {
        let id: UUID?
        let report: AnalysisInput
    }

    @ViewBuilder private func losses(_ delta: DependencyDelta, benched: UUID) -> some View {
        Section("With one member benched") {
            if delta.removedOverrides { Text("The benched member’s temporary conditions were removed.") }
            if delta.losses.isEmpty { Text("No confirmed provider lost.") }
            ForEach(delta.losses.indices, id: \.self) { index in
                let loss = delta.losses[index]
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        switch loss.intent {
                        case .weakness(let type), .resistance(let type):
                            TypeIcon(type).accessibilityHidden(true)
                        default: EmptyView()
                        }
                        Text(intentName(loss.intent, catalog: catalog)).font(.headline)
                    }
                    if loss.lastProvider { Text("Last provider lost").fontWeight(.semibold).accessibilityIdentifier("bench-last-provider") }
                    Text("Before · " + names(loss.original, report: delta.before))
                    Text("Remaining · " + names(loss.remaining, report: delta.after))
                    if loss.incomplete { Text("Partial evidence. Some alternatives are unresolved.").font(.footnote) }
                    if case .role(let role) = loss.intent { saveTest(role, source: "loss") }
                    Button("Find a backup") {
                        workspace.requestFix(loss.intent, context: delta.before.context, protecting: [benched])
                    }.disabled(!delta.before.canSearch)
                }.buttonStyle(.borderless)
            }
            if !delta.fewerWeaknesses.isEmpty {
                let types = delta.fewerWeaknesses.map { $0.rawValue.capitalized }.joined(separator: ", ")
                Text("Removing a weak member reduced exposure to \(types). No new resistance was added.").font(.footnote)
            }
        }
    }

    private func names(_ ids: Set<UUID>, report: TeamReport) -> String {
        let names = report.team.members.filter { ids.contains($0.id) }.compactMap { report.base.names[$0.id] }
        return names.isEmpty ? "None confirmed" : names.joined(separator: ", ")
    }

    private func saveTest(_ role: TeamRole, source: String) -> some View {
        var rule = MatchupRule(kind: .resilience)
        rule.role = role
        return NewMatchupTestButton(workspace: workspace, rule: rule,
                                    identifier: "matchup-" + source + "-" + role.rawValue)
    }

    @ViewBuilder private func roles(_ report: TeamReport) -> some View {
        Section("Full team · Roles") {
            ForEach(TeamRole.allCases, id: \.self) { role in
                let providers = report.roles[role] ?? [:]
                DisclosureGroup {
                    ForEach(report.team.members) { member in
                        if let sources = providers[member.id] {
                            AnalysisPokemonLabel(member, report: report, catalog: catalog).font(.headline)
                            ForEach(sources, id: \.self) { source in
                                let condition = source.condition.map { " · " + $0 } ?? ""
                                if source.isAbility {
                                    Text((catalog.abilities[source.source]?.name ?? source.source) + condition)
                                } else {
                                    AnalysisMoveLabel(id: source.source, catalog: catalog, suffix: condition)
                                }
                            }
                        }
                    }
                    saveTest(role, source: "role")
                    Button("Find another provider") {
                        workspace.requestFix(.role(role), context: report.context, protecting: providers.count == 1 ? Set(providers.keys) : [])
                    }.disabled(!report.canSearch)
                } label: {
                    LabeledContent(role.label, value: providers.isEmpty ? "Unconfirmed" : "\(providers.count)")
                }
            }
        }
        Section("Equipped attacks") {
            ForEach(report.team.members) { member in
                if let row = report.attacks[member.id] {
                    LabeledContent {
                        Text("\(row.physical.count) physical · \(row.special.count) special")
                    } label: {
                        AnalysisPokemonLabel(member, report: report, catalog: catalog)
                    }
                }
            }
        }
    }
}

func intentName(_ intent: AnalysisIntent, catalog: Catalog) -> String {
    switch intent {
    case .attackers(let target): "Attackers against " + target.name(catalog: catalog)
    case .speed(let value): "Speed benchmark · \(value)"
    case .weakness(let type): type.rawValue.capitalized + " weakness"
    case .resistance(let type): type.rawValue.capitalized + " resistance or immunity"
    case .role(let role): role.label
    }
}
