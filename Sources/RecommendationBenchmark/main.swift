import Foundation
import PokelyticsCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main
struct Benchmark {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let runs = Int(environment["POKELYTICS_BENCHMARK_RUNS"] ?? "30"), runs > 0 else {
            throw Failure("POKELYTICS_BENCHMARK_RUNS must be a positive integer.")
        }
        let start = ContinuousClock.now
        let catalog = try Catalog.bundled()
        let index = RecommendationIndex(catalog: catalog)
        let load = milliseconds(start.duration(to: .now))
        print("Desktop · \(host) · \(ProcessInfo.processInfo.operatingSystemVersionString) · \(ProcessInfo.processInfo.activeProcessorCount) CPUs")
        #if DEBUG
        print("Configuration · debug")
        #else
        print("Configuration · release")
        #endif
        print("Revision · \(catalog.revision) · \(AnalysisContext.version)")
        print("Cold SQLite load and feature compilation · \(format(load)) ms")
        print("First runs excluded from warm percentiles. Times in ms. RSS is the process high-water mark in KiB.")
        print("First result measures engine discovery of a complete solution. Completion measures return to the caller.")
        if runs < 30 { print("Smoke run only · fewer than 30 warm trials") }
        try await swaps(catalog, index, runs: runs)
        try await additions(catalog, index, runs: runs)
        try await edits(catalog, runs: runs)
        print("Peak process RSS · \(try peakRSS()) KiB")
    }

    static var host: String {
        #if canImport(Darwin)
        func systemValue(_ name: String) -> String {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
            var bytes = [UInt8](repeating: 0, count: size)
            guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "unknown" }
            return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return systemValue("hw.model") + " · " + systemValue("machdep.cpu.brand_string")
        #else
        var info = utsname()
        guard uname(&info) == 0 else { return "unknown" }
        return withUnsafeBytes(of: info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        #endif
    }

    static func peakRSS() throws -> Int {
        var usage = rusage()
        #if canImport(Darwin)
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw Failure("getrusage failed.") }
        return Int(usage.ru_maxrss) / 1024
        #else
        guard getrusage(Int32(RUSAGE_SELF.rawValue), &usage) == 0 else { throw Failure("getrusage failed.") }
        return Int(usage.ru_maxrss)
        #endif
    }

    static func milliseconds(_ duration: Duration) -> Double {
        let c = duration.components
        return Double(c.seconds) * 1_000 + Double(c.attoseconds) / 1e15
    }

    static func format(_ value: Double) -> String { String(format: "%.3f", value) }

    // Nearest rank keeps the upper tail visible with only 30 observations.
    static func summary(_ samples: [Double]) -> String {
        let sorted = samples.sorted()
        guard !sorted.isEmpty else { return "n/a" }
        func percentile(_ p: Double) -> String { format(sorted[Int(ceil(Double(sorted.count) * p)) - 1]) }
        return "p50=\(percentile(0.5)) p95=\(percentile(0.95))"
    }

    static func swaps(_ catalog: Catalog, _ index: RecommendationIndex, runs: Int) async throws {
        let sets = catalog.sets.filter(\.validated).sorted { $0.id < $1.id }
        var species = Set<Int>(), members = [Member]()
        for entry in sets {
            guard let number = catalog.species[entry.set.species]?.num, species.insert(number).inserted else { continue }
            members.append(Member(set: entry.set))
            if members.count == 6 { break }
        }
        guard members.count == 6 else { throw Failure("The benchmark needs six distinct validated builds.") }
        let team = Team(name: "Benchmark", catalogRevision: catalog.revision, members: members)
        let request = RecommendationRequest(team: team)
        print("Swap roster · \(members.map(\.set.species).joined(separator: ", "))")
        try await timeSwap("Actual pool", request, catalog, index, runs: runs)

        // Repeated records measure enumeration overhead without changing legality.
        let expandedSets = (0..<500).map { row in
            let entry = sets[row % sets.count]
            return CatalogSet(id: "\(entry.id)-bench-\(row)", purpose: entry.purpose,
                              set: entry.set, validated: entry.validated, source: entry.source)
        }
        let expanded = copy(catalog, sets: expandedSets)
        let scaledIndex = RecommendationIndex(catalog: expanded)
        try await timeSwap("Scaled 500-record pool", request, expanded, scaledIndex, runs: runs)
        var filters = SearchOptions(mode: .swap)
        filters.resist = [.ground, .water]
        filters.requiredRoles = [.hazardRemoval]
        let constrained = RecommendationRequest(team: team, options: filters)
        try await timeSwap("Scaled pool, resist Ground and Water and keep removal",
                           constrained, expanded, scaledIndex, runs: runs)
        try await cancelSearch("Swap", request, expanded, scaledIndex, after: .milliseconds(10))
    }

    static func cancelSearch(_ label: String, _ request: RecommendationRequest, _ catalog: Catalog,
                             _ index: RecommendationIndex, after delay: Duration) async throws {
        let task = Task { try await RecommendationEngine.search(request, catalog: catalog, index: index) }
        try await Task.sleep(for: delay)
        let cancelStart = ContinuousClock.now
        task.cancel()
        do {
            _ = try await task.value
            print("\(label) completed before cancellation could be measured.")
        } catch is CancellationError {
            print("\(label) cancellation · \(format(milliseconds(cancelStart.duration(to: .now)))) ms")
        }
    }

    static func timeSwap(_ label: String, _ request: RecommendationRequest, _ catalog: Catalog,
                         _ index: RecommendationIndex, runs: Int) async throws {
        var samples = [Double](), count = 0
        for trial in 0...runs {
            let start = ContinuousClock.now
            let report = try await RecommendationEngine.search(request, catalog: catalog, index: index)
            let elapsed = milliseconds(start.duration(to: .now))
            guard !report.ranked.isEmpty, request.mode == .swap, report.ranked.allSatisfy({ choice in
                choice.outgoingID != nil && request.options.requiredRoles.allSatisfy { choice.after.roles[$0]?.isEmpty == false }
            }) else { throw Failure(report.message ?? "Unexpected swap result in \(label).") }
            if trial == 0 {
                count = report.ranked.count
                print("\(label) · first run \(format(elapsed))")
            } else {
                guard report.ranked.count == count else { throw Failure("Unstable swap count in \(label).") }
                samples.append(elapsed)
            }
        }
        print("\(label) · warm n=\(runs) \(summary(samples)) · \(catalog.sets.count) sets × 6 slots · eligible=\(count)")
    }

    /// Model the Builder's default query with its shared in-memory index. Leave
    /// the first pick unfinished while accepting real builds into the other slots.
    static func additions(_ catalog: Catalog, _ index: RecommendationIndex, runs: Int) async throws {
        var team = Team(catalogRevision: catalog.revision, members: [Member(set: PokemonSet(species: "kingambit"))])
        for size in 1...5 {
            let label = "Add · \(size) " + (size == 1 ? "species only" : "members, mixed draft")
            let evidence: RecommendationEvidence = size == 1 ? .typesOnly : .knownMoves
            let request = RecommendationRequest(team: team)
            let first = try await RecommendationEngine.search(request, catalog: catalog, index: index)
            guard let choice = first.ranked.first, choice.evidence == evidence, choice.validation == .draft,
                  choice.outgoingID == nil else { throw Failure(first.message ?? "No draft choice in \(label).") }
            if size == 1 || size == 3 || size == 5 {
                let ids = first.ranked.map(\.id)
                var samples = [Double]()
                for _ in 0..<runs {
                    let next = RecommendationRequest(team: team)
                    let start = ContinuousClock.now
                    let report = try await RecommendationEngine.search(next, catalog: catalog, index: index)
                    samples.append(milliseconds(start.duration(to: .now)))
                    guard report.requestID == next.id, report.ranked.map(\.id) == ids else {
                        throw Failure("Stale or unstable additions in \(label).")
                    }
                }
                print("\(label) · warm n=\(runs) \(summary(samples)) · eligible=\(ids.count) · first=\(choice.incoming.id)")
                try await cancelSearch(label, request, catalog, index, after: .milliseconds(1))
            }
            _ = try RecommendationEngine.apply(choice, currentRequest: request, team: &team, catalog: catalog)
        }
    }

    /// Keep the same source revision for benchmark-only template restrictions.
    /// No altered catalog is persisted or shared with an index for the original pool.
    static func copy(_ catalog: Catalog, sets: [CatalogSet]) -> Catalog {
        Catalog(revision: catalog.revision, species: catalog.species, moves: catalog.moves, items: catalog.items,
                abilities: catalog.abilities, natures: catalog.natures, sets: sets, learnsets: catalog.learnsets,
                aliases: catalog.aliases, complete: catalog.complete, sourceRevision: catalog.sourceRevision)
    }

    static func edits(_ catalog: Catalog, runs: Int) async throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/ground-six.txt")
        let active = Team()
        let source = ImportPreview(text: try String(contentsOf: file, encoding: .utf8), mode: .newTeam,
                                   active: active, catalog: catalog)
        let team = try source.confirmed(against: active)
        guard team.members.map(\.set.species) == ["kingambit", "irontreads", "dragonite", "primarina", "dragapult", "clefable"]
        else { throw Failure("The Fault Line roster changed.") }
        let target = AnalysisIntent.attackers(.species("corviknight"))
        let goal = EditGoal(metric: target, desired: 2)
        let dragon = team.members[2].id, clefable = team.members[5].id
        let original = EditRequest(team: team, goal: goal)
        try await timeEdit("Original six", original, catalog, runs: runs) { report in
            report.progress.members == 6 && report.results.first?.beforeCount == 1 && report.results.first?.afterCount == 2
        }
        try await timeEdit("Original six", original, catalog, runs: runs, deep: true) { report in
            report.progress.composed > 0 && report.progress.members == 6 && !report.results.isEmpty
        }

        guard let bulky = catalog.sets.first(where: { $0.id == "slowkinggalar-pivot" }),
              let moves = catalog.learnsets[bulky.set.species], moves.count >= 90 else {
            throw Failure("Missing large learnset.")
        }
        let single = Team(catalogRevision: catalog.revision, members: [Member(set: bulky.set)])
        let large = EditRequest(team: single, goal: EditGoal(metric: target, desired: 1), allowed: [.move])
        try await timeEdit("Large learnset", large, catalog, runs: runs) { report in
            report.progress.generated >= (moves.count - 4) * 4 && report.limited && !report.results.isEmpty
        }

        func locked(except slots: Set<Int>) -> Team {
            var copy = team
            for i in copy.members.indices { copy.members[i].locked = !slots.contains(i) }
            return copy
        }
        let five = locked(except: [2])
        try await timeEdit("Five locks", EditRequest(team: five, goal: goal), catalog, runs: runs) {
            $0.progress.members == 1 && $0.results.first?.edits.map(\.memberID) == [dragon]
        }
        let oneSlot = EditField.all.subtracting([.move(3)])
        let narrow = EditRequest(team: five, goal: goal, protected: [dragon: oneSlot],
                                 allowed: [.move], movePool: [dragon: ["firepunch"]])
        try await timeEdit("Narrow goal", narrow, catalog, runs: runs) {
            $0.progress.generated == 1 && $0.results.first?.edits.first?.proposed.moves[3] == "firepunch"
        }

        // Both individual replacements are legal in the negative control.
        // Together they remove both hazard setters, so only partials may survive.
        for loss in [true, false] {
            let slot = loss ? 1 : 2, id = team.members[slot].id
            let pair = EditRequest(team: locked(except: [slot, 5]), goal: EditGoal(metric: target, desired: 3),
                constraints: [EditGoal(metric: .role(.hazards), desired: 1), EditGoal(metric: .role(.hazardRemoval), desired: 1)],
                protected: [id: EditField.all.subtracting([.move(loss ? 1 : 3)]),
                            clefable: EditField.all.subtracting([.move(2)])],
                allowed: [.move], movePool: [id: [loss ? "voltswitch" : "firepunch"], clefable: ["thunderbolt"]])
            try await timeEdit(loss ? "No qualifying plan" : "Coordinating pair", pair, catalog, runs: runs) { report in
                guard report.progress.depth == 2 else { return false }
                if loss { return report.results.isEmpty && report.partials.count == 2 }
                return report.results.first?.edits.count == 2 && report.results.first?.afterCount == 3
            }
        }

        var slow = five
        slow.members[2].set.evs = Stats(hp: 252, atk: 252, spd: 4)
        let speed = EditRequest(team: slow, goal: EditGoal(metric: .speed(270), desired: 1, memberID: dragon),
                                allowed: [.nature, .evs])
        let restricted = copy(catalog, sets: catalog.sets.filter {
            $0.set.species != "dragonite" || $0.id == "dragonite-dance"
        })
        let quick = try await EditSearch.quick(speed, catalog: restricted)
        guard quick.results.isEmpty else { throw Failure("A single edit bypassed the same-member combination.") }
        try await timeEdit("Same member", speed, restricted, runs: runs, deep: true) {
            $0.results.contains { plan in
                plan.edits.count == 1 && plan.edits[0].fields == [.nature, .evs] && plan.edits[0].proposed.nature == "jolly"
                    && plan.before.speeds[dragon]?.effective == 196 && plan.after.speeds[dragon]?.effective == 284
            }
        }

        let thresholds = try team.members.map { member in
            guard let speed = SpeedAnalyzer.line(set: member.set, catalog: catalog).effective else {
                throw Failure("Missing baseline Speed for \(member.set.species).")
            }
            return EditGoal(metric: .speed(speed), desired: 1, memberID: member.id)
        }
        let six = EditRequest(team: team, goal: thresholds[0], constraints: Array(thresholds.dropFirst()), allowed: [.item])
        try await timeEdit("All six", six, catalog, runs: runs, deep: true) {
            guard let plan = $0.results.first else { return false }
            return $0.progress.depth == 6 && plan.edits.count == 6 && plan.edits.allSatisfy { $0.proposed.item == "choicescarf" }
        }
        try await cancellation(original, catalog, runs: runs)
    }

    static func timeEdit(_ label: String, _ request: EditRequest, _ catalog: Catalog, runs: Int,
                         deep: Bool = false, verify: (EditReport) -> Bool) async throws {
        let title = label + (deep ? " · Deep" : " · Quick")
        var samples = [Double](), first = [Double](), expected = [String]()
        var counters = ""
        for trial in 0...runs {
            let start = ContinuousClock.now
            let report = try await (deep ? DeepEditSearch.run(request, catalog: catalog)
                                         : EditSearch.quick(request, catalog: catalog))
            let elapsed = milliseconds(start.duration(to: .now))
            guard verify(report) else { throw Failure("Unexpected path in \(title).") }
            let ids = (report.results + report.partials).map(\.id)
            let p = report.progress
            let row = "members=\(p.members) generated=\(p.generated) shortlisted=\(p.shortlisted) evaluated=\(p.evaluated) " +
                "pruned=\(p.pruned) composed=\(p.composed) depth=\(p.depth) complete=\(report.results.count) partial=\(report.partials.count)"
            if trial == 0 {
                counters = row
                expected = ids
                print("\(title) · first run \(format(elapsed)) · \(report.limits)")
            } else {
                guard ids == expected, row == counters else { throw Failure("Unstable ordering or counts in \(title).") }
                samples.append(elapsed)
                if let discovery = p.firstResultSeconds { first.append(discovery * 1000) }
            }
        }
        print("\(title) · warm n=\(runs) \(summary(samples)) · first \(summary(first)) · \(counters) · peakRSS=\(try peakRSS())")
    }

    static func cancellation(_ request: EditRequest, _ catalog: Catalog, runs: Int) async throws {
        var samples = [Double]()
        for _ in 0..<runs {
            // Cancel after real composition begins, rather than measuring task startup.
            let (events, progress) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let worker = Task {
                defer { progress.finish() }
                return try await DeepEditSearch.run(request, catalog: catalog) {
                    if $0.composed >= 128 { progress.yield(()) }
                }
            }
            for await _ in events { break }
            let start = ContinuousClock.now
            worker.cancel()
            do {
                _ = try await worker.value
                throw Failure("Deep search ended before cancellation.")
            } catch is CancellationError {
                samples.append(milliseconds(start.duration(to: .now)))
            }
        }
        print("Deep cancellation · warm n=\(runs) \(summary(samples))")
    }
}
