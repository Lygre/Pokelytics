import PokelyticsCore
import XCTest
@testable import Pokelytics

final class EditorValidationTests: XCTestCase {
    func testNumericFieldsRejectOutOfRangeAndMalformedTextThenAcceptBoundaries() {
        let blank = PokemonSet(species: "kingambit")
        let cases: [(EditorNumber, Int, Int)] = [
            (.level, 1, 100), (.happiness, 0, 255), (.iv, 0, 31), (.ev(.atk, in: blank), 0, 252)
        ]
        for (field, low, high) in cases {
            for text in ["", " ", "2.5", "5e1", "1a", String(low - 1), String(high + 1),
                         String(Int.max), String(Int.min)] {
                XCTAssertNotNil(field.problem(text), text)
                XCTAssertNil(field.adjusted(text, increasing: true), text)
                XCTAssertNil(field.adjusted(text, increasing: false), text)
            }
            XCTAssertNil(field.problem(String(low)))
            XCTAssertNil(field.problem(String(high)))
            XCTAssertNil(field.adjusted(String(low), increasing: false))
            XCTAssertNil(field.adjusted(String(high), increasing: true))
        }
    }

    func testEditingEachEVReclaimsItsCurrentAllocationAndRespectsTheRemainingBudget() {
        for stat in Stat.allCases {
            var set = PokemonSet(species: "kingambit")
            let others = Stat.allCases.filter { $0 != stat }
            set.evs[others[0]] = 252
            set.evs[others[1]] = 252
            set.evs[stat] = 6
            let field = EditorNumber.ev(stat, in: set)
            XCTAssertNil(field.problem("6"))
            XCTAssertNotNil(field.problem("7"))
            XCTAssertNil(field.problem("5"), "Typing permits single EVs")
            XCTAssertEqual(field.adjusted("6", increasing: false), 2)
            XCTAssertEqual(field.adjusted("2", increasing: true), 6)
            XCTAssertNil(field.adjusted("3", increasing: true))
            set.evs[others[1]] -= 1
            XCTAssertNil(EditorNumber.ev(stat, in: set).problem("7"))
        }
        XCTAssertEqual(EditorNumber.iv.adjusted("30", increasing: true), 31)
        XCTAssertEqual(EditorNumber.level.adjusted("2", increasing: false), 1)
        XCTAssertEqual(EditorNumber.happiness.adjusted("254", increasing: true), 255)
    }

    func testOptionalShowdownFieldsAllowClearingAndRejectUnsafeText() {
        for field in [EditorText.nickname, .ball] {
            for invalid in [" leading", "trailing ", "\t", "bad\nline", "a\u{0}b"] {
                XCTAssertNotNil(field.problem(invalid))
            }
            XCTAssertNil(field.problem(""))
            XCTAssertNil(field.problem("Moon Ball"))
        }
        for nickname in ["=== Header", "A (B)", "A | B", "A @ B", "A @"] {
            XCTAssertNotNil(EditorText.nickname.problem(nickname), nickname)
        }
        let eighteen = String(repeating: "🐉", count: 9)
        XCTAssertNil(EditorText.nickname.problem(eighteen))
        XCTAssertNotNil(EditorText.nickname.problem(eighteen + "A"))
        XCTAssertNil(EditorText.nickname.problem("A@B"))
        XCTAssertNil(EditorText.ball.problem("A longer ball description"))
    }
}
