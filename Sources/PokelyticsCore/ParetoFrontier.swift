import Foundation

public enum PlanError: LocalizedError {
    case invalidAxes, invalidGoal(String)

    public var errorDescription: String? {
        switch self {
        case .invalidAxes: "Choose one or more available measures in their original order."
        case .invalidGoal(let reason): reason
        }
    }
}

public struct ParetoFrontier: Sendable {
    public let axes: [PlanAxis]
    /// Efficient vectors in ascending signed lexicographic order.
    public let vectors: [PlanVector]
    /// Includes dominated vectors too, with every matching build in canonical key order.
    public let groups: [PlanVector: [PlanRow]]
    public let witnesses: [PlanVector: PlanVector]
    public let count: Int
    private let first: PlanRow?
    private let scales: [Double]

    init(rows: [PlanRow], axes: [PlanAxis], pins: Int) throws {
        self.axes = axes
        scales = axes.map { $0.scale(pinCount: pins) }
        var groups = [PlanVector: [PlanRow]]()
        for row in rows {
            try Task.checkCancellation()
            guard let vector = row.vector(axes: axes) else { throw PlanError.invalidAxes }
            groups[vector, default: []].append(row)
        }
        let (efficient, dominated) = try Self.survivors(groups.keys)
        var total = 0
        for key in groups.keys {
            try Task.checkCancellation()
            if dominated[key] == nil { total += groups[key]?.count ?? 0 }
            try groups[key]?.sort {
                try Task.checkCancellation()
                return $0.key < $1.key
            }
        }
        self.groups = groups
        witnesses = dominated
        vectors = efficient
        count = total
        first = try rows.first { row in
            try Task.checkCancellation()
            guard let vector = row.vector(axes: axes) else { return false }
            return dominated[vector] == nil
        }
    }

    /// Descending lexicographic order puts all possible dominators before the
    /// vector under consideration. The first survivor that dominates a point
    /// is a deterministic, efficient explanation of the exclusion.
    static func survivors(_ input: some Sequence<PlanVector>) throws
    -> (vectors: [PlanVector], witnesses: [PlanVector: PlanVector]) {
        var unique = Set<PlanVector>()
        for vector in input {
            try Task.checkCancellation()
            unique.insert(vector)
        }
        let ordered = try unique.sorted {
            try Task.checkCancellation()
            return $0 > $1
        }
        var result = [PlanVector](), witnesses = [PlanVector: PlanVector]()
        outer: for vector in ordered {
            try Task.checkCancellation()
            for (i, earlier) in result.enumerated() {
                if i.isMultiple(of: 64) { try Task.checkCancellation() }
                if earlier.dominates(vector) {
                    witnesses[vector] = earlier
                    continue outer
                }
            }
            result.append(vector)
        }
        return (result.reversed(), witnesses)
    }

    /// Start with Standard's best efficient plan. Then maximize the distance
    /// from the closest card already shown. Never use this sample for dominance.
    public func explore(limit: Int = 3) -> [PlanRow] {
        guard limit > 0, let first, let initial = first.vector(axes: axes) else { return [] }
        var chosen = [first], seen = Set([first.speciesKey])
        var latest = initial, nearest = [PlanVector: Double]()
        while chosen.count < min(limit, vectors.count) {
            var best: (PlanVector, PlanRow)?
            var distance = -Double.infinity
            for vector in vectors {
                var squared = 0.0
                for i in scales.indices {
                    let delta = Double(vector.values[i] - latest.values[i]) / scales[i]
                    squared += delta * delta
                }
                let value = min(nearest[vector] ?? .infinity, squared)
                nearest[vector] = value
                guard value > 0, value >= distance, let group = groups[vector],
                      let row = group.first(where: { !seen.contains($0.speciesKey) }) ?? group.first else { continue }
                if value == distance, let best,
                   !seen.contains(best.1.speciesKey) || seen.contains(row.speciesKey) { continue }
                distance = value
                best = (vector, row)
            }
            guard let best else { break }
            latest = best.0
            chosen.append(best.1)
            seen.insert(best.1.speciesKey)
        }
        return chosen
    }
}
