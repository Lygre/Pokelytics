import PokelyticsCore
import SwiftUI

func teraChoices(_ set: PokemonSet, catalog: Catalog) -> [TeraKind] {
    let all = PokeType.allCases.map(TeraKind.ordinary) + [.stellar]
    if let required = catalog.effectiveSpecies(for: set)?.requiredTeraType {
        return all.filter { $0.label.lowercased() == required.lowercased() }
    }
    return all
}

struct TeraPreviewView: View {
    let workspace: Workspace
    let initial: UUID?
    @State private var delta: ScenarioDelta?
    @State private var failure: String?
    private var model: AnalysisModel { workspace.analysis }
    private var catalog: Catalog { workspace.catalog }

    private func select(_ member: Member) {
        if let type = TeraPreview.configured(set: member.set, catalog: catalog) {
            model.tera = TeraChoice(memberID: member.id, type: type)
        }
    }

    var body: some View {
        let input = AnalysisInput(workspace)
        let pins = model.pins(for: input.team.id)
        List {
            Section("Preview one member") {
                Text("Try a temporary type. Your team, Showdown export and base score stay unchanged.").font(.footnote)
                ForEach(input.team.members) { member in
                    let species = catalog.effectiveSpecies(for: member.set)
                    let name = member.set.nickname ?? species?.name ?? member.set.species
                    Button { select(member) } label: {
                        LabeledContent {
                            HStack(spacing: 6) {
                                if model.tera?.memberID == member.id {
                                    Image(systemName: "checkmark").accessibilityLabel("Selected")
                                }
                                if let type = TeraPreview.configured(set: member.set, catalog: catalog) {
                                    TypeBadge(tera: type)
                                } else {
                                    Text("Unknown")
                                }
                            }
                        } label: {
                            AnalysisPokemonLabel(species: species, set: member.set, name: name)
                        }
                    }.accessibilityIdentifier("tera-" + member.set.species)
                }
            }
            if let choice = model.tera, let member = input.team.members.first(where: { $0.id == choice.memberID }) {
                Section {
                    let inferred = member.set.teraType == nil && member.set.stellarTera != true
                    let configured = TeraPreview.configured(set: member.set, catalog: catalog)
                    LabeledContent {
                        if let configured { TypeBadge(tera: configured) }
                        else { Text("Unknown") }
                    } label: {
                        Text(inferred ? "Inferred" : "Configured")
                    }
                    Picker("Preview type", selection: Binding(get: { choice.type }, set: {
                        model.tera = .init(memberID: member.id, type: $0)
                    })) {
                        ForEach(teraChoices(member.set, catalog: catalog), id: \.self) { type in
                            TypeMenuLabel(tera: type).tag(type)
                        }
                    }
                    if !pins.isEmpty {
                        Picker("Opponent", selection: Binding(get: { model.target }, set: { model.select($0) })) {
                            Text("No target").tag(nil as ThreatTarget?)
                            ForEach(pins, id: \.self) { target in Text(target.name(catalog: catalog)).tag(Optional(target)) }
                        }
                    }
                    NavigationLink("Check dependencies", value: AnalysisRoute.dependencies(member.id))
                    Button("Reset preview") { model.tera = nil; model.select(nil) }.accessibilityIdentifier("tera-reset")
                }
                if let failure { Text(failure) }
                if let delta, let report = input.current(model) {
                    details(delta, report: report)
                }
            }
        }
        .navigationTitle("Preview Tera")
        .inlineNavigationTitle()
        .onAppear {
            if let member = input.team.members.first(where: { $0.id == initial }) { select(member) }
        }
        .task(id: input) {
            delta = nil
            failure = nil
            let scenario = input.context.scenario
            guard let choice = scenario.tera else { return }
            let catalog = catalog
            do {
                let result = try await Task.detached {
                    try TeraPreview.compare(team: input.team, choice: choice, target: scenario.opponent,
                                            opposingTera: scenario.opposingTera, withAbilities: scenario.withAbilities, catalog: catalog)
                }.value
                if !Task.isCancelled { delta = result }
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }

    @ViewBuilder private func details(_ delta: ScenarioDelta, report: TeamReport) -> some View {
        ForEach(delta.limitations, id: \.self) { Text($0).font(.footnote) }
        if let choice = report.context.scenario.tera, let line = report.speeds[choice.memberID],
           let raw = line.raw, let active = line.effective, raw != active {
            LabeledContent("Speed · Base → preview", value: "\(raw) → \(active)")
        }
        Section("Defense · Before → preview") {
            let changed = PokeType.allCases.filter { delta.before[$0]?.effective != delta.after[$0]?.effective }
            if changed.isEmpty { Text("Defensive typing is unchanged.") }
            ForEach(changed, id: \.self) { type in
                let from = delta.before[type]?.effective
                let to = delta.after[type]?.effective
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent {
                        Text(multiplierText(from) + " → " + multiplierText(to))
                    } label: {
                        TypeBadge(type)
                    }.accessibilityIdentifier("tera-effect-" + type.rawValue)
                        .accessibilityValue(multiplierText(from) + " → " + multiplierText(to))
                    if let from, let to, (from < 1) != (to < 1) {
                        let row = report.defense[type]
                        let count = (row?.immune ?? 0) + (row?.resistant ?? 0)
                        Text("\(to < 1 ? "Gained" : "Lost") an answer · \(count) team answers remain").font(.footnote)
                        if to >= 1 {
                            Button("Find another answer") { workspace.requestFix(.resistance(type), context: report.context) }
                                .disabled(!report.canSearch)
                        }
                    }
                }
            }
        }
        Section("Offense · STAB before → preview") {
            ForEach(delta.offenseAfter.keys.sorted(), id: \.self) { id in
                let before = delta.offenseBefore[id]?.stab
                let after = delta.offenseAfter[id]?.stab
                VStack(alignment: .leading) {
                    LabeledContent {
                        Text(bonus(before) + " → " + bonus(after))
                    } label: {
                        AnalysisMoveLabel(id: id, catalog: catalog)
                    }
                    if let ability = delta.offenseAfter[id]?.stabSource ?? delta.offenseBefore[id]?.stabSource {
                        Text(catalog.abilities[ability]?.name ?? ability).font(.footnote)
                    }
                    if let target = model.target {
                        Text(target.name(catalog: catalog) + " · " + multiplierText(delta.offenseAfter[id]?.effective))
                            .font(.footnote)
                    }
                }
            }
            Text("Original same-type attacks retain STAB. Matching Tera can increase the bonus without changing type effectiveness.")
                .font(.footnote)
        }
        if let target = model.target, let threat = report.threats[target] {
            Button("Find another attacker against \(threat.name)") {
                workspace.requestFix(.attackers(target), context: report.context)
            }.disabled(!report.canSearch)
        }
    }

    private func bonus(_ value: Double?) -> String {
        value.map { $0.formatted() + "×" } ?? "Excluded"
    }
}
