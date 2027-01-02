import Charts
import PokelyticsCore
import SwiftUI

private extension Stat {
    var label: String {
        switch self {
        case .hp: "HP"
        case .atk: "Attack"
        case .def: "Defense"
        case .spa: "Sp. Attack"
        case .spd: "Sp. Defense"
        case .spe: "Speed"
        }
    }
}

struct SpeciesDetails: View {
    let species: SpeciesRecord
    let catalog: Catalog
    var set: PokemonSet? = nil
    @State private var shinyPreview: Bool?

    var body: some View {
        Section {
            VStack(spacing: 10) {
                PokemonSprite(species, set: previewSet, size: 124)
                TypeBadges(species.types)
                Text("Pokédex #\(species.num)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            Toggle("Preview shiny sprite", isOn: Binding(
                get: { previewSet.shiny == true },
                set: { shinyPreview = $0 }
            ))
            LabeledContent("Format eligibility", value: species.eligible ? "Available" : "Restricted")
        }
        Section("Base stats") {
            ForEach(Stat.allCases, id: \.self) { stat in
                LabeledContent(stat.label, value: String(species.baseStats[stat]))
            }
        }
        Section("Abilities") {
            ForEach(species.abilities, id: \.self) { id in
                VStack(alignment: .leading) {
                    Text(catalog.abilities[id]?.name ?? id)
                    Text(catalog.abilities[id]?.effect ?? "Effect unavailable")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        Section {
            Text("Pokémon artwork © Nintendo, Creatures, GAME FREAK and The Pokémon Company. Sprites sourced from Smogon and Pokémon Showdown.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // Viewing the alternate palette never edits a set or changes its Showdown export.
    private var previewSet: PokemonSet {
        var preview = set ?? PokemonSet(species: species.id)
        preview.shiny = shinyPreview ?? set?.shiny
        return preview
    }
}

struct SpeciesBrowser: View {
    let workspace: Workspace
    var replacing: UUID?
    let choose: (SpeciesRecord) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var eligibleOnly = true
    @State private var includeAdditional = false

    private var rows: [SpeciesRecord] {
        workspace.catalog.speciesChoices(matching: query, eligibleOnly: eligibleOnly,
                                         includeAdditional: includeAdditional)
    }

    private func conflict(for species: SpeciesRecord) -> String? {
        var set = workspace.team.members.first { $0.id == replacing }?.set ?? PokemonSet(species: species.id)
        set.species = species.id
        return workspace.speciesConflict(for: set, replacing: replacing)
    }

    var body: some View {
        NavigationStack {
            List {
                Toggle("Gen 9 OU eligible", isOn: $eligibleOnly)
                    .accessibilityIdentifier("species-eligible")
                Toggle("Show cosmetic and unevolved forms", isOn: $includeAdditional)
                    .accessibilityIdentifier("species-additional")
                let rows = self.rows
                ForEach(rows, id: \.id) { species in
                    NavigationLink {
                        List {
                            Section {
                                let conflict = self.conflict(for: species)
                                Button("Choose \(species.name)") { choose(species) }
                                    .disabled(!species.eligible || conflict != nil)
                                    .accessibilityIdentifier("choose-species-\(species.id)")
                                if let conflict {
                                    Text(conflict).accessibilityIdentifier("species-conflict-\(species.id)")
                                }
                            }
                            SpeciesDetails(species: species, catalog: workspace.catalog)
                        }
                        .navigationTitle(species.name)
                    } label: {
                        BuildHeading(species: species, name: species.name)
                    }.accessibilityIdentifier("species-\(species.id)")
                }
                if rows.isEmpty { Text("No species match this search.") }
            }
            .catalogFilter(text: $query, prompt: "Species or form", drawer: true)
            .navigationTitle("Choose species")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("species-cancel")
                }
            }
        }
    }
}

private enum EditorSheet: Identifiable {
    case species, ability, item, level, happiness, nickname, ball, stat(Stat, Bool), move(Int), replacement(String)
    var id: String {
        switch self {
        case .species: "species"
        case .ability: "ability"
        case .item: "item"
        case .level: "level"
        case .happiness: "happiness"
        case .nickname: "nickname"
        case .ball: "ball"
        case let .stat(s, iv): "\(s.rawValue)-\(iv)"
        case let .move(i): "move\(i)"
        case let .replacement(id): "replace-\(id)"
        }
    }
}

struct SetEditor: View {
    let workspace: Workspace
    let memberID: UUID
    var actions: BuilderActions?
    @State private var sheet: EditorSheet?
    @State private var deleteMember = false

    private var member: Member? { workspace.team.members.first { $0.id == memberID } }
    private var catalog: Catalog { workspace.catalog }

    private func update(_ f: (inout PokemonSet) -> Void) {
        workspace.update(memberID) { f(&$0.set) }
    }

    private func field<T>(_ key: WritableKeyPath<PokemonSet, T>, fallback: T) -> Binding<T> {
        Binding(get: { member?.set[keyPath: key] ?? fallback }, set: { value in update { $0[keyPath: key] = value } })
    }

    var body: some View {
        Group {
            if let member {
                let set = member.set
                Form {
                    #if os(iOS)
                    if actions != nil && !workspace.team.allMatchupTests.isEmpty {
                        MatchupSummary(workspace: workspace)
                    }
                    if let actions { BuilderPicks(workspace: workspace, actions: actions) }
                    #endif
                    Section {
                        if let species = catalog.effectiveSpecies(for: set) {
                            NavigationLink {
                                List { SpeciesDetails(species: species, catalog: catalog, set: set) }.navigationTitle(species.name)
                            } label: {
                                BuildHeading(species: species, name: species.name, set: set, large: true)
                            }
                        }
                        Button("Change species or form") { sheet = .species }
                            .accessibilityIdentifier("editor-species")
                        Button { sheet = .nickname } label: {
                            LabeledContent("Nickname", value: set.nickname ?? "None")
                        }
                        .accessibilityIdentifier("editor-nickname")
                        Toggle("Lock for recommendations", isOn: Binding(get: { self.member?.locked ?? false }, set: { value in
                            workspace.update(memberID) { $0.locked = value }
                        }))
                        .accessibilityIdentifier("editor-lock")
                    }
                    buildFields(set)
                    moves(set)
                    stats(set)
                    optionalDetails(set)
                    let issues = TeamValidator.issues(workspace.team, catalog: catalog).filter { $0.memberID == member.id }
                    if !issues.isEmpty {
                        Section("Set review") {
                            ForEach(issues.indices, id: \.self) { i in
                                Label(issues[i].message, systemImage: "exclamationmark.circle")
                            }
                        }
                    }
                    Section {
                        Button("Remove member", role: .destructive) { deleteMember = true }
                            .accessibilityIdentifier("editor-remove-member")
                    }
                }
                .confirmationDialog("Remove this member?", isPresented: $deleteMember, titleVisibility: .visible) {
                    Button("Remove member", role: .destructive) { workspace.remove(memberID) }
                        .accessibilityIdentifier("editor-confirm-remove")
                    Button("Cancel", role: .cancel) {}
                }
                .navigationTitle(set.nickname ?? catalog.effectiveSpecies(for: set)?.name ?? set.species)
                .inlineNavigationTitle()
                .toolbar {
                    if actions != nil && workspace.canUndo {
                        ToolbarItem(placement: .primaryAction) {
                            Button { workspace.undo() } label: {
                                Label("Undo last edit", systemImage: "arrow.uturn.backward")
                            }
                            .accessibilityIdentifier("editor-undo")
                        }
                    }
                }
                .plannerSheet(item: $sheet) { route in modal(route, set: set) }
            }
        }
    }

    @ViewBuilder private func buildFields(_ set: PokemonSet) -> some View {
        Section("Build") {
            Button { sheet = .ability } label: {
                LabeledContent("Ability", value: set.ability.flatMap { catalog.abilities[$0]?.name ?? $0 } ?? "Choose")
            }
            .accessibilityIdentifier("editor-ability")
            Button { sheet = .item } label: {
                LabeledContent("Held item") {
                    HeldItemLabel(value: set.item, catalog: catalog, empty: "None")
                        .foregroundStyle(Color.primary)
                }
            }
            .accessibilityIdentifier("held-item")
            Picker("Nature", selection: field(\.nature, fallback: nil)) {
                Text("Unspecified").tag(String?.none)
                ForEach(catalog.natures.values.sorted { $0.id < $1.id }, id: \.id) { nature in
                    let delta = nature.plus.map { "+\($0.label)" } ?? ""
                    let loss = nature.minus.map { " −\($0.label)" } ?? ""
                    Text("\(nature.name) \(delta)\(loss)").tag(Optional(nature.id))
                }
            }
            .accessibilityIdentifier("editor-nature")
            Button { sheet = .level } label: { LabeledContent("Level", value: "\(set.level)") }
                .accessibilityIdentifier("editor-level")
            Picker("Tera type", selection: Binding(get: {
                member?.set.stellarTera == true ? "stellar" : (member?.set.teraType?.rawValue ?? "")
            }, set: { type in
                update { $0.teraType = PokeType(rawValue: type); $0.stellarTera = type == "stellar" ? true : nil }
            })) {
                Text("Unspecified").tag("")
                ForEach(PokeType.allCases, id: \.self) { TypeMenuLabel($0).tag($0.rawValue) }
                TypeMenuLabel.stellar.tag("stellar")
            }
            .accessibilityIdentifier("editor-tera")
        }
    }

    @ViewBuilder private func optionalDetails(_ set: PokemonSet) -> some View {
        Section {
            DisclosureGroup {
                let fixedGender = catalog.effectiveSpecies(for: set)?.gender
                Picker("Gender", selection: field(\.gender, fallback: nil)) {
                    Text("Unspecified").tag(String?.none)
                    if fixedGender == nil || fixedGender == "M" || set.gender == "M" {
                        Text("Male").tag(Optional("M"))
                    }
                    if fixedGender == nil || fixedGender == "F" || set.gender == "F" {
                        Text("Female").tag(Optional("F"))
                    }
                    if fixedGender == "N" || set.gender == "N" {
                        Text("Genderless").tag(Optional("N"))
                    }
                }
                .accessibilityIdentifier("editor-gender")
                Picker("Shiny", selection: field(\.shiny, fallback: nil)) {
                    Text("Unspecified").tag(Bool?.none)
                    Text("Yes").tag(Optional(true))
                    Text("No").tag(Optional(false))
                }
                .accessibilityIdentifier("editor-shiny")
                Button { sheet = .ball } label: {
                    LabeledContent("Poké Ball", value: set.pokeball ?? "Unspecified")
                }
                .accessibilityIdentifier("editor-ball")
                Button { sheet = .happiness } label: {
                    LabeledContent("Happiness", value: set.happiness.map(String.init) ?? "Unspecified")
                }
                .accessibilityIdentifier("editor-happiness")
                if set.happiness != nil {
                    Button("Clear happiness") { update { $0.happiness = nil } }
                        .accessibilityIdentifier("editor-clear-happiness")
                }
                ForEach(set.extraLines.indices, id: \.self) { Text(set.extraLines[$0]) }
            } label: {
                Text("Showdown details").accessibilityIdentifier("editor-details")
            }
        }
    }

    @ViewBuilder private func moves(_ set: PokemonSet) -> some View {
        Section("Moves · \(set.moves.count) / 4") {
            ForEach(set.moves.indices, id: \.self) { i in
                let move = catalog.moves[set.moves[i]]
                HStack {
                    Button { sheet = .move(i) } label: {
                        VStack(alignment: .leading) {
                            Text(move?.name ?? set.moves[i])
                            if let move {
                                MoveKind(move: move)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .accessibilityIdentifier("edit-move-\(i + 1)")
                    Menu {
                        Button("Move earlier") { update { $0.moves.swapAt(i, i - 1) } }.disabled(i == 0)
                            .accessibilityIdentifier("move-earlier-\(i + 1)")
                        Button("Move later") { update { $0.moves.swapAt(i, i + 1) } }.disabled(i + 1 == set.moves.count)
                            .accessibilityIdentifier("move-later-\(i + 1)")
                        Button("Remove move", role: .destructive) { update { $0.moves.remove(at: i) } }
                            .accessibilityIdentifier("move-remove-\(i + 1)")
                    } label: { Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44) }
                    .accessibilityLabel("Options for move \(i + 1)")
                    .accessibilityIdentifier("move-options-\(i + 1)")
                }
                .buttonStyle(.borderless)
            }
            if set.moves.count < 4 {
                Button("Add move") { sheet = .move(set.moves.count) }
                    .accessibilityIdentifier("editor-add-move")
            }
        }
    }

    @ViewBuilder private func stats(_ set: PokemonSet) -> some View {
        Section("Calculated stats") {
            if let species = catalog.effectiveSpecies(for: set),
               let calculated = StatCalculator.calculate(set: set, species: species, nature: set.nature.flatMap { catalog.natures[$0] }) {
                Chart(Stat.allCases, id: \.self) { stat in
                    BarMark(x: .value("Stat", stat.rawValue.uppercased()), y: .value("Value", calculated[stat]))
                        .foregroundStyle(.indigo)
                        .annotation(position: .top) { Text("\(calculated[stat])").font(.caption2) }
                        .accessibilityLabel(stat.label).accessibilityValue("\(calculated[stat])")
                }
                .frame(minHeight: 160)
                .chartLegend(.hidden)
            } else { Text("Check base stats, level, EVs and IVs to calculate this set.") }
        }
        Section("Training · \(510 - set.evs.total) EVs remaining") {
            ForEach(Stat.allCases, id: \.self) { stat in
                ViewThatFits(in: .horizontal) {
                    HStack { Text(stat.label); Spacer(); statButtons(stat, set: set) }
                    VStack(alignment: .leading) { Text(stat.label); statButtons(stat, set: set) }
                }
            }
        }
    }

    private func statButtons(_ stat: Stat, set: PokemonSet) -> some View {
        HStack(spacing: 8) {
            Button("EV \(set.evs[stat])") { sheet = .stat(stat, false) }
                .accessibilityLabel("\(stat.label) effort value \(set.evs[stat])")
                .accessibilityIdentifier("editor-ev-\(stat.rawValue)")
            Button("IV \(set.ivs[stat])") { sheet = .stat(stat, true) }
                .accessibilityLabel("\(stat.label) individual value \(set.ivs[stat])")
                .accessibilityIdentifier("editor-iv-\(stat.rawValue)")
        }
        .buttonStyle(.bordered)
        .frame(minHeight: 44)
    }

    @ViewBuilder private func modal(_ route: EditorSheet, set: PokemonSet) -> some View {
        switch route {
        case .species:
            SpeciesBrowser(workspace: workspace, replacing: memberID) { sheet = .replacement($0.id) }
        case let .replacement(species):
            replacement(species, set: set)
        case .ability:
            let selected = catalog.species[set.species]?.abilities ?? []
            let effective = catalog.effectiveSpecies(for: set)?.abilities ?? []
            let ids = Set(selected + effective)
            EffectPicker(kind: .ability, records: ids.compactMap { catalog.abilities[$0] }.filter(\.eligible)) { choice in
                update { $0.ability = choice }; sheet = nil
            }
        case .item:
            EffectPicker(kind: .item, records: catalog.items.values.filter(\.eligible)) { choice in
                update { $0.item = choice }; sheet = nil
            }
        case .nickname:
            ShowdownNameField(.nickname, initial: set.nickname) { value in
                update { $0.nickname = value }; sheet = nil
            }
        case .ball:
            ShowdownNameField(.ball, initial: set.pokeball) { value in
                update { $0.pokeball = value }; sheet = nil
            }
        case .happiness:
            ExactNumber(title: "Happiness", initial: set.happiness ?? 255, field: .happiness) { value in
                update { $0.happiness = value }; sheet = nil
            }
        case .level:
            ExactNumber(title: "Level", initial: set.level, field: .level) { value in
                update {
                    $0.level = value
                    $0.explicitLevel = true
                }
                sheet = nil
            }
        case let .stat(stat, iv):
            ExactNumber(title: "\(stat.label) \(iv ? "IV" : "EV")", initial: iv ? set.ivs[stat] : set.evs[stat],
                        field: iv ? .iv : .ev(stat, in: set)) { value in
                update {
                    if iv {
                        $0.ivs[stat] = value
                        $0.explicitIVStats = ($0.explicitIVStats ?? []).union([stat])
                    } else {
                        $0.evs[stat] = value
                        $0.explicitEVStats = ($0.explicitEVStats ?? []).union([stat])
                    }
                }
                sheet = nil
            }
        case let .move(index):
            MovePicker(workspace: workspace, memberID: memberID, set: set, slot: index) { choice in
                update {
                    if $0.moves.indices.contains(index) { $0.moves[index] = choice }
                    else if $0.moves.count == index && index < 4 { $0.moves.append(choice) }
                }
                sheet = nil
            }
        }
    }

    private func replacement(_ species: String, set: PokemonSet) -> some View {
        var revised = set
        revised.species = species
        let candidate = Member(set: revised, locked: member?.locked ?? false)
        var proposed = workspace.team
        if let index = proposed.members.firstIndex(where: { $0.id == memberID }) { proposed.members[index] = candidate }
        let issues = TeamValidator.issues(proposed, catalog: catalog)
        return NavigationStack {
            List {
                Section("Proposed species") {
                    let form = catalog.effectiveSpecies(for: revised)
                    BuildHeading(species: form, name: form?.name ?? species, set: revised)
                    Text("Your item, ability, moves and training carry over. You can correct flagged fields in the editor.")
                }
                MatchupChanges(before: workspace.team, after: proposed, catalog: catalog)
                Section("Local checks") {
                    if issues.isEmpty { Text("No local issues found.") }
                    ForEach(issues.indices, id: \.self) { Text(issues[$0].message) }
                }
            }
            .navigationTitle("Review change")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { sheet = nil }.accessibilityIdentifier("editor-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use in draft") { workspace.commit(proposed, selecting: candidate.id); sheet = nil }
                        .disabled(workspace.speciesConflict(for: revised, replacing: memberID) != nil)
                        .accessibilityIdentifier("editor-replace")
                }
            }
        }
    }
}

enum EditorText: String {
    case nickname = "Nickname"
    case ball = "Poké Ball"

    func problem(_ text: String) -> String? {
        if text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) != nil {
            return "Use a single line without control characters."
        }
        if text != text.trimmingCharacters(in: .whitespaces) {
            return "Remove leading or trailing spaces for a consistent Showdown export."
        }
        if self == .nickname {
            if text.utf16.count > 18 { return "Showdown accepts up to 18 UTF-16 code units for a nickname." }
            if !ShowdownCodec.isExportableNickname(text) {
                return "Avoid an opening parenthesis, a vertical bar, a spaced @ separator or a leading ===."
            }
        }
        return nil
    }
}

private struct ShowdownNameField: View {
    let field: EditorText
    let apply: (String?) -> Void
    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(_ field: EditorText, initial: String?, apply: @escaping (String?) -> Void) {
        self.field = field
        self.apply = apply
        _text = State(initialValue: initial ?? "")
    }

    var body: some View {
        let problem = field.problem(text)
        NavigationStack {
            Form {
                TextField(field.rawValue, text: $text).accessibilityIdentifier("editor-value")
                if let problem {
                    Label(problem, systemImage: "exclamationmark.circle").accessibilityIdentifier("editor-value-error")
                }
            }
            .navigationTitle(field.rawValue)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("editor-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { apply(text.isEmpty ? nil : text) }.disabled(problem != nil)
                        .accessibilityIdentifier("editor-apply")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct EditorNumber {
    static let level = Self(allowed: 1...100, stride: 1, budget: nil)
    static let happiness = Self(allowed: 0...255, stride: 1, budget: nil)
    static let iv = Self(allowed: 0...31, stride: 1, budget: nil)
    static func ev(_ stat: Stat, in set: PokemonSet) -> Self {
        Self(allowed: 0...252, stride: 4, budget: 510 - set.evs.total + set.evs[stat])
    }

    private let allowed: ClosedRange<Int>
    let stride: Int
    private let budget: Int?

    func adjusted(_ text: String, increasing: Bool) -> Int? {
        guard let number = Int(text), problem(text) == nil else { return nil }
        let next = number + (increasing ? stride : -stride)
        return problem(String(next)) == nil ? next : nil
    }

    func problem(_ text: String) -> String? {
        guard let number = Int(text), allowed.contains(number) else {
            return "Enter a whole number from \(allowed.lowerBound) to \(allowed.upperBound)."
        }
        if let budget, number > budget { return "The team member’s remaining EV budget allows up to \(budget) here." }
        return nil
    }
}

private struct ExactNumber: View {
    let title: String
    let field: EditorNumber
    let apply: (Int) -> Void
    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(title: String, initial: Int, field: EditorNumber, apply: @escaping (Int) -> Void) {
        self.title = title
        self.field = field
        self.apply = apply
        _text = State(initialValue: String(initial))
    }

    var body: some View {
        let problem = field.problem(text)
        let lower = field.adjusted(text, increasing: false)
        let higher = field.adjusted(text, increasing: true)
        NavigationStack {
            Form {
                TextField(title, text: $text).numberPadInput().accessibilityIdentifier("editor-value")
                HStack {
                    Button("−\(field.stride)") { if let lower { text = String(lower) } }
                        .disabled(lower == nil).accessibilityIdentifier("editor-step-down")
                    Spacer()
                    Button("+\(field.stride)") { if let higher { text = String(higher) } }
                        .disabled(higher == nil).accessibilityIdentifier("editor-step-up")
                }
                .buttonStyle(.bordered)
                if let problem {
                    Label(problem, systemImage: "exclamationmark.circle").accessibilityIdentifier("editor-value-error")
                }
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("editor-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { if let n = Int(text), field.problem(text) == nil { apply(n) } }
                        .disabled(problem != nil).accessibilityIdentifier("editor-apply")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct EffectPicker: View {
    enum Kind: String { case ability = "Ability", item = "Held item" }
    let kind: Kind
    let records: [EffectRecord]
    let choose: (String?) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if kind == .item {
                    Button("No item") { choose(nil) }.accessibilityIdentifier("item-none")
                }
                ForEach(records.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
                    .sorted { $0.name < $1.name }, id: \.id) { row in
                    Button { choose(row.id) } label: {
                        HStack(alignment: .top, spacing: 10) {
                            if kind == .item { HeldItemIcon(id: row.id, size: 38) }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.name).fontWeight(.medium)
                                Text(row.effect.isEmpty ? "Effect unavailable" : row.effect)
                                    .font(.subheadline).foregroundStyle(Color.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier((kind == .item ? "item-" : "ability-") + row.id)
                }
            }
            .navigationTitle(kind.rawValue)
            .catalogFilter(text: $query, prompt: "Search")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct MoveKind: View {
    let move: MoveRecord

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { labels }
            VStack(alignment: .leading, spacing: 4) { labels }
        }
    }

    @ViewBuilder private var labels: some View {
        TypeBadge(move.type)
        Text(move.category.rawValue.capitalized)
            .font(.caption)
            .foregroundStyle(Color.secondary)
    }
}

private struct MovePicker: View {
    let workspace: Workspace
    let memberID: UUID
    private var catalog: Catalog { workspace.catalog }
    let set: PokemonSet
    let slot: Int
    let choose: (String) -> Void
    @State private var query = ""
    @State private var category: MoveCategory?
    @State private var reviewFirst = false
    @State private var impact: MoveImpact?
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    private var rows: [MoveRecord] {
        let id = catalog.effectiveSpecies(for: set)?.id ?? set.species
        return (catalog.learnsets[id] ?? []).compactMap { catalog.moves[$0] }.filter { move in
            move.eligible && (category == nil || move.category == category) &&
                (query.isEmpty || move.name.localizedCaseInsensitiveContains(query)) &&
                !set.moves.enumerated().contains { $0.offset != slot && $0.element == move.id }
        }.sorted { $0.name < $1.name }
    }

    var body: some View {
        NavigationStack {
            List {
                Picker("Category", selection: $category) {
                    Text("All").tag(MoveCategory?.none)
                    ForEach([MoveCategory.physical, .special, .status], id: \.self) {
                        Text($0.rawValue.capitalized).tag(Optional($0))
                    }
                }
                .accessibilityIdentifier("editor-move-category")
                Toggle("Preview team impact", isOn: $reviewFirst)
                    .accessibilityIdentifier("preview-impact")
                if let failure { Text(failure) }
                ForEach(rows, id: \.id) { move in
                    Button {
                        guard reviewFirst else { choose(move.id); return }
                        do {
                            impact = try MoveImpact(workspace: workspace, memberID: memberID, slot: slot, move: move.id)
                        } catch { failure = error.localizedDescription }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(move.name).font(.headline)
                            MoveKind(move: move)
                            Text("Power \(move.power.map(String.init) ?? "—") · Accuracy \(move.accuracy.map { "\($0)%" } ?? "—")")
                            Text(move.effect.isEmpty ? "Effect unavailable" : move.effect).foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                    }
                    .accessibilityIdentifier("choose-move-\(move.id)")
                }
                if rows.isEmpty { Text("No available learnset moves match.") }
            }
            .catalogFilter(text: $query, prompt: "Move name")
            .navigationTitle("Move \(slot + 1)")
            .plannerSheet(item: $impact) { preview in
                MoveImpactPreview(workspace: workspace, preview: preview) {
                    impact = nil
                    dismiss()
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
