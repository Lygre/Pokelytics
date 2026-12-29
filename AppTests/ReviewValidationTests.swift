import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

@MainActor
final class ReviewValidationTests: XCTestCase {
    private let question = ReviewCases.comparisons[0].question

    private func workspace() throws -> Workspace {
        let container = try ModelContainer(for: LocalTeamRecord.self, configurations:
            ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        return try Workspace(catalog: Catalog.bundled(), context: container.mainContext)
    }

    private func reference() async throws -> (AdaptivePlanner, [PlanRow], URL, UUID) {
        let work = try workspace()
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let eventID = UUID()
        var saved = PreferenceArchive()
        saved.remember = true
        saved.profiles[.init(axes: [.defense, .coverage])] = [
            .init(id: eventID, delta: [0.25, -0.5], pinCount: 0)
        ]
        try PreferenceFile(directory: directory).replace(PreferenceArchive(), with: saved)
        var members = try ["dragonite-dance", "primarina-pivot", "kingambit-endgame", "dragapult-specs"].map { id in
            Member(set: try XCTUnwrap(work.catalog.sets.first { $0.id == id }).set)
        }
        members[0].set.nickname = "PrivateWing"
        members[0].set.extraLines = ["SecretImportCanary"]
        let original = Team(name: "SavedTitleCanary", catalogRevision: work.catalog.revision, members: members)
        XCTAssertTrue(work.open(original))
        XCTAssertTrue(work.save())
        let model = AdaptivePlanner(workspace: work, preferences: PreferenceSession(directory: directory))
        model.draft.completion.useHazards()
        model.draft.completion.differentProviders = true
        await model.search()
        let rows = try ["irontreads-lead|torkoal-sun", "blissey-support|tentacruel-spin", "blissey-support|irontreads-support"].map { key in
            try XCTUnwrap(model.pool?.rows.first { $0.key == key })
        }
        return (model, rows, directory, eventID)
    }

    func testThreePlansCorrectDirectionsAndLocalOnlyEvidence() async throws {
        let (model, rows, directory, event) = try await reference()
        let exports = try rows.map { ShowdownCodec.export(try model.checked($0), catalog: model.catalog) }
        let store = model.workspace.store.state.active
        let ranking = model.learning.ranking
        let file = PreferenceFile(directory: directory)
        let preferences = try file.read()
        model.select(Array(rows.prefix(2)))
        model.sheet = .compare
        model.response = "ChatHistoryCanary"
        model.openReview(rows: model.selected, baseline: nil)
        let session = try XCTUnwrap(model.review)
        XCTAssertTrue(session.question.isEmpty)
        session.third(rows[2])
        session.reference("B")
        session.edit(question)
        session.preview()
        let request = try XCTUnwrap(session.request, session.message ?? "")
        let packet = request.packet
        XCTAssertEqual(packet.plans, ["A", "B", "C"])
        XCTAssertEqual(packet.baseline, "B")
        XCTAssertEqual(packet.question, question)
        XCTAssertLessThanOrEqual(request.json.utf8.count, 12 * 1024)
        XCTAssertLessThanOrEqual(packet.facts.count, 36)
        XCTAssertEqual(try packet.serialized(), request.json)
        let prompt = request.json + ReviewApple.reviewInstructions
        let canaries = ["PrivateWing", "SavedTitleCanary", "SecretImportCanary", "ChatHistoryCanary",
            "Dragonite", "Iron Treads", "Blissey", "blissey-support", "irontreads-lead",
            "preferenceEvent", "weights", "Booster Energy", "Leftovers", "Tentacruel",
            event.uuidString, model.generation.uuidString, model.workspace.anchorToken.uuidString,
            model.workspace.team.id.uuidString, rows[0].id.requestID.uuidString]
        for secret in canaries {
            XCTAssertFalse(prompt.localizedCaseInsensitiveContains(secret), secret)
        }
        let byKey = Dictionary(uniqueKeysWithValues: packet.facts.map { ($0.key, $0) })
        let speed = try XCTUnwrap(byKey["speed2"]), bell = try XCTUnwrap(byKey["healbell"])
        let ground = try XCTUnwrap(byKey["ground"]), water = try XCTUnwrap(byKey["water"])
        let coverage = try XCTUnwrap(byKey["coverageQuarterPoints"]), risk = try XCTUnwrap(byKey["risk"])
        XCTAssertEqual(speed.values, ["A": 342, "B": 328, "C": 342])
        XCTAssertEqual(coverage.improvement("C", over: "B"), 4)
        XCTAssertEqual(coverage.formatted(89), "22.25")
        XCTAssertEqual(ground.values["C"], 2)
        XCTAssertEqual(risk.improvement("C", over: "B"), -1)
        XCTAssertEqual(water.improvement("C", over: "B"), -1)
        XCTAssertEqual(session.evidence.detail(bell, alias: "C", catalog: model.catalog), ["Blissey"])
        XCTAssertEqual(session.evidence.detail(water, alias: "C", catalog: model.catalog), ["Iron Treads"])
        XCTAssertTrue(session.evidence.detail(speed, alias: "C", catalog: model.catalog).contains { $0.contains("342") })
        let ids = [speed, bell, ground, coverage].map(\.id)
        let cost = [water.id, risk.id]
        guard case .comparison("C", "B", let support, let allCosts) = try request.validate(
            .compare(focus: "C", baseline: "B", support: ids, cost: [risk.id])) else { return XCTFail() }
        XCTAssertEqual(support.map(\.id), ids)
        XCTAssertTrue(Set(cost).isSubset(of: allCosts.map(\.id)))
        let bad: [ReviewSelection] = [
            .compare(focus: "A", baseline: "B", support: ids, cost: cost),
            .compare(focus: "C", baseline: "A", support: ids, cost: cost),
            .compare(focus: "Z", baseline: "B", support: ids, cost: cost),
            .compare(focus: "B", baseline: "C", support: ids, cost: cost),
            .compare(focus: "C", baseline: "B", support: [], cost: cost),
            .compare(focus: "C", baseline: "B", support: ids, cost: []),
            .compare(focus: "C", baseline: "B", support: ids, cost: [risk.id, risk.id]),
            .compare(focus: "C", baseline: "B", support: ids, cost: [coverage.id]),
            .compare(focus: "C", baseline: "B", support: ids, cost: ["f999"]),
            .compare(focus: "C", baseline: "B", support: [bell.id, ground.id], cost: cost),
            .compare(focus: "C", baseline: "B", support: ids + ["f90"], cost: cost),
            .compare(focus: "C", baseline: "B", support: [speed.id, bell.id, water.id], cost: cost),
            .clarify("invented"), .explainCap("w1")
        ]
        for invalid in bad { XCTAssertThrowsError(try request.validate(invalid)) }
        session.stayLocal()
        XCTAssertNotNil(session.card)
        session.reference("A")
        XCTAssertNil(session.card)
        session.preview()
        XCTAssertNil(session.request, "An explicit conflicting baseline must be resolved.")
        session.edit("Does C match A’s Speed with fewer Ground weaknesses?")
        session.preview()
        session.stayLocal()
        guard case .comparison("C", "A", _, _) = session.card else { return XCTFail(session.message ?? "") }
        model.closeReview()
        XCTAssertEqual(model.selected.map(\.id), Array(rows.prefix(2)).map(\.id))
        XCTAssertEqual(model.learning.ranking, ranking)
        XCTAssertEqual(try file.read(), preferences)
        XCTAssertEqual(model.workspace.store.state.active, store)
        XCTAssertEqual(try rows.map { ShowdownCodec.export(try model.checked($0), catalog: model.catalog) }, exports)
        XCTAssertTrue(exports[0].contains("Iron Treads @ Booster Energy"))
        XCTAssertTrue(exports[2].contains("Iron Treads @ Leftovers"))
    }

    func testNegatedNumericBoundsIncludeTheLimitAndKeepStrictComparisonsStrict() throws {
        let catalog = try Catalog.bundled()
        let cases: [(String, [Int])] = [
            ("no more than two", [1, 2]), ("no greater than 2", [1, 2]), ("no higher than two", [1, 2]),
            ("no fewer than two", [2, 3]), ("no less than 2", [2, 3]), ("no lower than two", [2, 3]),
            ("at most two", [1, 2]), ("at least two", [2, 3]),
            ("more than two", [3]), ("fewer than two", [1])
        ]
        for (bound, allowed) in cases {
            let text = "Compare B with \(bound) Ground weaknesses"
            let query = try ReviewQuery(text, catalog: catalog, cap: false)
            for count in 1...3 {
                let packet = ReviewPacket(schema: 1, kind: .compare, question: text, baseline: "A", plans: ["A", "B"],
                    scope: .init(evidence: "complete", bounded: false, conditions: "default"), search: nil,
                    facts: [ReviewFact(1, .weaknesses, term: "ground", values: ["A": 4, "B": count])])
                XCTAssertEqual(query.permits("B", in: packet), allowed.contains(count), "\(text), B has \(count)")
            }
        }
    }

    func testNoMoreThanFiltersBothLocalAndModelSelections() throws {
        let text = "Which plan has no more than two Ground weaknesses?"
        let query = try ReviewQuery(text, catalog: Catalog.bundled(), cap: false)
        let ground = ReviewFact(1, .weaknesses, term: "ground", values: ["A": 4, "B": 3, "C": 2])
        let packet = ReviewPacket(schema: 1, kind: .compare, question: text, baseline: "A", plans: ["A", "B", "C"],
            scope: .init(evidence: "complete", bounded: false, conditions: "default"), search: nil, facts: [ground])
        let request = try ReviewRequest(packet: packet, query: query)
        XCTAssertEqual(try request.validate(request.localSelection()),
                       .comparison(focus: "C", baseline: "A", support: [ground], costs: []))
        XCTAssertThrowsError(try request.validate(.compare(focus: "B", baseline: "A", support: [ground.id], cost: []))) {
            XCTAssertEqual($0 as? ReviewFailure, .invalid)
        }
    }

    func testNumericNegationDoesNotNegateAMoveRequirement() async throws {
        let (model, rows, _, _) = try await reference()
        let evidence = try ReviewEvidence(model, rows: rows, cap: false)
        XCTAssertNoThrow(try evidence.packet(question: "Can C keep Heal Bell with no more than two Ground weaknesses?",
                                             baseline: "B", catalog: model.catalog))
        XCTAssertThrowsError(try evidence.packet(question: "Can C have no Heal Bell and no more than two Ground weaknesses?",
                                                 baseline: "B", catalog: model.catalog))
    }

    func testAmbiguousAndContradictoryClausesRequireEditing() async throws {
        let (model, rows, _, _) = try await reference()
        let value = try ReviewEvidence(model, rows: rows, cap: false)
        for text in ["Compare C to A on Speed", "Is C faster than A?", "Does C have fewer than two Ground weaknesses?",
                     "Can C avoid Heal Bell and gain Speed over B?", "Can C drop Heal Bell?",
                     "Does C have more than 342 Speed?", "Can C get 342 Speed and zero Ground weaknesses?",
                     "Does C have Speed 342 coverage?", "Can C have Speed at least 343?",
                     "Can C improve Speed, risk, coverage, role depth and Ground weaknesses?"] {
            XCTAssertThrowsError(try value.packet(question: text, baseline: "B", catalog: model.catalog), text)
        }
        XCTAssertNoThrow(try value.packet(question: "Can C have fewer than three Ground weaknesses?", baseline: "B", catalog: model.catalog))
        model.draft.weaknessCaps[.ground] = 2
        await model.search()
        model.openCapReview()
        let cap = try XCTUnwrap(model.review?.evidence)
        XCTAssertThrowsError(try cap.packet(question: "Show a new pair that is faster than the removed pair", baseline: nil, catalog: model.catalog))
    }

    func testQuestionBoundaryAndByteBudget() throws {
        let accepted = String(repeating: "é", count: 240)
        XCTAssertNoThrow(try ReviewPrivacy.check(accepted, names: []))
        for prompt in ["", " ", accepted + "x", "C\nA", "C\tA", "A\u{202e}C", "A\u{2028}B", "a@b.com",
                       "Call 212-555-0190", "Visit 123 Example Lane", "example.com", "https://x", "www.site",
                       "player#123", "u/player", "342 Elm Pkwy", "username trainer_blue", "//localhost/private", "＠player", "Ability: Swift Swim", "EVs: 4 HP",
                       "Iron Treads @ Booster Energy", "Does privatewing have Speed?"] {
            XCTAssertThrowsError(try ReviewPrivacy.check(prompt, names: ["PrivateWing"]), prompt)
        }
        XCTAssertEqual(ReviewPrivacy.removingNicknames("My PrivateWing?", names: ["PrivateWing"]), "My ?")
        let scope = ReviewPacket.Scope(evidence: "complete", bounded: false, conditions: "default")
        for count in [1, 37] {
            let facts = (1...count).map { ReviewFact($0, .speed2, values: ["A": 1, "B": 2]) }
            let packet = ReviewPacket(schema: 1, kind: .compare, question: count == 1 ? String(repeating: "x", count: 13_000) : "Speed?",
                                      baseline: "A", plans: ["A", "B"], scope: scope, search: nil, facts: facts)
            XCTAssertThrowsError(try packet.serialized())
        }
    }

    func testProvisionalAndUnknownEvidenceCannotProduceSpeedOrThreatClaims() async throws {
        for moves in [[], ["roost"]] {
            let work = try workspace()
            work.add(.init(species: "dragonite", moves: moves))
            XCTAssertTrue(work.analysis.pin(.species("unresolved-canary"), for: work.team.id))
            let planner = AdaptivePlanner(workspace: work)
            await planner.search()
            let rows = Array(try XCTUnwrap(planner.pool).rows.prefix(2))
            let evidence = try ReviewEvidence(planner, rows: rows, cap: false)
            let packet = try evidence.packet(question: "Compare B on risk.", baseline: "A", catalog: planner.catalog).packet
            XCTAssertEqual(packet.scope.evidence, moves.isEmpty ? "typesOnly" : "knownMoves")
            XCTAssertEqual(Set(packet.facts.compactMap(\.metric.axis)), moves.isEmpty ? [.defense] : [.defense, .coverage, .roles])
            for text in ["Does B have Speed 342?", "Compare pinned threats for B."] {
                XCTAssertThrowsError(try evidence.packet(question: text, baseline: "A", catalog: planner.catalog))
            }
            if moves.isEmpty {
                XCTAssertThrowsError(try evidence.packet(question: "Does B keep Roost?", baseline: "A", catalog: planner.catalog))
            }
        }
    }
}
