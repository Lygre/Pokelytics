import PokelyticsCore
import SwiftUI

/// A new, isolated editor for the last one or two slots. A single owner drives
/// both size classes so a rotation or Split View resize does not launch a search.
struct TwoPickView: View {
    let workspace: Workspace
    let close: () -> Void
    let source: InsightsModel?
    @State private var session: PlanningSession
    @State private var model: TwoPickModel
    @State private var exploring = false
    @State private var editingGoals = false
    @State private var slot: FinishSlot?
    @State private var preview: CompletionPair?
    @Environment(\.dynamicTypeSize) private var textSize

    init(workspace: Workspace, session: PlanningSession, source: InsightsModel? = nil, close: @escaping () -> Void) {
        self.workspace = workspace
        self.close = close
        self.source = source
        _session = State(initialValue: session)
        let retained = session.original.members.count == 5 ? workspace.finishGoals : nil
        _model = State(initialValue: TwoPickModel(goals: retained ?? .init()))
    }

    private struct SearchKey: Hashable {
        let token: UUID
        let team: Team
        let anchor: UUID
        let saved: UUID?
    }

    private var catalog: Catalog { workspace.catalog }
    private var four: Bool { session.original.members.count == 4 }
    private var current: CompletionReport? { model.currentReport(session, in: workspace) }
    private var key: SearchKey {
        SearchKey(token: model.token, team: workspace.team, anchor: workspace.anchorToken,
                  saved: model.goals.scope == .catalog ? nil : workspace.savedTeamsToken)
    }

    var body: some View {
        Group {
            if session.original.members.count == 5 && workspace.retainedAdaptive != nil {
                Button("Review remaining requirements") { exploring = true }
            } else if session.original != workspace.team {
                ContentUnavailableView {
                    Label("Team changed", systemImage: "arrow.clockwise")
                } description: {
                    Text("Refresh to compare the current draft.")
                } actions: {
                    if (4...5).contains(workspace.team.members.count) {
                        Button("Refresh") { refresh() }
                    } else {
                        Button("Return to team", action: close)
                    }
                }
            } else {
                GeometryReader { size in
                    let wide = size.size.width >= 740 && !textSize.isAccessibilitySize
                    HStack(spacing: 0) {
                        if wide {
                            List { lineup }.frame(width: min(size.size.width * 0.35, 370))
                            Divider()
                        }
                        choices(compact: !wide)
                    }
                }
            }
        }
        .navigationTitle("Finish the Six")
        .inlineNavigationTitle()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", action: close).accessibilityIdentifier("finish-close")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { editingGoals = true } label: { Label("Goals", systemImage: "slider.horizontal.3") }
                    .accessibilityIdentifier("pair-filters")
            }
        }
        .plannerCover(isPresented: $exploring) {
            AdaptiveView(workspace: workspace, existing: model, source: source, close: close, closeAfterFifth: true)
        }
        .plannerSheet(isPresented: $editingGoals) {
            CompletionGoalsView(workspace: workspace, goals: model.goals) { model.goals = $0 }
        }
        .plannerSheet(item: $slot) { selection in
            if let report = current {
                FinishPicker(slot: selection, catalog: catalog, report: report, goals: model.goals) { id in
                    if selection == .fifth { model.goals.fifth.pinnedSet = id }
                    else { model.goals.sixth.pinnedSet = id }
                    slot = nil
                }
            } else { expired }
        }
        .plannerSheet(item: $preview) { pair in
            if let report = current, report.requestID == pair.requestID {
                FinishPreview(workspace: workspace, model: model, session: session, report: report,
                              pair: pair, close: close, refresh: refresh)
            } else { expired }
        }
        .task(id: key) {
            guard session.original == workspace.team, current == nil, !model.cancelled else { return }
            await model.refresh(session, in: workspace)
        }
        .onChange(of: model.goals) {
            if !four && session.original == workspace.team { workspace.finishGoals = model.goals }
        }
    }

    private func refresh() {
        slot = nil
        preview = nil
        if workspace.team.members.count == 5, let retained = workspace.finishGoals {
            model.goals = retained
        }
        session = PlanningSession(team: workspace.team)
        model.invalidate()
    }

    private var expired: some View {
        ContentUnavailableView {
            Label("Comparison changed", systemImage: "arrow.clockwise")
        } actions: {
            Button("Refresh") { refresh() }
        }
    }

    private var lineup: some View {
        Section("Your lineup") {
            ForEach(session.original.members) { member in
                let form = catalog.effectiveSpecies(for: member.set)
                BuildHeading(species: form, name: member.set.nickname ?? form?.name ?? member.set.species,
                             set: member.set, heldItem: catalog.heldItem(member.set.item))
                if member.locked { Label("Locked", systemImage: "lock") }
                if member.id == workspace.anchor?.memberID {
                    Label("Favorite", systemImage: "star.fill")
                }
            }
        }
    }

    private func choices(compact: Bool) -> some View {
        List {
            Section {
                if compact {
                    TeamSpriteStrip(sets: session.original.members.map(\.set), catalog: catalog)
                }
                Button { exploring = true } label: {
                    Label("Explore finishes", systemImage: "chart.xyaxis.line")
                }
                .accessibilityIdentifier("explore-finishes")
                Button { editingGoals = true } label: {
                    LabeledContent("Goals for six", value: goalLabel)
                }
                .accessibilityIdentifier("finish-goals")
                if model.goals.moves.isEmpty {
                    Button("Require Stealth Rock + Rapid Spin") { model.goals.useHazards() }
                        .accessibilityIdentifier("finish-hazards")
                }
                if model.goals.moves.count == 2 {
                    Toggle("Use different teammates for these moves", isOn: $model.goals.differentProviders)
                        .accessibilityIdentifier("separate-providers")
                }
                if four { pinButton(.fifth, pin: model.goals.fifth.pinnedSet) }
                pinButton(.sixth, pin: model.goals.sixth.pinnedSet)
            } header: {
                Text(four ? "Choose two teammates" : "Choose your last teammate").textCase(nil)
            } footer: {
                if model.goals.moves.contains("rapidspin") {
                    Text("Rapid Spin must hit to clear hazards. Only confirmed moves count.")
                }
            }
            if let report = current {
                results(report)
            } else if let failure = model.failure {
                Text(failure)
                Button("Refresh", action: refresh)
            } else if model.cancelled {
                Text("Search cancelled.")
                Button("Resume search", action: refresh)
            } else {
                ProgressView(four ? "Comparing pairs…" : "Checking sixth picks…")
                Button("Cancel search") { model.cancel() }
            }
        }
    }

    private var goalLabel: String {
        let moves = model.goals.moves.map { catalog.moves[$0]?.name ?? $0 }
        let requirements = model.goals.requiredRoles.count + model.goals.keepCoverage.count
        var pieces = moves
        if requirements > 0 { pieces.append("\(requirements) role or coverage goals") }
        if !model.goals.requiredMatchupTests.isEmpty {
            pieces.append("Required matchup tests · \(model.goals.requiredMatchupTests.count)")
        }
        return pieces.isEmpty ? "Optional" : pieces.joined(separator: " + ")
    }

    private func pinButton(_ selection: FinishSlot, pin: String?) -> some View {
        let build = pin.flatMap { id in
            workspace.searchSources(in: model.goals.scope).first { $0.id == id }
        }
        return Button { slot = selection } label: {
            HStack {
                if let build {
                    PokemonSprite(catalog.effectiveSpecies(for: build.set), set: build.set, size: 38)
                    VStack(alignment: .leading) {
                        Text(selection.label + " · " + catalog.finishName(build))
                        Text(catalog.finishDetail(build)).font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Text(pin == nil ? selection.title : selection.label + " · Pin unavailable")
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote).accessibilityHidden(true)
            }
        }
        .disabled(current == nil)
        .accessibilityIdentifier(selection.identifier)
    }

    @ViewBuilder private func results(_ report: CompletionReport) -> some View {
        let evidence = report.readiness.displayEvidence
        Section {
            Text(countLabel(report)).font(.headline).accessibilityIdentifier("pair-count")
            if let message = report.message { Text(message) }
            if evidence.isProvisional { Text(evidence.explanation).font(.subheadline) }
            if let issue = report.readiness.blocking.first {
                Text(issue.field + " · " + issue.message)
                if let member = issue.memberID {
                    Button("Edit " + issue.field) { close(); workspace.editMember(member) }
                } else {
                    Button("Review team", action: close)
                }
            }
            if report.ranked.isEmpty && report.readiness.blocking.isEmpty && report.repairs.isEmpty {
                if report.message == nil { Text("No confirmed finish with the current requirements.") }
                Button("Edit goals") { editingGoals = true }
            }
        } footer: {
            if !report.ranked.isEmpty {
                Text("Counts show options in this collection. They do not affect scores.")
            }
        }
        if !report.repairs.isEmpty {
            Section("Change one requirement") {
                ForEach(suggestedChanges(report)) { repair in
                    Button {
                        guard current?.requestID == report.requestID else { return }
                        model.goals = repair.constraints
                    } label: {
                        VStack(alignment: .leading) {
                            Text(repair.title)
                            Text("Restores " + counts(species: repair.speciesCount, builds: repair.count, goals: repair.constraints))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("finish-repair-" + Catalog.canonicalID(repair.id))
                }
            }
        }
        if !report.featured.isEmpty {
            Section("Suggested finishes") {
                ForEach(report.featured) { pair in
                    FinishCard(pair: pair, catalog: catalog, report: report) { preview = pair }
                        .accessibilityIdentifier(pair.id == report.ranked.first?.id ? "best-pair" : "featured-" + pair.id)
                }
                if report.ranked.count > report.featured.count {
                    NavigationLink("All \(report.ranked.count) finishes") {
                        FinishList(report: report, catalog: catalog, preview: $preview)
                    }
                    .accessibilityIdentifier("all-finishes")
                }
            }
        }
        if !report.reasons.isEmpty {
            DisclosureGroup("Why options were excluded") {
                ForEach(report.reasons.keys.sorted(), id: \.self) { reason in
                    LabeledContent(reason, value: "\(report.reasons[reason, default: 0])")
                }
            }
        }
        Text(evidence.assumptions).font(.footnote)
    }

    /// Preserve the player's chosen builds and both exact moves in the first
    /// recovery suggestion whenever sharing the duties is enough.
    private func suggestedChanges(_ report: CompletionReport) -> [CompletionRepair] {
        var shared = model.goals
        guard shared.differentProviders else { return report.repairs }
        shared.differentProviders = false
        guard let preferred = report.repairs.first(where: { $0.constraints == shared }) else {
            return report.repairs
        }
        return [preferred] + report.repairs.filter { $0.id != preferred.id }
    }

    /// A repair that unpins the fifth restores whole pairs. Other repairs
    /// may still be scoped to that fifth and count only possible sixths.
    private func counts(species: Int, builds: Int, goals: CompletionConstraints) -> String {
        if four && goals.fifth.pinnedSet == nil && goals.sixth.pinnedSet == nil {
            return "\(species) species pairs · \(builds) build pairs"
        }
        return "\(species) species · \(builds) " + (builds == 1 ? "build" : "builds")
    }

    private func countLabel(_ report: CompletionReport) -> String {
        let prefix = four && model.goals.fifth.pinnedSet != nil ? "Compatible sixth picks · " : ""
        return prefix + counts(species: report.speciesPairs, builds: report.eligiblePairs, goals: model.goals)
    }
}

private enum FinishSlot: String, Identifiable {
    case fifth, sixth
    var id: Self { self }
    var label: String { rawValue.capitalized }
    var title: String { self == .fifth ? "Try as fifth" : "Choose a sixth" }
    var identifier: String { "pin-" + rawValue }
}
/// Show even a fifth that leaves zero sixths. Once pinned, the full report
/// recomputes the counts with that exact build fixed in the first slot.
private struct FinishPicker: View {
    let slot: FinishSlot
    let catalog: Catalog
    let report: CompletionReport
    let goals: CompletionConstraints
    let choose: (String?) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var builds: [CatalogSet] {
        let pool = slot == .fifth ? report.fifths : report.sixths
        let search = Catalog.canonicalID(query)
        return pool.flatMap { report.sources(for: $0.id) }.filter {
            search.isEmpty || Catalog.canonicalID(catalog.finishName($0) + $0.id + $0.purpose + $0.strategyID).contains(search)
        }.sorted {
            let a = catalog.finishName($0), b = catalog.finishName($1)
            return a == b ? $0.id < $1.id : a < b
        }
    }

    var body: some View {
        NavigationStack {
            List {
                TextField("Search species or build", text: $query)
                    .noAutocapitalization().autocorrectionDisabled()
                    .accessibilityIdentifier("finish-search")
                Button("Any " + slot.rawValue + " build") { choose(nil) }
                    .accessibilityIdentifier("unpin-" + slot.rawValue)
                ForEach(builds) { build in
                    Button { choose(build.id) } label: {
                        HStack {
                            PokemonSprite(catalog.effectiveSpecies(for: build.set), set: build.set, size: 46)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(catalog.finishName(build)).font(.headline)
                                Text(catalog.finishDetail(build)).font(.subheadline)
                                Text(build.set.moves.map { catalog.moves[catalog.resolve($0)]?.name ?? $0 }.joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(.secondary)
                                if slot == .fifth && (goals.fifth.pinnedSet == nil || goals.fifth.pinnedSet == build.id) {
                                    let count = report.speciesCount(for: build.id)
                                    let options = report.partners(for: build.id).count
                                    Text("Sixth options · \(count) species · \(options) builds")
                                        .font(.subheadline.bold())
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("try-" + build.id)
                }
            }
            .navigationTitle(slot.title)
            .inlineNavigationTitle()
            .toolbar { Button("Cancel") { dismiss() } }
        }
    }
}

private struct FinishList: View {
    let report: CompletionReport
    let catalog: Catalog
    @Binding var preview: CompletionPair?
    @State private var query = ""

    private var matches: [CompletionPair] {
        guard !query.isEmpty else { return report.ranked }
        let target = Catalog.canonicalID(query)
        return report.ranked.filter { pair in
            [pair.first, pair.second].compactMap { $0 }.contains {
                Catalog.canonicalID(catalog.finishName($0) + $0.strategyID + $0.id).contains(target)
            }
        }
    }

    var body: some View {
        List(matches) { pair in
            FinishCard(pair: pair, catalog: catalog, report: report) { preview = pair }
        }
        .navigationTitle("All finishes")
        .searchable(text: $query, prompt: "Find a species or build")
    }
}

/// Expand evidence lazily, only for visible cards. Keep catalog guidance
/// separate from measured changes on this particular team.
private struct FinishCard: View {
    let pair: CompletionPair
    let catalog: Catalog
    let report: CompletionReport
    let show: () -> Void

    var body: some View {
        if let detail = try? report.preview(pair) {
            Button(action: show) {
                VStack(alignment: .leading, spacing: 10) {
                    if let first = pair.first, let score = detail.firstScore {
                        contribution(first, score: score, detail: detail)
                    }
                    contribution(pair.second, score: detail.secondScore, detail: detail)
                    LabeledContent("Team change", value: points(pair.quarterPoints))
                        .font(.headline.monospacedDigit())
                    TypingScoreSummary(score: detail.score)
                    if let cost = detail.score.warningNotes.first {
                        ScoreNoteLabel(note: cost).font(.footnote)
                    } else if let build = [pair.first, pair.second].compactMap({ $0 }).first(where: { !$0.drawback.isEmpty }) {
                        Text("Trade-off · " + build.drawback).font(.footnote)
                    }
                    Text(report.readiness.displayEvidence.label + " · " + pair.validation.rawValue)
                        .font(.caption).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            Label("This combination needs a fresh comparison.", systemImage: "exclamationmark.triangle")
        }
    }

    private func contribution(_ build: CatalogSet, score: ScoreBreakdown, detail: CompletionPreview) -> some View {
        let equipped = build.set.moves.map(catalog.resolve)
        let supplied = equipped.filter { detail.moveProviders[$0] != nil }.compactMap { catalog.moves[$0]?.name }
        return HStack(alignment: .top) {
            PokemonSprite(catalog.effectiveSpecies(for: build.set), set: build.set, size: 42)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(catalog.finishName(build)).font(.headline)
                Text(catalog.finishDetail(build)).font(.subheadline).foregroundStyle(.secondary)
                if !supplied.isEmpty {
                    Text("Provides " + supplied.formatted()).font(.footnote.bold())
                } else if let gain = score.gainNotes.first {
                    Text(gain.text).font(.footnote)
                } else if let change = score.strongestGain {
                    ScoreExplanation(change: change).font(.footnote)
                } else if build.id.hasPrefix("saved/") {
                    Text(equipped.compactMap { catalog.moves[$0]?.name }.joined(separator: " · ")).font(.footnote)
                } else {
                    Text("Set purpose · " + build.purpose).font(.footnote)
                }
            }
        }
    }
}
