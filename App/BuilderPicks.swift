import PokelyticsCore
import SwiftUI

/// The outer Builder presents all sheets so they survive List row recycling
/// and selection changes when a plan is applied in the set editor.
struct BuilderActions {
    let preview: (TeammateIntent) -> Void
    let showFavorite: () -> Void
    let showFinish: () -> Void
}

/// Both locations read the same live result. Neither lazy row starts a search.
struct BuilderPicks: View {
    let workspace: Workspace
    let actions: BuilderActions
    private var model: InsightsModel { workspace.builderSearch }

    var body: some View {
        @Bindable var model = model
        MatchupRequirementPicker(team: workspace.team, required: $model.options.requiredMatchupTests)
        if let report = model.currentReport(in: workspace), let request = model.request {
            if let choice = report.ranked.first {
                Section {
                    suggestion(choice, request: request, canKeep: report.readiness.blocking.isEmpty && report.currentPassesMatchups)
                } header: {
                    let action = request.mode == .add ? "Add" : "Swap"
                    Text("\(action) · \(request.team.members.count)/6 · \(choice.displayEvidence.label)")
                        .textCase(nil)
                        .accessibilityIdentifier("recommendation-status")
                        .accessibilityHint(choice.displayEvidence.explanation)
                } footer: {
                    if let pending = report.pendingSummary { Text(pending) }
                }
            } else {
                Section("Teammates") {
                    Text(report.message ?? "No eligible builds for this team.")
                    if workspace.needsCatalogReview {
                        Button("Mark catalog reviewed") { workspace.reviewCatalog() }
                    } else if let id = report.firstRepairID {
                        Button("Edit " + (report.baseline.names[id] ?? "member")) { workspace.editMember(id) }
                    } else if request.mode == .swap && request.team.members.allSatisfy(\.locked) {
                        Text(workspace.anchor == nil ? "Unlock a member in the set editor to compare swaps."
                             : "End Build Around or unlock a member to compare swaps.").font(.footnote)
                    } else {
                        Button("Review in Insights") { workspace.destination = .insights }
                    }
                }
            }
        } else if model.failure != nil || model.cancelled {
            Section("Teammates") {
                Text(model.failure ?? "Comparison cancelled.")
                Button("Try again") { model.invalidate() }
            }
        } else {
            ProgressView("Comparing teammates…")
        }
        PlannerEntry(workspace: workspace, actions: actions)
    }

    private func suggestion(_ choice: Recommendation, request: RecommendationRequest, canKeep: Bool) -> some View {
        let catalog = workspace.catalog
        let record = choice.incoming
        let species = catalog.species[choice.speciesID]
        let name = species?.name ?? record.set.species
        let item = catalog.heldItem(record.set.item)
        let firstMove = record.set.moves.first.flatMap { catalog.moves[$0]?.name }
        let build = [record.role, firstMove, item?.name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let outgoing = choice.outgoingID.flatMap { choice.before.names[$0] }
        let comparison = outgoing.map { "Compare with " + $0 } ?? "Preview addition"
        let keep = canKeep && request.mode == .swap && choice.score.quarterPoints <= 0
        return Button {
            workspace.fixIntent = nil
            actions.preview(TeammateIntent(choice, request: request))
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                if keep {
                    Text("Keep this team · No swap scores higher").font(.subheadline.bold())
                }
                BuildHeading(species: species, name: name, set: record.set, heldItem: item)
                    .accessibilityLabel(([name] + (species?.types.map { $0.rawValue.capitalized } ?? [])).joined(separator: ", "))
                Text(build.isEmpty ? record.purpose : build).font(.subheadline.weight(.medium))
                Text(choice.reason(in: catalog)).font(.subheadline).foregroundStyle(.secondary)
                HStack {
                    Text(comparison)
                    Spacer(minLength: 4)
                    if choice.evidence == .typesOnly {
                        Text(points(choice.score.quarterPoints)).monospacedDigit()
                            .foregroundStyle(ScoreChangeStyle(.defense, quarterPoints: choice.score.quarterPoints))
                    } else {
                        Text(points(choice.score.quarterPoints)).monospacedDigit()
                    }
                    Image(systemName: "chevron.forward").font(.caption)
                }
                .font(.subheadline.bold()).foregroundStyle(Color.accentColor)
            }
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("suggested-build")
        .accessibilityHint("Preview the moves, score and trade-offs before applying.")
    }
}

struct BuilderComparison: View {
    let workspace: Workspace
    let intent: TeammateIntent
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let choice = intent.resolve(in: workspace) {
            ChangePreview(choice: choice, workspace: workspace) {
                do { try workspace.apply(intent) }
                catch { workspace.message = error.localizedDescription }
                dismiss()
            }
        } else {
            ContentUnavailableView {
                Label("Comparison changed", systemImage: "arrow.clockwise")
            } description: {
                Text("The team or available sets changed. Review the latest suggestion before applying.")
            } actions: {
                Button("Review latest suggestion") { dismiss() }
            }
        }
    }
}

private struct PlannerEntry: View {
    let workspace: Workspace
    let actions: BuilderActions

    private var favorite: Member? {
        guard let anchor = workspace.anchor else { return workspace.selectedMember }
        return workspace.team.members.first { $0.id == anchor.memberID }
    }

    var body: some View {
        Section {
            if let favorite, let species = workspace.catalog.effectiveSpecies(for: favorite.set), species.eligible,
               !workspace.needsCatalogReview {
                Button {
                    do {
                        if workspace.anchor == nil { try workspace.beginPlan(memberID: favorite.id) }
                        actions.showFavorite()
                    } catch { workspace.message = error.localizedDescription }
                } label: {
                    Label("Build around \(species.name)", systemImage: workspace.anchor == nil ? "star" : "star.fill")
                }
                .accessibilityIdentifier("build-around")
            }
            if (4...5).contains(workspace.team.members.count) {
                Button(action: actions.showFinish) {
                    Label("Finish the Six", systemImage: "person.2.badge.plus")
                }
                .accessibilityIdentifier("builder-lookahead")
            } else {
                Button(action: actions.showFinish) {
                    Label(workspace.team.members.count == 6 ? "Compare swaps" : "Explore team plans", systemImage: "chart.xyaxis.line")
                }
                .accessibilityIdentifier("builder-adaptive")
            }
        }
    }
}
