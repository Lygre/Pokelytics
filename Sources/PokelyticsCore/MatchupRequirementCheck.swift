import Foundation

/// Search workers repeatedly combine the same few builds in different rosters.
/// Cache the truth of each independent clause once per distinct build. As in the
/// full evaluator, only a proved pass counts toward a hard requirement.
public final class MatchupRequirementCheck: @unchecked Sendable {
    private struct Clause {
        let id: UUID
        let rule: MatchupRule
        let role: TeamRole?
        let minimum: Int
        let subject: String?
    }
    private struct MemberProof {
        let form: String?
        let results: [Bool]
    }
    private let clauses: [Clause]
    private let engine: MatchupEvaluator
    private let lock = NSLock()
    private var cache: [PokemonSet: MemberProof] = [:]

    public init(team: Team, required: Set<UUID>, catalog: Catalog) throws {
        let tests = team.allMatchupTests.filter { required.contains($0.id) }
        guard required.isEmpty || (team.formatID == "gen9ou" &&
            (team.catalogRevision.isEmpty || team.catalogRevision == catalog.revision)),
            tests.count == required.count, Set(tests.map(\.id)) == required else { throw EditError.stale }
        engine = MatchupEvaluator(catalog: catalog)
        var clauses = [Clause]()
        for test in tests {
            var rule = test.rule
            let count = rule.count
            let named = ![MatchupKind.resilience, .answers].contains(rule.kind)
            if rule.kind == .endgame {
                for role in rule.support {
                    clauses.append(.init(id: test.id, rule: rule, role: role, minimum: 1, subject: nil))
                }
                rule.support = []
            }
            if rule.kind == .answers {
                guard (1...6).contains(count) else { throw EditError.invalid("Check the answer count.") }
                rule.count = 1
            }
            clauses.append(.init(id: test.id, rule: rule, role: rule.kind == .resilience ? rule.role : nil,
                                 minimum: rule.kind == .resilience ? 2 : rule.kind == .answers ? count : 1,
                                 subject: named ? catalog.resolve(rule.subject) : nil))
        }
        self.clauses = clauses
    }

    private func proof(_ set: PokemonSet) -> MemberProof {
        if let cached = lock.withLock({ cache[set] }) { return cached }
        let form = engine.catalog.effectiveSpecies(for: set)?.id
        let results = clauses.map { clause -> Bool in
            if let role = clause.role { return engine.provider(role, set).status == .pass }
            if let id = clause.subject, form != id { return false }
            return engine.check(clause.rule, sets: [set]).status == .pass
        }
        let next = MemberProof(form: form, results: results)
        lock.withLock { cache[set] = next }
        return next
    }

    public func passes(_ sets: [PokemonSet]) -> Bool { failures(sets).isEmpty }

    public func failures(_ sets: [PokemonSet]) -> [UUID] {
        guard !clauses.isEmpty else { return [] }
        let members = sets.map(proof)
        var failed = [UUID]()
        for (i, clause) in clauses.enumerated() {
            let passes = members.lazy.filter { $0.results[i] }.count >= clause.minimum
            let ambiguous = clause.subject.map { form in members.lazy.filter { $0.form == form }.count != 1 } ?? false
            if (!passes || ambiguous) && !failed.contains(clause.id) { failed.append(clause.id) }
        }
        return failed
    }
}
