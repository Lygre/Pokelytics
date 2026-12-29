import PokelyticsCore
import SwiftData
import XCTest
#if os(macOS)
import Darwin
#endif
@testable import Pokelytics

@MainActor
final class PreferenceSessionTests: XCTestCase {
    private let axes: [PlanAxis] = [.defense, .coverage, .roles, .speed]
    private let choices = [
        PreferenceCandidate(key: "lead", vector: PlanVector([-21, 101, 3, 342])),
        PreferenceCandidate(key: "blissey|tentacruel", vector: PlanVector([-17, 85, 4, 328])),
        PreferenceCandidate(key: "blissey|support", vector: PlanVector([-18, 89, 4, 342])),
        PreferenceCandidate(key: "tie", vector: PlanVector([-20, 95, 4, 342]))
    ]

    private func configure(_ session: PreferenceSession, complete: Bool = true) {
        session.configure(requestID: UUID(), axes: axes, pinCount: 0, complete: complete, candidates: choices)
    }

    private func directory() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func catalogPlanner(split: Bool) async throws -> AdaptivePlanner {
        let container = try ModelContainer(for: LocalTeamRecord.self, configurations:
            ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let catalog = try Catalog.bundled()
        let work = try Workspace(catalog: catalog, context: container.mainContext)
        for id in ["dragonite-dance", "primarina-pivot", "kingambit-endgame", "dragapult-specs"] {
            work.add(try XCTUnwrap(catalog.sets.first { $0.id == id }).set)
        }
        let model = AdaptivePlanner(workspace: work, client: ManualPlannerClient(),
                                    preferences: PreferenceSession(directory: directory()))
        model.draft.completion.useHazards()
        model.draft.completion.differentProviders = split
        await model.search()
        return model
    }

    func testCompletedQuestionKeepsDisplayedBuildsAndExplainsTheThirdLeaderLocally() async throws {
        let model = try await catalogPlanner(split: true)
        let pool = try XCTUnwrap(model.pool)
        let session = model.learning
        let original = model.workspace.team
        let initial = session.ranking
        let tied = model.tiedLeaders.map(\.key)
        XCTAssertEqual(pool.rows.count, 124)
        XCTAssertEqual(model.front?.count, 19)
        XCTAssertEqual(tied, ["irontreads-lead|torkoal-sun", "glimmora-lead|irontreads-support"])
        let selected = Array(pool.rows.prefix(2))
        model.select(selected)
        model.ask()
        let question = try XCTUnwrap(session.question)
        XCTAssertTrue(model.learningReviewRows.isEmpty)
        model.respond(question, prefer: question.b)
        let change = try XCTUnwrap(session.lastChange)
        XCTAssertEqual(change.question, question)
        XCTAssertEqual(change.baseline, "B")
        XCTAssertFalse(change.alreadyFirst)
        XCTAssertEqual(change.previousLeaders.map(\.key), tied)
        XCTAssertEqual(change.reference, question.a)
        XCTAssertEqual(change.signedDifference, [3, -12, 1, 0])
        XCTAssertEqual(change.scales, [4, 8, 2, 80])
        XCTAssertEqual(change.previousWeights, [0.25, 0.25, 0.25, 0.25])
        XCTAssertEqual(change.currentWeights, session.weights)
        XCTAssertEqual(change.before.reduce(0, +), -0.062500, accuracy: 1e-12)
        XCTAssertEqual(change.after.reduce(0, +), 0.12730169714502265, accuracy: 1e-12)
        XCTAssertEqual(model.tiedLeaders.map(\.key), ["blissey-support|irontreads-support"])

        let rows = model.learningReviewRows
        XCTAssertEqual(rows.map(\.key), ["irontreads-lead|torkoal-sun", "blissey-support|tentacruel-spin",
                                         "blissey-support|irontreads-support"])
        let exports = try rows.map { ShowdownCodec.export(try model.checked($0), catalog: model.catalog) }
        XCTAssertTrue(exports[0].contains("Iron Treads @ Booster Energy"))
        XCTAssertTrue(exports[2].contains("Iron Treads @ Leftovers"))
        let ranking = session.ranking
        let revision = session.revision
        model.openReview(rows: rows, baseline: change.baseline)
        XCTAssertNotNil(model.review)
        model.closeReview()
        XCTAssertNil(model.review)
        XCTAssertEqual(session.revision, revision)
        XCTAssertEqual(session.ranking, ranking)
        XCTAssertEqual(model.order, .personal)
        model.order = .standard
        XCTAssertEqual(model.learningReviewRows.map(\.id), rows.map(\.id))
        XCTAssertEqual(model.selected.map(\.id), selected.map(\.id))
        try model.save(model.prepareCopies(selected))
        XCTAssertEqual(session.count, 1)
        XCTAssertEqual(session.ranking, ranking)
        XCTAssertEqual(model.workspace.team, original)
        XCTAssertEqual(try rows.map { ShowdownCodec.export(try model.checked($0), catalog: model.catalog) }, exports)
        session.undo()
        XCTAssertEqual(model.tiedLeaders.map(\.key), tied)
        XCTAssertEqual(session.ranking, initial)
        XCTAssertEqual(session.count, 0)
        XCTAssertTrue(model.learningReviewRows.isEmpty)
        XCTAssertNil(session.lastDisplayedID)
        XCTAssertNil(session.lastChange)

        // Selecting the already tied leader never creates a duplicate C.
        model.ask()
        let again = try XCTUnwrap(session.question)
        model.respond(again, prefer: again.a)
        XCTAssertEqual(session.lastChange?.baseline, "A")
        XCTAssertTrue(try XCTUnwrap(session.lastChange).alreadyFirst)
        XCTAssertEqual(model.learningReviewRows.map(\.key), [again.a.key, again.b.key])
        model.draft.weaknessCaps[.ground] = 2
        XCTAssertNil(session.lastDisplayedID)
        XCTAssertNil(session.lastChange)
        XCTAssertTrue(model.learningReviewRows.isEmpty)
    }

    func testUnchangedLeaderAndNeutralReviewDoNotInventPreferenceChanges() async throws {
        let model = try await catalogPlanner(split: false)
        let session = model.learning
        XCTAssertEqual(model.pool?.rows.count, 499)
        XCTAssertEqual(model.front?.count, 27)
        let initial = session.ranking
        let leader = try XCTUnwrap(initial.first)
        XCTAssertEqual(leader.key, "landorustherian-scarf|torkoal-sun")
        for baseline in ["A", "B"] {
            model.ask()
            let question = try XCTUnwrap(session.question)
            let pick = baseline == "A" ? question.a : question.b
            model.respond(question, prefer: pick)
            let change = try XCTUnwrap(session.lastChange)
            XCTAssertEqual(change.baseline, baseline)
            XCTAssertTrue(change.alreadyFirst)
            XCTAssertEqual(change.oldLeader, leader)
            XCTAssertEqual(change.newLeader, leader)
            XCTAssertEqual(change.reference, pick)
            XCTAssertEqual(model.learningReviewRows.map(\.key), [question.a.key, question.b.key, leader.key])
            session.undo()
        }
        model.ask()
        let skipped = try XCTUnwrap(session.question)
        model.respond(skipped, prefer: nil)
        XCTAssertEqual(model.learningReviewRows.map(\.key), [skipped.a.key, skipped.b.key])
        XCTAssertEqual(session.lastDisplayedID, skipped.id)
        model.openReview(rows: model.learningReviewRows, baseline: nil)
        XCTAssertNotNil(model.review)
        model.closeReview()
        XCTAssertNil(session.lastChange)
        XCTAssertEqual(session.ranking, initial)
        XCTAssertEqual(session.count, 0)
        model.ask(next: true)
        let active = try XCTUnwrap(session.question)
        XCTAssertTrue(model.learningReviewRows.isEmpty)
        model.dismissQuestion(active)
        XCTAssertEqual(model.learningReviewRows.map(\.key), [active.a.key, active.b.key])
        XCTAssertEqual(session.count, 0)
        session.reset()
        XCTAssertTrue(model.learningReviewRows.isEmpty)
        XCTAssertNil(session.lastDisplayedID)
    }

    func testSessionOnlyByDefaultQuestionsConsumeOnceAndUndoIsIndependent() throws {
        let url = directory()
        let session = PreferenceSession(directory: url)
        configure(session)
        XCTAssertEqual(session.leaders.map(\.key), ["lead", "tie"])
        XCTAssertNil(session.question)
        session.ask()
        let q = try XCTUnwrap(session.question)
        XCTAssertEqual(q.a, choices[0])
        XCTAssertEqual(q.b, choices[1])
        session.answer(q, preferred: choices[2])
        XCTAssertEqual(session.count, 0)
        session.answer(q, preferred: q.b)
        session.answer(q, preferred: q.a)
        XCTAssertEqual(session.count, 1)
        XCTAssertEqual(session.lastChange?.winner, q.b)
        XCTAssertEqual(session.lastChange?.oldLeader, q.a)
        XCTAssertEqual(session.ranking.first, choices[2])
        XCTAssertLessThan(try XCTUnwrap(session.lastChange).before.reduce(0, +), 0)
        XCTAssertGreaterThan(try XCTUnwrap(session.lastChange).after.reduce(0, +), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        session.undo()
        XCTAssertEqual(session.leaders.map(\.key), ["lead", "tie"])
        session.ask()
        let again = try XCTUnwrap(session.question)
        XCTAssertNotEqual(again.id, q.id)
        XCTAssertEqual(again.pair, q.pair)
        session.answer(q, preferred: q.a)
        XCTAssertEqual(session.count, 0)
    }

    private func isExcludedFromBackup(_ directory: URL) throws -> Bool {
        if try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true {
            return true
        }
        #if os(macOS)
        // Hosted Mac runners can deny backupd's XPC connection, making
        // Foundation report false even when it wrote the exclusion marker.
        // Check the persisted value, not just the presence of an attribute.
        let key = "com.apple.metadata:com_apple_backup_excludeItem"
        let size = getxattr(directory.path, key, nil, 0, 0, 0)
        guard size > 0 else { return false }
        var bytes = Data(count: size)
        let count = bytes.withUnsafeMutableBytes { getxattr(directory.path, key, $0.baseAddress, size, 0, 0) }
        guard count == size else { return false }
        let marker = try PropertyListSerialization.propertyList(from: bytes, format: nil)
        return marker as? String == "com.apple.backupd"
        #else
        return false
        #endif
    }

    func testOptInDisclosureRelaunchBackupExclusionProfileIsolationAndReset() throws {
        for include in [true, false] {
            let directory = directory()
            let session = PreferenceSession(directory: directory)
            configure(session)
            session.ask()
            let first = try XCTUnwrap(session.question)
            session.answer(first, preferred: first.b)
            session.setRemembering(true, includeSession: include)
            XCTAssertEqual(session.hasSessionAnswers, !include)
            session.next()
            if session.question == nil { session.ask() }
            let second = try XCTUnwrap(session.question)
            session.answer(second, preferred: second.a)
            XCTAssertEqual(session.count, 2)
            let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
            let contents = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(contents.contains("blissey"))
            XCTAssertTrue(contents.contains("delta"))
            XCTAssertTrue(try isExcludedFromBackup(directory))
            let reopened = PreferenceSession(directory: directory)
            configure(reopened)
            XCTAssertEqual(reopened.count, include ? 2 : 1)
            XCTAssertTrue(reopened.remembering)
            if include { XCTAssertEqual(reopened.weights, session.weights) }
            reopened.configure(requestID: UUID(), axes: [.defense, .coverage], pinCount: 0, complete: true, candidates: [])
            XCTAssertEqual(reopened.count, 0)
            configure(reopened)
            reopened.setRemembering(false)
            reopened.ask()
            let next = try XCTUnwrap(reopened.question)
            reopened.answer(next, preferred: next.b)
            let another = PreferenceSession(directory: directory)
            configure(another)
            XCTAssertEqual(another.count, include ? 2 : 1)
            XCTAssertFalse(another.remembering)
            another.reset()
            XCTAssertEqual(another.count, 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
    }

    func testSkipRoundLimitPauseAndLateQuestionAfterReset() async throws {
        let session = PreferenceSession(directory: directory())
        configure(session)
        session.ask()
        var seen = Set<PreferencePair>()
        for _ in 0..<3 {
            let q = try XCTUnwrap(session.question)
            XCTAssertTrue(seen.insert(q.pair).inserted)
            session.answer(q, preferred: nil)
            session.next()
        }
        XCTAssertNil(session.question)
        XCTAssertFalse(session.canNext)
        XCTAssertEqual(session.count, 0)
        session.ask()
        let q = try XCTUnwrap(session.question)
        session.setPaused(true)
        session.answer(q, preferred: q.a)
        XCTAssertNil(session.question)
        XCTAssertFalse(session.canAsk)
        session.setPaused(false)
        session.setRemembering(true)
        session.ask()
        let stale = try XCTUnwrap(session.question)
        let delayed = Task { @MainActor in session.answer(stale, preferred: stale.b) }
        session.reset()
        await delayed.value
        XCTAssertEqual(session.count, 0)
        XCTAssertFalse(session.canUndo)
        configure(session, complete: false)
        XCTAssertFalse(session.canAsk)
        XCTAssertTrue(session.ranking.isEmpty)
        configure(session)
        session.ask()
        let beforeRefresh = try XCTUnwrap(session.question)
        configure(session)
        session.answer(beforeRefresh, preferred: beforeRefresh.b)
        XCTAssertEqual(session.count, 0)
    }

    func testDiskFailurePreservesAnswerForRetryAndCorruptStoreIsIsolated() throws {
        let directory = directory()
        let session = PreferenceSession(directory: directory)
        configure(session)
        session.setRemembering(true)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        let original = try Data(contentsOf: file)
        session.ask()
        let q = try XCTUnwrap(session.question)
        try Data([0xff]).write(to: file)
        session.answer(q, preferred: q.b)
        XCTAssertEqual(session.count, 0)
        XCTAssertEqual(session.question, q)
        XCTAssertTrue(session.canRetry)
        let broken = PreferenceSession(directory: directory)
        configure(broken)
        XCTAssertNotNil(broken.message)
        XCTAssertFalse(broken.remembering)
        try original.write(to: file)
        session.retry()
        XCTAssertEqual(session.count, 1)
        XCTAssertFalse(session.canRetry)
        session.next()
        let next = try XCTUnwrap(session.question)
        try Data([0x00]).write(to: file)
        session.answer(next, preferred: next.a)
        session.useSessionOnly()
        XCTAssertFalse(session.remembering)
        XCTAssertEqual(session.count, 2)
    }

    func testUndoRestoresTheEvictedAnswerBothHereAndOnDisk() throws {
        let directory = directory()
        let session = PreferenceSession(directory: directory)
        session.setRemembering(true)
        var before = [Double]()
        for index in 0...64 {
            // Distinct actual recommendations with the same trade-off, as can
            // occur in consecutive drafts. Opposite answers keep gain high.
            let inputs = choices.prefix(2).map { PreferenceCandidate(key: "\(index)\($0.key)", vector: $0.vector) }
            session.configure(requestID: UUID(), axes: axes, pinCount: 0, complete: true, candidates: inputs)
            session.ask()
            let q = try XCTUnwrap(session.question)
            before = session.weights
            session.answer(q, preferred: index == 64 || index % 2 == 1 ? q.b : q.a)
        }
        XCTAssertEqual(session.count, 64)
        XCTAssertNotEqual(session.weights, before)
        session.undo()
        XCTAssertEqual(session.count, 64)
        XCTAssertEqual(session.weights, before)
        let reopened = PreferenceSession(directory: directory)
        configure(reopened)
        XCTAssertEqual(reopened.count, 64)
        XCTAssertEqual(reopened.weights, before)
    }

    func testReplayRejectsDuplicateEventsAndIncompatibleOrUnscaledFeatures() throws {
        let key = PreferenceProfile(axes: [.coverage, .threats])
        let event = PreferenceEvent(id: UUID(), delta: [0.5, -1.0 / 3], pinCount: 3)
        var saved = PreferenceArchive()
        saved.profiles[key] = [event]
        XCTAssertNoThrow(try saved.validate())
        saved.profiles[key] = [event, event]
        XCTAssertThrowsError(try saved.validate())
        saved.profiles[key] = [PreferenceEvent(id: UUID(), delta: [0.5, -1.0 / 3], pinCount: 2)]
        XCTAssertThrowsError(try saved.validate())
        saved.profiles[key] = [event]
        saved.schema += 1
        XCTAssertThrowsError(try saved.validate())
    }

    func testFailedOptOutPreventsNewSavesUntilRetryOrSessionOnly() throws {
        for retry in [true, false] {
            let url = directory()
            let session = PreferenceSession(directory: url)
            configure(session)
            session.setRemembering(true)
            session.ask()
            let first = try XCTUnwrap(session.question)
            session.answer(first, preferred: first.a)
            session.ask()
            let stale = try XCTUnwrap(session.question)
            let file = url.appending(path: "choices.json")
            let original = try Data(contentsOf: file)
            try Data([0xff]).write(to: file)
            session.setRemembering(false)
            try original.write(to: file)

            // Disk has recovered, but no write may silently supersede the opt-out.
            session.answer(stale, preferred: stale.b)
            session.undo()
            session.ask()
            XCTAssertNil(session.question)
            XCTAssertFalse(session.canAsk)
            XCTAssertFalse(session.canUndo)
            XCTAssertTrue(session.canRetry)
            XCTAssertEqual(session.count, 1)
            XCTAssertEqual(try Data(contentsOf: file), original)
            if retry { session.retry() } else { session.useSessionOnly() }
            XCTAssertFalse(session.remembering)
            session.ask()
            let next = try XCTUnwrap(session.question)
            session.answer(next, preferred: next.a)
            XCTAssertEqual(session.count, 2)
            let reopened = PreferenceSession(directory: url)
            configure(reopened)
            XCTAssertEqual(reopened.count, 1)
            XCTAssertEqual(reopened.remembering, !retry)
        }
    }

    func testFailedResetBlocksTrainingUntilRetry() throws {
        let url = directory()
        let session = PreferenceSession(directory: url)
        configure(session)
        session.setRemembering(true)
        session.ask()
        let stale = try XCTUnwrap(session.question)
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: url.path)
        session.reset()
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        session.answer(stale, preferred: stale.a)
        XCTAssertTrue(session.canRetry)
        XCTAssertFalse(session.canAsk)
        XCTAssertNil(session.question)
        XCTAssertEqual(session.count, 0)
        session.retry()
        XCTAssertFalse(session.canRetry)
        XCTAssertFalse(session.remembering)
        XCTAssertFalse(manager.fileExists(atPath: url.appending(path: "choices.json").path))
    }

    func testOldWindowCannotRestoreAResetProfile() async throws {
        let url = directory()
        let old = PreferenceSession(directory: url)
        configure(old)
        old.setRemembering(true)
        old.ask()
        let first = try XCTUnwrap(old.question)
        old.answer(first, preferred: first.b)
        old.ask()
        let q = try XCTUnwrap(old.question)
        let independent = PreferenceSession(directory: directory())
        configure(independent)
        independent.ask()
        let delayed = Task { @MainActor in old.answer(q, preferred: q.a) }
        let current = PreferenceSession(directory: url)
        current.reset()
        await delayed.value
        XCTAssertNil(old.question)
        XCTAssertNil(old.lastChange)
        XCTAssertFalse(old.canUndo)
        XCTAssertFalse(old.canRetry)
        XCTAssertFalse(old.remembering)
        XCTAssertEqual(old.count, 0)
        XCTAssertNotNil(independent.question)
        let fresh = PreferenceSession(directory: url)
        configure(fresh)
        XCTAssertFalse(fresh.remembering)
        XCTAssertEqual(fresh.count, 0)
    }
}
