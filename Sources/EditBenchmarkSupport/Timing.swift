import Foundation
import PokelyticsCore

private struct Trial: Codable {
    let version, block, position: Int
    let id, policy, configurationSHA256: String
    let quickMS, reusedDeepMS, freshPairMS: Double
    let quickDiscoveryMS, deepDiscoveryMS: Double?
    let quick, deep: [String]
    let composed, evaluated: Int
}

private struct Cancellation: Codable {
    let version, block: Int
    let policy: String
    let composedAtSignal: Int
    let cancelMS: Double?
}

private struct Memory: Codable {
    let version: Int
    let policy: String
    let peakKiB: Int
}

enum Timing {
    static func percentiles(_ values: [Double]) -> [String] {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return ["0", "", ""] }
        return [String(sorted.count)] + [0.5, 0.95].map { p in
            String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"),
                   sorted[Int(ceil(Double(sorted.count) * p)) - 1])
        }
    }

    private static func measure(_ fixture: Fixture, catalog: Catalog, policy: Policy,
                                key: String, block: Int, position: Int) async throws -> Trial {
        let request = fixture.request
        func deep(_ request: EditRequest) async throws -> EditReport {
            if policy.experiment == EditExperiment() {
                return try await DeepEditSearch.run(request, catalog: catalog, budget: policy.budget)
            }
            return try await DeepEditSearch.run(request, catalog: catalog, budget: policy.budget,
                                                experiment: policy.experiment)
        }
        // No observers, exact evaluation or serialization inside either interval.
        let start = ContinuousClock.now
        let q = try await EditSearch.quick(request, catalog: catalog)
        let boundary = ContinuousClock.now
        let d = try await deep(request)
        let end = ContinuousClock.now
        let fresh = EditRequest(team: request.team, goal: request.goal, context: request.context,
            constraints: request.constraints, protected: request.protected, allowed: request.allowed,
            profile: request.profile, movePool: request.movePool)
        let paired = ContinuousClock.now
        let q2 = try await EditSearch.quick(fresh, catalog: catalog)
        let d2 = try await deep(fresh)
        let elapsed = EditBench.ms(paired.duration(to: .now))
        func ids(_ report: EditReport) -> [String] { (report.results + report.partials).map(\.id) }
        guard ids(q) == ids(q2), ids(d) == ids(d2),
              q.results.isEmpty == (q.progress.firstResultSeconds == nil),
              d.results.isEmpty == (d.progress.firstResultSeconds == nil) else {
            throw BenchmarkError("Inconsistent timing result for \(fixture.id) \(policy.name)")
        }
        return Trial(version: 1, block: block, position: position, id: fixture.id, policy: policy.name,
            configurationSHA256: key, quickMS: EditBench.ms(start.duration(to: boundary)),
            reusedDeepMS: EditBench.ms(boundary.duration(to: end)), freshPairMS: elapsed,
            quickDiscoveryMS: q.progress.firstResultSeconds.map { $0 * 1000 },
            deepDiscoveryMS: d.progress.firstResultSeconds.map { $0 * 1000 }, quick: ids(q), deep: ids(d),
            composed: d.progress.composed, evaluated: d.progress.evaluated)
    }

    /// Synchronize on the first real work callback. A completed worker is a
    /// missed cancellation opportunity, never a zero-latency cancellation.
    private static func cancel(_ request: EditRequest, catalog: Catalog,
                               policy: Policy, block: Int) async throws -> Cancellation {
        let (events, stream) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let task = Task.detached {
            defer { stream.finish() }
            return try await DeepEditSearch.run(request, catalog: catalog, budget: policy.budget,
                                                 experiment: policy.experiment) { progress in
                if progress.composed >= 128 { stream.yield(progress.composed) }
            }
        }
        var iterator = events.makeAsyncIterator()
        let signal = await iterator.next() ?? 0
        let start = ContinuousClock.now
        if signal > 0 { task.cancel() }
        var elapsed: Double?
        do { _ = try await task.value }
        catch is CancellationError where signal > 0 { elapsed = EditBench.ms(start.duration(to: .now)) }
        return Cancellation(version: 1, block: block, policy: policy.name, composedAtSignal: signal, cancelMS: elapsed)
    }

    /// Each policy gets a separate cold process and the same workload schedule.
    /// Never compare high-water marks sampled sequentially in the latency process.
    private static func memory(_ policy: Policy, manifest: Manifest, output: URL) throws -> Memory {
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).absoluteURL
        let directory = output.appendingPathComponent("rss-\(policy.name)")
        worker.arguments = ["timing", "--suite", "finalists", "--seed", String(manifest.seed),
                            "--memory-policy", policy.name, "--output", directory.path]
        worker.standardOutput = FileHandle.nullDevice
        try worker.run()
        worker.waitUntilExit()
        guard worker.terminationStatus == 0 else { throw BenchmarkError("Isolated RSS worker failed") }
        return try JSONDecoder().decode(Memory.self, from: Data(contentsOf: directory.appendingPathComponent("memory.json")))
    }

    static func run(_ manifest: Manifest, catalog: Catalog, output: URL, memoryPolicy: String?,
                    peakRSS: @escaping @Sendable () throws -> Int) async throws {
        #if DEBUG
        throw BenchmarkError("Timing requires swift run -c release")
        #else
        guard let runs = Int(ProcessInfo.processInfo.environment["POKELYTICS_BENCHMARK_RUNS"] ?? "30"),
              runs > 0 else { throw BenchmarkError("POKELYTICS_BENCHMARK_RUNS must be positive") }
        var rng = SplitMix64(seed: manifest.seed)
        let policies = Policy.finalists.filter { memoryPolicy == nil || $0.name == memoryPolicy }
        guard !policies.isEmpty else { throw BenchmarkError("Unknown memory policy") }
        let trials = try JSONLines(output.appendingPathComponent("trials.jsonl"))
        let cancellations = try JSONLines(output.appendingPathComponent("cancellation.jsonl"))
        var samples = [String: [Trial]](), cancelled = [String: [Cancellation]]()
        // Block zero is a full excluded first pass for each workload/policy.
        for block in 0...(memoryPolicy == nil ? runs : 1) {
            for row in manifest.cases {
                let c = row.fixture.catalog(catalog)
                var keys = row.policies.filter { key in policies.contains { $0 == manifest.configurations[key] } }
                rng.shuffle(&keys)
                for (position, key) in keys.enumerated() {
                    guard let policy = manifest.configurations[key] else { throw BenchmarkError("Missing timing policy") }
                    let trial = try await measure(row.fixture, catalog: c, policy: policy, key: key,
                                                  block: block, position: position)
                    let name = trial.id + "," + trial.policy
                    if let first = samples[name]?.first,
                       first.quick != trial.quick || first.deep != trial.deep ||
                       first.composed != trial.composed || first.evaluated != trial.evaluated {
                        throw BenchmarkError("Unstable run for \(name)")
                    }
                    samples[name, default: []].append(trial)
                    try trials.append(trial)
                }
            }
        }
        if let memoryPolicy {
            let row = try Memory(version: 1, policy: memoryPolicy, peakKiB: peakRSS())
            try StableJSON.encode(row).write(to: output.appendingPathComponent("memory.json"))
            return
        }

        // Only the cancellation probe uses an unrestricted six. No quality
        // metrics are inferred from this latency-only workload.
        let team = try Fixtures.faultLine(catalog)
        let request = EditRequest(team: team, goal: .init(metric: Fixtures.bird, desired: 2))
        let probe = Fixture(id: "cancel", stratum: "latency", split: "latency", request: request, catalog: catalog)
        try StableJSON.normalized(probe).write(to: output.appendingPathComponent("cancellation-fixture.json"))
        for block in 0...runs {
            var order = policies
            rng.shuffle(&order)
            for policy in order {
                let trial = try await cancel(request, catalog: catalog, policy: policy, block: block)
                try cancellations.append(trial)
                cancelled[policy.name, default: []].append(trial)
            }
        }
        var csv = ["fixture,policy,metric,excludedFirstMS,warmTrials,hits,p50MS,p95MS"]
        for name in samples.keys.sorted() {
            guard let group = samples[name], let first = group.first else { continue }
            let metrics: [(String, (Trial) -> Double?)] = [
                ("quick", { $0.quickMS }), ("deepAfterQuick", { $0.reusedDeepMS }),
                ("freshQuickThenDeep", { $0.freshPairMS }), ("quickDiscovery", { $0.quickDiscoveryMS }),
                ("deepDiscovery", { $0.deepDiscoveryMS })
            ]
            for (label, read) in metrics {
                let excluded = read(first).map { String($0) } ?? ""
                let fields = [name, label, excluded, String(runs)] + percentiles(group.dropFirst().compactMap(read))
                csv.append(fields.joined(separator: ","))
            }
        }
        let memoryRows = try JSONLines(output.appendingPathComponent("memory.jsonl"))
        for policy in policies {
            let group = cancelled[policy.name] ?? []
            let excluded = group.first?.cancelMS.map { String($0) } ?? ""
            let fields = ["cancel", policy.name, "cancellation", excluded, String(runs)] +
                percentiles(group.dropFirst().compactMap(\.cancelMS))
            csv.append(fields.joined(separator: ","))
            try memoryRows.append(memory(policy, manifest: manifest, output: output))
        }
        try Data((csv.joined(separator: "\n") + "\n").utf8).write(to: output.appendingPathComponent("summary.csv"))
        print("Desktop only · \(runs) warm trials · \(runs < 30 ? "smoke" : runs < 100 ? "screen" : "tail comparison")")
        #endif
    }
}
