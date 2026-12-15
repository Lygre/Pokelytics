import PokelyticsCore
import SwiftUI

/// The type column remains stationary while the six member columns scroll.
/// Large text and VoiceOver use an equivalent list with one labelled value per row.
struct MatchupGrid: View {
    let report: TeamReport
    let catalog: Catalog
    let hideNeutral: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @ScaledMetric private var rowHeight: CGFloat = 34
    @ScaledMetric(relativeTo: .caption) private var headerHeight: CGFloat = 60
    @State private var list = false

    private var warningColor: Color {
        scheme == .dark ? Color(red: 1, green: 0.71, blue: 0.34) : Color(red: 0.65, green: 0.23, blue: 0.03)
    }

    var body: some View {
        if !size.isAccessibilitySize && !voiceOver {
            Toggle("List by type", isOn: $list)
        }
        if list || size.isAccessibilitySize || voiceOver {
            ForEach(PokeType.allCases.sorted { (report.defense[$0]?.risk ?? 0) > (report.defense[$1]?.risk ?? 0) }, id: \.self) { type in
                VStack(alignment: .leading, spacing: 6) {
                    TypeBadge(type)
                    ForEach(report.team.members) { member in
                        if !hideNeutral || report.defense[type]?.multipliers[member.id] != 1 {
                            cell(type, member: member, named: true)
                        }
                    }
                }
            }
        } else {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Incoming").bold().frame(height: max(headerHeight, 56))
                    ForEach(PokeType.allCases, id: \.self) { type in
                        TypeBadge(type).frame(height: rowHeight)
                    }
                }.fixedSize()
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 18) {
                        ForEach(report.team.members) { member in
                            VStack(spacing: 0) {
                                VStack(spacing: 2) {
                                    PokemonSprite(catalog.effectiveSpecies(for: member.set), set: member.set, size: 36)
                                    Text(report.base.names[member.id] ?? member.set.species).font(.caption.bold())
                                }.frame(height: max(headerHeight, 56))
                                ForEach(PokeType.allCases, id: \.self) { type in
                                    cell(type, member: member, named: false).frame(height: rowHeight)
                                }
                            }.fixedSize()
                        }
                    }
                }
            }.font(.subheadline)
        }
    }

    private func cell(_ type: PokeType, member: Member, named: Bool) -> some View {
        let value = report.defense[type]?.multipliers[member.id]
        let base = report.base.defense[type]?.multipliers[member.id]
        let name = report.base.names[member.id] ?? member.set.species
        let hidden = hideNeutral && value == 1
        let label = (base != value ? multiplierText(base) + " → " : "") + multiplierText(value)
        let weak = (value ?? 1) >= 2
        let source = report.hits[type]?[member.id]?.ability.flatMap { catalog.abilities[$0]?.name }
        let spoken = "\(type.rawValue) against \(name), \(label)" + (source.map { ", " + $0 } ?? "")
        return HStack {
            if named {
                AnalysisPokemonLabel(member, report: report, catalog: catalog)
                Spacer()
            }
            VStack(alignment: named ? .trailing : .center, spacing: 0) {
                Text(hidden ? "" : label)
                    .monospacedDigit()
                    .fontWeight(weak ? .bold : .regular)
                    .foregroundStyle(weak ? warningColor : Color.primary)
                if let source, !hidden { Text(source).font(.caption2).foregroundStyle(.secondary) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityHidden(hidden)
    }
}
