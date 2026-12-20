import Foundation
import PokelyticsCore

struct Work: Codable {
    let generated, shortlisted, evaluated, composed, pruned, depth, members: Int
    init(_ progress: SearchProgress) {
        generated = progress.generated
        shortlisted = progress.shortlisted
        evaluated = progress.evaluated
        composed = progress.composed
        pruned = progress.pruned
        depth = progress.depth
        members = progress.members
    }
}

struct QualityRow: Codable {
    let version: Int
    let id, stratum, split, policy, configurationSHA256: String
    let depth: Int
    let status: String
    let quick, deepResidual, union: Scope?
    let quickWork, deepWork: Work?
    let bound: TraceBound?
    let rescue: Bool
    let ablation: Ablation?
}

struct Ablation: Codable {
    let policy: Policy
    let returned: [String]
    let recovered: Bool
}

private struct ProofRecord: Codable {
    let version: Int
    let id, policy: String
    let vocabulary: ReferenceProof
    let cartesian: ReferenceProof?
    let completeFound, partialFound: Int
    let bestComplete, bestPartial: [ReferenceRank]
    let winnerRoutes: [String: [String]]
}

private struct Diagnostics: Codable {
    let version: Int
    let id, policy: String
    let quick: TraceSummary?
    let deep: TraceSummary
    let missedCompletions: [String: Int]?
}

private struct Failure: Codable {
    let version: Int
    let id, policy, reason, replay: String
    let correctness: Bool
}

private struct Section {
    let shown: [ReferenceRank]
    let trace: Trace
    let work: Work

    init(_ output: (report: EditReport, trace: Trace), fixture: Fixture, catalog: Catalog,
         reference: ReferenceResult, valid: Set<ReferenceRank>) throws {
        trace = output.trace
        shown = try reference.validate(output.report, request: fixture.request, catalog: catalog)
        work = Work(output.report.progress)
        // Check the actual emitted order against *all* discoveries, then
        // compare every available incremental tuple with full leaf evidence.
        let accepted = trace.accepted
        let complete = accepted.filter { $0.gap == 0 }
        let best = (complete.isEmpty ? accepted : complete).sorted().prefix(5)
        guard shown.elementsEqual(best), shown.map(\.key) == trace.returned,
              work.evaluated == trace.summary.evaluated, trace.examined.count == work.evaluated,
              accepted.count == Set(accepted).count,
              !reference.proof.fullRanks || (accepted.allSatisfy(valid.contains) &&
                valid.lazy.filter { output.trace.examined.contains($0.key) }.count == accepted.count) else {
            throw BenchmarkError("Incremental evidence, coverage or display order differs")
        }
    }

    func scope(_ reference: ReferenceResult, excluding quick: Trace? = nil) -> Scope {
        let skip = quick?.examined ?? []
        return Scope(shown: shown, discovered: trace.complete, partials: trace.partial,
                     complete: reference.complete.filter { !skip.contains($0.key) },
                     partial: reference.partial.filter { !skip.contains($0.key) },
                     proof: reference.proof, explain: { trace.blocker($0, quick: quick) })
    }
}

enum Quality {
    private static func solve(_ row: CaseRecord, _ catalog: Catalog, _ manifest: Manifest, policy: String,
                              proofs: JSONLines) throws -> ReferenceResult {
        let fixture = row.fixture
        func run(_ explicit: [UUID: [PokemonSet]]?) -> ReferenceResult {
            Reference.solve(fixture.request, catalog: catalog, depth: fixture.depth, explicit: explicit,
                            maxLeaves: manifest.maxLeaves, maxCandidates: manifest.maxCandidates, prune: explicit == nil)
        }
        let explicit = fixture.explicit.map(run)
        let exact = run(nil)
        let best = exact.bestComplete.first ?? exact.bestPartial.first
        var routes = [String: [String]]()
        for key in best?.key.split(separator: ";").map(String.init) ?? [] {
            routes[key] = exact.provenance[key]
        }
        try proofs.append(ProofRecord(version: 1, id: fixture.id, policy: policy, vocabulary: exact.proof,
            cartesian: explicit?.proof, completeFound: exact.complete.count, partialFound: exact.partial.count,
            bestComplete: exact.bestComplete, bestPartial: exact.bestPartial, winnerRoutes: routes))
        for result in [exact, explicit].compactMap({ $0 }) where ["invalid", "error"].contains(result.proof.status) {
            throw BenchmarkError("\(result.proof.status) \(result.proof.stopReason)")
        }
        if let explicit, explicit.proof.domainsComplete && exact.proof.domainsComplete {
            guard explicit.domains == exact.domains else { throw BenchmarkError("Explicit and generated domains differ") }
            if explicit.proof.allCounts && exact.proof.allCounts {
                guard explicit.complete == exact.complete && explicit.partial == exact.partial else {
                    throw BenchmarkError("Cartesian ranks differ from pruned reference")
                }
            }
        }
        return exact
    }

    static func run(_ manifest: Manifest, catalog base: Catalog, output: URL) async throws {
        let rows = try JSONLines(output.appendingPathComponent("quality.jsonl"))
        let proofs = try JSONLines(output.appendingPathComponent("reference.jsonl"))
        let diagnostics = try JSONLines(output.appendingPathComponent("trace.jsonl"))
        let failures = try JSONLines(output.appendingPathComponent("failures.jsonl"))
        let replays = output.appendingPathComponent("failures")
        try FileManager.default.createDirectory(at: replays, withIntermediateDirectories: true)
        var results = [QualityRow](), failed = 0, examples = Set<String>()
        for (number, row) in manifest.cases.enumerated() {
            let f = row.fixture, c = f.catalog(base)
            let request = f.request
            var active = manifest.configurations[row.policies[0]]!
            func failure(_ message: String, correctness: Bool) throws {
                // Reduce a failure to its single request, exact restrictions
                // and offending configuration. Do not mutate the domain.
                let digest = try StableJSON.sha256(StableJSON.encode(active))
                let file = "\(number)-\(digest.prefix(12)).json"
                let replay = try Manifest(suite: manifest.suite, seed: manifest.seed, maxLeaves: manifest.maxLeaves,
                    maxCandidates: manifest.maxCandidates, catalog: base, fixtures: [f], override: [active])
                try StableJSON.normalized(replay).write(to: replays.appendingPathComponent(file), options: .atomic)
                try failures.append(Failure(version: 1, id: f.id, policy: active.name,
                                            reason: message, replay: "failures/" + file, correctness: correctness))
            }
            do {
                var exact = try solve(row, c, manifest, policy: f.depth > 3 ? active.name : "shared", proofs: proofs)
                let valid = Set(exact.complete + exact.partial)
                let canCheck = exact.proof.domainsComplete || exact.proof.status == "alreadyMet"
                let quick = canCheck ? try await Section(Trace.quick(request, catalog: c), fixture: f,
                                                         catalog: c, reference: exact, valid: valid) : nil
                let quickScope = quick?.scope(exact)
                for (index, key) in row.policies.enumerated() {
                    guard let policy = manifest.configurations[key] else { throw BenchmarkError("Missing policy") }
                    active = policy
                    // Expanded comparisons get an independent solve for each
                    // policy, including when a D=3 policy is tested against D=4.
                    if f.depth > 3 && index > 0 {
                        let other = try solve(row, c, manifest, policy: policy.name, proofs: proofs)
                        guard exact.complete == other.complete, exact.partial == other.partial,
                              exact.domains == other.domains else { throw BenchmarkError("Expanded reference drift") }
                        exact = other
                    }
                    var residual: Scope?, union: Scope?, work: Work?, bound: TraceBound?, ablation: Ablation?
                    if let quick {
                        let deep = try await Section(Trace.deep(request, catalog: c, budget: policy.budget,
                                                              experiment: policy.experiment),
                                                     fixture: f, catalog: c, reference: exact, valid: valid)
                        work = deep.work
                        let limit = TraceBound(policy.budget, members: deep.work.members, final: policy.experiment.final)
                        guard deep.work.composed <= limit.composed,
                              quick.trace.examined.isDisjoint(with: deep.trace.examined) else {
                            throw BenchmarkError("Quick/Deep overlap or composed bound exceeded")
                        }
                        bound = limit
                        var missed = [String: Int]()
                        if exact.proof.allCounts {
                            for rank in exact.complete where !quick.trace.complete.contains(rank.key)
                                && !deep.trace.complete.contains(rank.key) {
                                missed[deep.trace.blocker(rank.key, quick: quick.trace), default: 0] += 1
                            }
                        }
                        try diagnostics.append(Diagnostics(version: 1, id: f.id, policy: policy.name,
                            quick: index == 0 ? quick.trace.summary : nil, deep: deep.trace.summary,
                            missedCompletions: exact.proof.allCounts ? missed : nil))
                        residual = deep.scope(exact, excluding: quick.trace)
                        union = Scope(shown: Scope.union(quick.shown, deep.shown),
                            discovered: quick.trace.complete.union(deep.trace.complete),
                            partials: quick.trace.partial.union(deep.trace.partial),
                            complete: exact.complete, partial: exact.partial, proof: exact.proof,
                            explain: { deep.trace.blocker($0, quick: quick.trace) })
                        if union?.blocker == "unresolved" || residual?.blocker == "unresolved" {
                            // Change one cap only. Keep ambiguous diagnoses ambiguous.
                            let probeWidth = policy.perMember < 96 ? 96 : (policy.perMember == Int.max ? 96 : policy.perMember + 1)
                            let wider = Policy("width-probe", states: policy.states, perField: policy.perField,
                                fields: policy.fields, perMember: probeWidth, beam: policy.beam,
                                experiment: policy.experiment)
                            let alt = try await Section(Trace.deep(request, catalog: c, budget: wider.budget,
                                experiment: wider.experiment), fixture: f, catalog: c, reference: exact, valid: valid)
                            let goal = (exact.complete + exact.partial).first { !quick.trace.examined.contains($0.key) }
                            ablation = Ablation(policy: wider, returned: alt.trace.returned,
                                                recovered: goal.map { alt.trace.returned.contains($0.key) } ?? false)
                        }
                        if let reason = union?.blocker ?? residual?.blocker,
                           examples.insert("\(f.stratum)/\(reason)").inserted {
                            try failure(reason, correctness: false)
                        }
                    }
                    let result = QualityRow(version: 1, id: f.id, stratum: f.stratum, split: f.split,
                        policy: policy.name, configurationSHA256: key, depth: f.depth, status: exact.proof.status,
                        quick: quickScope, deepResidual: residual, union: union, quickWork: quick?.work, deepWork: work,
                        bound: bound, rescue: quickScope?.hasAnswer == false && union?.hasAnswer == true, ablation: ablation)
                    try rows.append(result)
                    results.append(result)
                }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                failed += 1
                try failure(String(describing: error), correctness: true)
                print("FAIL \(f.id) \(active.name) \(error)")
            }
        }
        try Summary.write(results, failures: failed, output: output)
        guard failed == 0 else { throw BenchmarkError("\(failed) correctness failures. See failures.jsonl") }
        let bytes = try Data(contentsOf: output.appendingPathComponent("quality.jsonl"), options: .mappedIfSafe)
        let digest = try StableJSON.sha256(bytes)
        try Data((digest + "\n").utf8).write(to: output.appendingPathComponent("quality.sha256"))
        print("\(manifest.cases.count) requests · \(results.count) policies across requests · quality SHA-256 \(digest)")
    }
}
