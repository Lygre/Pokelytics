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
        if !goals.requiredMatchupTests.isEmpty { lines.append("Required matchup tests · \(goals.requiredMatchupTests.count)") }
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
    let closeAfterFifth: Bool
    @State private var model: AdaptivePlanner
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.dismiss) private var dismiss

    init(workspace: Workspace, existing: TwoPickModel? = nil, source: InsightsModel? = nil, close: @escaping () -> Void, closeAfterFifth: Bool = false) {
        self.closeAfterFifth = closeAfterFifth
        _model = State(initialValue: AdaptivePlanner(workspace: workspace, existing: existing, source: source))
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
                    ScrollViewReader { proxy in
                        List {
                            if !wide { roster }
                            if model.current && model.selected.count == 2 {
                                Section("Selected for comparison") {
                                    Text("A · " + model.title(model.selected[0]))
                                    Text("B · " + model.title(model.selected[1]))
                                    Button("Discuss this comparison") { model.sheet = .compare }
                                    Button("Clear comparison") { model.select([]) }
                                }
                            }
                            AskPlanner(model: model)
                            if model.mode == .starter {
                                FavoritePicker(model: model)
                            } else { requirements }
                            if let notice = model.notice { Text(notice).font(.callout) }
                            if model.current, let pool = model.pool, let front = model.front {
                                results(pool, front, wide: wide)
                            }
                            if !model.current || !model.learning.eligible || model.pool?.rows.isEmpty == true {
                                Section { PreferencePrivacy(model: model) }
                            }
                            if let previous = model.previous {
                                Section("Earlier comparison · expired") {
                                    Text(previous.labels.joined(separator: " vs "))
                                    Text(previous.requirements.joined(separator: " · ")).font(.footnote)
                                }
                            }
                        }
                        // The results can start below the fold. Recenter after an
                        // explicit search, answer or undo, never after rotation.
                        .onChange(of: model.pending) {
                            if !model.pending && model.current && model.front != nil {
                                proxy.scrollTo("plan-results", anchor: .top)
                            }
                        }
                        .onChange(of: model.learning.count) { previousCount, _ in
                            // A new search replays the saved answers. Let the search
                            // scroll to its counts and cap comparison in that case.
                            guard previousCount > 0 || model.learning.lastChange != nil else { return }
                            if model.current && !model.pending && model.learning.eligible {
                                proxy.scrollTo("plan-prior", anchor: .top)
                            }
                        }
                    }
                }
            }
            .navigationTitle(model.mode == .finish ? "Explore finishes" : model.mode.rawValue)
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") {
                    if closeAfterFifth && model.workspace.team.members.count == 5 { close() }
                    else { dismiss() }
                }.accessibilityIdentifier("adaptive-close") }
                ToolbarItem(placement: .primaryAction) {
                    if model.current && model.selected.count == 2 {
                        Button("Compare") { model.sheet = .compare }.accessibilityIdentifier("compare-selected")
                    }
                }
            }
        }
        .plannerSheet(item: $model.sheet, wide: true) { sheet in display(sheet) }
        .modifier(ReviewPresentation(model: model, fromComparison: false))
        .onChange(of: model.learning.revision) {
            if model.current { model.clearDiscussion() }
        }
        .onChange(of: model.live) {
            if let input = model.input, input != model.live {
                model.invalidate()
                model.notice = "The draft, pins or available builds changed. Refresh to continue."
            }
        }
        .onChange(of: model.openKeep) {
            if model.openKeep { close() }
        }
        .onDisappear { if model.review == nil { model.invalidate() } }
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
            if !work.team.members.isEmpty {
                TeamSpriteStrip(sets: work.team.members.map(\.set), catalog: model.catalog)
            }
            if !names.isEmpty {
                Label("Protected · " + names.formatted(), systemImage: "lock").font(.footnote)
            }
        }
    }

    @ViewBuilder private var requirements: some View {
        let options = PlanningMode.options(model.workspace.team.members.count)
        if options.count > 1 {
            Picker("Plan", selection: Binding(get: { model.mode }, set: { model.changeMode($0) })) {
                ForEach(options, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.menu).accessibilityIdentifier("adaptive-mode")
        }
        if model.mode == .bounded {
            Text("Bounded search · up to \(model.beamWidth) cores at each depth, then every legal finish for each retained four.").font(.footnote)
        }
        if model.mode == .swap {
            Section {
                Button("Keep My Six") { model.keepSix(); close() }
            } footer: {
                Text("Opens the bounded edit search with required matchup tests, supported role goals and weakness caps. Review other requirements separately.")
            }
        }
        Section {
            if model.mode.single {
                if !model.singleLabels.isEmpty { Text(model.singleLabels.formatted()).font(.footnote) }
                Button("Incoming filters and Standard priorities") { model.sheet = .filters }
            }
            Button { model.sheet = .goals } label: { Label("Choose goals manually", systemImage: "slider.horizontal.3") }
            if model.draft.completion.moves.isEmpty {
                Button("Stealth Rock + Rapid Spin") { model.draft.completion.useHazards() }
                    .accessibilityIdentifier("adaptive-hazards")
            }
            if !model.draft.completion.moves.isEmpty {
                let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    ForEach(model.draft.completion.moves, id: \.self) { id in
                        let name = model.catalog.moves[model.catalog.resolve(id)]?.name ?? id
                        Button {
                            var next = model.draft
                            next.completion.moves.removeAll { $0 == id }
                            next.completion.differentProviders = false
                            model.draft = next
                        } label: {
                            HStack(spacing: 4) {
                                Text(name)
                                Image(systemName: "xmark.circle.fill").imageScale(.small)
                            }
                        }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule)
                        .accessibilityLabel("Remove " + name)
                    }
                }.font(.subheadline)
            }
            if model.draft.completion.moves.count == 2 {
                Toggle("Use different teammates", isOn: $model.draft.completion.differentProviders)
                    .accessibilityIdentifier("adaptive-split")
            }
            let labels = model.draft.labels(model.catalog)
            // Moves and provider policy have their own controls above.
            let skip = model.draft.completion.moves.count + (model.draft.completion.differentProviders ? 1 : 0)
            let summary = labels.prefix(1) + labels.dropFirst(1 + skip)
            Button { model.sheet = .goals } label: {
                Label(summary.joined(separator: " · "), systemImage: "pencil")
                    .font(.subheadline).multilineTextAlignment(.leading)
            }.accessibilityHint("Edit requirements")
            if model.pending {
                HStack { ProgressView("Comparing plans…"); Spacer(); Button("Cancel") { model.cancel() } }
            } else if !model.current {
                Button(model.reviewed == nil ? "Search" : "Refresh") { model.start() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityIdentifier("adaptive-search")
            }
        } header: { Text("Review requirements") }
    }

    private var orderExplanation: String {
        switch model.order {
        case .standard: "Standard uses your type and role priorities."
        case .personal: "For you ranks efficient plans using your estimated priorities. Eligibility stays the same."
        case .explore: "You can’t improve one selected measure without giving up ground on another. Explore starts with the highest Standard score among efficient plans, then shows distinct alternatives."
        }
    }

    @ViewBuilder private func results(_ pool: AdaptivePool, _ front: ParetoFrontier, wide: Bool) -> some View {
        let noun = model.mode == .finish && model.session.original.members.count == 4 ? "pairs" : "plans"
        Section {
            Text("\(pool.rows.count) eligible \(noun) · \(front.count) efficient \(noun)")
                .font(.headline.monospacedDigit()).accessibilityIdentifier("adaptive-count").id("plan-results")
            if model.capDifference != nil {
                Button { model.openCapReview() } label: {
                    Label("What changed? Compare searches", systemImage: "arrow.left.arrow.right")
                }.accessibilityIdentifier("compare-searches")
            }
            if let earlier = model.earlierSearch {
                DisclosureGroup("Earlier search · separate report") {
                    Text("\(earlier.eligible) eligible \(noun) · \(earlier.efficient) efficient \(noun)")
                    Text(earlier.requirements.joined(separator: " · ")).font(.footnote)
                    Text("Only a single tighter base-type cap can explain changes between otherwise identical exact catalog searches.").font(.footnote)
                }
            }
            if let limits = pool.bounds {
                Text("Best trade-offs among searched plans").bold()
                Text("Width \(limits.width) · \(limits.cores) cores · \(limits.examined) examined · \(limits.skipped) branches skipped").font(.footnote)
                if limits.width < 48 {
                    Button("Search wider") { model.beamWidth *= 2; model.start() }
                }
            }
            if model.mode == .swap {
                if let keep = pool.rows.first(where: \.isCurrent) {
                    Button("Keep current team · 0.00") { model.sheet = .preview(keep) }
                } else { Text("Keep current team · 0.00 · outside these requirements") }
            }
            ForEach(PokeType.allCases.filter(pool.redundantCaps.contains), id: \.self) { type in
                Text("All \(pool.rows.count) plans already meet the \(type.rawValue.capitalized) cap under the other requirements.")
            }
            if let message = pool.message { Text(message) }
            ForEach(pool.repairs) { repair in
                Button(repair.title + " · \(repair.speciesCount) species · \(repair.count) builds") {
                    model.draft = repair.goals
                }
            }
            Text(pool.readiness.displayEvidence.label).font(.subheadline.bold())
            if pool.readiness.displayEvidence.isProvisional { Text(pool.readiness.displayEvidence.explanation) }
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
                    Text("Defensive risk ↓ · lower is better. Coverage is shown in points, with four quarter-points per point. Each role and pinned threat counts up to two distinct providers.").font(.footnote)
                }
                Picker("Order", selection: $model.order) {
                    Text("Explore").tag(PlanOrder.explore)
                    if model.learning.eligible { Text("For you").tag(PlanOrder.personal) }
                    Text("Standard").tag(PlanOrder.standard)
                }.pickerStyle(.segmented)
                if model.mode == .finish {
                    ForEach(model.visible) { row in FinishSummary(model: model, row: row) }
                }
                Text(orderExplanation).font(.footnote)
            }
        } header: { Text("Trade-offs") }
        if !pool.rows.isEmpty {
            PreferenceControls(model: model).disabled(model.pending)
            if !wide && front.axes.count > 1 {
                DisclosureGroup("Trade-off chart") { FrontierPlot(model: model, frontier: front).id(front.axes) }
            }
            if model.mode != .finish {
                ForEach(model.visible) { row in
                    Section {
                        if row.id == model.visible.first?.id && model.mode == .bounded {
                            Button("Preview plan") { model.sheet = .preview(row) }.accessibilityIdentifier("adaptive-first-plan")
                        }
                        PlanCard(model: model, row: row, detailed: true)
                    }
                }
            }
            Section {
                NavigationLink("All efficient plans · \(front.count)") {
                    List(model.orderedVectors(front), id: \.self) { vector in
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
        case .copies(let receipt):
            ConfirmCopies(model: model, receipt: receipt)
        case .goals:
            AdaptiveRequirements(model: model)
        case .favorite(let build, let snapshot):
            FavoritePreview(model: model, build: build, input: snapshot)
        case .filters:
            TeammateFilters(workspace: model.workspace, options: Binding(get: { model.effectiveSingleOptions }, set: { options in
                model.singleOptions = options
                model.draft.completion.scope = options.scope
                model.draft.completion.profile = options.profile
                model.draft.completion.excludedSets = options.excludedSets
                model.draft.completion.excludedSpecies = options.excludedSpecies
                model.draft.completion.requiredMatchupTests = options.requiredMatchupTests
                model.invalidate()
            }))
        case .question(let question):
            PreferenceQuestionView(model: model, question: question)
        case .compare:
            ComparisonView(model: model)
        case .preview(let row):
            if model.mode != .finish {
                RosterPreview(model: model, row: row, close: close)
            } else if let (report, pair) = try? model.pair(row) {
                FinishPreview(workspace: model.workspace, model: model.pairs, session: model.session,
                              report: report, pair: pair, close: close, refresh: {
                    model.sheet = nil
                    model.draft.completion = model.workspace.finishGoals ?? .init()
                    model.start()
                }, reviewedApply: { try model.apply(row, firstOnly: $0) })
            } else {
                ContentUnavailableView {
                    Label("Refresh to preview", systemImage: "arrow.clockwise")
                } actions: {
                    Button("Return to plans") { model.sheet = nil }
                }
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
                    AskPlanner(model: model, title: "Discuss this comparison")
                    if model.pool?.readiness.evidence == .complete && (model.mode != .add || model.session.original.members.count == 5) {
                        SavePlans(model: model, rows: model.selected)
                    }
                    let a = model.selected[0], b = model.selected[1]
                    #if os(macOS)
                    MacPlanColumns {
                        comparisonCard("Plan A", a)
                        comparisonCard("Plan B", b)
                    }
                    #else
                    ForEach(Array(model.selected.enumerated()), id: \.element.id) { index, row in
                        Section(index == 0 ? "A" : "B") { PlanCard(model: model, row: row, detailed: true, selectable: false) }
                    }
                    #endif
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
            .inlineNavigationTitle()
            .toolbar { Button("Done") { dismiss() } }
        }
        .modifier(ReviewPresentation(model: model, fromComparison: true))
    }

    #if os(macOS)
    private func comparisonCard(_ title: String, _ row: PlanRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).foregroundStyle(.secondary)
            PlanCard(model: model, row: row, detailed: true, selectable: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    #endif
}

struct PlanDifferences: View {
    let model: AdaptivePlanner
    let a, b: PlanRow
    var heading = "B compared with A"
    var body: some View {
        Section(heading) {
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
