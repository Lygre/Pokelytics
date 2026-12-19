import XCTest
@testable import PokelyticsCore

final class PreferenceTests: XCTestCase {
    private let four: [PlanAxis] = [.defense, .coverage, .roles, .speed]

    private func check(_ actual: [Double], _ expected: [Double],
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.count, expected.count, file: file, line: line)
        for (x, y) in zip(actual, expected) {
            XCTAssertEqual(x, y, accuracy: 1e-8, file: file, line: line)
        }
    }

    func testHandFixtureMatchesExactPosteriorAndDisplayOrderDoesNotTrain() throws {
        let a = PlanVector([4, 0]), b = PlanVector([0, 4])
        var model = try PreferencePosterior(scales: [4, 4], denominator: 4, beta: 2 * log(3.0))
        let delta = try model.difference(a, over: b)
        check(model.probabilities(for: delta), [0.75, 0.5, 0.25])
        let score = try model.score(a, against: b)
        XCTAssertEqual(score.probability, 0.5, accuracy: 1e-8)
        XCTAssertEqual(score.gain, 0.1258145837, accuracy: 1e-8)
        var flipped = model
        try model.observe(winner: a, loser: b)
        try flipped.observe(delta: flipped.difference(b, over: a).map { -$0 })
        check(model.mass, [0.5, 1.0 / 3, 1.0 / 6])
        check(model.mean, [7.0 / 12, 5.0 / 12])
        XCTAssertEqual(model.mass, flipped.mass)
    }

    func testProjectionValidationExtremeUpdatesAndReplay() throws {
        XCTAssertThrowsError(try PreferencePosterior(axes: [.defense]))
        XCTAssertThrowsError(try PreferencePosterior(axes: [.speed, .speed]))
        XCTAssertThrowsError(try PreferencePosterior(axes: [.speed, .defense]))
        XCTAssertThrowsError(try PreferencePosterior(axes: PlanAxis.allCases))
        let pinned = try PreferencePosterior(axes: PlanAxis.allCases, pinCount: 3)
        XCTAssertEqual(pinned.mass.count, 126)
        let raw = PlanVector([4, 8, 2, 80, 3])
        check(try pinned.difference(raw, over: PlanVector([0, 0, 0, 0, 0])), [1, 1, 1, 1, 1])
        var model = try PreferencePosterior(axes: four)
        XCTAssertEqual(model.mass.count, 84)
        var replay = model
        let events: [[Double]] = [[1, -1, 0, 0], [0, 0, 2, -5], [-1, 1, 0, 0]]
        for delta in events { try model.observe(delta: delta) }
        for delta in events.reversed() { try replay.observe(delta: delta) }
        check(model.mass, replay.mass)
        try model.observe(delta: [2_000, -2_000, 0, 0])
        XCTAssertEqual(model.mass.reduce(0, +), 1, accuracy: 1e-10)
        XCTAssertTrue(model.mass.allSatisfy { $0.isFinite && $0 >= 0 })
        let prior = model.mass
        for invalid: [Double] in [[], [1, 2], [0, 0, 0, 0], [0, .nan, 0, 1], [.infinity, 0, 0, 0],
                                  [.greatestFiniteMagnitude, 1, 0, 0]] {
            XCTAssertThrowsError(try model.observe(delta: invalid))
            XCTAssertEqual(model.mass, prior)
        }
    }

    private struct Reference: Decodable {
        struct State: Decodable {
            let mean_weights: [Double]
            let top_vector: [Int]
            let top_pairs: [[String]]
            let co_maximizing_vectors: [[Int]]
        }
        struct Question: Decodable {
            let before, after_a, after_b: State
            let a, b: [Int]
            let pair_count: Int
            let information_bits, model_choice_probability_a: Double
        }
        struct Group: Decodable {
            let vector: [Int]
            let unordered_pairs: [[String]]
        }
        struct Scenario: Decodable { let frontier: [Group] }
        let cases: [String: Scenario]
        let first_questions: [String: Question]
    }

    func testEverySuppliedQuestionAndBothAnswersAgainstIndependentReference() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Adaptive", withExtension: "json", subdirectory: "Fixtures"))
        let ref = try JSONDecoder().decode(Reference.self, from: Data(contentsOf: url))
        XCTAssertEqual(ref.first_questions.count, 2)
        for (name, expected) in ref.first_questions {
            let options = try XCTUnwrap(ref.cases[name]).frontier.flatMap { group in
                group.unordered_pairs.map {
                    PreferenceCandidate(key: $0.joined(separator: "|"), vector: PlanVector(group.vector))
                }
            }
            func verify(_ model: PreferencePosterior, _ expected: Reference.State) {
                check(model.mean, expected.mean_weights)
                let ranked = model.ranked(options.reversed())
                XCTAssertEqual(ranked.first?.vector.values, expected.top_vector)
                XCTAssertEqual(Set(ranked), Set(options))
                XCTAssertEqual(ranked.filter { $0.vector.values == expected.top_vector }.map(\.key),
                               expected.top_pairs.map { $0.joined(separator: "|") }.sorted())
                let tied = Set(model.leaders(options).map(\.vector))
                XCTAssertEqual(tied.sorted().map(\.values), expected.co_maximizing_vectors)
            }
            var model = try PreferencePosterior(axes: four)
            verify(model, expected.before)
            let next = try XCTUnwrap(QuestionSelector.best(in: options.reversed(), posterior: model))
            XCTAssertEqual(next.pairCount, expected.pair_count)
            XCTAssertEqual(next.a.vector.values, expected.a)
            XCTAssertEqual(next.b.vector.values, expected.b)
            XCTAssertEqual(next.probability, expected.model_choice_probability_a, accuracy: 1e-8)
            XCTAssertEqual(next.gain, expected.information_bits, accuracy: 1e-8)
            var opposite = model
            try model.observe(winner: next.a.vector, loser: next.b.vector)
            try opposite.observe(winner: next.b.vector, loser: next.a.vector)
            verify(model, expected.after_a)
            verify(opposite, expected.after_b)
        }
    }

    func testQuestionCapDeterminismRepresentativesAndExclusions() throws {
        let model = try PreferencePosterior(axes: [.defense, .coverage])
        let options = (0...40).map { i in PreferenceCandidate(key: "z\(i)", vector: PlanVector([-i, 2 * i])) }
        let first = options[0], last = options[40]
        let alias = PreferenceCandidate(key: "a", vector: first.vector)
        XCTAssertNil(QuestionSelector.best(in: [], posterior: model))
        XCTAssertNil(QuestionSelector.best(in: [first, alias], posterior: model))
        let two = try XCTUnwrap(QuestionSelector.best(in: [first, alias, last], posterior: model))
        XCTAssertEqual(two.b, alias)
        XCTAssertNil(QuestionSelector.best(in: [last, first, alias], posterior: model, excluding: [two.pair]))
        let question = try XCTUnwrap(QuestionSelector.best(in: options, posterior: model))
        XCTAssertEqual(question.pairCount, 276)
        XCTAssertEqual(question.pair, QuestionSelector.best(in: options.reversed(), posterior: model)?.pair)
        let lowGain = [PlanVector([0, 1]), PlanVector([1, 0])].enumerated().map {
            PreferenceCandidate(key: String($0.offset), vector: $0.element)
        }
        XCTAssertNil(QuestionSelector.best(in: lowGain, posterior: try PreferencePosterior(axes: [.coverage, .speed])))
    }
}
