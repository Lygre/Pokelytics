import Foundation
import PokelyticsCore

/// Maximum combinations, excluding atom generation, evaluation and reporting.
/// Grow the beam geometrically only until it fills, then add its flat tail at
/// once. Saturating arithmetic also handles synthetic Int.max inputs.
struct TraceBound: Codable, Sendable {
    let within, cross, composed: Int
    init(_ budget: SearchBudget, members: Int, final: Int? = nil) {
        func add(_ x: Int, _ y: Int) -> Int {
            let (n, overflow) = x.addingReportingOverflow(y)
            return overflow ? .max : n
        }
        func multiply(_ x: Int, _ y: Int) -> Int {
            let (n, overflow) = x.multipliedReportingOverflow(by: y)
            return overflow ? .max : n
        }
        let branch = add(max(1, final ?? budget.perMember), 1)
        var remaining = max(0, members), width = 1, attempts = 0
        while remaining > 0 && width < budget.beam {
            width = multiply(width, branch)
            attempts = add(attempts, width)
            remaining -= 1
        }
        within = budget.states - min(10_000, 2 * (budget.states / 5))
        cross = add(attempts, multiply(remaining, multiply(branch, budget.beam)))
        composed = min(budget.states, add(within, cross))
    }
}

/// Ordered evidence and compact stage counts are persisted. Transient prefix
/// sets used for attribution stay out of the artifact and timed path.
struct TraceSummary: Codable, Sendable {
    struct Cut: Codable, Sendable {
        let kept, dropped: Int
    }
    struct Within: Codable, Sendable {
        var attempts = 0, duplicates = 0, invalid = 0, built = 0, satisfying = 0
        var frontier: Cut?
    }
    struct MemberStats: Codable, Sendable {
        var atoms = 0, bundles = 0, templates = 0, speedExclusions = 0
        var quickPairs = [String]()
        var fields = [Int: Cut]()
        var allocation, localLimitDepth: Int?
        var within = [Int: Within]()
        var finalList: Cut?
        var satisfyingBuilt = 0, satisfyingRetained = 0
    }
    struct Cross: Codable, Sendable {
        var attempts = 0, unchanged = 0, leaders = 0, dropped = 0
    }

    var version = 1
    var members = [String: MemberStats]()
    var cross = [Int: Cross]()
    var globalLimitDepth: Int?
    var evaluated = 0
    var accepted = [ReferenceRank]()
    var returned = [String]()
    // One-based evaluation numbers, including rejects. Best is the best
    // partial when no complete plan was reached.
    var first, best, firstPartial: Int?
}

struct Trace: Sendable {
    private(set) var summary = TraceSummary()
    private(set) var examined = Set<String>()
    private(set) var complete = Set<String>()
    private(set) var partial = Set<String>()
    var accepted: [ReferenceRank] { summary.accepted }
    var returned: [String] { summary.returned }
    var first: Int? { summary.first }
    var best: Int? { summary.best }

    private var bestRank: ReferenceRank?
    private var order = [String]()
    private var atoms = Set<String>(), excluded = Set<String>(), fieldChoices = Set<String>()
    private var duplicatePrefixes = Set<String>()
    private var built = Set<String>(), satisfying = Set<String>(), frontier = Set<String>(), final = Set<String>()
    private var attempts = [Int: Set<String>](), survivors = [Int: Set<String>]()
    private let depth: Int?

    private init(depth: Int?) { self.depth = depth }

    static func quick(_ request: EditRequest, catalog: Catalog) async throws -> (report: EditReport, trace: Trace) {
        var trace = Trace(depth: nil)
        let report = try EditSearch.quick(request, catalog: catalog, observe: { trace.record($0) })
        trace.summary.returned = (report.results + report.partials).map(\.id)
        return (report, trace)
    }

    static func deep(_ request: EditRequest, catalog: Catalog, budget: SearchBudget,
                     experiment: EditExperiment = .init()) async throws -> (report: EditReport, trace: Trace) {
        var trace = Trace(depth: budget.fields)
        let report = try DeepEditSearch.search(request, catalog: catalog, budget: budget,
                                               shortlists: experiment.hooks(for: request), observe: { trace.record($0) })
        trace.summary.returned = (report.results + report.partials).map(\.id)
        return (report, trace)
    }

    private mutating func record(_ event: EditTraceEvent) {
        switch event {
        case let .atom(id, key, fields, template, speedExcluded, meets):
            let member = id.uuidString
            summary.members[member, default: .init()].atoms += 1
            if fields > 1 { summary.members[member]?.bundles += 1 }
            if template { summary.members[member]?.templates += 1 }
            if speedExcluded {
                summary.members[member]?.speedExclusions += 1
                excluded.insert(key)
                return
            }
            atoms.insert(key)
            if meets {
                satisfying.insert(key)
                summary.members[member]?.satisfyingBuilt += 1
            }
        case let .quickPairs(id, keys):
            summary.members[id.uuidString, default: .init()].quickPairs = keys
        case let .allocation(id, count):
            order.append(id.uuidString)
            summary.members[id.uuidString]?.allocation = count
        case let .field(id, index, input, kept):
            fieldChoices.formUnion(kept)
            summary.members[id.uuidString]?.fields[index] = .init(kept: kept.count, dropped: input - kept.count)
        case let .within(id, depth, key, duplicate, meets):
            let member = id.uuidString
            summary.members[member]?.within[depth, default: .init()].attempts += 1
            if duplicate {
                summary.members[member]?.within[depth]?.duplicates += 1
                if let key { duplicatePrefixes.insert(key) }
            } else if let key {
                built.insert(key)
                summary.members[member]?.within[depth]?.built += 1
                if meets {
                    satisfying.insert(key)
                    summary.members[member]?.within[depth]?.satisfying += 1
                    summary.members[member]?.satisfyingBuilt += 1
                }
            } else { summary.members[member]?.within[depth]?.invalid += 1 }
        case let .localLimit(id, depth):
            summary.members[id.uuidString]?.localLimitDepth = depth
        case let .frontier(id, depth, keys):
            frontier.formUnion(keys)
            let input = summary.members[id.uuidString]?.within[depth]?.built ?? 0
            summary.members[id.uuidString]?.within[depth, default: .init()].frontier =
                .init(kept: keys.count, dropped: input - keys.count)
        case let .finalList(id, keys):
            final.formUnion(keys)
            guard let stats = summary.members[id.uuidString] else { return }
            let input = stats.atoms - stats.speedExclusions + stats.within.values.reduce(0) { $0 + $1.built }
            summary.members[id.uuidString]?.finalList = .init(kept: keys.count, dropped: input - keys.count)
            summary.members[id.uuidString]?.satisfyingRetained = keys.filter(satisfying.contains).count
        case let .cross(depth, key, unchanged):
            attempts[depth, default: []].insert(key)
            summary.cross[depth, default: .init()].attempts += 1
            if unchanged { summary.cross[depth]?.unchanged += 1 }
        case let .globalLimit(depth):
            if summary.globalLimitDepth == nil { summary.globalLimitDepth = depth }
        case let .beam(depth, leaders, dropped, kept):
            survivors[depth] = Set(kept)
            summary.cross[depth, default: .init()].leaders = leaders
            summary.cross[depth]?.dropped = dropped
        case let .examined(key):
            summary.evaluated += 1
            examined.insert(key)
        case let .accepted(gap, members, lost, fields, points, key, evaluation):
            let rank = ReferenceRank(gap: gap, members: members, lost: lost, fields: fields, points: points, key: key)
            summary.accepted.append(rank)
            if gap == 0 {
                complete.insert(key)
                if summary.first == nil { summary.first = evaluation }
            } else {
                partial.insert(key)
                if summary.firstPartial == nil { summary.firstPartial = evaluation }
            }
            if bestRank.map({ rank < $0 }) ?? true {
                bestRank = rank
                summary.best = evaluation
            }
        }
    }
}

extension Trace {
    /// Attribute a missing exact key without mistaking a discarded generation
    /// path for a discarded roster. Production permits a direct bundle OR a
    /// unique increasing-field product, followed by exactly one teammate path.
    func blocker(_ key: String, quick: Trace? = nil) -> String {
        if let quick, quick.examined.contains(key) {
            if quick.returned.contains(key) { return "Quick coverage" }
            if quick.complete.contains(key) || quick.partial.contains(key) { return "Quick display limit" }
            return "unresolved"
        }
        if returned.contains(key) { return "returned" }
        if complete.contains(key) || partial.contains(key) { return "display limit" }
        if examined.contains(key) { return "unresolved" }

        let edits = key.split(separator: ";").map(String.init)
        guard !edits.isEmpty else { return "unresolved" }
        if !excluded.isDisjoint(with: edits) { return "Speed exclusion" }
        guard let depth else {
            if edits.count > 2 { return "Quick member count" }
            if !atoms.isSuperset(of: edits) { return "Quick atomic scope" }
            let pairs = Set(summary.members.values.flatMap(\.quickPairs))
            return edits.count == 2 && !pairs.isSuperset(of: edits) ? "Quick pair shortlist" : "unresolved"
        }

        var byMember = [String: String]()
        for edit in edits {
            guard let id = edit.split(separator: "#").last.map(String.init),
                  order.contains(id), byMember.updateValue(edit, forKey: id) == nil else { return "unresolved" }
        }
        // Member generation, local cap and final shortlist happen serially,
        // before any teammate combinations. Check in actual processing order.
        for id in order {
            guard let edit = byMember[id], !final.contains(edit) else { continue }
            if atoms.contains(edit) || built.contains(edit) { return "final member shortlist" }
            return compositionBlocker(edit, depth: depth, local: summary.members[id]?.localLimitDepth)
        }

        var prefix = [String]()
        for (index, id) in order.enumerated() {
            if let edit = byMember[id] { prefix.append(edit) }
            let step = index + 1, path = prefix.sorted().joined(separator: ";")
            guard attempts[step]?.contains(path) == true else {
                if let limit = summary.globalLimitDepth, step >= limit { return "global allowance" }
                return "unresolved"
            }
            // A changed prefix is evaluated immediately with its suffix unchanged.
            // Losing it at this or any later beam cut cannot explain a miss.
            if prefix.count == edits.count { return "unresolved" }
            if survivors[step]?.contains(path) != true { return "beam at member \(step)" }
        }
        return "unresolved"
    }

    private func compositionBlocker(_ key: String, depth: Int, local: Int?) -> String {
        let components = key.split(separator: "#").map(String.init)
        guard components.count >= 4, let species = components.first, let id = components.last else {
            return "unresolved"
        }
        let fields = components.dropFirst().dropLast()
        if fields.count > depth { return "field depth" }
        for field in fields {
            let atom = "\(species)#\(field)#\(id)"
            if excluded.contains(atom) { return "Speed exclusion" }
            guard atoms.contains(atom) else { return "unresolved" }
            if !fieldChoices.contains(atom) { return "per-field shortlist" }
        }
        for n in 2...fields.count {
            let prefix = species + "#" + fields.prefix(n).joined(separator: "#") + "#" + id
            if !built.contains(prefix) {
                // A bundle is eligible directly, but seen suppresses the same
                // prefix as an independent product that could have been extended.
                if duplicatePrefixes.contains(prefix) && atoms.contains(prefix) { return "bundle duplicate prefix" }
                if let local, n >= local { return "local allowance" }
                return "unresolved"
            }
            if n < fields.count && !frontier.contains(prefix) {
                if local == n { return "local allowance" }
                return "frontier at depth \(n)"
            }
        }
        return "unresolved"
    }
}
