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
        let clock = ContinuousClock()
        let start = clock.now
        let catalog = try Catalog.bundled()
        let index = RecommendationIndex(catalog: catalog)
        let load = start.duration(to: clock.now)
        let sets = catalog.sets.filter(\.validated).sorted { $0.id < $1.id }
        var species: Set<Int> = []
        var members: [Member] = []
        for entry in sets {
            guard let number = catalog.species[entry.set.species]?.num,
                  species.insert(number).inserted else { continue }
            members.append(Member(set: entry.set))
            if members.count == 6 { break }
        }
        guard members.count == 6 else { throw Failure("The benchmark needs six distinct validated builds.") }
        let team = Team(name: "Benchmark", catalogRevision: catalog.revision, members: members)
        let request = RecommendationRequest(team: team)
        print("Host: \(ProcessInfo.processInfo.operatingSystemVersionString) · \(ProcessInfo.processInfo.activeProcessorCount) CPUs")
        #if DEBUG
        print("Configuration: debug")
        #else
        print("Configuration: release")
        #endif
        print("Revision: \(catalog.revision), roster: \(team.members.map(\.set.species).joined(separator: ", "))")
        print("Cold SQLite load and feature compilation: \(load)")
        try await time("Actual pool, first search", request, catalog, index)
        try await time("Actual pool, warm search", request, catalog, index)

        // Replicate complete validated records with benchmark-only IDs. This scales enumeration
        // without changing move sets, team eligibility, or any bundled recommendation records.
        let expandedSets = (0..<500).map { row in
            let entry = sets[row % sets.count]
            return CatalogSet(id: "\(entry.id)-bench-\(row)", purpose: entry.purpose,
                              set: entry.set, validated: entry.validated, source: entry.source)
        }
        let expanded = Catalog(revision: catalog.revision, species: catalog.species, moves: catalog.moves,
            items: catalog.items, abilities: catalog.abilities, natures: catalog.natures, sets: expandedSets,
            learnsets: catalog.learnsets, aliases: catalog.aliases, complete: catalog.complete,
            sourceRevision: catalog.sourceRevision)
        let scaledIndex = RecommendationIndex(catalog: expanded)
        try await time("Scaled 500-record pool", request, expanded, scaledIndex)
        var filters = SearchOptions(mode: .swap)
        filters.resist = [.ground, .water]
        filters.requiredRoles = [.hazardRemoval]
        let constrained = RecommendationRequest(team: team, options: filters)
        try await time("Scaled pool, resist Ground and Water and keep removal", constrained, expanded, scaledIndex)
        let task = Task { try await RecommendationEngine.search(request, catalog: expanded, index: scaledIndex) }
        try await Task.sleep(for: .milliseconds(10))
        let cancelStart = clock.now
        task.cancel()
        do {
            _ = try await task.value
            print("Cancellation: workload finished before the cancellation check")
        } catch is CancellationError {
            print("Cancel to return: \(cancelStart.duration(to: clock.now))")
        }
        var usage = rusage()
        #if canImport(Darwin)
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw Failure("getrusage failed.") }
        print("Peak process RSS: \(usage.ru_maxrss / 1024) KiB")
        #else
        guard getrusage(Int32(RUSAGE_SELF.rawValue), &usage) == 0 else { throw Failure("getrusage failed.") }
        print("Peak process RSS: \(usage.ru_maxrss) KiB")
        #endif
    }

    static func time(_ label: String, _ request: RecommendationRequest, _ catalog: Catalog,
                     _ index: RecommendationIndex) async throws {
        let start = ContinuousClock.now
        let report = try await RecommendationEngine.search(request, catalog: catalog, index: index)
        guard !report.ranked.isEmpty else { throw Failure(report.message ?? "No eligible results") }
        print("\(label): \(start.duration(to: .now)), \(catalog.sets.count) sets × 6 slots, \(report.ranked.count) eligible")
    }
}
