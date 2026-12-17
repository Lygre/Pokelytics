import PokelyticsCore
import SwiftUI

/// Defense uses teal and rose, coverage uses blue and amber. Keep the text
/// opaque so its contrast does not depend on the containing button's tint.
struct ScoreChangeStyle: ShapeStyle {
    let metric: ScoreMetric
    let direction: ScoreNote.Direction?

    init(_ metric: ScoreMetric, quarterPoints: Int) {
        self.metric = metric
        direction = quarterPoints == 0 ? nil : (quarterPoints > 0 ? .gain : .loss)
    }

    init(_ change: Contribution) {
        self.init(change.metric, quarterPoints: change.quarterPoints)
    }

    init(_ note: ScoreNote) {
        metric = note.metric
        direction = note.direction
    }

    func resolve(in environment: EnvironmentValues) -> Color {
        guard let direction else { return .primary }
        let dark = environment.colorScheme == .dark
        let rgb: Int
        switch (metric, direction) {
        case (.defense, .gain):  rgb = dark ? 0x8CDCCB : 0x155E57
        case (.defense, .loss):  rgb = dark ? 0xF6ACBC : 0x913953
        case (.coverage, .gain): rgb = dark ? 0xA8CBFF : 0x305789
        case (.coverage, .loss): rgb = dark ? 0xF5C58F : 0x7E4A1E
        case (.role, _): return .primary
        }
        func channel(_ shift: Int) -> Double {
            let value = Double((rgb >> shift) & 255) / 255
            guard environment.colorSchemeContrast == .increased else { return value }
            return value + ((dark ? 1 : 0) - value) * 0.2
        }
        return Color(red: channel(16), green: channel(8), blue: channel(0))
    }
}

func points(_ quarterPoints: Int) -> String {
    quarterPoints == 0 ? "0.00" : String(format: "%+.2f", Double(quarterPoints) / 4)
}

/// Show only assessed subtotals, even when the strongest change is a role.
/// The visible labels and signs carry the same information as the colors.
struct TypingScoreSummary: View {
    let score: ScoreBreakdown

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { metrics }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 3) { metrics }
        }
        .font(.subheadline.weight(.semibold).monospacedDigit())
    }

    @ViewBuilder private var metrics: some View {
        ForEach([ScoreMetric.defense, .coverage], id: \.self) { metric in
            if let delta = score.quarterPoints(for: metric) {
                Text(metric.rawValue.capitalized + " " + points(delta))
                    .foregroundStyle(ScoreChangeStyle(metric, quarterPoints: delta))
            }
        }
    }
}

struct ScoreNoteLabel: View {
    let note: ScoreNote

    var body: some View {
        Text(note.text).foregroundStyle(ScoreChangeStyle(note))
    }
}

struct ScoreExplanation: View {
    let change: Contribution

    var body: some View {
        Text(points(change.quarterPoints) + " · " + change.explanation)
            .foregroundStyle(ScoreChangeStyle(change))
    }
}
