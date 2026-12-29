import PokelyticsCore
import SwiftUI

struct ComparisonSource: Identifiable, Hashable {
    let id: String
    let label: String
    let team: Team

    @MainActor static func all(in workspace: Workspace) -> [Self] {
        let graph = workspace.store.state.graph
        let active = Self(id: "active", label: "Current draft · \(workspace.team.name)", team: workspace.team)
        let drafts = workspace.drafts.compactMap { draft -> Self? in
            guard let team = draft.team else { return nil }
            return Self(id: "draft/\(draft.id.key)/\(draft.sequence)",
                        label: "\(team.name) · \(draft.device) · \(draft.date.formatted())", team: team)
        }
        let versions = graph.versions.values.sorted { $0.date > $1.date }.compactMap { version -> Self? in
            guard !graph.pending.contains(version.id), let team = version.team else { return nil }
            return Self(id: version.id.uuidString, label: "\(team.name) · \(version.label)", team: team)
        }
        return [active] + versions + drafts
    }
}

extension TeamVersion {
    var label: String {
        "\(operation.rawValue.capitalized) · \(date.formatted(date: .abbreviated, time: .standard)) · \(id.uuidString.prefix(4))"
    }
}

struct TeamComparisonView: View {
    let workspace: Workspace
    @State private var leftID: String
    @State private var rightID: String
    @State private var changesOnly = true

    init(workspace: Workspace, leftID: String = "active", rightID: String? = nil) {
        self.workspace = workspace
        _leftID = State(initialValue: leftID)
        _rightID = State(initialValue: rightID ?? ComparisonSource.all(in: workspace).dropFirst().first?.id ?? "active")
    }

    var body: some View {
        let options = ComparisonSource.all(in: workspace)
        List {
            Section {
                Picker("Before", selection: $leftID) {
                    ForEach(options) { Text($0.label).tag($0.id) }
                }
                Picker("After", selection: $rightID) {
                    ForEach(options) { Text($0.label).tag($0.id) }
                }
                Toggle("Changes only", isOn: $changesOnly)
            } footer: {
                Text("Saved tests use their own conditions. Other comparisons use your current targets and scenario.")
            }
            if let left = options.first(where: { $0.id == leftID }),
               let right = options.first(where: { $0.id == rightID }) {
                let context = workspace.analysis.context(for: workspace.team.id)
                let result = TeamComparison.diff(left.team, right.team, context: context, catalog: workspace.catalog)
                MatchupChanges(before: left.team, after: right.team, catalog: workspace.catalog)
                Section("Sources") {
                    source("Before", left)
                    source("After", right)
                    fields(result.metadata)
                }
                ForEach(result.members.indices, id: \.self) { index in
                    let row = result.members[index]
                    if row.kind != .unchanged || !changesOnly || !row.metrics.isEmpty {
                        Section(row.kind.rawValue.capitalized) {
                            Text("\(title(left.team, row.left)) → \(title(right.team, row.right))").font(.headline)
                            if row.matchedByForm { Text("Matched by unique form").foregroundStyle(.secondary) }
                            if row.ambiguous { Text("Ambiguous form. No match assumed.").foregroundStyle(.secondary) }
                            fields(row.changes)
                            if !row.metrics.isEmpty {
                                Text("Recalculated stats").font(.subheadline.bold())
                                fields(row.metrics)
                            }
                            DisclosureGroup("Set details") {
                                detail(left.team, index: row.left)
                                detail(right.team, index: row.right)
                            }
                        }
                    }
                }
                Section("Recalculated team evidence") {
                    fields(result.metrics)
                    if result.metrics.isEmpty { Text("No team metric changed.") }
                }
                if !result.limitations.isEmpty {
                    Section("Partial analysis") {
                        ForEach(result.limitations, id: \.self) { Text($0).font(.footnote) }
                    }
                }
            } else {
                Text("This draft changed. Select the latest snapshot to compare.")
            }
        }
        .navigationTitle("Compare teams")
    }

    private func source(_ label: String, _ source: ComparisonSource) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(label) · \(source.label)")
            TeamSpriteStrip(sets: source.team.members.map(\.set), catalog: workspace.catalog)
        }
    }

    private func title(_ team: Team, _ index: Int?) -> String {
        guard let index else { return "—" }
        let set = team.members[index].set
        return "\(index + 1). \(workspace.catalog.effectiveSpecies(for: set)?.name ?? set.species)"
    }

    @ViewBuilder private func fields(_ values: [TeamDiff.Field]) -> some View {
        ForEach(values.indices, id: \.self) { index in
            let value = values[index]
            if value.name == "Item" {
                LabeledContent("Held item") {
                    HeldItemComparison(before: value.left == "—" ? nil : value.left,
                                       after: value.right == "—" ? nil : value.right, catalog: workspace.catalog)
                }
            } else {
                LabeledContent(value.name) { Text("\(value.left) → \(value.right)").textSelection(.enabled) }
            }
        }
    }

    @ViewBuilder private func detail(_ team: Team, index: Int?) -> some View {
        if let index {
            let member = team.members[index]
            Text(ShowdownCodec.export(Team(members: [member]), catalog: workspace.catalog))
                .font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
        }
    }
}
