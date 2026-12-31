import Foundation
import PokelyticsCore

private struct Environment: Codable {
    let version: Int
    let machine, os, toolchain, build, commit: String
    let processors: Int
    let trackedChanges: Bool
    let variables: [String: String]
    let manifestSHA256: String
    let catalogLoadMS: Double

    init(machine: String, digest: String, load: Double) {
        func read(_ arguments: String...) -> String {
            let proc = Process(), pipe = Pipe()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = arguments
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            do { try proc.run() } catch { return "unavailable" }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
                ? String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : "unavailable"
        }
        self.machine = machine
        version = 1
        let info = ProcessInfo.processInfo
        os = info.operatingSystemVersionString
        processors = info.activeProcessorCount
        variables = info.environment.filter {
            ["POKELYTICS_BENCHMARK_RUNS", "SWIFT_DETERMINISTIC_HASHING", "LANG", "LC_ALL"].contains($0.key)
        }
        #if DEBUG
        build = "SwiftPM debug -Onone"
        #else
        build = "SwiftPM release -O"
        #endif
        toolchain = read("swift", "--version")
        commit = read("git", "rev-parse", "HEAD")
        trackedChanges = !read("git", "status", "--porcelain", "--untracked-files=no").isEmpty
        manifestSHA256 = digest
        catalogLoadMS = load
    }
}

package enum EditBench {
    static func ms(_ elapsed: Duration) -> Double {
        let c = elapsed.components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }

    package static func run(_ arguments: [String], machine: String,
                            peakRSS: @escaping @Sendable () throws -> Int) async throws {
        let mode = arguments[0]
        var args = [String: String]()
        let allowed = switch mode {
        case "timing": ["--suite", "--seed", "--output", "--memory-policy"]
        case "replay": ["--manifest", "--output", "--only", "--max-leaves"]
        default: ["--suite", "--seed", "--output", "--cases", "--max-leaves", "--max-candidates"]
        }
        var rest = arguments.dropFirst().makeIterator()
        while let key = rest.next() {
            guard allowed.contains(key), args[key] == nil, let value = rest.next() else {
                throw BenchmarkError("Invalid or missing option \(key). Options \(allowed.joined(separator: ", "))")
            }
            args[key] = value
        }
        guard let directory = args["--output"], !directory.isEmpty else {
            throw BenchmarkError("Specify --output .build/editbench/<name>")
        }
        let output = URL(fileURLWithPath: directory, isDirectory: true)
        let start = ContinuousClock.now
        let base = try Catalog.bundled()
        let cold = ms(start.duration(to: .now))
        let manifest: Manifest
        if mode == "replay" {
            guard let file = args["--manifest"] else { throw BenchmarkError("Specify --manifest <path>") }
            let source = URL(fileURLWithPath: file).standardizedFileURL
            guard source != output.appendingPathComponent("manifest.json").standardizedFileURL else {
                throw BenchmarkError("Replay into a new directory to preserve the input manifest")
            }
            let saved = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: source))
            manifest = try Manifest(replaying: saved, only: args["--only"], leaves: args["--max-leaves"])
        } else {
            let suite = args["--suite"] ?? (mode == "timing" ? "finalists" : "compact")
            guard let seed = UInt64(args["--seed"] ?? "19122026"),
                  let count = Int(args["--cases"] ?? "240"), count > 0,
                  let leaves = Int(args["--max-leaves"] ?? "50000"), leaves >= 0,
                  let candidates = Int(args["--max-candidates"] ?? "100000"), candidates >= 0 else {
                throw BenchmarkError("Expect UInt64 seed, positive case count and nonnegative limits")
            }
            let fixtures: [Fixture]
            switch (mode, suite) {
            case ("quality", "generated"):
                fixtures = try Fixtures.generated(base, seed: seed, cases: count)
            case ("quality", "anchors"): fixtures = try Fixtures.anchors(base)
            case ("quality", "compact"):
                fixtures = try Fixtures.anchors(base).filter { ["irontreads", "dragonite", "beam", "quick-pair"].contains($0.id) }
            case ("timing", "finalists"):
                let controlled = try Fixtures.anchors(base).filter { ["irontreads", "dragonite", "beam", "mixed"].contains($0.id) }
                // Include the first training roster from each ordinary stratum
                // without conditioning the latency sample on search outcomes.
                fixtures = try controlled + Fixtures.generated(base, seed: seed, cases: 5)
            default: throw BenchmarkError("Use quality --suite compact|anchors|generated or timing --suite finalists")
            }
            manifest = try Manifest(suite: suite, seed: seed, maxLeaves: leaves, maxCandidates: candidates,
                                    catalog: base, fixtures: fixtures)
        }
        try manifest.validate(base)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let bytes = try StableJSON.normalized(manifest)
        let digest = try StableJSON.sha256(bytes)
        let environment = Environment(machine: machine, digest: digest, load: cold)
        try bytes.write(to: output.appendingPathComponent("manifest.json"), options: .atomic)
        try StableJSON.encode(environment).write(to: output.appendingPathComponent("environment.json"), options: .atomic)
        print("\(manifest.suite) · \(manifest.cases.count) requests · \(environment.build) · manifest SHA-256 \(digest)")
        if mode == "timing" {
            try await Timing.run(manifest, catalog: base, output: output, memoryPolicy: args["--memory-policy"], peakRSS: peakRSS)
        } else {
            try await Quality.run(manifest, catalog: base, output: output)
        }
    }
}
