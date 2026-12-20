import XCTest
import PokelyticsCore
@testable import EditBenchmarkSupport

final class RetrievalTests: XCTestCase {
    private func row(_ id: Int, lost: Int = 0, points: Int = 20) -> ReferenceRank {
        ReferenceRank(gap: 0, members: 2, lost: lost, fields: 2, points: points, key: "\(id)")
    }

    func testShortReversedMissingAndTies() throws {
        let list = (1...7).map { row($0) }
        XCTAssertNil(Retrieval(exact: [], shown: []))
        let none = try XCTUnwrap(Retrieval(exact: list, shown: []))
        XCTAssertEqual(none.ndcg, 0)
        XCTAssertNil(none.difference)
        XCTAssertNil(none.quarterPointRegret)
        let short = try XCTUnwrap(Retrieval(exact: list, shown: [row(2)]))
        XCTAssertEqual(short.recall, 0.2)
        XCTAssertEqual(short.boundaryTies, 2)
        XCTAssertEqual(short.difference?.objective, "key")
        XCTAssertTrue(short.tiedTop1)
        XCTAssertFalse(short.top1)
        XCTAssertFalse(short.ordered)
        let reversed = try XCTUnwrap(Retrieval(exact: list, shown: list.prefix(5).reversed()))
        XCTAssertEqual(reversed.recall, 1)
        XCTAssertLessThan(reversed.ndcg, 1)
        XCTAssertEqual(reversed.ranks, [5, 4, 3, 2, 1])
        let absent = try XCTUnwrap(Retrieval(exact: list, shown: [row(12), row(6)]))
        XCTAssertEqual(absent.ranks, [nil, 6])
        XCTAssertEqual(absent.ndcg, 0)
        XCTAssertNil(absent.quarterPointRegret)
        let small = try XCTUnwrap(Retrieval(exact: [row(1), row(2)], shown: [row(1), row(2)]))
        XCTAssertEqual(small.ndcg, 1)
        XCTAssertEqual(small.k, 2)
        XCTAssertTrue(small.ordered)
    }

    func testEarlierObjectivesAndRegret() {
        let list = [row(1), row(2, points: 8), row(3, lost: 1, points: 30)]
        XCTAssertEqual(Retrieval(exact: list, shown: [list[1]])?.quarterPointRegret, 12)
        XCTAssertNil(Retrieval(exact: list, shown: [list[2]])?.quarterPointRegret)
        XCTAssertEqual(Retrieval(exact: list, shown: [list[2]])?.difference?.objective, "lost")
        XCTAssertEqual(Scope.union([row(2), row(3)], [row(1), row(2)]), [row(1), row(2), row(3)])
    }
}
