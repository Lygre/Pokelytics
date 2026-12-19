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
private struct ProviderEvidence: View {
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
                    let lines = team.members.map { ($0, SpeedAnalyzer.line(set: $0.set, catalog: catalog)) }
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
    @State private var query = ""
    var body: some View {
        List {
            if model.current, model.pool?.requestID == rows.first?.id.requestID {
                ForEach(query.isEmpty ? rows : rows.filter {
                    model.title($0).localizedCaseInsensitiveContains(query) || $0.key.localizedCaseInsensitiveContains(query)
                }) { row in PlanCard(model: model, row: row, detailed: true) }
            } else { Text("This list has expired. Refresh the search.") }
        }
        .navigationTitle(title)
        .searchable(text: $query, prompt: "Species or build")
        .toolbar {
            if model.selected.count == 2 {
                Button("Compare") { model.sheet = .compare }
            }
        }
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

    /// Project only after the full-dimensional dominance test. The linked
    /// list is the same set of buckets as the marks, including collisions.
    private var buckets: [PlanVector: [PlanVector]] {
        let x = frontier.axes.firstIndex(of: horizontal) ?? 0
        let y = frontier.axes.firstIndex(of: vertical) ?? 1
        return Dictionary(grouping: frontier.vectors) { PlanVector([$0.values[x], $0.values[y]]) }
    }

    var body: some View {
        let xAxis = horizontal, yAxis = vertical
        let groups = buckets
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
    }
}
