import PokelyticsCore
import SwiftUI
import XCTest
@testable import Pokelytics

final class ScoreChangeStyleTests: XCTestCase {
    @MainActor
    func testFourDistinctReadableHuesInLightAndDarkLists() {
        for scheme in [ColorScheme.light, .dark] {
            var environment = EnvironmentValues()
            environment.colorScheme = scheme
            var colors = Set<Color.Resolved>()
            // Include the darker light-mode and lighter dark-mode grouped backgrounds.
            let background = scheme == .light ? Color(white: 0.94) : Color(white: 0.18)
            let paper = luminance(background.resolve(in: environment))
            for metric in [ScoreMetric.defense, .coverage] {
                for delta in [-1, 1] {
                    let style = ScoreChangeStyle(metric, quarterPoints: delta)
                    XCTAssertEqual(style.direction, delta > 0 ? .gain : .loss)
                    let color = style.resolve(in: environment).resolve(in: environment)
                    XCTAssertEqual(color.opacity, 1)
                    XCTAssertTrue(colors.insert(color).inserted)
                    let ink = luminance(color)
                    let contrast = (max(ink, paper) + 0.05) / (min(ink, paper) + 0.05)
                    XCTAssertGreaterThanOrEqual(contrast, 4.5, "\(scheme), \(metric), \(delta)")
                }
            }
            for metric in ScoreMetric.allCases {
                XCTAssertEqual(ScoreChangeStyle(metric, quarterPoints: 0).resolve(in: environment), Color.primary)
            }
            for delta in [-4, 4] {
                XCTAssertEqual(ScoreChangeStyle(.role, quarterPoints: delta).resolve(in: environment), Color.primary)
            }
        }
    }

    func testSignsRemainVisibleWithoutColor() {
        XCTAssertEqual(points(-1), "-0.25")
        XCTAssertEqual(points(0), "0.00")
        XCTAssertEqual(points(1), "+0.25")
    }

    private func luminance(_ color: Color.Resolved) -> Float {
        0.2126 * color.linearRed + 0.7152 * color.linearGreen + 0.0722 * color.linearBlue
    }
}
