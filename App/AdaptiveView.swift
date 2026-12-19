import PokelyticsCore
import SwiftUI

extension AdaptiveGoals {
    func labels(_ catalog: Catalog) -> [String] {
        func build(_ id: String) -> String {
            guard let set = catalog.sets.first(where: { $0.id == id }) else { return "Saved build · " + id }
            return catalog.finishName(set) + " · " + catalog.finishDetail(set)
        }
        let goals = completion
        var lines = goals.moves.map { catalog.moves[catalog.resolve($0)]?.name ?? $0 }
        if goals.differentProviders { lines.append("Different teammates") }
        for role in UtilityRole.allCases where goals.requiredRoles.contains(role) { lines.append(role.label) }
        for type in PokeType.allCases {
            let name = type.rawValue.capitalized
            if goals.keepCoverage.contains(type) { lines.append("Cover " + name) }
            if let limit = weaknessCaps[type] { lines.append("≤ \(limit) " + name + " weaknesses · base typing") }
        }
        lines += requiredSpecies.sorted().map { "Keep " + (catalog.species[$0]?.name ?? $0) }
        lines += requiredBuilds.sorted().map { "Keep " + build($0) }
        if let fastSpecial {
            lines.append("\(fastSpecial.count) special attackers · Speed \(fastSpecial.inclusive ? "≥" : ">") \(fastSpecial.threshold)")
        }
        for (label, slot) in [("Fifth", goals.fifth), ("Sixth", goals.sixth)] {
            if let id = slot.pinnedSet { lines.append(label + " · " + build(id)) }
            for role in UtilityRole.allCases where slot.roles.contains(role) { lines.append(label + " · " + role.label) }
            for type in PokeType.allCases where slot.resist.contains(type) { lines.append(label + " resists " + type.rawValue.capitalized) }
        }
        lines += goals.excludedSpecies.sorted().map { "Exclude " + (catalog.species[$0]?.name ?? $0) }
        lines += goals.excludedSets.sorted().map { "Exclude " + build($0) }
        return [goals.scope.rawValue.capitalized] + lines
    }
}

struct AdaptiveView: View {
    let close: () -> Void
    @State private var model: AdaptivePlanner
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.dismiss) private var dismiss

    init(workspace: Workspace, existing: TwoPickModel? = nil, close: @escaping () -> Void) {
        _model = State(initialValue: AdaptivePlanner(workspace: workspace, existing: existing))
        self.close = close
    }

    var body: some View {
        NavigationStack {
            GeometryReader { size in
                let wide = size.size.width >= 790 && !textSize.isAccessibilitySize
                HStack(spacing: 0) {
                    if wide {
                        List {
                            roster
                            if let front = model.front, front.axes.count > 1, !front.vectors.isEmpty {
                                Section("Trade-off chart") { FrontierPlot(model: model, frontier: front).id(front.axes) }
                            }
                        }.frame(width: min(420, size.size.width * 0.41))
                        Divider()
                    }
                    List {
                        if !wide { roster }
                        requirements
                        if let notice = model.notice { Text(notice).font(.callout) }
                        if model.current, let pool = model.pool, let front = model.front {
                            results(pool, front, wide: wide)
                        }
                        if let previous = model.previous {
                            Section("Earlier comparison · expired") {
                                Text(previous.labels.joined(separator: " vs "))
                                Text(previous.requirements.joined(separator: " · ")).font(.footnote)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Explore finishes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    if model.current && model.selected.count == 2 {
                        Button("Compare") { model.sheet = .compare }.accessibilityIdentifier("compare-selected")
                    }
                }
            }
        }
        .sheet(item: $model.sheet) { sheet in display(sheet) }
        .onChange(of: model.live) {
            if let input = model.input, input != model.live {
                model.invalidate()
                model.notice = "The draft, pins or available builds changed. Refresh to continue."
            }
        }
        .onDisappear { model.invalidate() }
    }

    private var roster: some View {
        let work = model.workspace
        let names = work.team.members.compactMap { member -> String? in
            let favorite = work.anchor?.memberID == member.id
            guard work.team.members.count < 6 || member.locked || favorite else { return nil }
            let name = model.catalog.effectiveSpecies(for: member.set)?.name ?? member.set.species
            return favorite ? name + " (" + (work.anchor?.policy.rawValue ?? "Favorite") + ")" : name
        }
        return Section {
            TeamSpriteStrip(sets: work.team.members.map(\.set), catalog: model.catalog)
            if !names.isEmpty {
                Label("Protected · " + names.formatted(), systemImage: "lock").font(.footnote)
            }
        }
    }

    @ViewBuilder private var requirements: some View {
        Section {
            Button { model.sheet = .goals } label: { Label("Choose goals manually", systemImage: "slider.horizontal.3") }
            if model.draft.completion.moves.isEmpty {
                Button("Stealth Rock + Rapid Spin") { model.draft.completion.useHazards() }
                    .accessibilityIdentifier("adaptive-hazards")
            }
            if model.draft.completion.moves.count == 2 {
                Toggle("Use different teammates", isOn: $model.draft.completion.differentProviders)
                    .accessibilityIdentifier("adaptive-split")
            }
            Text(model.draft.labels(model.catalog).joined(separator: " · ")).font(.subheadline)
            if model.pending {
                HStack { ProgressView("Comparing plans…"); Spacer(); Button("Cancel") { model.cancel() } }
            } else if !model.current {
                Button(model.reviewed == nil ? "Search" : "Refresh") { model.start() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityIdentifier("adaptive-search")
            }
        } header: { Text("Review requirements") }
    }

    @ViewBuilder private func results(_ pool: AdaptivePool, _ front: ParetoFrontier, wide: Bool) -> some View {
        let noun = model.session.original.members.count == 4 ? "pairs" : "plans"
        Section {
            Text("\(pool.rows.count) eligible \(noun) · \(front.count) efficient \(noun)")
                .font(.headline.monospacedDigit()).accessibilityIdentifier("adaptive-count")
            if let message = pool.message { Text(message) }
            Text(pool.readiness.evidence.label).font(.subheadline.bold())
            if pool.readiness.evidence.isProvisional { Text(pool.readiness.evidence.explanation) }
            ForEach(Array((pool.readiness.blocking + pool.readiness.pending).enumerated()), id: \.offset) { _, issue in
                Text(issue.field + " · " + issue.message).font(.footnote)
            }
            if let reason = pool.threatLimitation { Text(reason) }
            if !pool.rows.isEmpty {
                DisclosureGroup("Measures · \(front.axes.count)") {
                    ForEach(pool.supported, id: \.self) { axis in
                        Toggle(axis.label, isOn: Binding(get: { front.axes.contains(axis) }, set: { included in
                            let axes = pool.supported.filter { $0 == axis ? included : front.axes.contains($0) }
                            Task { await model.project(axes) }
                        })).disabled(model.pending || front.axes == [axis])
                    }
                    Text("Defensive risk ↓ · lower is better. Coverage uses quarter-points. Each role and pinned threat counts up to two distinct providers.").font(.footnote)
                }
                Picker("Order", selection: $model.order) {
                    Text("Explore").tag(PlanOrder.explore)
                    if model.learning.eligible { Text("For you").tag(PlanOrder.personal) }
                    Text("Standard").tag(PlanOrder.standard)
                }.pickerStyle(.segmented)
                Text(model.order == .standard ? "Standard uses your type and role priorities." :
                        "You can’t improve one selected measure without giving up ground on another. Explore starts with the highest Standard score among efficient plans, then shows distinct alternatives.")
                    .font(.footnote)
            }
        } header: { Text("Trade-offs") }
        if !pool.rows.isEmpty {
            PreferenceControls(model: model).disabled(model.pending)
            if !wide && front.axes.count > 1 {
                DisclosureGroup("Trade-off chart") { FrontierPlot(model: model, frontier: front).id(front.axes) }
            }
            ForEach(model.visible) { row in
                Section { PlanCard(model: model, row: row, detailed: true) }
            }
            Section {
                NavigationLink("All efficient plans · \(front.count)") {
                    List(front.vectors, id: \.self) { vector in
                        let rows = front.groups[vector, default: []]
                        if let first = rows.first {
                            NavigationLink { PlanRows(model: model, rows: rows, title: "Equivalent plans") } label: {
                                VStack(alignment: .leading) {
                                    Text(model.title(first) + " · \(rows.count) build choices")
                                    Text(zip(front.axes, vector.values).map { $0.label + " " + $0.formatted($1) }.joined(separator: " · ")).font(.footnote)
                                }
                            }
                        }
                    }.navigationTitle("Trade-offs")
                }
                NavigationLink("All eligible · \(pool.rows.count)") {
                    PlanRows(model: model, rows: pool.rows, title: "All eligible")
                }
            } footer: {
                Text("Defensive risk ↓ · lower is better. Measures omit damage rolls, guaranteed KOs, safe switches and win rate. Preview checks are local.")
            }
        }
    }

    @ViewBuilder private func display(_ sheet: PlannerSheet) -> some View {
        switch sheet {
        case .goals:
            CompletionGoalsView(workspace: model.workspace, goals: model.draft.completion) { model.draft.completion = $0 }
        case .question(let question):
            PreferenceQuestionView(model: model, question: question)
        case .compare:
            ComparisonView(model: model)
        case .preview(let row):
            if let (report, pair) = try? model.pair(row) {
                FinishPreview(workspace: model.workspace, model: model.pairs, session: model.session,
                              report: report, pair: pair, close: close, refresh: {
                    model.sheet = nil
                    model.draft.completion = model.workspace.finishGoals ?? .init()
                    model.start()
                }, reviewedApply: { try model.apply(row, firstOnly: $0) })
            } else {
                ContentUnavailableView("Refresh to preview", systemImage: "arrow.clockwise")
            }
        }
    }
}

struct ComparisonView: View {
    let model: AdaptivePlanner
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                if model.current, model.selected.count == 2 {
                    ForEach(Array(model.selected.enumerated()), id: \.element.id) { index, row in
                        Section(index == 0 ? "A" : "B") { PlanCard(model: model, row: row, detailed: true, selectable: false) }
                    }
                    let a = model.selected[0], b = model.selected[1]
                    PlanDifferences(model: model, a: a, b: b)
                    if let left = a.vector(axes: model.axes), let right = b.vector(axes: model.axes), model.learning.eligible {
                        Section("Estimated advantage of B · For you") {
                            let delta = model.learning.contributions(right, over: left)
                            ForEach(Array(delta.enumerated()), id: \.offset) { i, contribution in
                                LabeledContent(model.axes[i].label, value: String(format: "%+.3f", contribution))
                            }
                            Text("Positive values favor B. These terms add up to the estimated preference gap.").font(.footnote)
                        }
                    }
                } else { Text("This comparison expired. Refresh and choose two plans.") }
            }
            .navigationTitle("Compare plans")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

struct PlanDifferences: View {
    let model: AdaptivePlanner
    let a, b: PlanRow
    var body: some View {
        Section("B compared with A") {
            ForEach(model.axes, id: \.self) { axis in
                if let left = a.evidence[axis], let right = b.evidence[axis] {
                    LabeledContent(axis.label, value: axis.formatted(left) + " → " + axis.formatted(right))
                }
            }
            ForEach(PokeType.allCases, id: \.self) { type in
                let first = a.evidence.weaknesses(to: type), last = b.evidence.weaknesses(to: type)
                if first != last {
                    LabeledContent(type.rawValue.capitalized + " weaknesses", value: "\(first) → \(last)")
                }
            }
        }
    }
}
