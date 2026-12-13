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
                    Section(plan.before.base.names[edit.memberID] ?? edit.original.species) {
                        ForEach(edit.fields.sorted { $0.index < $1.index }, id: \.self) { field in
                            comparison(field.title, field.value(in: edit.original, catalog: workspace.catalog),
                                       field.value(in: edit.proposed, catalog: workspace.catalog))
                        }
                        if let old = plan.before.speeds[edit.memberID]?.effective,
                           let new = plan.after.speeds[edit.memberID]?.effective, old != new {
                            comparison("Active Speed", "\(old)", "\(new)")
                        }
                        if let a = stats(edit.original), let b = stats(edit.proposed) {
                            ForEach(Stat.allCases.filter { a[$0] != b[$0] }, id: \.self) { stat in
                                comparison(stat.rawValue.uppercased(), "\(a[stat])", "\(b[stat])")
                            }
                        }
                        if let id = edit.projectedTemplateID { Text("Adapted from \(id). Other fields stay as entered.") }
                        if let id = edit.exactTemplateID { Text("Matches individually validated build \(id).") }
                    }
                }
                Section("Team effects") {
                    ForEach(plan.warnings, id: \.self) { Text($0) }
                    ForEach(TeamRole.allCases, id: \.self) { role in
                        if let rows = plan.after.roles[role], rows.count == 1, let id = rows.keys.first,
                           plan.before.roles[role]?.keys.sorted(by: { $0.uuidString < $1.uuidString }) != [id] {
                            Text("\(role.label) now depends on \(plan.after.base.names[id] ?? "one member").")
                        }
                    }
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
                    DisclosureGroup("Base typing score change · " + String(format: "%+.2f", Double(plan.score.quarterPoints) / 4)) {
                        ForEach(plan.score.contributions.indices, id: \.self) { Text(plan.score.contributions[$0].explanation) }
                        ForEach(plan.score.warnings, id: \.self) { Text($0) }
                    }
                    Text("One Undo restores every change. Matchups do not predict a knockout or a safe switch.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Review edits").navigationBarTitleDisplayMode(.inline)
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

    @ViewBuilder private func comparison(_ label: String, _ old: String, _ new: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            if width == .regular && !textSize.isAccessibilitySize {
                HStack { Text(old); Image(systemName: "arrow.right"); Text(new).bold() }
            } else {
                Text("Before · \(old)")
                Text("After · \(new)").bold()
            }
        }.accessibilityElement(children: .combine)
    }
}

extension EditField {
    var title: String {
        switch self {
        case .move(let i): "Move \(i + 1)"
        case .evs: "EVs"
        default: kind.rawValue.capitalized
        }
    }
}
