import PokelyticsCore
import SwiftUI

extension ThreatTarget {
    /// A species pin names an exact form. Only complete sets have equipment-driven form changes.
    func form(in catalog: Catalog) -> SpeciesRecord? {
        if case .species(let id) = self { return catalog.species[catalog.resolve(id)] }
        return knownSet(catalog: catalog).flatMap { catalog.effectiveSpecies(for: $0) }
    }
}

struct ThreatView: View {
    let workspace: Workspace
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var query = ""
    @State private var mode: Mode = .species
    @State private var paste = false
    @State private var counts: [ThreatTarget: Int] = [:]
    private enum Mode: String, CaseIterable { case species = "Species", sets = "Sets", types = "Types" }

    private var catalog: Catalog { workspace.catalog }
    private var model: AnalysisModel { workspace.analysis }

    private func matches(_ species: SpeciesRecord) -> Bool {
        let key = catalog.resolve(query)
        return key.isEmpty || species.id.contains(key) || matches(types: species.types)
    }

    private func matches(types: [PokeType]) -> Bool {
        let tokens = query.lowercased().split(whereSeparator: { !$0.isLetter })
        return tokens.allSatisfy { token in types.contains { $0.rawValue.hasPrefix(token) } }
    }

    private var species: [SpeciesRecord] {
        catalog.species.values.filter { $0.isRegularChoice && matches($0) }.sorted {
            let a = counts[.types($0.types)] ?? 7, b = counts[.types($1.types)] ?? 7
            return a != b ? a < b : $0.name < $1.name
        }
    }

    private var pairs: [ThreatTarget] {
        let key = catalog.resolve(query)
        let forms: Set<ThreatTarget> = key.isEmpty ? [] : Set(catalog.species.values.compactMap { form in
            form.isRegularChoice && form.id.contains(key) ? .types(form.types) : nil
        })
        return ThreatTarget.typeCombinations.filter { forms.contains($0) || matches(types: $0.typing(catalog: catalog)) }.sorted {
            (counts[$0] ?? 7) < (counts[$1] ?? 7)
        }
    }

    var body: some View {
        let team = workspace.team
        let input = AnalysisInput(workspace)
        let pins = model.pins(for: team.id)
        List {
            Section {
                TextField("Name, alias or typing", text: $query)
                    .autocorrectionDisabled().noAutocapitalization()
                    .accessibilityIdentifier("threat-search")
                Picker("Opponent source", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented)
                Button { paste = true } label: { Label("Paste one opponent", systemImage: "doc.on.clipboard") }
                    .accessibilityIdentifier("threat-paste")
            }
            if !pins.isEmpty {
                let threats = input.current(model)?.threats ?? [:]
                Section("Pinned to this team · \(pins.count) of 6") {
                    ForEach(pins.sorted { (threats[$0]?.attackerIDs.count ?? 7) < (threats[$1]?.attackerIDs.count ?? 7) }, id: \.self) { target in
                        let available = !target.typing(catalog: catalog).isEmpty
                        let count = threats[target].map { "\($0.attackerIDs.count) confirmed attackers" }
                        let subtitle = available ? count ?? "Checking" : "Unavailable · Review pin"
                        #if os(macOS)
                        HStack {
                            choice(target, subtitle: subtitle)
                            Button("Unpin") { model.unpin(target, for: team.id) }
                                .buttonStyle(.bordered)
                                .accessibilityLabel("Unpin " + target.name(catalog: workspace.catalog))
                        }
                        #else
                        choice(target, subtitle: subtitle)
                            .swipeActions {
                                Button("Unpin", role: .destructive) { model.unpin(target, for: team.id) }
                            }
                        #endif
                    }
                }
            }
            switch mode {
            case .species:
                Section("Eligible forms · Typing only") {
                    ForEach(species) { entry in
                        choice(.species(entry.id), subtitle: counts[.types(entry.types)].map { "\($0) attackers" })
                            .accessibilityIdentifier("threat-species-" + entry.id)
                    }
                }
            case .sets:
                Section("Known sets · Validated individually") {
                    ForEach(catalog.sets.filter { build in
                        guard build.validated, let form = catalog.effectiveSpecies(for: build.set),
                              form.isRegularChoice else { return false }
                        return matches(form) || build.purpose.localizedCaseInsensitiveContains(query)
                    }) { build in
                        choice(.template(build.id), subtitle: nil, set: build.set)
                            .accessibilityIdentifier("threat-set-" + build.id)
                    }
                }
            case .types:
                Section("18 single types and 153 pairs") {
                    LazyVGrid(columns: [GridItem(textSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: 150), spacing: 12)],
                              alignment: .leading, spacing: 12) {
                        ForEach(pairs, id: \.self) { target in
                            choice(target, subtitle: counts[target].map { "\($0) confirmed attackers" } ?? "Checking")
                                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                                .padding(8)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
            }
        }
        .navigationTitle("Threats")
        .inlineNavigationTitle()
        .scrollDismissesKeyboard(.interactively)
        .plannerSheet(isPresented: $paste) {
            OpponentPaste(catalog: catalog) { select($0) }
        }
        .task(id: input) {
            let catalog = catalog
            let worker = Task.detached(priority: .userInitiated) {
                var cache = [ThreatTarget: Int]()
                for target in ThreatTarget.typeCombinations {
                    if Task.isCancelled { break }
                    cache[target] = ThreatAnalyzer.report(team: team, target: target, scenario: input.context.scenario,
                                                          catalog: catalog).attackerIDs.count
                }
                return cache
            }
            let next = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled { counts = next }
        }
    }

    private func select(_ target: ThreatTarget) {
        workspace.activeEditID = nil
        model.select(target)
        model.coveragePath.append(.threat(target))
    }

    private func choice(_ target: ThreatTarget, subtitle: String?, set: PokemonSet? = nil) -> some View {
        Button { select(target) } label: {
            HStack(spacing: 8) {
                let form = target.form(in: catalog)
                if let form { PokemonSprite(form, set: target.knownSet(catalog: catalog)) }
                VStack(alignment: .leading, spacing: 5) {
                    if case .types = target {
                        TypeBadges(target.typing(catalog: catalog))
                    } else {
                        Text(target.name(catalog: catalog)).font(.headline)
                        if let form { TypeBadges(form.types) }
                    }
                    if let set {
                        SetSummary(set: set, catalog: catalog).font(.subheadline).foregroundStyle(.secondary)
                    } else if let subtitle {
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct OpponentPaste: View {
    let catalog: Catalog
    var actionTitle = "Analyze opponent"
    let choose: (ThreatTarget) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var reviewed: OpponentPreview?

    var body: some View {
        NavigationStack {
            Form {
                Section("One Showdown set · Your roster stays unchanged") {
                    TextEditor(text: $text).frame(minHeight: 160)
                        .font(.system(.body, design: .monospaced)).autocorrectionDisabled()
                        .onChange(of: text) { reviewed = nil }
                    Button("Review opponent") { reviewed = OpponentPreview(text: text, catalog: catalog) }
                        .disabled(text.isEmpty)
                }
                if let reviewed {
                    if reviewed.preview.proposed.members.count != 1 {
                        Text("Paste exactly one opponent.")
                    }
                    ForEach(reviewed.preview.diagnostics) { issue in
                        Text("Line \(issue.line) · \(issue.field)\n\(issue.message)")
                    }
                    if let target = reviewed.target {
                        Section(target.name(catalog: catalog)) {
                            if let form = target.form(in: catalog) {
                                HStack {
                                    PokemonSprite(form, set: target.knownSet(catalog: catalog))
                                    TypeBadges(form.types)
                                }
                            }
                            Text("Local check only. Additional fields are preserved but unchecked.").font(.footnote)
                            Button(actionTitle) {
                                dismiss()
                                choose(target)
                            }
                        }
                    }
                }
            }.navigationTitle("Paste opponent")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct SetSummary: View {
    let set: PokemonSet
    let catalog: Catalog

    var body: some View {
        let ability = set.ability.flatMap { catalog.abilities[catalog.resolve($0)]?.name } ?? "Ability unknown"
        VStack(alignment: .leading, spacing: 3) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    HeldItemLabel(value: set.item, catalog: catalog)
                    Text("· " + ability)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HeldItemLabel(value: set.item, catalog: catalog)
                    Text(ability)
                }
            }
            Text(set.moves.map { catalog.moves[catalog.resolve($0)]?.name ?? $0 }.joined(separator: ", "))
        }
    }
}

struct ThreatDetail: View {
    let workspace: Workspace
    let target: ThreatTarget
    private var model: AnalysisModel { workspace.analysis }
    private var catalog: Catalog { workspace.catalog }

    var body: some View {
        let team = workspace.team
        let pins = model.pins(for: team.id)
        let pinned = pins.contains(target)
        List {
            if let report = AnalysisInput(workspace).current(model), let threat = report.threats[target] {
                Section {
                    if threat.available {
                        HStack(spacing: 12) {
                            if let form = target.form(in: catalog) {
                                PokemonSprite(form, set: threat.set, size: 64)
                            }
                            // Use the preview's defensive typing, which can differ from the starting form.
                            TypeBadges(threat.types)
                        }
                    }
                    Text("\(threat.attackerIDs.count) of \(team.members.count) attackers")
                        .font(.title2.bold()).accessibilityIdentifier("threat-attackers")
                        .accessibilityLabel("\(threat.attackerIDs.count) of \(team.members.count) attackers")
                        .accessibilityValue(team.members.filter { threat.attackerIDs.contains($0.id) }
                            .compactMap { report.base.names[$0.id] }.joined(separator: ", "))
                    if !threat.unknownIDs.isEmpty { Text("\(threat.unknownIDs.count) unresolved") }
                    Button {
                        workspace.activeEditID = nil
                        workspace.fixIntent = nil
                        if pinned { model.unpin(target, for: team.id) }
                        else { model.pin(target, for: team.id) }
                    } label: {
                        Label(pinned ? "Unpin opponent" : "Pin opponent", systemImage: pinned ? "pin.slash" : "pin")
                    }
                    .disabled(!pinned && (!threat.available || pins.count == 6))
                    .accessibilityIdentifier("threat-pin")
                    if !pinned && pins.count == 6 { Text("Unpin a target to save this one.").font(.footnote) }
                    if threat.available {
                        NewMatchupTestButton(workspace: workspace, rule: answersRule,
                                             identifier: "matchup-threat")
                    }
                    Button("Find another attacker") {
                        workspace.requestFix(.attackers(target), context: report.context,
                                             protecting: threat.attackerIDs.count == 1 ? threat.attackerIDs : [])
                    }.disabled(!report.canSearch).accessibilityIdentifier("threat-fix")
                    ForEach(threat.limitations, id: \.self) { Text($0).font(.footnote) }
                }
                if let set = threat.set {
                    opposing(set, report: report)
                }
                Section("Your attacks · Best type multiplier") {
                    ForEach(team.members) { member in
                        let moves = threat.outgoing[member.id] ?? [:]
                        DisclosureGroup {
                            ForEach(member.set.moves.indices, id: \.self) { index in
                                let id = catalog.resolve(member.set.moves[index])
                                if let hit = moves[id] {
                                    hitRow(hit) { AnalysisMoveLabel(id: id, catalog: catalog) }
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                LabeledContent {
                                    Text(multiplierText(threat.best(member.id)))
                                } label: {
                                    AnalysisPokemonLabel(member, report: report, catalog: catalog)
                                }
                                let providers = moves.keys.filter { (moves[$0]?.effective ?? 0) > 1 }.sorted()
                                if !providers.isEmpty {
                                    Text(providers.map { catalog.moves[$0]?.name ?? $0 }.joined(separator: ", "))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if !threat.incoming.isEmpty {
                    Section("Opposing moves") {
                        ForEach(threat.incoming.keys.sorted(), id: \.self) { id in
                            DisclosureGroup {
                                ForEach(team.members) { member in
                                    if let hit = threat.incoming[id]?[member.id] {
                                        hitRow(hit) { AnalysisPokemonLabel(member, report: report, catalog: catalog) }
                                    }
                                }
                            } label: {
                                AnalysisMoveLabel(id: id, catalog: catalog)
                            }
                        }
                    }
                }
                if case .species(let id) = target {
                    let builds = catalog.sets.filter { $0.validated && catalog.effectiveSpecies(for: $0.set)?.id == catalog.resolve(id) }
                    if !builds.isEmpty {
                        Section("Choose a validated set") {
                            ForEach(builds) { build in
                                Button {
                                    model.select(.template(build.id))
                                    model.coveragePath.append(.threat(.template(build.id)))
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(build.purpose)
                                        SetSummary(set: build.set, catalog: catalog).font(.footnote).foregroundStyle(Color.secondary)
                                    }
                                }
                                .accessibilityIdentifier("threat-variant-" + build.id)
                            }
                        }
                    }
                }
                Text(MatchupResolver.assumptions).font(.footnote)
            } else { ProgressView("Checking opponent") }
        }
        .navigationTitle(target.name(catalog: catalog))
        .inlineNavigationTitle()
        .onAppear { model.select(target) }
    }

    private var answersRule: MatchupRule {
        var rule = MatchupRule(kind: .answers)
        rule.target = target.frozen(in: catalog)
        rule.incomingMove = attackOptions(target.knownSet(catalog: catalog), catalog).first ?? ""
        return rule
    }

    @ViewBuilder private func opposing(_ set: PokemonSet, report: TeamReport) -> some View {
        @Bindable var model = model
        Section("Known set") {
            if case .template(let id) = target, let build = catalog.sets.first(where: { $0.id == id }) {
                Text("Individually validated · \(build.source)").font(.footnote)
            } else { Text("Pasted opponent · Local checks only").font(.footnote) }
            SetSummary(set: set, catalog: catalog)
            DisclosureGroup("Show full set") {
                Text(ShowdownCodec.export(set, catalog: catalog)).font(.system(.footnote, design: .monospaced))
            }
            Picker("Preview opposing Tera", selection: $model.opposingTera) {
                Text("Off").tag(nil as TeraKind?)
                ForEach(teraChoices(set, catalog: catalog), id: \.self) { type in
                    TypeMenuLabel(tera: type).tag(Optional(type))
                }
            }
            let speed = report.opponentSpeeds[target]?.effective.map(String.init) ?? "Unknown"
            NavigationLink("Compare Speed · \(speed)", value: AnalysisRoute.speed)
        }
    }

    private func hitRow<Title: View>(_ hit: HitEvidence, @ViewBuilder label: () -> Title) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent { Text(multiplierText(hit.effective)) } label: { label() }
            if !hit.components.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { hitComponents(hit) }
                    VStack(alignment: .leading, spacing: 4) { hitComponents(hit) }
                }
            }
            if let stab = hit.stab, stab > 1 { Text("STAB ×\(stab.formatted()) · Separate from typing").font(.footnote) }
            if let source = hit.stabSource { Text(catalog.abilities[source]?.name ?? source).font(.caption) }
            if let ability = hit.ability {
                Text("\(catalog.abilities[ability]?.name ?? ability) · \(multiplierText(hit.base)) → \(multiplierText(hit.effective))")
            }
            if let bypass = hit.bypass { Text("Bypass · \(catalog.abilities[bypass]?.name ?? bypass)") }
            ForEach(hit.limitations, id: \.self) { Text($0).font(.footnote) }
        }
    }

    private func hitComponents(_ hit: HitEvidence) -> some View {
        ForEach(hit.components.keys.sorted { $0.rawValue < $1.rawValue }, id: \.self) { type in
            HStack(spacing: 4) {
                TypeBadge(type)
                Text(multiplierText(hit.components[type])).font(.caption)
            }.accessibilityElement(children: .combine)
        }
    }
}
