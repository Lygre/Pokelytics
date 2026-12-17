import PokelyticsCore
import SwiftUI

struct TwoPickView: View {
    let workspace: Workspace
    let session: PlanningSession
    let close: () -> Void
    @State private var model: TwoPickModel
    @State private var filters = false
    @State private var preview: TwoPickPlan?

    init(workspace: Workspace, session: PlanningSession, options: SearchOptions = .init(), close: @escaping () -> Void) {
        self.workspace = workspace
        self.session = session
        self.close = close
        // Copy the initial Insights filters once. Exploring pairs has its own
        // lifetime and cannot change the single-pick or Keep My Six session.
        _model = State(initialValue: TwoPickModel(options: options))
    }

    private struct SearchKey: Hashable {
        let token: UUID
        let team: Team
        let saved: [Team]
        let filtering: Bool
    }

    var body: some View {
        List {
            if session.original != workspace.team {
                ContentUnavailableView("Team changed", systemImage: "arrow.clockwise",
                                       description: Text("Close this preview and start from the updated draft."))
            } else {
                Section {
                    Button { filters = true } label: {
                        Label("Constraints and preferences", systemImage: "slider.horizontal.3")
                    }.accessibilityIdentifier("pair-filters")
                    if let core = session.core,
                       let favorite = core.proposed.members.first(where: { $0.id == core.anchor.memberID }) {
                        let name = workspace.catalog.effectiveSpecies(for: favorite.set)?.name ?? favorite.set.species
                        Label("Building around " + name, systemImage: "lock.fill")
                            .font(.subheadline)
                    }
                }
                if let report = model.currentReport(session, in: workspace), let request = model.request {
                    results(report, request: request)
                } else if let failure = model.failure {
                    Text(failure)
                    Button("Try again") { model.invalidate() }
                } else {
                    ProgressView("Comparing pairs…")
                }
            }
        }
        .navigationTitle("Two-pick lookahead")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel", action: close) } }
        .sheet(isPresented: $filters) {
            TeammateFilters(workspace: workspace, options: $model.options, pairs: true)
        }
        .sheet(item: $preview) { plan in
            PairPreview(workspace: workspace, model: model, session: session, plan: plan, close: close)
        }
        .task(id: SearchKey(token: model.token, team: workspace.team, saved: workspace.savedTeams, filtering: filters)) {
            guard !filters, model.currentReport(session, in: workspace) == nil else { return }
            await model.refresh(session, in: workspace)
        }
    }

    private func name(_ build: CatalogSet) -> String {
        workspace.catalog.effectiveSpecies(for: build.set)?.name ?? build.set.species
    }

    @ViewBuilder private func results(_ report: TwoPickReport, request: RecommendationRequest) -> some View {
        let evidence = report.readiness.evidence
        Section {
            Text("\(report.eligiblePairs) of \(report.evaluatedPairs) build pairs qualify")
                .font(.headline).accessibilityIdentifier("pair-count")
            Text(evidence.explanation).font(.subheadline)
            if let message = report.message { Text(message) }
        } header: {
            Text("\(request.team.members.count) / 6 · \(evidence.label)").textCase(nil)
        }
        if let best = report.ranked.first {
            Section("Best pair") {
                pairButton(best).accessibilityIdentifier("best-pair")
            }
            Section("What if I take the top single pick?") {
                if let single = report.bestSingle {
                    LabeledContent(name(single.incoming), value: points(single.score.quarterPoints))
                    if let greedy = report.greedy {
                        let difference = best.quarterPoints - greedy.quarterPoints
                        if difference == 0 {
                            Text("Adding \(name(greedy.second)) next reaches the same total as the best pair.")
                        } else {
                            Text("Even with \(name(greedy.second)) next, the best pair still scores \(points(difference)) more.")
                        }
                        if greedy.id != best.id { pairButton(greedy) }
                    } else {
                        Text("No second partner can complete this pick under the current constraints.")
                    }
                } else {
                    Text("No single build satisfies every requirement on its own. These pairs meet them together.")
                }
            }
            if report.ranked.count > 1 {
                Section {
                    ForEach(report.ranked.dropFirst()) { pair in pairButton(pair) }
                } header: {
                    Text("Other combinations")
                } footer: {
                    Text("Showing the highest-scoring build for each of the top \(report.ranked.count) species pairs. Open a pair to inspect both sets and the trade-offs.")
                }
            }
        } else {
            let changes = report.filterChanges(for: request, catalog: workspace.catalog)
            if !changes.isEmpty {
                Section("Change one filter") {
                    ForEach(changes) { change in
                        Button {
                            guard model.currentReport(session, in: workspace)?.requestID == request.id else { return }
                            model.options = change.options
                        } label: {
                            VStack(alignment: .leading) {
                                Text(change.title)
                                Text(change.count == 1 ? "Restores 1 pair" : "Restores \(change.count) pairs")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        if !report.reasons.isEmpty {
            DisclosureGroup("Excluded pairs") {
                ForEach(report.reasons.keys.sorted { $0.label < $1.label }, id: \.self) { reason in
                    LabeledContent(request.rejectionLabel(reason, catalog: workspace.catalog),
                                   value: "\(report.reasons[reason, default: 0])")
                }
            }
        }
        Text(evidence.assumptions).font(.footnote).foregroundStyle(.secondary)
    }

    private func pairButton(_ plan: TwoPickPlan) -> some View {
        Button { preview = plan } label: {
            VStack(alignment: .leading, spacing: 6) {
                ForEach([plan.first, plan.second]) { build in
                    HStack(spacing: 10) {
                        PokemonSprite(workspace.catalog.effectiveSpecies(for: build.set), set: build.set, size: 44)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading) {
                            Text(name(build)).font(.headline)
                            let item = workspace.catalog.heldItem(build.set.item)?.name
                            Text([build.role, item].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                LabeledContent("Together", value: points(plan.quarterPoints))
                    .foregroundStyle(Color.accentColor).font(.headline.monospacedDigit())
                TypingScoreSummary(score: plan.score)
                if let gain = plan.score.strongestGain { ScoreExplanation(change: gain).font(.footnote) }
                if let loss = plan.score.strongestLoss { ScoreExplanation(change: loss).font(.footnote) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct PairPreview: View {
    let workspace: Workspace
    let model: TwoPickModel
    let session: PlanningSession
    let plan: TwoPickPlan
    let close: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if model.currentReport(session, in: workspace)?.requestID == plan.requestID {
                    Section {
                        VStack(spacing: 8) {
                            pickSummary(plan.first, score: plan.firstScore, title: "First")
                            pickSummary(plan.second, score: plan.secondScore, title: "Then")
                        }
                        LabeledContent("Combined change", value: points(plan.quarterPoints)).font(.headline)
                        TypingScoreSummary(score: plan.score)
                        if let roles = plan.score.quarterPoints(for: .role) {
                            LabeledContent("Roles", value: points(roles))
                        }
                        if plan.evidence.isProvisional { Text(plan.evidence.explanation).font(.footnote) }
                        Text(plan.validation.rawValue).font(.footnote.bold())
                        if session.core != nil {
                            Text("Applying also accepts the previewed core and locks the favorite. Undo restores the original draft in one step.")
                        }
                    } header: {
                        Text(plan.evidence.label).textCase(nil)
                    }
                    step(plan.first, score: plan.firstScore, title: "First pick")
                    step(plan.second, score: plan.secondScore, title: "Second pick · Change after the first")
                    if !plan.score.gainNotes.isEmpty {
                        Section("What you gain") {
                            ForEach(plan.score.gainNotes, id: \.text) { ScoreNoteLabel(note: $0) }
                        }
                    }
                    Section("Trade-offs") {
                        if plan.score.warningNotes.isEmpty { Text("No losses in the assessed matchups or roles.") }
                        ForEach(plan.score.warningNotes, id: \.text) { ScoreNoteLabel(note: $0) }
                        ForEach([plan.first, plan.second]) { build in
                            if !build.drawback.isEmpty {
                                Text((workspace.catalog.effectiveSpecies(for: build.set)?.name ?? build.set.species) + " · " + build.drawback)
                            }
                        }
                    }
                    DisclosureGroup("Combined score evidence") {
                        ForEach(plan.score.contributions, id: \.label) { change in ScoreExplanation(change: change) }
                    }
                    if plan.firstChoice != nil {
                        Button(session.core == nil ? "Add first pick only" : "Apply core and first pick") { apply(firstOnly: true) }
                            .accessibilityIdentifier("pair-first-only")
                    } else {
                        Text("The first pick needs the second to satisfy your requirements.")
                    }
                    Text(plan.evidence.assumptions).font(.footnote)
                } else {
                    ContentUnavailableView("Comparison changed", systemImage: "arrow.clockwise",
                                           description: Text("Review the latest pairs before applying."))
                }
            }
            .navigationTitle("Preview pair")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("pair-cancel")
                }
                if model.currentReport(session, in: workspace)?.requestID == plan.requestID {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(session.core == nil ? "Add both" : "Apply team") { apply(firstOnly: false) }
                            .accessibilityIdentifier("pair-apply")
                    }
                }
            }
            .alert("Couldn’t apply changes", isPresented: Binding(get: { error != nil },
                   set: { if !$0 { error = nil } })) { Button("OK") { error = nil } }
            message: { Text(error ?? "") }
        }
    }

    private func apply(firstOnly: Bool) {
        do {
            try model.apply(plan, firstOnly: firstOnly, session: session, in: workspace)
            close()
        } catch { self.error = error.localizedDescription }
    }

    private func pickSummary(_ build: CatalogSet, score: ScoreBreakdown, title: String) -> some View {
        let species = workspace.catalog.effectiveSpecies(for: build.set)
        return LabeledContent {
            Text(points(score.quarterPoints)).monospacedDigit()
        } label: {
            HStack {
                PokemonSprite(species, set: build.set, size: 34).accessibilityHidden(true)
                Text(title + " · " + (species?.name ?? build.set.species))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func step(_ build: CatalogSet, score: ScoreBreakdown, title: String) -> some View {
        let species = workspace.catalog.effectiveSpecies(for: build.set)
        return Section(title) {
            BuildHeading(species: species, name: species?.name ?? build.set.species, set: build.set,
                         heldItem: workspace.catalog.heldItem(build.set.item), score: points(score.quarterPoints))
            Text(build.purpose)
            SetExport(set: build.set, catalog: workspace.catalog)
            DisclosureGroup("Score for this step") {
                ForEach(score.contributions, id: \.label) { change in ScoreExplanation(change: change) }
            }
        }
    }
}
