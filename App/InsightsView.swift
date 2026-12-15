import Observation
import PokelyticsCore
import SwiftUI

private struct SearchIdentity: Hashable {
    let team: Team
    let controls: UUID
    let savedTeams: [Team]
    let keep: Bool
}

private struct TeammateSearch: ViewModifier {
    let enabled: Bool
    @Binding var query: String
    func body(content: Content) -> some View {
        if enabled { content.searchable(text: $query, prompt: "Search species, form or set") }
        else { content }
    }
}

@Observable @MainActor
private final class InsightsModel {
    var options = SearchOptions() {
        didSet { token = UUID(); request = nil; report = nil }
    }
    private(set) var token = UUID()
    private(set) var request: RecommendationRequest?
    private(set) var report: SearchReport?
    var failure: String?
    private var index: RecommendationIndex?

    func invalidate() { token = UUID(); request = nil; report = nil }

    func choose(_ change: FilterChange, from source: RecommendationRequest, workspace: Workspace) {
        guard request?.id == source.id, source.team == workspace.team, source.savedTeams == workspace.savedTeams else {
            invalidate()
            return
        }
        var next = change.options
        // A full roster forces Swap only while all slots are filled. Keep the
        // player's chosen mode and any dormant outgoing pin on a partial team.
        next.mode = options.mode
        if source.mode == .add { next.pinnedOutgoing = options.pinnedOutgoing }
        options = next
    }

    func refresh(team: Team, catalog: Catalog, savedTeams: [Team] = []) async {
        var effective = options
        if team.members.count == 6 { effective.mode = .swap }
        if effective.mode != .swap { effective.pinnedOutgoing = nil }
        let current = RecommendationRequest(team: team, options: effective, savedTeams: savedTeams)
        request = current
        report = nil
        failure = nil
        do {
            if index?.revision != catalog.revision {
                let compiled = await Task.detached { RecommendationIndex(catalog: catalog) }.value
                try Task.checkCancellation()
                index = compiled
            }
            let result = try await RecommendationEngine.search(current, catalog: catalog, index: index)
            try Task.checkCancellation()
            if request?.id == current.id { report = result }
        } catch {
            if !Task.isCancelled && request?.id == current.id { failure = error.localizedDescription }
        }
    }
}

struct BuilderPicks: View {
    let workspace: Workspace
    @State private var model = InsightsModel()

    var body: some View {
        Button { workspace.destination = .insights } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(workspace.team.members.isEmpty ? "Explore starter sets" : "Compare teammate changes")
                        .font(.headline)
                    if let first = model.report?.ranked.first {
                        if first.outgoingID != nil && first.score.quarterPoints <= 0 {
                            Text("No swap improves this score").font(.subheadline)
                        } else {
                            HStack(spacing: 6) {
                                PokemonSprite(workspace.catalog.species[first.speciesID], set: first.incoming.set, size: 32)
                                Text(buildName(first.incoming, workspace.catalog) + " · " + points(first.score.quarterPoints))
                                    .font(.subheadline)
                            }
                        }
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
            }
        }
        .task(id: workspace.team) { await model.refresh(team: workspace.team, catalog: workspace.catalog) }
    }
}

struct InsightPicker: View {
    let count: Int
    @Binding var action: InsightAction

    var body: some View {
        Picker("Action", selection: $action) {
            ForEach(InsightAction.available(count: count), id: \.self) { mode in
                switch mode {
                case .add: Text("Add").tag(mode)
                case .swap: Text("Swap").tag(mode)
                case .keep: Text(count == 6 ? "Keep My Six" : "Keep my roster").tag(mode)
                }
            }
        }.pickerStyle(.segmented)
    }
}

struct InsightsView: View {
    let workspace: Workspace
    @State private var model = InsightsModel()
    @State private var preview: Recommendation?
    @State private var filters = false
    @State private var excluded = false
    @State private var keep = false
    @State private var library = false

    private var action: Binding<InsightAction> {
        Binding(get: {
            if workspace.team.members.isEmpty { return .add }
            if keep { return .keep }
            return workspace.team.members.count == 6 || model.options.mode == .swap ? .swap : .add
        }, set: { next in
            keep = next == .keep
            workspace.activeEditID = nil
            workspace.fixIntent = nil
            if !keep && workspace.team.members.count < 6 { model.options.mode = next == .swap ? .swap : .add }
        })
    }

    var body: some View {
        Group {
            if action.wrappedValue == .keep {
                KeepRosterView(workspace: workspace, action: action)
                    .id(workspace.searchScope)
            } else {
                List {
                    Section {
                        InsightPicker(count: workspace.team.members.count, action: action)
                        Button { filters = true } label: { Label("Constraints and preferences", systemImage: "slider.horizontal.3") }
                        Button { library = true } label: { Label("Browse sets", systemImage: "list.star") }
                    }
                    teammateResults
                }
            }
        }
        .navigationTitle("Insights")
        .modifier(TeammateSearch(enabled: action.wrappedValue != .keep, query: $model.options.query))
        .onChange(of: workspace.fixIntent?.id, initial: true) {
            if workspace.fixIntent?.teamID == workspace.team.id { keep = true }
        }
        .onChange(of: workspace.team.id) {
            if workspace.fixIntent?.teamID != workspace.team.id { workspace.fixIntent = nil; keep = false }
        }
        .sheet(isPresented: $library) { SetLibraryView(workspace: workspace) }
        .task(id: SearchIdentity(team: workspace.team, controls: model.token, savedTeams: workspace.savedTeams, keep: keep)) {
            guard action.wrappedValue != .keep else { return }
            await model.refresh(team: workspace.team, catalog: workspace.catalog, savedTeams: workspace.savedTeams)
        }
        .sheet(isPresented: $filters) { filterSheet }
        .sheet(item: $preview) { choice in
            ChangePreview(choice: choice, workspace: workspace) {
                guard let request = model.request, request.id == choice.requestID, request.savedTeams == workspace.savedTeams else {
                    preview = nil
                    workspace.message = "The search changed. Review the updated choices."
                    return
                }
                do {
                    var next = workspace.team
                    let edit = try RecommendationEngine.apply(choice, currentRequest: request, team: &next, catalog: workspace.catalog)
                    try workspace.commitAtomically(next, selecting: edit.incomingID)
                    preview = nil
                } catch {
                    preview = nil
                    workspace.message = error.localizedDescription
                    model.invalidate()
                }
            }
        }
    }

    @ViewBuilder private var teammateResults: some View {
            if let report = model.report {
                if let message = report.message { Text(message) }
                if model.request?.options.mode == .swap || workspace.team.members.count == 6 {
                    LabeledContent("Keep current team", value: "0.00")
                    if let best = report.ranked.first, best.score.quarterPoints < 0 {
                        Text("The lowest-cost qualifying swap scores \(points(best.score.quarterPoints)) compared with keeping this team.")
                            .font(.subheadline)
                    }
                }
                if !report.ranked.isEmpty {
                    Section(resultTitle(report)) {
                        if workspace.team.members.isEmpty {
                            starterChoices(report)
                        } else if model.options.pinnedSet != nil {
                            ForEach(report.ranked, id: \.id) { choice in row(choice) }
                        } else {
                            ForEach(report.groups, id: \.species) { group in
                                if let best = group.choices.first { row(best) }
                                if group.choices.count > 1 {
                                    DisclosureGroup("Alternatives for " + (workspace.catalog.species[group.species]?.name ?? group.species)) {
                                        ForEach(Array(group.choices.dropFirst()), id: \.id) { row($0) }
                                    }
                                }
                            }
                        }
                    }
                }
                if let request = model.request, !report.reasons.isEmpty {
                    let changes = report.filterChanges(for: request, catalog: workspace.catalog)
                    if !changes.isEmpty {
                        Section {
                            ForEach(changes) { change in
                                Button {
                                    model.choose(change, from: request, workspace: workspace)
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(change.title)
                                        Text(change.count == 1 ? "Restores 1 choice" : "Restores \(change.count) choices")
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    .frame(minHeight: 44)
                                }
                            }
                        } header: {
                            Text("Change one filter")
                        } footer: {
                            Text("Choose a change to search again. Locks and all other requirements stay in place.")
                        }
                    }
                    DisclosureGroup("Excluded choices", isExpanded: $excluded) {
                        ForEach(report.reasons.keys.sorted { $0.label < $1.label }, id: \.self) { reason in
                            LabeledContent(request.rejectionLabel(reason, catalog: workspace.catalog),
                                           value: "\(report.reasons[reason, default: 0])")
                        }
                    }
                }
                if report.isPartial {
                    Section("Typing preview") {
                        ForEach(PokeType.allCases, id: \.self) { type in
                            if let evidence = report.baseline.defense[type] {
                                LabeledContent { Text(defenseSummary(evidence)) } label: { TypeBadge(type) }
                            }
                        }
                    }
                }
            } else if let failure = model.failure { Text(failure) }
            else { ProgressView("Comparing sets") }
            Section { Text(TeamAnalyzer.assumptions).font(.footnote) }
        }

    @ViewBuilder private func starterChoices(_ report: SearchReport) -> some View {
        ForEach(UtilityRole.allCases, id: \.self) { role in
            let choices = report.ranked.filter { $0.after.roles[role]?.isEmpty == false }
            if !choices.isEmpty {
                DisclosureGroup(role.label) {
                    ForEach(choices, id: \.id) { row($0) }
                }
            }
        }
        let other = report.ranked.filter { $0.after.roles.isEmpty }
        if !other.isEmpty {
            DisclosureGroup("Other starter builds") {
                ForEach(other, id: \.id) { row($0) }
            }
        }
    }

    private func resultTitle(_ report: SearchReport) -> String {
        if workspace.team.members.isEmpty { return "Starter sets by role" }
        if model.request?.mode == .swap && (report.ranked.first?.score.quarterPoints ?? 0) <= 0 {
            return "Least-cost alternatives"
        }
        return report.ranked.first?.validation.rawValue ?? "Team changes"
    }

    private func row(_ choice: Recommendation) -> some View {
        let outgoing = workspace.team.members.first { $0.id == choice.outgoingID }?.set.species ?? "add"
        return Button { preview = choice } label: {
            VStack(alignment: .leading, spacing: 4) {
                BuildHeading(species: workspace.catalog.species[choice.speciesID],
                             name: buildName(choice.incoming, workspace.catalog), set: choice.incoming.set,
                             heldItem: workspace.catalog.heldItem(choice.incoming.set.item),
                             score: choice.quarterPoints.map(points))
                if let id = choice.outgoingID {
                    Text("Replace " + (choice.before.names[id] ?? "member")).font(.subheadline.bold())
                }
                Text(choice.incoming.purpose).font(.subheadline)
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
                if !choice.isStarter { TypingScoreSummary(score: choice.score) }
                if let gain = choice.score.strongestGain {
                    contribution(gain, symbol: "plus.circle")
                }
                if let loss = choice.score.strongestLoss {
                    contribution(loss, symbol: "minus.circle")
                }
            }
        }
        .accessibilityIdentifier("recommend-\(choice.incoming.id)-\(outgoing)")
    }

    private func contribution(_ item: Contribution, symbol: String) -> some View {
        HStack(spacing: 6) {
            if let type = item.type { TypeIcon(type, size: 18).accessibilityHidden(true) }
            else { Image(systemName: symbol).accessibilityHidden(true) }
            Text(item.label + " " + points(item.quarterPoints))
        }
        .font(.subheadline).foregroundStyle(ScoreChangeStyle(item))
    }

    private var availableSets: [CatalogSet] {
        let saved = workspace.savedTeams.flatMap { team in
            team.members.map { member in
                CatalogSet(id: "saved/\(team.id.uuidString)/\(member.id.uuidString)", purpose: team.name,
                           set: member.set, validated: false, source: "Saved team")
            }
        }
        switch model.options.scope {
        case .catalog: return workspace.catalog.sets
        case .saved: return saved
        case .all: return workspace.catalog.sets + saved
        }
    }

    private var candidateSpecies: [String] {
        Set(availableSets.map { workspace.catalog.effectiveSpecies(for: $0.set)?.id ?? $0.set.species }).sorted()
    }

    private var filterSheet: some View {
        NavigationStack {
            Form {
                Section("Limit search") {
                    Picker("Set collection", selection: $model.options.scope) {
                        Text("Catalog").tag(CandidateScope.catalog)
                        Text("Saved teams").tag(CandidateScope.saved)
                        Text("Catalog and saved teams").tag(CandidateScope.all)
                    }
                    if model.options.scope != .catalog {
                        Text("A saved set can be scored when its build matches one validated for this catalog.").font(.footnote)
                    }
                    Picker("Species or form", selection: $model.options.species) {
                        Text("Any species").tag(nil as String?)
                        if let id = model.options.species, !candidateSpecies.contains(id) {
                            Text("\(workspace.catalog.species[id]?.name ?? id) · Outside this collection")
                                .tag(Optional(id))
                        }
                        ForEach(candidateSpecies, id: \.self) { id in
                            Text(workspace.catalog.species[id]?.name ?? id).tag(Optional(id))
                        }
                    }
                    NavigationLink {
                        IncomingSetPicker(catalog: workspace.catalog, sets: availableSets, selected: $model.options.pinnedSet)
                    } label: {
                        LabeledContent("Pin incoming set") {
                            if let pinned = model.options.pinnedSet {
                                Text(availableSets.first { $0.id == pinned }.map { buildName($0, workspace.catalog) }
                                     ?? "Unavailable in this collection")
                            } else { Text("Any set") }
                        }
                    }
                    .accessibilityIdentifier("pin-incoming")
                    if model.options.mode == .swap || workspace.team.members.count == 6 {
                        Picker("Replace only", selection: $model.options.pinnedOutgoing) {
                            Text("Any unlocked member").tag(nil as UUID?)
                            if let id = model.options.pinnedOutgoing, !workspace.team.members.contains(where: { $0.id == id }) {
                                Text("Previous member is no longer on the team").tag(Optional(id))
                            }
                            ForEach(workspace.team.members) { member in
                                let name = member.set.nickname ?? workspace.catalog.effectiveSpecies(for: member.set)?.name ?? member.set.species
                                Text(member.locked ? name + " (locked)" : name)
                                    .tag(Optional(member.id))
                                    .disabled(member.locked)
                            }
                        }
                        .pickerStyle(.navigationLink)
                        .accessibilityIdentifier("pin-outgoing")
                    }
                    DisclosureGroup("Exclude sets") {
                        ForEach(availableSets, id: \.id) { set in
                            Toggle(isOn: contains($model.options.excludedSets, set.id)) {
                                HStack {
                                    PokemonSprite(workspace.catalog.effectiveSpecies(for: set.set), set: set.set, size: 36)
                                    Text(buildName(set, workspace.catalog) + " · " + set.purpose)
                                }
                            }
                        }
                    }
                    DisclosureGroup("Exclude species and forms") {
                        ForEach(candidateSpecies, id: \.self) { id in
                            Toggle(isOn: contains($model.options.excludedSpecies, id)) {
                                HStack {
                                    PokemonSprite(workspace.catalog.species[id], size: 36)
                                    Text(workspace.catalog.species[id]?.name ?? id)
                                }
                            }
                        }
                    }
                    roleControls("Incoming roles", $model.options.candidateRoles)
                }
                Section("Requirements") {
                    typeControls("Incoming must resist", $model.options.resist)
                    typeControls("Reduce team weaknesses", $model.options.reduceWeaknesses)
                    typeControls("Keep attacking coverage", $model.options.keepCoverage)
                    roleControls("Required team roles", $model.options.requiredRoles)
                }
                Section("Scoring preferences") {
                    DisclosureGroup("Priority types") {
                        ForEach(PokeType.allCases, id: \.self) { type in
                            Toggle(isOn: Binding(get: {
                                model.options.profile.weight(for: type) == 2
                            }, set: { model.options.profile.typeWeights[type] = $0 ? 2 : 1 })) {
                                TypeBadge(type)
                            }
                        }
                    }
                    ForEach(UtilityRole.allCases, id: \.self) { role in
                        Stepper("\(role.label) · \(model.options.profile.weight(for: role))",
                                value: Binding(get: { model.options.profile.weight(for: role) },
                                               set: { model.options.profile.roleWeights[role] = $0 }), in: 0...8)
                    }
                }
                Button("Reset filters and preferences") { model.options = SearchOptions() }
            }
            .navigationTitle("Search options")
            .toolbar { Button("Done") { filters = false } }
        }
    }

    private func typeControls(_ label: String, _ selection: Binding<Set<PokeType>>) -> some View {
        DisclosureGroup(label) {
            ForEach(PokeType.allCases, id: \.self) { type in
                Toggle(isOn: contains(selection, type)) { TypeBadge(type) }
            }
        }
    }

    private func roleControls(_ label: String, _ selection: Binding<Set<UtilityRole>>) -> some View {
        DisclosureGroup(label) {
            ForEach(UtilityRole.allCases, id: \.self) { role in
                Toggle(role.label, isOn: contains(selection, role))
            }
        }
    }

    private func contains<T: Hashable>(_ selection: Binding<Set<T>>, _ value: T) -> Binding<Bool> {
        Binding(get: { selection.wrappedValue.contains(value) }, set: { included in
            if included { selection.wrappedValue.insert(value) } else { selection.wrappedValue.remove(value) }
        })
    }
}

private struct IncomingSetPicker: View {
    let catalog: Catalog
    let sets: [CatalogSet]
    @Binding var selected: String?
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            TextField("Species, form or purpose", text: $query)
                .accessibilityIdentifier("filter-incoming")
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Any set") { selected = nil; dismiss() }
            ForEach(sets.filter { record in
                query.isEmpty || record.purpose.localizedCaseInsensitiveContains(query)
                    || catalog.resolve(record.set.species).contains(catalog.resolve(query))
                    || record.id.contains(query.lowercased())
            }) { record in
                Button {
                    selected = record.id
                    dismiss()
                } label: {
                    HStack {
                        PokemonSprite(catalog.effectiveSpecies(for: record.set), set: record.set, size: 44)
                        Text(buildName(record, catalog) + " · " + record.purpose)
                        if record.id == selected { Image(systemName: "checkmark") }
                    }
                }
            }
        }.navigationTitle("Pin incoming set")
    }
}

private func buildName(_ record: CatalogSet, _ catalog: Catalog) -> String {
    catalog.effectiveSpecies(for: record.set)?.name ?? record.set.species
}

private struct ChangePreview: View {
    let choice: Recommendation
    let workspace: Workspace
    let apply: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Proposed change") {
                    BuildHeading(species: workspace.catalog.species[choice.speciesID],
                                 name: buildName(choice.incoming, workspace.catalog), set: choice.incoming.set, large: true)
                    if let id = choice.outgoingID { Text("Replace " + (choice.before.names[id] ?? "member")) }
                    if let item = choice.incoming.set.item {
                        LabeledContent("Held item") {
                            HeldItemLabel(value: item, catalog: workspace.catalog)
                                .foregroundStyle(Color.primary)
                        }
                    }
                    Text(choice.incoming.purpose)
                    if let species = workspace.catalog.species[choice.speciesID] {
                        NavigationLink("Species details") {
                            List { SpeciesDetails(species: species, catalog: workspace.catalog, set: choice.incoming.set) }.navigationTitle(species.name)
                        }
                    }
                    Text(ShowdownCodec.export(Team(members: [Member(set: choice.incoming.set)]), catalog: workspace.catalog))
                        .font(.system(.subheadline, design: .monospaced)).textSelection(.enabled)
                }
                if !choice.isStarter {
                    Section("Change under your preferences") {
                        LabeledContent("Total", value: points(choice.score.quarterPoints))
                        ForEach(ScoreMetric.allCases, id: \.self) { metric in
                            let delta = choice.score.quarterPoints(for: metric)
                            let style = ScoreChangeStyle(metric, quarterPoints: delta)
                            LabeledContent {
                                Text(points(delta)).monospacedDigit().foregroundStyle(style)
                            } label: {
                                Text(metric.rawValue.capitalized).foregroundStyle(style)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("score-" + metric.rawValue)
                        }
                        if let gain = choice.score.strongestGain {
                            Text("Strongest gain · \(points(gain.quarterPoints)) · \(gain.explanation)")
                                .foregroundStyle(ScoreChangeStyle(gain))
                        }
                        if let loss = choice.score.strongestLoss {
                            Text("Strongest loss · \(points(loss.quarterPoints)) · \(loss.explanation)")
                                .foregroundStyle(ScoreChangeStyle(loss))
                        }
                    }
                    let gains = choice.score.gainNotes
                    if !gains.isEmpty {
                        Section("What you gain") { ForEach(gains, id: \.text) { ScoreNoteLabel(note: $0) } }
                    }
                    if !choice.score.warningNotes.isEmpty {
                        Section("Trade-offs") {
                            ForEach(choice.score.warningNotes, id: \.text) { ScoreNoteLabel(note: $0) }
                        }
                    }
                    Section("Team roles") {
                        ForEach(UtilityRole.allCases, id: \.self) { role in
                            let previous = choice.before.roles[role] ?? [:]
                            let proposed = choice.after.roles[role] ?? [:]
                            if !previous.isEmpty || !proposed.isEmpty {
                                DisclosureGroup {
                                    Text("Before · " + details(.role(previous), choice.before))
                                    Text("After · " + details(.role(proposed), choice.after))
                                } label: {
                                    LabeledContent(role.label, value: "\(previous.count) → \(proposed.count)")
                                }
                            }
                        }
                    }
                    Section("Evidence") {
                        ForEach(choice.score.contributions.indices, id: \.self) { index in
                            let item = choice.score.contributions[index]
                            let style = ScoreChangeStyle(item)
                            DisclosureGroup {
                                Text("Before · " + details(item.before, choice.before)).foregroundStyle(style)
                                Text("After · " + details(item.after, choice.after)).foregroundStyle(style)
                            } label: {
                                VStack(alignment: .leading) {
                                    LabeledContent {
                                        Text(points(item.quarterPoints)).monospacedDigit().foregroundStyle(style)
                                    } label: {
                                        HStack(spacing: 6) {
                                            if let type = item.type { TypeIcon(type).accessibilityHidden(true) }
                                            Text(item.label)
                                        }
                                    }
                                    Text(item.before.summary + " → " + item.after.summary).font(.footnote)
                                }
                                .foregroundStyle(style)
                                .accessibilityElement(children: .combine)
                            }
                            .accessibilityIdentifier("change-\(item.metric.rawValue)-\(item.type?.rawValue ?? item.role?.rawValue ?? "")")
                        }
                    }
                }
                Section("Validation and assumptions") {
                    Text(choice.validation.rawValue)
                    if choice.validation == .local { Text("Full team legality requires the pinned Showdown validator.") }
                    Text(TeamAnalyzer.assumptions)
                }.font(.footnote)
            }
            .navigationTitle("Preview change")
            .navigationBarTitleDisplayMode(.inline)
            // Compact toolbars can disappear while reading the evidence. Keep
            // both decisions in reach at every scroll position and text size.
            .safeAreaInset(edge: .bottom) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { decisions }.fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 8) { decisions }
                }
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .padding(.horizontal).padding(.vertical, 8)
                .background(.bar)
            }
        }
    }

    @ViewBuilder private var decisions: some View {
        Button("Cancel", role: .cancel) { dismiss() }.buttonStyle(.bordered)
        Button("Apply", action: apply).buttonStyle(.borderedProminent)
    }

    private func details(_ evidence: MetricEvidence, _ snapshot: TeamSnapshot) -> String {
        let rows = evidence.providers.map { id in
            let name = snapshot.names[id] ?? "Member"
            if case let .defense(row) = evidence, let value = row.multipliers[id] {
                return "\(name) \(value.formatted())×"
            }
            let moves = (evidence.moves[id] ?? []).map { move in
                let name = workspace.catalog.moves[move]?.name ?? move
                if case let .coverage(row) = evidence, row.stabMoves[id]?.contains(move) == true {
                    return name + " (STAB)"
                }
                return name
            }
            return name + " · " + moves.joined(separator: ", ")
        }
        return rows.isEmpty ? "None" : rows.joined(separator: "\n")
    }
}
