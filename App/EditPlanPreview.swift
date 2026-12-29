import PokelyticsCore
import SwiftUI

struct EditPlanPreview: View {
    let workspace: Workspace
    let request: EditRequest
    let plan: EditPlan
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                Section(request.goal.label(catalog: workspace.catalog, trickRoom: request.context.scenario.trickRoom)) {
                    Text("\(plan.beforeCount) → \(plan.afterCount) · Target \(request.goal.desired)")
                        .font(.headline.monospacedDigit()).accessibilityIdentifier("plan-outcome")
                    Text(plan.validation.rawValue + ". Generated teams have no exact Showdown validation.")
                    if request.goal.gap(plan.afterCount) > 0 { Text("Partial improvement. The goal remains unmet.") }
                    ForEach(request.constraints, id: \.self) { requirement in
                        comparison(requirement.label(catalog: workspace.catalog, trickRoom: request.context.scenario.trickRoom),
                                   "\(requirement.count(in: plan.before))", "\(requirement.count(in: plan.after))")
                    }
                }
                ForEach(plan.edits, id: \.memberID) { edit in
                    Section {
                        ForEach(edit.fields.sorted { $0.index < $1.index }, id: \.self) { field in
                            if field == .item {
                                Text("Held item").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                                HeldItemComparison(before: edit.original.item, after: edit.proposed.item,
                                                   catalog: workspace.catalog)
                            } else {
                                comparison(field.title, field.value(in: edit.original, catalog: workspace.catalog),
                                           field.value(in: edit.proposed, catalog: workspace.catalog),
                                           oldType: field.moveType(in: edit.original, catalog: workspace.catalog),
                                           newType: field.moveType(in: edit.proposed, catalog: workspace.catalog))
                            }
                        }
                        if let old = plan.before.speeds[edit.memberID]?.effective,
                           let new = plan.after.speeds[edit.memberID]?.effective, old != new {
                            comparison("Active Speed", "\(old)", "\(new)")
                                .accessibilityIdentifier("active-speed-" + edit.original.species)
                        }
                        if let a = stats(edit.original), let b = stats(edit.proposed) {
                            ForEach(Stat.allCases.filter { a[$0] != b[$0] }, id: \.self) { stat in
                                comparison(stat.rawValue.uppercased(), "\(a[stat])", "\(b[stat])")
                            }
                        }
                        if let id = edit.projectedTemplateID { Text("Adapted from \(id). Other fields stay as entered.") }
                        if let id = edit.exactTemplateID { Text("Matches individually validated build \(id).") }
                    } header: {
                        HStack {
                            PokemonSprite(workspace.catalog.effectiveSpecies(for: edit.original), set: edit.original, size: 36)
                            Text(plan.before.base.names[edit.memberID] ?? edit.original.species)
                        }
                    }
                }
                Section("Team effects") {
                    ForEach(plan.warnings, id: \.self) { Text($0) }
                    TeamImpactEvidence(before: plan.before, after: plan.after, catalog: workspace.catalog)
                    ForEach(plan.after.context.targets, id: \.self) { target in
                        if let old = plan.before.threats[target], let new = plan.after.threats[target] {
                            comparison(target.name(catalog: workspace.catalog), "\(old.attackerIDs.count)", "\(new.attackerIDs.count)")
                            ForEach(plan.after.team.members) { member in
                                if new.attackerIDs.contains(member.id), let moves = new.outgoing[member.id] {
                                    let names = moves.keys.sorted().filter { (moves[$0]?.effective ?? 0) > 1 }
                                        .map { workspace.catalog.moves[$0]?.name ?? $0 }
                                    Text((newName(member)) + " · " + names.joined(separator: ", "))
                                }
                            }
                        }
                    }
                    DisclosureGroup("Base typing score change · " + points(plan.score.quarterPoints)) {
                        ForEach(plan.score.contributions.indices, id: \.self) {
                            ScoreExplanation(change: plan.score.contributions[$0])
                        }
                        ForEach(plan.score.warningNotes, id: \.text) { ScoreNoteLabel(note: $0) }
                    }
                    Text("One Undo restores every change. Matchups do not predict a knockout or a safe switch.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Review edits").inlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                VStack {
                    if let failure { Text(failure).font(.footnote) }
                    Button {
                        do { try workspace.applyPlan(plan, current: request); dismiss() }
                        catch { failure = error.localizedDescription }
                    } label: {
                        Text(plan.edits.count == 2 ? "Apply both" : "Apply changes").frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("apply-plan").buttonStyle(.borderedProminent)
                    .disabled(workspace.activeEditID != request.id)
                }.padding().background(.bar)
            }
        }
    }

    private func newName(_ member: Member) -> String { plan.after.base.names[member.id] ?? member.set.species }

    private func stats(_ set: PokemonSet) -> Stats? {
        guard let species = workspace.catalog.effectiveSpecies(for: set) else { return nil }
        return StatCalculator.calculate(set: set, species: species, nature: set.nature.flatMap { workspace.catalog.natures[$0] })
    }

    private func comparison(_ label: String, _ old: String, _ new: String,
                            oldType: PokeType? = nil, newType: PokeType? = nil) -> some View {
        let stacked = VStack(alignment: .leading, spacing: 5) {
            editValue("Before · \(old)", type: oldType)
            editValue("After · \(new)", type: newType).bold()
        }
        return VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            if width != .compact && !textSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        editValue(old, type: oldType)
                        Image(systemName: "arrow.right")
                        editValue(new, type: newType).bold()
                    }
                    stacked
                }
            } else {
                stacked
            }
        }.accessibilityElement(children: .combine)
    }
}

@MainActor
private func editValue(_ name: String, type: PokeType?) -> some View {
    HStack(spacing: 6) {
        if let type { TypeIcon(type) }
        Text(name)
    }
}

extension EditField {
    func moveType(in set: PokemonSet, catalog: Catalog) -> PokeType? {
        guard case let .move(slot) = self, set.moves.indices.contains(slot) else { return nil }
        return catalog.moves[catalog.resolve(set.moves[slot])]?.type
    }

    var title: String {
        switch self {
        case .move(let i): "Move \(i + 1)"
        case .evs: "EVs"
        default: kind.rawValue.capitalized
        }
    }
}

/// A manual choice can be part of an unfinished draft. It has no generated
/// goal or validation certificate. Only the selected move slot may change.
struct MoveImpact: Identifiable {
    let id = UUID()
    let before, after: TeamReport
    let oldName, newName: String
    let oldType: PokeType?
    let newType: PokeType
    let issues: [ValidationIssue]
    let score: ScoreBreakdown

    @MainActor init(workspace: Workspace, memberID: UUID, slot: Int, move: String) throws {
        var team = workspace.team
        let catalog = workspace.catalog
        guard let index = team.members.firstIndex(where: { $0.id == memberID }),
              (0..<4).contains(slot), slot <= team.members[index].set.moves.count,
              let record = catalog.moves[move], record.eligible else { throw EditError.stale }
        let set = team.members[index].set
        let species = catalog.effectiveSpecies(for: set)?.id ?? set.species
        guard catalog.learnsets[species]?.contains(move) == true,
              !set.moves.map(catalog.resolve).contains(move) else {
            throw EditError.invalid("Choose a different available move.")
        }
        oldType = EditField.move(slot).moveType(in: set, catalog: catalog)
        newType = record.type
        if slot < set.moves.count {
            oldName = catalog.moves[catalog.resolve(set.moves[slot])]?.name ?? set.moves[slot]
            team.members[index].set.moves[slot] = move
        } else {
            oldName = "Open slot"
            team.members[index].set.moves.append(move)
        }
        newName = record.name
        let context = workspace.analysis.context(for: team.id)
        before = TeamReport.make(team: workspace.team, context: context, catalog: catalog)
        after = TeamReport.make(team: team, context: context, catalog: catalog)
        score = TeamScorer.compare(before: before.base, after: after.base)
        issues = TeamValidator.issues(team, catalog: catalog)
    }

    @MainActor func apply(in workspace: Workspace) throws {
        guard workspace.team == before.team, workspace.catalog.revision == before.catalogRevision,
              workspace.analysis.context(for: before.team.id) == before.context else { throw EditError.stale }
        try workspace.commitAtomically(after.team)
    }
}

struct MoveImpactPreview: View {
    let workspace: Workspace
    let preview: MoveImpact
    let applied: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                Section("Move change") {
                    editValue("Before · " + preview.oldName, type: preview.oldType)
                    editValue("After · " + preview.newName, type: preview.newType).bold()
                    Text("Manual draft edit. Only local checks are available.")
                    ForEach(preview.issues.indices, id: \.self) { Text(preview.issues[$0].message) }
                }
                Section("Team effects") {
                    TeamImpactEvidence(before: preview.before, after: preview.after, catalog: workspace.catalog)
                    ForEach(preview.after.context.targets, id: \.self) { target in
                        if let a = preview.before.threats[target], let b = preview.after.threats[target] {
                            Text(target.name(catalog: workspace.catalog) + " · Attackers \(a.attackerIDs.count) → \(b.attackerIDs.count)")
                        }
                    }
                    ForEach(preview.score.warningNotes, id: \.text) { ScoreNoteLabel(note: $0) }
                    DisclosureGroup("Base typing score change · " + points(preview.score.quarterPoints)) {
                        ForEach(preview.score.contributions.indices, id: \.self) {
                            ScoreExplanation(change: preview.score.contributions[$0])
                        }
                    }
                }
            }
            .navigationTitle("Review move")
            .inlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                VStack {
                    if let failure { Text(failure).font(.footnote) }
                    Button("Apply move") {
                        do { try preview.apply(in: workspace); applied() }
                        catch { failure = error.localizedDescription }
                    }.buttonStyle(.borderedProminent)
                }.padding().background(.bar)
            }
        }
    }
}
