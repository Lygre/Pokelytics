import Foundation
import PokelyticsCore

/// Reproducible, synthetic preferences only. No device choices, team files or
/// model downloads. The test drafts are never used to select a question.
enum PreferenceEvaluation {
    private static let axes: [PlanAxis] = [.defense, .coverage, .roles, .speed]

    private struct Seed {
        var state: UInt64 = 0x2026_1219
        mutating func draw(_ count: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 16) % UInt64(count))
        }
    }

    private struct Metrics {
        var count = 0, trials = 0
        var correct = 0.0, loss = 0.0, regret = 0.0

        mutating func record(gap: Double, probability: Double, choseFirst: Bool) {
            count += 1
            correct += gap == 0 ? 0.5 : ((gap > 0) == choseFirst ? 1 : 0)
            loss -= log(max(1e-12, choseFirst ? probability : 1 - probability))
        }

        func report(_ label: String) {
            print("\(label) n=\(count) accuracy=\(Benchmark.format(correct / Double(count))) "
                  + "logLoss=\(Benchmark.format(loss / Double(count))) regret=\(Benchmark.format(regret / Double(trials)))")
        }
    }

    private struct Scenario {
        let options: [PreferenceCandidate]
        let standardScores: [String: Int]
        let standardLeader: PlanVector

        init(_ ids: [String], catalog: Catalog, training: Bool = false) async throws {
            let team = Team(catalogRevision: catalog.revision, members: try ids.map { id in
                guard let record = catalog.sets.first(where: { $0.id == id }) else { throw Benchmark.Failure(id) }
                return Member(set: record.set)
            })
            var goals = AdaptiveGoals()
            if training {
                goals.completion.moves = ["stealthrock", "rapidspin"]
                goals.completion.differentProviders = true
            }
            let report = try await CompletionEngine.search(.init(team: team, constraints: goals.completion), catalog: catalog)
            let pool = try AdaptiveEngine.finishes(report, goals: goals)
            let front = try pool.frontier(axes: axes)
            guard let leader = pool.rows.first?.vector(axes: axes), front.vectors.count >= 12 else {
                throw Benchmark.Failure("Too few complete trade-offs in preference evaluation.")
            }
            standardLeader = leader
            standardScores = Dictionary(uniqueKeysWithValues: pool.rows.map { ($0.key, $0.quarterPoints) })
            options = try front.vectors.map { vector in
                guard let first = front.groups[vector]?.first else { throw Benchmark.Failure("Missing representative.") }
                return PreferenceCandidate(key: first.key, vector: vector)
            }
        }

        func pairs() -> [PreferencePair] {
            options.indices.flatMap { i in options.dropFirst(i + 1).map { PreferencePair(options[i], $0) } }
        }
    }

    private static func utility(_ vector: PlanVector, _ weights: [Double]) -> Double {
        axes.indices.reduce(0.0) { partial, i in
            partial + weights[i] * Double(vector.values[i]) / axes[i].scale(pinCount: 0)
        }
    }

    private static func train(_ scenario: Scenario, profile: [Double], inconsistent: Bool,
                              active: Bool, seed: inout Seed) throws -> PreferencePosterior {
        var model = try PreferencePosterior(axes: axes)
        var seen = Set<PreferencePair>()
        var unused = scenario.pairs()
        for turn in 0..<3 {
            let pair: PreferencePair
            if active {
                guard let question = QuestionSelector.best(in: scenario.options, posterior: model, excluding: seen) else {
                    throw Benchmark.Failure("Active questions ended before the three-answer evaluation budget.")
                }
                pair = question.pair
                seen.insert(pair)
            } else {
                pair = unused.remove(at: seed.draw(unused.count))
            }
            let prefersA = utility(pair.a.vector, profile) >= utility(pair.b.vector, profile)
            let chosenA = prefersA != (turn == 1 && inconsistent)
            try model.observe(winner: chosenA ? pair.a.vector : pair.b.vector,
                              loser: chosenA ? pair.b.vector : pair.a.vector)
        }
        return model
    }

    static func run(catalog: Catalog) async throws {
        let training = try await Scenario(
            ["dragonite-dance", "primarina-pivot", "kingambit-endgame", "dragapult-specs"],
            catalog: catalog, training: true)
        var heldOut = [Scenario]()
        for draft in [
            ["pelipper-rain", "barraskewda-band", "zapdos-rain", "walkingwake-rain"],
            ["rillaboom-band", "gholdengo-setup", "greattusk-bulky", "heatran-trap"],
            ["rotomwash-pivot", "azumarill-vest", "moltres-burn", "garchomp-dance"]
        ] {
            heldOut.append(try await Scenario(draft, catalog: catalog))
        }

        // Four grid profiles, four off grid. Repeat each with its second
        // training answer deliberately inverted. Test outcomes use fresh
        // Bradley–Terry draws, shared by all four rankings.
        let profiles = [
            [0.6, 0.1, 0.1, 0.2], [0.1, 0.6, 0.2, 0.1], [0.1, 0.2, 0.6, 0.1], [0.1, 0.1, 0.2, 0.6],
            [0.73, 0.05, 0.13, 0.09], [0.16, 0.57, 0.12, 0.15], [0.07, 0.16, 0.49, 0.28], [0.21, 0.13, 0.03, 0.63]
        ]
        var seed = Seed()
        var standard = Metrics()
        var scores = [Metrics](repeating: Metrics(), count: 3)
        for profile in profiles {
            for noise in [false, true] {
                let models = try [
                    PreferencePosterior(axes: axes),
                    train(training, profile: profile, inconsistent: noise, active: true, seed: &seed),
                    train(training, profile: profile, inconsistent: noise, active: false, seed: &seed)
                ]
                for draft in heldOut {
                    guard let best = draft.options.map({ utility($0.vector, profile) }).max() else {
                        throw Benchmark.Failure("Missing held-out utility.")
                    }
                    standard.regret += best - utility(draft.standardLeader, profile)
                    standard.trials += 1
                    for (i, model) in models.enumerated() {
                        guard let leader = model.ranked(draft.options).first else { throw Benchmark.Failure("No leader.") }
                        scores[i].regret += best - utility(leader.vector, profile)
                        scores[i].trials += 1
                    }
                    var unseen = draft.pairs()
                    for _ in 0..<64 {
                        let pair = unseen.remove(at: seed.draw(unseen.count))
                        let a = pair.a.vector, b = pair.b.vector
                        let difference = utility(a, profile) - utility(b, profile)
                        let choseA = Double(seed.draw(1_000_000)) / 1e6 < 1 / (1 + exp(-4 * difference))
                        guard let left = draft.standardScores[pair.a.key], let right = draft.standardScores[pair.b.key]
                        else { throw Benchmark.Failure("Missing Standard score.") }
                        // Standard has no probability model. Give it a fixed
                        // baseline link of one logit per four weighted points.
                        let gap = Double(left - right) / 16
                        standard.record(gap: gap, probability: 1 / (1 + exp(-gap)), choseFirst: choseA)
                        for (i, model) in models.enumerated() {
                            let delta = try model.contributions(a, over: b).reduce(0, +)
                            let probability = try model.score(a, against: b).probability
                            scores[i].record(gap: (delta * 1e12).rounded(), probability: probability, choseFirst: choseA)
                        }
                    }
                }
            }
        }
        print("Synthetic preferences only · 8 profiles × clean/inconsistent · 3 questions · 3 held-out drafts × 64 pairs")
        print("Half credit for ties · predictive log loss in nats · Standard logit = weighted points / 4 · mean top regret")
        standard.report("Standard")
        for (i, name) in ["Balanced", "Active", "Random"].enumerated() { scores[i].report(name) }
    }
}
