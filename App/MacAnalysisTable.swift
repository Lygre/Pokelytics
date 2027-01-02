#if os(macOS)
import PokelyticsCore
import SwiftUI

/// Keep a type selected by identity while the columns reorder or abilities
/// change. Counts come from the same report as the evidence below the table.
struct MacAnalysisRow: Identifiable {
    let id: PokeType
    let summary: String
    let weak, fourfold, resistant, immune, neutral: Int
    let attackers, stabAttackers, moves: Int
    var name: String { id.rawValue.capitalized }

    static func rows(for report: TeamReport, sortedBy order: [KeyPathComparator<Self>]) -> [Self] {
        PokeType.allCases.map { Self(type: $0, report: report) }.sorted(using: order)
    }

    private init(type: PokeType, report: TeamReport) {
        id = type
        let defense = report.defense[type]
        summary = defense.map(defenseSummary) ?? ""
        weak = defense?.weak ?? 0
        fourfold = defense?.fourfold ?? 0
        resistant = defense?.resistant ?? 0
        immune = defense?.immune ?? 0
        neutral = defense?.neutral ?? 0
        let offense = report.base.offense[type]
        attackers = offense?.count ?? 0
        stabAttackers = offense?.stabMoves.count ?? 0
        moves = offense?.moves.values.reduce(0) { $0 + $1.count } ?? 0
    }
}

struct MacAnalysisTable: View {
    let report: TeamReport
    let weakness: Bool
    @Binding var selection: PokeType?
    @Binding var sortOrder: [KeyPathComparator<MacAnalysisRow>]

    private var rows: [MacAnalysisRow] {
        MacAnalysisRow.rows(for: report, sortedBy: sortOrder)
    }

    var body: some View {
        Group {
            if weakness {
                Table(rows, selection: $selection, sortOrder: $sortOrder) {
                    TableColumn("Incoming", value: \.name) { row in
                        TypeBadge(row.id)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("defense-" + row.id.rawValue)
                            .accessibilityValue(row.summary)
                    }.width(min: 100)
                    TableColumn("Weak", value: \.weak) { Text($0.weak, format: .number) }
                    TableColumn("4×", value: \.fourfold) { Text($0.fourfold, format: .number) }
                    TableColumn("Resistant", value: \.resistant) { Text($0.resistant, format: .number) }
                    TableColumn("Immune", value: \.immune) { Text($0.immune, format: .number) }
                    TableColumn("Neutral", value: \.neutral) { Text($0.neutral, format: .number) }
                }
                .accessibilityIdentifier("weakness-table")
            } else {
                Table(rows, selection: $selection, sortOrder: $sortOrder) {
                    TableColumn("Defender", value: \.name) { row in
                        TypeBadge(row.id)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("coverage-" + row.id.rawValue)
                            .accessibilityValue("\(row.attackers) attackers")
                    }.width(min: 100)
                    TableColumn("Attackers", value: \.attackers) { Text($0.attackers, format: .number) }
                    TableColumn("STAB attackers", value: \.stabAttackers) { Text($0.stabAttackers, format: .number) }
                    TableColumn("Equipped moves", value: \.moves) { Text($0.moves, format: .number) }
                }
                .accessibilityIdentifier("coverage-table")
            }
        }
        .monospacedDigit()
        .onAppear {
            if sortOrder.isEmpty {
                sortOrder = weakness ? [KeyPathComparator(\.weak, order: .reverse)] : [KeyPathComparator(\.attackers)]
            }
            if selection == nil { selection = rows.first?.id }
        }
    }
}
#endif
