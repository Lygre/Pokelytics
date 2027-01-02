import SwiftUI
import PokelyticsCore

struct AnalysisView: View {
    let workspace: Workspace
    let weakness: Bool
    @State private var hideNeutral = false
    #if os(macOS)
    @State private var selectedType: PokeType?
    @State private var sortOrder = [KeyPathComparator<MacAnalysisRow>]()
    #endif

    var body: some View {
        @Bindable var model = workspace.analysis
        let input = AnalysisInput(workspace)
        let tab: Destination = weakness ? .weakness : .coverage
        let path = weakness ? $model.weaknessPath : $model.coveragePath
        NavigationStack(path: path) {
            Group {
                if workspace.team.members.isEmpty {
                    ContentUnavailableView {
                        Label("Your roster is empty", systemImage: "person.3")
                    } description: {
                        Text("Add a member in Builder to see its matchups.")
                    } actions: {
                        if !weakness { matchupTestsLink }
                    }
                } else if let report = input.current(model) {
                    results(report)
                } else { ProgressView("Checking matchups") }
            }
            .navigationTitle(weakness ? "Weakness" : "Coverage")
            .navigationDestination(for: AnalysisRoute.self) { route in
                switch route {
                case .threats: ThreatView(workspace: workspace)
                case .threat(let target): ThreatDetail(workspace: workspace, target: target)
                case .speed: SpeedView(workspace: workspace)
                case .matchupTests: MatchupTestsView(workspace: workspace)
                case .dependencies(let member): DependencyView(workspace: workspace, initial: member)
                case .tera(let member): TeraPreviewView(workspace: workspace, initial: member)
                case .defense(let type): DefenseDetail(workspace: workspace, type: type)
                }
            }
        }
        .refreshingAnalysis(workspace, input: input)
        .onChange(of: path.wrappedValue) { old, new in
            guard new.count < old.count else { return }
            switch old.last {
            case .threat, .tera, .speed:
                if case .threat(let previous) = new.last { model.select(previous) }
                else { model.select(nil) }
                model.tera = nil
                model.speed = [:]
                model.trickRoom = false
                model.opponentSpeed = .init()
                model.benchmark = nil
            default: break
            }
        }
        .onChange(of: workspace.destination) { old, next in
            if old == tab && next != tab {
                model.reset()
                path.wrappedValue = []
            }
        }
        .onDisappear {
            guard workspace.destination != tab else { return }
            model.reset()
            path.wrappedValue = []
        }
        .onChange(of: workspace.team.id) {
            model.reset()
            path.wrappedValue = []
        }
    }

    private var matchupTestsLink: some View {
        NavigationLink(value: AnalysisRoute.matchupTests) {
            Label("Matchup tests", systemImage: "checklist")
        }
        .accessibilityIdentifier("analysis-matchup-tests")
    }

    @ViewBuilder private var analysisActions: some View {
        @Bindable var model = workspace.analysis
        if weakness {
            NavigationLink(value: AnalysisRoute.tera(nil)) { Label("Preview Tera", systemImage: "sparkles") }
                .accessibilityIdentifier("analysis-tera")
            Toggle("With abilities", isOn: $model.withAbilities)
                .accessibilityIdentifier("analysis-abilities")
            #if os(iOS)
            Text(model.withAbilities ? "Base → effective. Tap an incoming type for sources." : "Base typing only.")
                .font(.footnote).foregroundStyle(.secondary)
            #endif
        } else {
            NavigationLink(value: AnalysisRoute.threats) { Label("Threats", systemImage: "scope") }
                .accessibilityIdentifier("analysis-threats")
            NavigationLink(value: AnalysisRoute.speed) { Label("Speed", systemImage: "speedometer") }
                .accessibilityIdentifier("analysis-speed")
            NavigationLink(value: AnalysisRoute.dependencies(nil)) { Label("Dependencies", systemImage: "person.2") }
                .accessibilityIdentifier("analysis-dependencies")
            matchupTestsLink
        }
    }

    private func results(_ report: TeamReport) -> some View {
        let snapshot = report.base
        #if os(macOS)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { analysisActions }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 8) { analysisActions }
                }
                Spacer()
                if !report.limitations.isEmpty {
                    Label("Partial analysis", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                        .help(report.limitations.joined(separator: "\n"))
                }
            }
            .buttonStyle(.bordered)
            .padding(12)
            Divider()
            VSplitView {
                MacAnalysisTable(report: report, weakness: weakness, selection: $selectedType, sortOrder: $sortOrder)
                    .frame(minHeight: 150, idealHeight: 420)
                List {
                    if let type = selectedType {
                        if weakness, let row = report.defense[type] {
                            Section("Incoming " + type.rawValue.capitalized) {
                                incomingEvidence(type, row: row, snapshot: snapshot)
                            }
                        } else if let row = snapshot.offense[type] {
                            Section("Super-effective against " + type.rawValue.capitalized + " · Base typing") {
                                evidence(row.moves, stab: row.stabMoves, snapshot: snapshot)
                            }
                        }
                    } else {
                        Text("Select a type above to inspect the evidence.").foregroundStyle(.secondary)
                    }
                    if weakness {
                        DisclosureGroup("Matchups by member") { matchupGrid(report) }
                    } else {
                        utility(snapshot)
                    }
                    limitations(report)
                    assumptions(report)
                }
                .frame(minHeight: 130, idealHeight: 220)
            }
        }
        #else
        return List {
            Section { analysisActions }
            limitations(report)
            if weakness {
                Section {
                    matchupGrid(report)
                }
                Section("Incoming matchups") {
                    ForEach(PokeType.allCases, id: \.self) { type in
                        if let row = report.defense[type] {
                            DisclosureGroup {
                                incomingEvidence(type, row: row, snapshot: snapshot)
                            } label: {
                                LabeledContent { Text(defenseSummary(row)) } label: { TypeBadge(type) }
                            }
                            .accessibilityIdentifier("defense-" + type.rawValue)
                            .accessibilityValue(defenseSummary(row))
                        }
                    }
                }
            } else {
                Section("Super-effective coverage · Base typing") {
                    ForEach(PokeType.allCases, id: \.self) { type in
                        if let row = snapshot.offense[type] {
                            DisclosureGroup {
                                evidence(row.moves, stab: row.stabMoves, snapshot: snapshot)
                            } label: {
                                LabeledContent { Text("\(row.count) attackers") } label: { TypeBadge(type) }
                            }
                            .accessibilityIdentifier("coverage-" + type.rawValue)
                            .accessibilityValue("\(row.count) attackers")
                        }
                    }
                }
                utility(snapshot)
            }
            assumptions(report)
        }
        #endif
    }

    @ViewBuilder private func limitations(_ report: TeamReport) -> some View {
        if !report.limitations.isEmpty {
            Section("Partial analysis") {
                ForEach(report.limitations.indices, id: \.self) { Text(report.limitations[$0]) }
            }
        }
    }

    @ViewBuilder private func matchupGrid(_ report: TeamReport) -> some View {
        Toggle("Hide neutral matchups", isOn: $hideNeutral)
        MatchupGrid(report: report, catalog: workspace.catalog, hideNeutral: hideNeutral)
    }

    @ViewBuilder private func incomingEvidence(_ type: PokeType, row: DefenseEvidence, snapshot: TeamSnapshot) -> some View {
        NavigationLink("See sources and find a fix", value: AnalysisRoute.defense(type))
        ForEach([0.0, 0.25, 0.5, 1, 2, 4], id: \.self) { multiplier in
            let ids = row.providers(taking: multiplier)
            if !ids.isEmpty {
                LabeledContent(multiplierText(multiplier) + " · \(ids.count)",
                               value: ids.compactMap { snapshot.names[$0] }.joined(separator: ", "))
            }
        }
    }

    private func utility(_ snapshot: TeamSnapshot) -> some View {
        Section("Team utility") {
            ForEach(UtilityRole.allCases, id: \.self) { role in
                let providers = snapshot.roles[role] ?? [:]
                let names = workspace.team.members.compactMap { member in
                    providers[member.id] == nil ? nil : snapshot.names[member.id]
                }
                DisclosureGroup {
                    evidence(providers, stab: [:], snapshot: snapshot)
                } label: { LabeledContent(role.label, value: "\(providers.count)") }
                .accessibilityIdentifier("utility-" + role.rawValue)
                .accessibilityValue((["\(providers.count)"] + names).joined(separator: ", "))
            }
        }
    }

    private func assumptions(_ report: TeamReport) -> some View {
        let snapshot = report.base
        return Section("Model assumptions") {
            if weakness { Text(MatchupResolver.assumptions) }
            else { Text(TeamAnalyzer.assumptions) }
            Text("Analysis \(report.analysisVersion) · Catalog \(report.catalogRevision.suffix(10))")
            ForEach(snapshot.excludedMoves.indices, id: \.self) {
                Text("Excluded move · " + snapshot.excludedMoves[$0])
            }
        }.font(.footnote)
    }

    @ViewBuilder private func evidence(_ moves: [UUID: [String]], stab: [UUID: [String]], snapshot: TeamSnapshot) -> some View {
        if moves.isEmpty { Text(snapshot.missing.isEmpty ? "No providers" : "No confirmed providers").foregroundStyle(.secondary) }
        ForEach(workspace.team.members, id: \.id) { member in
            if let list = moves[member.id] {
                HStack(spacing: 10) {
                    PokemonSprite(workspace.catalog.effectiveSpecies(for: member.set), set: member.set, size: 40)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(snapshot.names[member.id] ?? member.set.species).font(.headline)
                        ForEach(list, id: \.self) { id in
                            AnalysisMoveLabel(id: id, catalog: workspace.catalog,
                                              suffix: stab[member.id]?.contains(id) == true ? " (STAB)" : "")
                                .font(.subheadline)
                        }
                    }
                }
            }
        }
    }
}

/// Keep the report's display name (including nicknames) next to the effective form.
struct AnalysisPokemonLabel: View {
    let species: SpeciesRecord?
    let set: PokemonSet
    let name: String

    var body: some View {
        HStack(spacing: 8) {
            PokemonSprite(species, set: set, size: 36)
            Text(name)
        }
    }
}

extension AnalysisPokemonLabel {
    init(_ member: Member, report: TeamReport, catalog: Catalog) {
        self.init(species: catalog.effectiveSpecies(for: member.set), set: member.set,
                  name: report.base.names[member.id] ?? member.set.species)
    }
}

struct AnalysisMoveLabel: View {
    let id: String
    let catalog: Catalog
    var suffix = ""

    var body: some View {
        let move = catalog.moves[id]
        HStack(spacing: 6) {
            if let move { TypeIcon(move.type) }
            Text((move?.name ?? id) + suffix)
        }.accessibilityElement(children: .combine)
    }
}

func defenseSummary(_ row: DefenseEvidence) -> String {
    [(row.weak, "weak"), (row.resistant, "resistant"), (row.immune, "immune"), (row.neutral, "neutral")]
        .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
}

func multiplierText(_ value: Double?) -> String {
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

private struct DefenseDetail: View {
    let workspace: Workspace
    let type: PokeType

    var body: some View {
        List {
            if let report = AnalysisInput(workspace).current(workspace.analysis) {
                Section("Ordinary attack · No bypass") {
                    ForEach(workspace.team.members) { member in
                        let hit = report.hits[type]?[member.id]
                        VStack(alignment: .leading) {
                            LabeledContent {
                                Text(multiplierText(hit?.base) + " → " + multiplierText(hit?.effective))
                            } label: {
                                AnalysisPokemonLabel(member, report: report, catalog: workspace.catalog)
                            }
                            if let ability = hit?.ability {
                                Text(workspace.catalog.abilities[ability]?.name ?? ability).font(.footnote)
                                Text("Mold Breaker can bypass this ability. Type immunities remain.").font(.caption)
                            }
                        }
                    }
                }
                Button("Find another resistance or immunity") {
                    workspace.requestFix(.resistance(type), context: report.context)
                }.disabled(!report.canSearch)
                Button("Reduce this weakness") {
                    workspace.requestFix(.weakness(type), context: report.context)
                }.disabled(!report.canSearch)
                Text(MatchupResolver.assumptions).font(.footnote)
            }
        }.navigationTitle(type.rawValue.capitalized)
    }
}
