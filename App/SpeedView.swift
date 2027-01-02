import PokelyticsCore
import SwiftUI

struct SpeedView: View {
    let workspace: Workspace
    private var model: AnalysisModel { workspace.analysis }
    @State private var benchmark = ""
    @State private var focused: SpeedSource?

    private enum SpeedSource: Hashable, Identifiable {
        case member(UUID), opponent(ThreatTarget)
        var id: Self { self }
    }

    private struct Entry: Identifiable {
        let id: SpeedSource
        let name: String
        let set: PokemonSet
        let line: SpeedLine
    }

    private func entries(_ report: TeamReport) -> [Entry] {
        var rows: [Entry] = []
        for member in report.team.members {
            if let line = report.speeds[member.id] {
                rows.append(Entry(id: .member(member.id), name: report.base.names[member.id] ?? member.set.species,
                                  set: member.set, line: line))
            }
        }
        for target in report.context.targets {
            guard let line = report.opponentSpeeds[target], let threat = report.threats[target], let set = threat.set else { continue }
            rows.append(Entry(id: .opponent(target), name: threat.name + " · Opponent", set: set, line: line))
        }
        return rows
    }

    var body: some View {
        @Bindable var model = model
        List {
            Section {
                Toggle("Trick Room", isOn: $model.trickRoom)
                TextField("Manual benchmark", text: $benchmark)
                    .numberPadInput()
                    .accessibilityIdentifier("speed-benchmark")
                    .onChange(of: benchmark) { _, text in
                        model.benchmark = Int(text).flatMap { (1...10000).contains($0) ? $0 : nil }
                    }
                if !benchmark.isEmpty && model.benchmark == nil { Text("Enter a Speed from 1 to 10,000.") }
                Text("Order assumes equal move priority. Priority and move conditions can change who acts first.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let report = AnalysisInput(workspace).current(model) {
                if let threshold = report.context.benchmark {
                    Section("Benchmark · \(threshold)") {
                        Text("\(report.earlier.count) teammates \(model.trickRoom ? "move earlier at equal priority" : "strictly outspeed").")
                        saveTest(report, benchmark: threshold)
                        Button("Find another earlier move") { workspace.requestFix(.speed(threshold), context: report.context) }
                            .disabled(!report.canSearch)
                        NavigationLink("Check benchmark dependencies", value: AnalysisRoute.dependencies(nil))
                    }
                }
                if let opponent = report.context.scenario.opponent,
                   opponent.knownSet(catalog: workspace.catalog) != nil {
                    Section("Against " + opponent.testLabel(in: workspace.catalog)) {
                        saveTest(report, opponent: opponent)
                    }
                }
                order(report)
                ForEach(report.context.targets.filter { report.opponentSpeeds[$0] == nil }, id: \.self) { target in
                    Text("\(target.name(catalog: workspace.catalog)) · Choose a set to measure Speed.").font(.footnote)
                }
                Section("Scenario") {
                    Button("Reset Speed preview") {
                        model.speed = [:]
                        model.trickRoom = false
                        model.opponentSpeed = .init()
                        model.benchmark = nil
                        benchmark = ""
                    }
                }
            } else { ProgressView("Comparing Speed") }
        }
        .navigationTitle("Speed")
        .inlineNavigationTitle()
        .scrollDismissesKeyboard(.interactively)
        .plannerSheet(item: $focused) { source in
            switch source {
            case .member(let id):
                SpeedControls(value: Binding(get: { model.speed[id] ?? .init() },
                                             set: { model.speed[id] = $0 == .init() ? nil : $0 }))
            case .opponent:
                SpeedControls(value: $model.opponentSpeed)
            }
        }
    }

    @ViewBuilder private func saveTest(_ report: TeamReport, opponent: ThreatTarget? = nil,
                                      benchmark: Int? = nil) -> some View {
        if let rule = speedRule(report, opponent: opponent, benchmark: benchmark) {
            NewMatchupTestButton(workspace: workspace, rule: rule,
                                 identifier: opponent == nil ? "matchup-speed-number" : "matchup-speed-opponent")
        } else {
            Text("Choose the same weather for your teammate and opponent in Adjust Speed conditions before saving this test.")
                .font(.footnote)
                .accessibilityIdentifier("matchup-speed-weather-conflict")
        }
    }

    private func speedRule(_ report: TeamReport, opponent: ThreatTarget?, benchmark: Int?) -> MatchupRule? {
        let scenario = report.context.scenario
        let modified = report.team.members.filter { scenario.speed[$0.id] != nil }
        let subject = modified.count == 1 ? modified.first : workspace.selectedMember ?? report.team.members.first
        let own = subject.flatMap { scenario.speed[$0.id] } ?? SpeedModifiers()
        guard let conditions = MatchupConditions.speedPreview(own: own, opponent: opponent == nil ? nil : scenario.opponentSpeed,
                                                               trickRoom: scenario.trickRoom,
                                                               withAbilities: scenario.withAbilities) else { return nil }
        var rule = MatchupRule(kind: .speed)
        rule.benchmark = benchmark
        rule.target = opponent?.frozen(in: workspace.catalog)
        rule.conditions = conditions
        if let subject {
            rule.subject = workspace.catalog.effectiveSpecies(for: subject.set)?.id ?? subject.set.species
            rule.conditions.own.tera = scenario.tera?.memberID == subject.id
        }
        if let tera = scenario.opposingTera, case .set(var foe) = rule.target {
            switch tera {
            case .ordinary(let type):
                foe.teraType = type
                foe.stellarTera = nil
            case .stellar:
                foe.teraType = nil
                foe.stellarTera = true
            }
            rule.target = .set(foe)
            rule.conditions.opponent.tera = true
        }
        return rule
    }

    @ViewBuilder private func order(_ report: TeamReport) -> some View {
        let rows = entries(report)
        let groups = Dictionary(grouping: rows) { row in
            row.line.effective.map { SpeedAnalyzer.actionSpeed($0, trickRoom: model.trickRoom) }
        }
        ForEach(groups.keys.compactMap { $0 }.sorted(by: >), id: \.self) { key in
            let group = groups[key] ?? []
            let speeds = Set(group.compactMap(\.line.effective)).sorted().map(String.init).joined(separator: " / ")
            Section {
                ForEach(group) { entry in speedEntry(entry) }
            } header: {
                if group.count > 1 {
                    Text("Tie · \(speeds)").accessibilityIdentifier("speed-tie-\(speeds)")
                } else { Text("Speed · \(speeds)") }
            }
        }
        let unknown = groups[nil] ?? []
        if !unknown.isEmpty {
            Section("Unresolved") {
                ForEach(unknown) { entry in speedEntry(entry) }
            }
        }
    }

    private func speedEntry(_ entry: Entry) -> some View {
        let catalog = workspace.catalog
        let line = entry.line
        let set = entry.set
        let species = catalog.effectiveSpecies(for: set)
        let base = species?.baseStats.spe
        let nature = set.nature.flatMap { catalog.natures[catalog.resolve($0)]?.name } ?? "Unknown nature"
        let prefix = switch entry.id {
        case .member: "speed-member-"
        case .opponent: "speed-opponent-"
        }
        let raw = line.raw.map(String.init) ?? "?"
        let effective = line.effective.map(String.init) ?? "?"
        return DisclosureGroup {
            Text("Level \(set.level) · Base \(base.map(String.init) ?? "?") · \(set.ivs.spe) IV · \(set.evs.spe) EV · \(nature)")
            ForEach(line.factors, id: \.self) { Text($0) }
            ForEach(line.limitations, id: \.self) { Text($0).font(.footnote) }
            Button("Adjust Speed conditions") {
                if case .opponent(let target) = entry.id { model.select(target) }
                focused = entry.id
            }
            ForEach(line.priority.keys.sorted(), id: \.self) { id in
                let item = line.priority[id]
                VStack(alignment: .leading) {
                    LabeledContent {
                        Text("Priority " + (item?.value.map(String.init) ?? "?"))
                    } label: {
                        AnalysisMoveLabel(id: id, catalog: catalog)
                    }
                    if let condition = item?.condition { Text(condition).font(.footnote) }
                }
            }
        } label: {
            LabeledContent {
                Text(raw == effective ? raw : "\(raw) → \(effective)").monospacedDigit()
            } label: {
                AnalysisPokemonLabel(species: species, set: set, name: entry.name)
            }
        }
        .accessibilityIdentifier(prefix + set.species)
        .accessibilityValue(raw == effective ? raw : "\(raw) → \(effective)")
    }
}

private struct SpeedControls: View {
    @Binding var value: SpeedModifiers
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Stepper("Speed stage · \(value.stage)", value: $value.stage, in: -6...6)
                Toggle("Paralysis", isOn: $value.paralyzed)
                Toggle("Tailwind", isOn: $value.tailwind)
                Picker("Weather", selection: $value.weather) {
                    ForEach(SpeedWeather.allCases, id: \.self) { Text($0.rawValue.capitalized) }
                }
                Toggle("Quark Drive or Protosynthesis Speed trigger", isOn: $value.speedBoost)
                Text("Conditions apply to this row only. Sun and Booster Energy activate matching abilities automatically. Use the trigger for an already active boost. Speed must be the highest stat after stages.")
                    .font(.footnote)
                Button("Clear conditions") { value = .init() }
            }
            .navigationTitle("Speed conditions")
            .inlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
