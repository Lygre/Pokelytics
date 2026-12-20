import Foundation
import PokelyticsCore

struct Policy: Codable, Sendable, Equatable {
    let version: Int
    let name: String
    let states, perField, fields, perMember, beam: Int
    let experiment: EditExperiment

    init(_ name: String, states: Int = 25_000, perField: Int = 8, fields: Int = 3,
         perMember: Int = 24, beam: Int = 64, experiment: EditExperiment = .init()) {
        version = 1
        self.name = name
        let budget = SearchBudget(states: states, perField: perField, fields: fields, perMember: perMember, beam: beam)
        self.states = budget.states
        self.perField = budget.perField
        self.fields = budget.fields
        self.perMember = budget.perMember
        self.beam = budget.beam
        self.experiment = experiment
    }

    var budget: SearchBudget {
        SearchBudget(states: states, perField: perField, fields: fields, perMember: perMember, beam: beam)
    }

    static let baseline = Policy("baseline")
    static let reservations = Policy("reservations", experiment: .init(satisfying: 5, speed: 5))
    static let wide = Policy("member64-beam96", perMember: 64, beam: 96)
    static let finalists = [baseline, reservations, wide, Policy("reserved-beam96", beam: 96, experiment: .init(satisfying: 5, speed: 5))]

    static func grid(_ fixture: Fixture, suite: String) -> [Policy] {
        if suite == "finalists" { return finalists }
        if fixture.depth == 4 {
            // Both comparisons refer to a separately solved D=4 domain.
            return [baseline, Policy("depth4", fields: 4), Policy("depth4-member64", fields: 4, perMember: 64)]
        }
        if suite == "compact" { return [baseline] }
        var grid = [baseline]
        grid += [16, 32, 96, 128].map { Policy("beam\($0)", beam: $0) }
        grid += [5000, 10000, 50000].map { Policy("states\($0)", states: $0) }
        grid += [12, 32, 48, 64].map { Policy("member\($0)", perMember: $0) }
        grid += [2, 4, 12].map { Policy("field\($0)", perField: $0) }
        if fixture.id == "beam" { grid += [72, 73, 77].map { Policy("beam\($0)", beam: $0) } }
        if ["irontreads", "dragonite"].contains(fixture.id) {
            grid += [28, 29, 72].map { Policy("member\($0)", perMember: $0) }
        }
        if fixture.id == "dragonite" { grid.append(Policy("field1", perField: 1)) }
        if fixture.id == "overlap" {
            grid.append(Policy("wide-overlap", perField: 32, perMember: 512))
        }
        if ["mixed", "relay"].contains(fixture.id) { grid.append(Policy("states5", states: 5)) }
        grid += [
            Policy("field4-member48", perField: 4, perMember: 48), wide,
            Policy("frontier64", experiment: .init(frontier: 64)),
            Policy("final64", experiment: .init(final: 64)),
            Policy("satisfying5", experiment: .init(satisfying: 5)),
            Policy("speed5", experiment: .init(speed: 5)), reservations, finalists[3]
        ]
        return grid
    }
}

struct CaseRecord: Codable, Sendable {
    let fixture: Fixture
    let fixtureSHA256, candidatesSHA256: String
    let policies: [String]
}

struct Manifest: Codable, Sendable {
    let version, domainVersion, scoringVersion: Int
    let suite, sourceRevision, contentRevision, analysisVersion: String
    let seed: UInt64
    let maxLeaves, maxCandidates: Int
    let configurations: [String: Policy]
    let cases: [CaseRecord]

    init(suite: String, seed: UInt64, maxLeaves: Int, maxCandidates: Int, catalog: Catalog,
         fixtures: [Fixture], override: [Policy]? = nil) throws {
        version = 1
        domainVersion = 1
        scoringVersion = ScoringProfile.version
        sourceRevision = catalog.sourceRevision
        contentRevision = String(catalog.revision.split(separator: "/").last ?? "")
        analysisVersion = AnalysisContext.version
        self.suite = suite
        self.seed = seed
        self.maxLeaves = maxLeaves
        self.maxCandidates = maxCandidates
        var policies = [String: Policy](), digests = [String: String]()
        cases = try fixtures.map { fixture in
            let ids = try (override ?? Policy.grid(fixture, suite: suite)).map { policy in
                if let key = digests[policy.name], policies[key] == policy { return key }
                let key = try StableJSON.sha256(StableJSON.encode(policy))
                policies[key] = policy
                digests[policy.name] = key
                return key
            }
            return try CaseRecord(fixture: fixture, fixtureSHA256: StableJSON.sha256(StableJSON.normalized(fixture)),
                candidatesSHA256: StableJSON.sha256(fixture.candidateBytes(catalog)), policies: ids)
        }
        configurations = policies
    }

    func validate(_ catalog: Catalog) throws {
        guard version == 1, domainVersion == 1, scoringVersion == ScoringProfile.version,
              analysisVersion == AnalysisContext.version, sourceRevision == catalog.sourceRevision,
              contentRevision == String(catalog.revision.split(separator: "/").last ?? ""),
              maxLeaves >= 0, maxCandidates >= 0, !cases.isEmpty,
              Set(cases.map(\.fixture.id)).count == cases.count else { throw BenchmarkError("Unsupported manifest or catalog") }
        for (key, p) in configurations {
            let effective = Policy(p.name, states: p.states, perField: p.perField, fields: p.fields,
                                   perMember: p.perMember, beam: p.beam, experiment: p.experiment)
            guard try StableJSON.sha256(StableJSON.encode(effective)) == key, p == effective else {
                throw BenchmarkError("Configuration checksum mismatch")
            }
        }
        for row in cases {
            guard try StableJSON.sha256(StableJSON.normalized(row.fixture)) == row.fixtureSHA256,
                  try StableJSON.sha256(row.fixture.candidateBytes(catalog)) == row.candidatesSHA256,
                  Set(row.policies.compactMap { configurations[$0]?.name }).count == row.policies.count,
                  !row.policies.isEmpty, row.policies.allSatisfy({ (configurations[$0]?.fields ?? 9) <= row.fixture.depth })
            else { throw BenchmarkError("Domain or fixture mismatch for \(row.fixture.id)") }
        }
    }

    /// Narrow a frozen run or raise a proof limit without resampling. Keep
    /// the original policies, fixture digests and candidate digests verbatim.
    init(replaying original: Manifest, only: String?, leaves: String?) throws {
        version = original.version
        domainVersion = original.domainVersion
        scoringVersion = original.scoringVersion
        suite = original.suite
        sourceRevision = original.sourceRevision
        contentRevision = original.contentRevision
        analysisVersion = original.analysisVersion
        seed = original.seed
        maxCandidates = original.maxCandidates
        guard let limit = Int(leaves ?? String(original.maxLeaves)), limit >= 0 else {
            throw BenchmarkError("Invalid --max-leaves")
        }
        maxLeaves = limit
        let ids = only.map { Set($0.split(separator: ",").map(String.init)) }
        let rows = original.cases.filter { ids?.contains($0.fixture.id) ?? true }
        guard !rows.isEmpty, rows.count == (ids?.count ?? rows.count) else {
            throw BenchmarkError("Unknown fixture in --only")
        }
        cases = rows
        let keys = Set(rows.flatMap(\.policies))
        configurations = original.configurations.filter { keys.contains($0.key) }
    }
}

/// Stream results one request at a time, including for capped traversals.
final class JSONLines {
    private let handle: FileHandle
    init(_ file: URL) throws {
        try Data().write(to: file, options: .atomic)
        handle = try FileHandle(forWritingTo: file)
    }
    func append(_ value: some Encodable) throws {
        var line = try StableJSON.encode(value)
        line.append(10)
        try handle.write(contentsOf: line)
    }
    deinit { try? handle.close() }
}
