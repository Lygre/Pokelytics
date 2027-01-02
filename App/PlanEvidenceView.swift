import Charts
import PokelyticsCore
import SwiftUI

extension PlanAxis {
    var label: String {
        switch self {
        case .defense: "Defensive risk ↓"
        case .coverage: "Coverage"
        case .roles: "Utility role depth"
        case .speed: "Second-fastest Speed"
        case .threats: "Pinned threats"
        }
    }

    func display(_ raw: Int) -> Double {
        switch self {
        case .defense: Double(-raw)
        case .coverage: Double(raw) / 4
        default: Double(raw)
        }
    }

    func formatted(_ raw: Int) -> String {
        display(raw).formatted(.number.precision(.fractionLength(0...2)))
    }
}

/// Keep exact finishes close to their count and ordering controls. A player
/// can compare without opening the questionnaire or expanding any set.
struct FinishSummary: View {
    let model: AdaptivePlanner
    let row: PlanRow
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var expanded = false

    private var metrics: String {
        model.axes.compactMap { axis -> String? in
            guard let value = row.evidence[axis] else { return nil }
            let name = switch axis {
            case .defense: "Risk ↓"
            case .coverage: "Coverage"
            case .roles: "Role depth"
            case .speed: "2nd Speed"
            case .threats: "Threats"
            }
            return name + " " + axis.formatted(value)
        }.joined(separator: " · ")
    }

    var body: some View {
        let selected = model.selected.contains { $0.id == row.id }
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 16))
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                HStack(spacing: -4) {
                    ForEach(row.incoming) { build in
                        PokemonSprite(model.catalog.effectiveSpecies(for: build.set), set: build.set, size: 30)
                    }
                }.accessibilityHidden(true)
                Text(model.title(row)).font(.headline)
            }
            Text(metrics).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            if let vector = row.vector(axes: model.axes), let tied = model.front?.groups[vector], tied.count > 1 {
                Text("\(tied.count) builds tie on these measures").font(.caption.bold())
            }
            layout {
                Button { model.toggle(row) } label: {
                    Label(selected ? "Selected" : "Compare", systemImage: selected ? "checkmark.circle.fill" : "circle")
                }.accessibilityLabel((selected ? "Remove from comparison " : "Compare ") + model.title(row))
                Button("Preview") { model.sheet = .preview(row) }
                    .accessibilityLabel("Preview " + model.title(row))
                Button(expanded ? "Less" : "Details") { expanded.toggle() }
                    .accessibilityLabel((expanded ? "Hide details for " : "Show details for ") + model.title(row))
            }
            .buttonStyle(.borderless).font(.subheadline.weight(.medium))
            if expanded {
                PlanCard(model: model, row: row, detailed: true, selectable: false)
                if model.pool?.readiness.evidence == .complete {
                    SavePlans(model: model, rows: [row]).buttonStyle(.borderless)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
    }
}

struct PlanCard: View {
    let model: AdaptivePlanner
    let row: PlanRow
    var detailed = false
    var selectable = true
    private var catalog: Catalog { model.catalog }
    private var selected: Bool { model.selected.contains { $0.id == row.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.title(row)).font(.headline)
            ForEach(row.incoming) { build in
                HStack(alignment: .top) {
                    PokemonSprite(catalog.effectiveSpecies(for: build.set), set: build.set, size: 38)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(catalog.finishName(build) + " · " + catalog.finishDetail(build)).font(.subheadline.weight(.medium))
                        Text(build.set.moves.map { catalog.moves[catalog.resolve($0)]?.name ?? $0 }.joined(separator: " · "))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if let vector = row.vector(axes: model.axes), let front = model.front {
                if let witness = front.witnesses[vector], let better = front.groups[witness]?.first {
                    let gains = model.axes.indices.filter { witness.values[$0] > vector.values[$0] }.map { model.axes[$0].label }
                    Text(model.title(better) + " is better on " + gains.formatted() + " and at least as good on the other selected measures.")
                        .font(.footnote)
                } else if let group = front.groups[vector], group.count > 1 {
                    Text("\(group.count) plans tied on these measures").font(.caption.bold())
                }
            }
            ForEach(model.axes, id: \.self) { axis in
                if let value = row.evidence[axis] {
                    LabeledContent(axis.label) {
                        if let base = model.pool?.baseline[axis], base != value {
                            Text(axis.formatted(base) + " →").foregroundStyle(.secondary)
                        }
                        Text(axis.formatted(value)).bold()
                    }
                }
            }
            .font(.subheadline.monospacedDigit())
            LabeledContent("Standard change", value: points(row.quarterPoints)).font(.footnote)
            if detailed {
                DisclosureGroup("Moves and providers") { ProviderEvidence(model: model, row: row) }
                if selectable && model.pool?.readiness.evidence == .complete &&
                    (model.mode != .add || model.session.original.members.count == 5) {
                    SavePlans(model: model, rows: [row]).buttonStyle(.borderless)
                }
            }
            if selectable {
                HStack {
                    Button { model.toggle(row) } label: {
                        Label(selected ? "Selected" : "Compare", systemImage: selected ? "checkmark.circle.fill" : "circle")
                    }.accessibilityLabel((selected ? "Remove from comparison " : "Compare ") + model.title(row))
                    Spacer()
                    Button("Preview") { model.sheet = .preview(row) }
                        .accessibilityLabel("Preview " + model.title(row))
                }
                .buttonStyle(.borderless)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 5)
    }
}

/// Only expand concrete providers for a visible, revalidated roster. The
/// display tier is still the starting draft's tier, even after a swap.
struct ProviderEvidence: View {
    let model: AdaptivePlanner
    let row: PlanRow

    var body: some View {
        if let team = try? model.checked(row) {
            let catalog = model.catalog
            let report = TeamAnalyzer.analyze(team, catalog: catalog)
            VStack(alignment: .leading, spacing: 8) {
                if model.axes.contains(.defense) {
                    Text("Base weaknesses").bold()
                    ForEach(PokeType.allCases, id: \.self) { type in
                        if let risk = report.defense[type], risk.weak > 0 {
                            let names = team.members.filter { risk.multipliers[$0.id, default: 1] >= 2 }.compactMap { report.names[$0.id] }
                            Text(type.rawValue.capitalized + " · " + names.formatted() + " · risk \(risk.risk)")
                        }
                    }
                }
                if model.axes.contains(.roles) {
                    ForEach(UtilityRole.allCases, id: \.self) { role in
                        if let supply = report.roles[role], !supply.isEmpty {
                            providers(role.label, supply, team, report)
                        }
                    }
                }
                if model.axes.contains(.speed) {
                    Text("Two fastest at default Speed").bold()
                    let lines = team.members.map { ($0, SpeedAnalyzer.defaultLine(set: $0.set, catalog: catalog)) }
                        .sorted { ($0.1.effective ?? 0) > ($1.1.effective ?? 0) }
                    ForEach(Array(lines.prefix(2)), id: \.0.id) { member, line in
                        if let speed = line.effective {
                            Text(([report.names[member.id] ?? member.set.species, String(speed)] + line.factors + line.limitations).joined(separator: " · "))
                        }
                    }
                    Text("Held items count. No assumed priority, activation, weather, boosts or Tera.")
                }
                if model.axes.contains(.threats) {
                    ForEach(model.pool?.pins ?? [], id: \.self) { target in
                        let threat = ThreatAnalyzer.report(team: team, target: target, catalog: catalog)
                        Text(threat.name + (threat.set == nil ? " · Typing only" : " · Specified set")).bold()
                        Text("Confirmed · " + threat.attackerIDs.compactMap { report.names[$0] }.sorted().formatted())
                        if !threat.unknownIDs.isEmpty {
                            Text("Unresolved · " + threat.unknownIDs.compactMap { report.names[$0] }.sorted().formatted())
                        }
                        Text(threat.limitations.joined(separator: " "))
                    }
                }
                if model.axes.contains(.coverage) {
                    if let total = row.evidence[.coverage] { Text("Super-effective coverage · \(total) quarter-points").bold() }
                    ForEach(PokeType.allCases, id: \.self) { type in
                        if let supply = report.offense[type] { providers(type.rawValue.capitalized, supply.moves, team, report) }
                    }
                }
                ForEach(report.missing + report.excludedMoves, id: \.self) { Text($0) }
            }.font(.footnote)
        }
    }

    private func providers(_ name: String, _ moves: [UUID: [String]], _ team: Team, _ report: TeamSnapshot) -> some View {
        let lines = team.members.compactMap { member -> String? in
            guard let supplied = moves[member.id] else { return nil }
            let labels = supplied.map { model.catalog.moves[model.catalog.resolve($0)]?.name ?? $0 }
            return (report.names[member.id] ?? member.set.species) + " · " + labels.formatted()
        }
        return Text(name + " · " + (lines.isEmpty ? "No confirmed move" : lines.joined(separator: ", ")))
    }
}

struct PlanRows: View {
    let model: AdaptivePlanner
    let rows: [PlanRow]
    let title: String
    var choosingThird: StrategyReviewSession? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var matches: [PlanRow]?
    @State private var limit = 60

    /// Avoid rebuilding tens of thousands of labels and SwiftUI identities
    /// synchronously while typing in a wide bounded search.
    private func search(_ text: String) async {
        limit = 60
        matches = nil
        let needle = Catalog.canonicalID(text)
        guard !needle.isEmpty else { return }
        let worker = Task.detached(priority: .userInitiated) { [rows, catalog = model.catalog] in
            try await Task.sleep(for: .milliseconds(180))
            var bySource = [String: Bool]()
            return try rows.filter { row in
                try Task.checkCancellation()
                return row.incoming.contains { item in
                    if let found = bySource[item.id] { return found }
                    let name = catalog.effectiveSpecies(for: item.set)?.name ?? item.set.species
                    let found = Catalog.canonicalID(name + " " + item.id).contains(needle)
                    bySource[item.id] = found
                    return found
                } || (row.isCurrent && "keepcurrentteam".contains(needle))
            }
        }
        let result = try? await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        if !Task.isCancelled && query == text { matches = result }
    }

    var body: some View {
        List {
            if model.current, model.pool?.requestID == rows.first?.id.requestID {
                let results = matches ?? rows
                if !Catalog.canonicalID(query).isEmpty && matches == nil { ProgressView("Filtering…") }
                else {
                    ForEach(results.prefix(limit)) { row in
                        if let review = choosingThird {
                            if !review.evidence.rows.contains(where: { $0.id == row.id }) {
                                Button {
                                    guard review.current, model.isMember(row) else { return }
                                    review.third(row)
                                    dismiss()
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(model.title(row)).bold()
                                        ForEach(row.incoming) { Text(model.catalog.finishDetail($0)).font(.footnote) }
                                    }
                                }.accessibilityIdentifier("review-alternative")
                            }
                        } else { PlanCard(model: model, row: row, detailed: true) }
                    }
                    if results.count > limit {
                        Button("Show more · \(limit) of \(results.count)") { limit += 60 }
                    } else if results.isEmpty { Text("No matching builds.") }
                }
            } else { Text("This list has expired. Refresh the search.") }
        }
        .navigationTitle(title)
        .task(id: query) { await search(query) }
        .searchable(text: $query, prompt: "Species or build")
        .toolbar {
            if choosingThird == nil, model.selected.count == 2 {
                Button("Compare") { model.sheet = .compare }
            }
        }
    }
}

extension ParetoFrontier {
    /// Project after the full-dimensional dominance test. Both the chart
    /// and its accessible list expand these same buckets, including ties.
    func projection(x: PlanAxis, y: PlanAxis) -> [PlanVector: [PlanVector]] {
        guard x != y, let i = axes.firstIndex(of: x), let j = axes.firstIndex(of: y) else { return [:] }
        return Dictionary(grouping: vectors) { PlanVector([$0.values[i], $0.values[j]]) }
    }
}

struct FrontierPlot: View {
    let model: AdaptivePlanner
    let frontier: ParetoFrontier
    @State private var horizontal: PlanAxis
    @State private var vertical: PlanAxis
    @State private var selected: PlanVector?

    init(model: AdaptivePlanner, frontier: ParetoFrontier) {
        self.model = model
        self.frontier = frontier
        _horizontal = State(initialValue: frontier.axes[0])
        _vertical = State(initialValue: frontier.axes[1])
    }

    var body: some View {
        let xAxis = horizontal, yAxis = vertical
        let groups = frontier.projection(x: horizontal, y: vertical)
        let points = groups.keys.sorted()
        Picker("X", selection: $horizontal) {
            ForEach(frontier.axes.filter { $0 != vertical }, id: \.self) { Text($0.label).tag($0) }
        }
        Picker("Y", selection: $vertical) {
            ForEach(frontier.axes.filter { $0 != horizontal }, id: \.self) { Text($0.label).tag($0) }
        }
        Button("Swap axes") { (horizontal, vertical) = (vertical, horizontal) }.buttonStyle(.borderless)
        Chart(points, id: \.self) { point in
            let count = groups[point, default: []].reduce(0) { $0 + (frontier.groups[$1]?.count ?? 0) }
            PointMark(x: .value(horizontal.label, horizontal.display(point.values[0])),
                      y: .value(vertical.label, vertical.display(point.values[1])))
                .symbolSize(selected == point ? 115 : 45)
                .annotation(position: .top) { if count > 1 { Text("\(count)").font(.caption2) } }
                .accessibilityLabel(horizontal.label + " " + horizontal.formatted(point.values[0]) + ", " +
                                    vertical.label + " " + vertical.formatted(point.values[1]))
                .accessibilityValue("\(count) plans")
        }
        .chartXScale(domain: .automatic(includesZero: false))
        .chartYScale(domain: .automatic(includesZero: false))
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture { location in
                    guard let frame = proxy.plotFrame else { return }
                    let origin = geometry[frame].origin
                    func distance(_ point: PlanVector) -> Double {
                        guard let x = proxy.position(forX: xAxis.display(point.values[0])),
                              let y = proxy.position(forY: yAxis.display(point.values[1])) else { return .infinity }
                        return hypot(location.x - origin.x - x, location.y - origin.y - y)
                    }
                    selected = points.min { distance($0) < distance($1) }
                }
            }
        }
        .frame(height: 210)
        .onChange(of: horizontal) { selected = nil }
        .onChange(of: vertical) { selected = nil }
        Text("Each dot can contain several plans. Other measures can keep a point efficient.").font(.footnote)
        if let selected, groups[selected] != nil { link(selected, groups) }
        DisclosureGroup("List all \(points.count) points") {
            ForEach(points, id: \.self) { link($0, groups) }
        }
    }

    private func link(_ point: PlanVector, _ groups: [PlanVector: [PlanVector]]) -> some View {
        let rows = groups[point, default: []].flatMap { frontier.groups[$0] ?? [] }
        let label = horizontal.label + " " + horizontal.formatted(point.values[0]) + " · " +
            vertical.label + " " + vertical.formatted(point.values[1])
        return NavigationLink { PlanRows(model: model, rows: rows, title: label) } label: {
            LabeledContent(label, value: "\(rows.count)")
        }
        .accessibilityIdentifier("trade-off-point-\(point.values[0])-\(point.values[1])")
    }
}
