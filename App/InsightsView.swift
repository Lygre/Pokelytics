import PokelyticsCore
import SwiftUI

private struct SearchIdentity: Hashable {
    let team: Team
    let controls: UUID
    let savedTeams: [Team]
    let catalogRevision: String
    let keep: Bool
    let anchorToken: UUID
}

private struct TeammateSearch: ViewModifier {
    let enabled: Bool
    @Binding var query: String
    func body(content: Content) -> some View {
        if enabled { content.searchable(text: $query, prompt: "Search species, form or set") }
        else { content }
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
    @State private var planning: PlanningSession?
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
                        if action.wrappedValue == .add && (4...5).contains(workspace.team.members.count) {
                            Button { planning = PlanningSession(team: workspace.team) } label: {
                                Label("Finish the Six", systemImage: "person.2.badge.plus")
                            }.accessibilityIdentifier("insights-lookahead")
                        }
                        if !(4...5).contains(workspace.team.members.count) {
                            Button { planning = PlanningSession(team: workspace.team) } label: {
                                Label(workspace.team.members.count == 6 ? "Compare swaps" : "Explore team plans", systemImage: "chart.xyaxis.line")
                            }.accessibilityIdentifier("insights-adaptive")
                        }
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
            if !model.options.requiredMatchupTests.isEmpty { model.options.requiredMatchupTests = [] }
            if workspace.fixIntent?.teamID != workspace.team.id { workspace.fixIntent = nil; keep = false }
        }
        .onChange(of: workspace.team.members.isEmpty) {
            if workspace.team.members.isEmpty { keep = false }
        }
        .plannerSheet(isPresented: $library) { SetLibraryView(workspace: workspace) }
        .task(id: SearchIdentity(team: workspace.team, controls: model.token, savedTeams: workspace.savedTeams,
                                 catalogRevision: workspace.catalog.revision, keep: keep, anchorToken: workspace.anchorToken)) {
            guard action.wrappedValue != .keep else { return }
            await model.refresh(team: workspace.protectedTeam, catalog: workspace.catalog, savedTeams: workspace.savedTeams,
                                index: workspace.recommendationIndex, anchorToken: workspace.anchorToken)
        }
        .plannerSheet(isPresented: $filters) { TeammateFilters(workspace: workspace, options: $model.options) }
        .plannerCover(item: $planning) { session in
            PlannerDestination(workspace: workspace, session: session, source: model) { planning = nil }
        }
        .plannerSheet(item: $preview) { choice in
            if model.currentReport(in: workspace)?.requestID == choice.requestID {
                ChangePreview(choice: choice, workspace: workspace) {
                    do {
                        guard let request = model.request, request.id == choice.requestID else {
                            throw RecommendationFailure.stale
                        }
                        try workspace.apply(choice, currentRequest: request)
                    } catch {
                        workspace.message = error.localizedDescription
                        model.invalidate()
                    }
                    preview = nil
                }
            } else {
                ContentUnavailableView {
                    Label("Comparison changed", systemImage: "arrow.clockwise")
                } description: {
                    Text("The team or search changed while this preview was open.")
                } actions: {
                    Button("Review updated choices") { preview = nil }
                }
            }
        }
    }

    @ViewBuilder private var teammateResults: some View {
            if let report = model.currentReport(in: workspace) {
                RecommendationGuidance(report: report, workspace: workspace)
                if let message = report.message, report.readiness.blocking.isEmpty || !report.ranked.isEmpty {
                    Text(message)
                }
                if model.request?.mode == .swap && report.readiness.blocking.isEmpty && report.currentPassesMatchups {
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
                Section { Text(report.readiness.displayEvidence.assumptions).font(.footnote) }
            } else if let failure = model.failure {
                Text(failure)
                Button("Try search again") { model.invalidate() }
            } else if model.cancelled {
                Text("Search cancelled.")
                Button("Resume search") { model.invalidate() }
            } else { ProgressView("Comparing sets") }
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
        if !report.readiness.blocking.isEmpty { return "Swaps that fix the team" }
        if model.request?.mode == .swap && (report.ranked.first?.score.quarterPoints ?? 0) <= 0 {
            return "Least-cost alternatives"
        }
        // A swap can complete the last unfinished set. Validation belongs to
        // each proposed roster and cannot describe the entire ranking.
        if report.readiness.displayEvidence.isProvisional {
            return model.request?.mode == .swap ? "Possible swaps" : "Suggested teammates"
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
                if choice.displayEvidence.isProvisional {
                    Text(choice.displayEvidence.label).font(.subheadline.weight(.medium)).foregroundStyle(Color.primary)
                }
                Text(choice.incoming.purpose).font(.subheadline)
                    .foregroundStyle(Color.secondary)
                if !choice.isStarter { TypingScoreSummary(score: choice.score) }
                if !choice.isStarter, let gain = choice.score.strongestGain {
                    contribution(gain, symbol: "plus.circle")
                }
                if !choice.isStarter, let loss = choice.score.strongestLoss {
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
}

extension Workspace {
    func searchSources(in scope: CandidateScope) -> [CatalogSet] {
        let saved = savedTeams.flatMap { team in
            team.members.map { member in
                CatalogSet(id: "saved/\(team.id.uuidString)/\(member.id.uuidString)", purpose: team.name,
                           set: member.set, validated: false, source: "Saved team")
            }
        }
        switch scope {
        case .catalog: return catalog.sets
        case .saved: return saved
        case .all: return catalog.sets + saved
        }
    }
}

struct TeammateFilters: View {
    let workspace: Workspace
    @Binding var options: SearchOptions
    @Environment(\.dismiss) private var dismiss

    private var availableSets: [CatalogSet] { workspace.searchSources(in: options.scope) }

    private var candidateSpecies: [String] {
        Set(availableSets.map { workspace.catalog.effectiveSpecies(for: $0.set)?.id ?? $0.set.species }).sorted()
    }

    private func outgoingName(_ member: Member) -> String {
        let name = member.set.nickname ?? workspace.catalog.effectiveSpecies(for: member.set)?.name ?? member.set.species
        return member.locked ? name + " (locked)" : name
    }

    #if os(macOS)
    // Pop-up pickers can still select disabled Text tags on macOS. Menu
    // actions let AppKit disable each locked slot while keeping it visible.
    private var outgoingMenu: some View {
        let members = workspace.protectedTeam.members
        return LabeledContent("Replace only") {
            Menu {
                Button("Any unlocked member") { options.pinnedOutgoing = nil }
                ForEach(members) { member in
                    Button(outgoingName(member)) { options.pinnedOutgoing = member.id }
                        .disabled(member.locked)
                }
            } label: {
                if let id = options.pinnedOutgoing {
                    Text(members.first { $0.id == id }.map(outgoingName) ?? "Previous member is no longer on the team")
                } else {
                    Text("Any unlocked member")
                }
            }
            .accessibilityIdentifier("pin-outgoing")
        }
    }
    #endif

    var body: some View {
        NavigationStack {
            Form {
                Section("Limit search") {
                    Picker("Set collection", selection: $options.scope) {
                        Text("Catalog").tag(CandidateScope.catalog)
                        Text("Saved teams").tag(CandidateScope.saved)
                        Text("Catalog and saved teams").tag(CandidateScope.all)
                    }
                    if options.scope != .catalog {
                        Text("A saved set can be scored when its build matches one validated for this catalog.").font(.footnote)
                    }
                    Picker("Species or form", selection: $options.species) {
                        Text("Any species").tag(nil as String?)
                        if let id = options.species, !candidateSpecies.contains(id) {
                            Text("\(workspace.catalog.species[id]?.name ?? id) · Outside this collection")
                                .tag(Optional(id))
                        }
                        ForEach(candidateSpecies, id: \.self) { id in
                            Text(workspace.catalog.species[id]?.name ?? id).tag(Optional(id))
                        }
                    }
                    NavigationLink {
                        IncomingSetPicker(catalog: workspace.catalog, sets: availableSets, selected: $options.pinnedSet)
                    } label: {
                        LabeledContent("Pin incoming set") {
                            if let pinned = options.pinnedSet {
                                Text(availableSets.first { $0.id == pinned }.map { buildName($0, workspace.catalog) }
                                     ?? "Unavailable in this collection")
                            } else { Text("Any set") }
                        }
                    }
                    .accessibilityIdentifier("pin-incoming")
                    if options.mode == .swap || workspace.team.members.count == 6 {
                        #if os(macOS)
                        outgoingMenu
                        #else
                        Picker("Replace only", selection: $options.pinnedOutgoing) {
                            Text("Any unlocked member").tag(nil as UUID?)
                            if let id = options.pinnedOutgoing, !workspace.team.members.contains(where: { $0.id == id }) {
                                Text("Previous member is no longer on the team").tag(Optional(id))
                            }
                            ForEach(workspace.protectedTeam.members) { member in
                                Text(outgoingName(member))
                                    .tag(Optional(member.id))
                                    .disabled(member.locked)
                            }
                        }
                        .pickerStyle(.navigationLink)
                        .accessibilityIdentifier("pin-outgoing")
                        #endif
                    }
                    DisclosureGroup("Exclude sets") {
                        ForEach(availableSets, id: \.id) { set in
                            Toggle(isOn: contains($options.excludedSets, set.id)) {
                                HStack {
                                    PokemonSprite(workspace.catalog.effectiveSpecies(for: set.set), set: set.set, size: 36)
                                    Text(buildName(set, workspace.catalog) + " · " + set.purpose)
                                }
                            }
                        }
                    }
                    DisclosureGroup("Exclude species and forms") {
                        ForEach(candidateSpecies, id: \.self) { id in
                            Toggle(isOn: contains($options.excludedSpecies, id)) {
                                HStack {
                                    PokemonSprite(workspace.catalog.species[id], size: 36)
                                    Text(workspace.catalog.species[id]?.name ?? id)
                                }
                            }
                        }
                    }
                    roleControls("Incoming roles", $options.candidateRoles)
                }
                Section("Requirements") {
                    typeControls("Incoming must resist", $options.resist)
                    typeControls("Reduce team weaknesses", $options.reduceWeaknesses)
                    typeControls("Keep attacking coverage", $options.keepCoverage)
                    roleControls("Required team roles", $options.requiredRoles)
                }
                MatchupRequirementPicker(team: workspace.team, required: $options.requiredMatchupTests)
                ScoringPreferences(profile: $options.profile)
                Button("Reset filters and preferences") { options = SearchOptions() }
            }
            .navigationTitle("Search options")
            .toolbar { Button("Done") { dismiss() } }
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

struct ScoringPreferences: View {
    @Binding var profile: ScoringProfile

    var body: some View {
        Section("Scoring preferences") {
            DisclosureGroup("Priority types") {
                ForEach(PokeType.allCases, id: \.self) { type in
                    Toggle(isOn: Binding(get: {
                        profile.weight(for: type) == 2
                    }, set: { profile.typeWeights[type] = $0 ? 2 : 1 })) {
                        TypeBadge(type)
                    }
                }
            }
            ForEach(UtilityRole.allCases, id: \.self) { role in
                Stepper("\(role.label) · \(profile.weight(for: role))",
                        value: Binding(get: { profile.weight(for: role) },
                                       set: { profile.roleWeights[role] = $0 }), in: 0...8)
            }
        }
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
                .noAutocapitalization().autocorrectionDisabled()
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

struct ChangePreview: View {
    let choice: Recommendation
    let workspace: Workspace
    let apply: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                RecommendedMatchupChanges(workspace: workspace, choice: choice)
                Section("Proposed change") {
                    BuildHeading(species: workspace.catalog.species[choice.speciesID],
                                 name: buildName(choice.incoming, workspace.catalog), set: choice.incoming.set, large: true)
                        .accessibilityIdentifier("recommendation-preview")
                    if let id = choice.outgoingID { Text("Replace " + (choice.before.names[id] ?? "member")) }
                    if choice.displayEvidence.isProvisional {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(choice.displayEvidence.label).font(.headline)
                            Text(choice.reason(in: workspace.catalog))
                                .accessibilityIdentifier("recommendation-reason")
                            Text(choice.displayEvidence.explanation).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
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
                        .accessibilityIdentifier("recommendation-set")
                }
                if !choice.isStarter {
                    Section("Change under your preferences") {
                        LabeledContent("Total", value: points(choice.score.quarterPoints))
                        ForEach(ScoreMetric.allCases, id: \.self) { metric in
                            if let delta = choice.score.quarterPoints(for: metric) {
                                let style = ScoreChangeStyle(metric, quarterPoints: delta)
                                LabeledContent {
                                    Text(points(delta)).monospacedDigit().foregroundStyle(style)
                                } label: {
                                    Text(metric.rawValue.capitalized).foregroundStyle(style)
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("score-" + metric.rawValue)
                            }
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
                    if choice.evidence.metrics.contains(.role) { roleChanges }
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
                                    Text(summary(item)).font(.footnote)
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
                    Text(choice.evidence.assumptions)
                }.font(.footnote)
            }
            .navigationTitle("Preview change")
            .inlineNavigationTitle()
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
            .accessibilityIdentifier("recommendation-apply")
    }

    private var roleChanges: some View {
        Section(choice.displayEvidence.isProvisional ? "Confirmed team roles" : "Team roles") {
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
    }

    private func summary(_ item: Contribution) -> String {
        let qualifier = choice.displayEvidence.isProvisional && item.metric != .defense ? "Confirmed · " : ""
        return qualifier + item.before.summary + " → " + item.after.summary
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
        if rows.isEmpty { return choice.displayEvidence.isProvisional ? "None confirmed" : "None" }
        return rows.joined(separator: "\n")
    }
}
