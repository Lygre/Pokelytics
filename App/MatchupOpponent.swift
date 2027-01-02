import PokelyticsCore
import SwiftUI

extension ThreatTarget {
    func frozen(in catalog: Catalog) -> Self {
        knownSet(catalog: catalog).map(Self.set) ?? self
    }

    func testLabel(in catalog: Catalog) -> String {
        if let form = form(in: catalog) { return form.name }
        return name(catalog: catalog)
    }
}

func attackOptions(_ set: PokemonSet?, _ catalog: Catalog) -> [String] {
    var seen = Set<String>()
    return (set?.moves ?? []).map(catalog.resolve).filter { id in
        guard let move = catalog.moves[id], move.category != .status else { return false }
        return seen.insert(id).inserted
    }
}

struct MatchupMovePicker: View {
    let label: String
    @Binding var choice: String
    let set: PokemonSet?
    let catalog: Catalog
    var learnableBy: String?

    var body: some View {
        let attacks = attackOptions(set, catalog)
        let alternatives = (catalog.learnsets[learnableBy ?? ""] ?? []).subtracting(attacks).sorted().filter {
            catalog.moves[$0]?.eligible == true && catalog.moves[$0]?.category != .status
        }
        Picker(label, selection: $choice) {
            if choice.isEmpty { Text("Choose a move").tag("") }
            if !choice.isEmpty && !attacks.contains(choice) && !alternatives.contains(choice) {
                Text((catalog.moves[choice]?.name ?? choice) + " · Missing").tag(choice)
            }
            ForEach(attacks, id: \.self) { id in Text(catalog.moves[id]?.name ?? id).tag(id) }
            if !alternatives.isEmpty {
                Section("Other learnable moves") {
                    ForEach(alternatives, id: \.self) { id in Text(catalog.moves[id]?.name ?? id).tag(id) }
                }
            }
        }
    }
}

struct MatchupTargetButton: View {
    let workspace: Workspace
    let target: ThreatTarget?
    var allowTyping = false
    let select: (ThreatTarget) -> Void
    @State private var choosing = false

    var body: some View {
        Button { choosing = true } label: {
            LabeledContent("Opponent", value: target?.testLabel(in: workspace.catalog) ?? "Choose opponent")
        }
        .accessibilityIdentifier("matchup-opponent")
        .plannerSheet(isPresented: $choosing) {
            MatchupOpponentPicker(workspace: workspace, allowTyping: allowTyping) { target in
                select(target.frozen(in: workspace.catalog))
                choosing = false
            }
        }
        if let set = target?.knownSet(catalog: workspace.catalog) {
            DisclosureGroup("Saved opponent details") {
                Text(ShowdownCodec.export(set, catalog: workspace.catalog))
                    .font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                Text("This test keeps a copy of the set, even if the original changes or is unpinned.")
                    .font(.footnote)
            }
        }
    }
}

private struct MatchupOpponentPicker: View {
    let workspace: Workspace
    let allowTyping: Bool
    let select: (ThreatTarget) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var paste = false
    @State private var mode: Mode = .sets
    private enum Mode: String, CaseIterable { case sets = "Sets", species = "Species", types = "Types" }

    private var catalog: Catalog { workspace.catalog }
    private var term: String { catalog.resolve(query) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Name or build", text: $query).autocorrectionDisabled().noAutocapitalization()
                        .accessibilityIdentifier("matchup-search")
                    if allowTyping {
                        Picker("Source", selection: $mode) {
                            ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented)
                    }
                    Button("Paste one Showdown set") { paste = true }
                }
                let pins = workspace.analysis.pins(for: workspace.team.id).filter {
                    ($0.knownSet(catalog: catalog) != nil || allowTyping) &&
                        !$0.typing(catalog: catalog).isEmpty && matches($0)
                }
                if !pins.isEmpty {
                    Section("Pinned opponents") {
                        ForEach(pins, id: \.self) { target in
                            Button(target.name(catalog: catalog)) { select(target) }
                        }
                    }
                }
                choices
            }
            .navigationTitle("Choose opponent")
            .inlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .plannerSheet(isPresented: $paste) {
                OpponentPaste(catalog: catalog, actionTitle: "Use this set", choose: select)
            }
        }
    }

    private func matches(_ target: ThreatTarget) -> Bool {
        term.isEmpty || Catalog.canonicalID(target.name(catalog: catalog)).contains(term)
    }

    @ViewBuilder private var choices: some View {
        switch mode {
        case .sets:
            Section("Known sets") {
                let sets = catalog.sets.filter {
                    $0.validated && catalog.effectiveSpecies(for: $0.set)?.isRegularChoice == true && matches(.template($0.id))
                }
                if sets.isEmpty { Text("No matching sets. Try pasting one opponent.") }
                ForEach(sets) { build in
                    Button { select(.template(build.id)) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(catalog.effectiveSpecies(for: build.set)?.name ?? build.set.species).bold()
                            Text(build.purpose).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("matchup-set-" + build.id)
                }
            }
        case .species:
            Section("Eligible forms · Typing only") {
                ForEach(catalog.speciesChoices(matching: query)) { item in
                    Button(item.name) { select(.species(item.id)) }
                        .accessibilityIdentifier("matchup-species-" + item.id)
                }
            }
        case .types:
            Section("Typing only") {
                ForEach(ThreatTarget.typeCombinations.filter(matches), id: \.self) { target in
                    Button { select(target) } label: { TypeBadges(target.typing(catalog: catalog)) }
                }
            }
        }
    }
}
