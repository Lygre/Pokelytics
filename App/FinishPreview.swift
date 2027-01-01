import PokelyticsCore
import SwiftUI

struct FinishPreview: View {
    let workspace: Workspace
    let model: TwoPickModel
    let session: PlanningSession
    let report: CompletionReport
    let pair: CompletionPair
    let close: () -> Void
    let refresh: () -> Void
    var reviewedApply: ((Bool) throws -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    private var catalog: Catalog { workspace.catalog }
    private var current: CompletionPreview? {
        guard model.currentReport(session, in: workspace)?.requestID == pair.requestID else { return nil }
        return try? report.preview(pair)
    }

    var body: some View {
        let detail = current
        NavigationStack {
            List {
                if let detail {
                    summary(detail)
                    if !session.original.allMatchupTests.isEmpty {
                        let middle = pair.first.map { session.original.matchupRoster(adding: $0.set, snapshot: detail.intermediate) } ?? session.original
                        let final = middle.matchupRoster(adding: pair.second.set, snapshot: detail.after)
                        Section("After the sixth pick") {
                            MatchupChanges(before: session.original, after: final, catalog: catalog)
                        }
                        if pair.first != nil {
                            Section("Fifth pick alone") {
                                MatchupChanges(before: session.original, after: middle, catalog: catalog)
                            }
                        }
                    }
                    if let first = pair.first, let firstScore = detail.firstScore {
                        step(first, sources: pair.firstSources, score: firstScore, title: "Fifth pick")
                    }
                    step(pair.second, sources: pair.secondSources, score: detail.secondScore,
                         title: pair.first == nil ? "Sixth pick" : "Sixth pick · Change after the fifth")
                    evidence(detail)
                    if pair.first != nil {
                        Section {
                            Button("Add fifth only") { apply(firstOnly: true) }
                                .accessibilityIdentifier("pair-first-only")
                        } footer: {
                            Text("Keep these goals for the remaining slot in Finish the Six.")
                        }
                    }
                    Text(pair.evidence.assumptions).font(.footnote)
                } else {
                    Button("Comparison changed · Refresh", action: refresh)
                }
            }
            .navigationTitle(pair.first == nil ? "Preview sixth" : "Preview pair")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("pair-cancel")
                }
                if detail != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(pair.first == nil ? "Add sixth" : "Apply both") { apply(firstOnly: false) }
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
            if let reviewedApply { try reviewedApply(firstOnly) }
            else { try model.apply(pair, firstOnly: firstOnly, session: session, in: workspace) }
            if firstOnly { refresh() } else { close() }
        } catch { self.error = error.localizedDescription }
    }

    @ViewBuilder private func summary(_ detail: CompletionPreview) -> some View {
        Section {
            VStack(spacing: 8) {
                if let first = pair.first, let score = detail.firstScore {
                    pickSummary(first, score: score, title: "Fifth")
                }
                pickSummary(pair.second, score: detail.secondScore, title: "Sixth")
            }
            LabeledContent("Team change", value: points(pair.quarterPoints)).font(.headline)
            TypingScoreSummary(score: detail.score)
            if let roles = detail.score.quarterPoints(for: .role) {
                LabeledContent("Roles", value: points(roles))
            }
            if report.readiness.displayEvidence.isProvisional { Text(report.readiness.displayEvidence.explanation).font(.footnote) }
            Text(pair.validation.rawValue).font(.footnote.bold())
        } header: {
            Text(report.readiness.displayEvidence.label).textCase(nil)
        }
        if !detail.moveProviders.isEmpty {
            Section("Confirmed on the final team") {
                ForEach(model.goals.moves, id: \.self) { move in
                    let ids = detail.moveProviders[move, default: []]
                    let names = ids.compactMap { detail.after.names[$0] }.sorted()
                    LabeledContent(catalog.moves[move]?.name ?? move, value: names.formatted())
                }
                if model.goals.differentProviders { Text("Different teammates can provide these moves.") }
                if model.goals.moves.contains("rapidspin") { Text("Rapid Spin needs to hit to clear hazards.") }
            }
        }
    }

    @ViewBuilder private func evidence(_ detail: CompletionPreview) -> some View {
        if !detail.score.gainNotes.isEmpty {
            Section("What you gain") {
                ForEach(detail.score.gainNotes, id: \.text) { ScoreNoteLabel(note: $0) }
            }
        }
        Section("Trade-offs") {
            if detail.score.warningNotes.isEmpty { Text("No losses in the assessed matchups or roles.") }
            ForEach(detail.score.warningNotes, id: \.text) { ScoreNoteLabel(note: $0) }
            ForEach([pair.first, pair.second].compactMap { $0 }) { build in
                if !build.drawback.isEmpty {
                    Text(catalog.finishName(build) + " · " + build.drawback)
                }
            }
        }
        DisclosureGroup("Before and after") {
            ForEach(detail.score.contributions, id: \.label) { change in ScoreExplanation(change: change) }
        }
    }

    private func pickSummary(_ build: CatalogSet, score: ScoreBreakdown, title: String) -> some View {
        LabeledContent {
            Text(points(score.quarterPoints)).monospacedDigit()
        } label: {
            HStack {
                PokemonSprite(catalog.effectiveSpecies(for: build.set), set: build.set, size: 34).accessibilityHidden(true)
                Text(title + " · " + catalog.finishName(build))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func step(_ build: CatalogSet, sources: [CatalogSet], score: ScoreBreakdown, title: String) -> some View {
        Section(title) {
            BuildHeading(species: catalog.effectiveSpecies(for: build.set), name: catalog.finishName(build),
                         set: build.set, heldItem: catalog.heldItem(build.set.item), score: points(score.quarterPoints))
            Text(build.purpose)
            SetExport(set: build.set, catalog: catalog)
                .accessibilityIdentifier(build.id == pair.first?.id ? "finish-set-five" : "finish-set-six")
            // Showdown omits perfect IVs and zero EVs. Show all six explicitly.
            LabeledContent("EVs", value: spread(build.set.evs))
            LabeledContent("IVs", value: spread(build.set.ivs))
            if sources.count > 1 || build.id.hasPrefix("saved/") {
                LabeledContent("Sources", value: sources.map { $0.id.hasPrefix("saved/") ? $0.purpose : "Catalog" }.formatted())
            }
            DisclosureGroup("Score for this step") {
                ForEach(score.contributions, id: \.label) { change in ScoreExplanation(change: change) }
            }
        }
    }

    private func spread(_ stats: Stats) -> String {
        zip(Stat.allCases, ["HP", "Atk", "Def", "SpA", "SpD", "Spe"])
            .map { "\(stats[$0]) \($1)" }.joined(separator: " · ")
    }
}
