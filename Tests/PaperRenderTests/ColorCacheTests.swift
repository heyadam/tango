import CoreGraphics
import Foundation
import Testing
import PaperModel
@testable import PaperRender

/// `ColorValue.cgColor` keeps the colors it made: every view asks for its colors on every frame.
@Suite struct ColorCacheTests {
    /// A color as it was made before any was kept.
    static func made(_ color: ColorValue) -> CGColor {
        func component(_ value: Double, fallback: Double = 0) -> CGFloat {
            value.isFinite ? min(max(value, 0), 1) : fallback
        }
        return CGColor(
            srgbRed: component(color.red), green: component(color.green), blue: component(color.blue),
            alpha: component(color.alpha, fallback: 1)
        )
    }

    @Test func aKeptColorIsTheColorThatWouldBeMade() {
        let numbers: [Double] = [0, -0.0, 0.25, 1.0 / 3, 0.999_999, 1, 1.5, -2, .nan, .infinity, -.infinity]
        for red in numbers {
            for green in [0, 0.5, .nan] {
                for alpha in numbers {
                    let color = ColorValue(red: red, green: green, blue: 1 - (red.isFinite ? red : 0), alpha: alpha)
                    let fresh = Self.made(color)
                    #expect(color.cgColor == fresh, "\(color)")
                    #expect(color.cgColor == fresh, "\(color)")
                    #expect(color.cgColor.components == fresh.components)
                    #expect(color.cgColor.colorSpace == fresh.colorSpace)
                }
            }
        }
    }

    @Test func aColorThatChangesEveryFrameDoesNotFillTheCache() {
        for step in 0..<(MadeColors.most * 3) {
            _ = ColorValue(red: Double(step) / Double(MadeColors.most * 3), green: 0.5, blue: 0.5).cgColor
            #expect(MadeColors.count <= MadeColors.most)
        }
    }
}
