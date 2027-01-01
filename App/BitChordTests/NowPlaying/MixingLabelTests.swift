import BitChordCore
import SwiftUI
import XCTest
@testable import BitChord

/// "Mixing" in the player and the mini player while Automix blends two songs, as on PC and TV.
@MainActor
final class MixingLabelTests: XCTestCase {
    func testTheRippleHasNoJumpAndLeavesFromTheMiddleOfTheWord() {
        XCTAssertEqual(MixRipple.sample(0).y, MixRipple.sample(0.999_999).y, accuracy: 0.001)
        XCTAssertEqual(MixRipple.sample(0.25).y, -1.9, accuracy: 0.001)
        XCTAssertEqual(MixRipple.sample(0.25).opacity, 1, accuracy: 0.001)
        // Any moment, a negative one included, stays within the ripple's own limits.
        var last = MixRipple.sample(-1)
        for step in -100...200 {
            let now = MixRipple.sample(Double(step) / 100)
            XCTAssertTrue((-1.91...0.91).contains(now.y))
            XCTAssertTrue((0.55...1.001).contains(now.opacity))
            XCTAssertLessThan(abs(now.y - last.y), 0.25)
            last = now
        }
        // The letters beside the middle follow it, the same on both sides.
        let peak = MixRipple.period * 0.25
        XCTAssertEqual(MixRipple.sample(at: peak, letter: 2, of: 5).y, -1.9, accuracy: 0.001)
        XCTAssertEqual(MixRipple.sample(at: peak + MixRipple.lag, letter: 1, of: 5).y, -1.9, accuracy: 0.001)
        XCTAssertEqual(
            MixRipple.sample(at: 0.9, letter: 0, of: 5), MixRipple.sample(at: 0.9, letter: 4, of: 5))
    }

    func testLettersThatJoinMoveAsOneWord() {
        XCTAssertEqual(MixRipple.pieces(of: "Mixing"), ["M", "i", "x", "i", "n", "g"])
        XCTAssertEqual(MixRipple.pieces(of: "ミックス").count, 4)
        XCTAssertEqual(MixRipple.pieces(of: "मिक्सिंग"), ["मिक्सिंग"])
        XCTAssertEqual(MixRipple.pieces(of: "مزج"), ["مزج"])
    }

    /// The bar breathes, it never goes dark.
    func testTheFillNeverGoesOut() {
        for step in 0...40 {
            let value = MixRipple.breathing(at: Double(step) * 0.1)
            XCTAssertTrue((MixRipple.breathRest - 0.001...1.001).contains(value))
        }
    }

    /// The word is as tall as the line it stands on, moving or still, so neither the player nor the
    /// mini player's row changes height when a blend begins.
    func testTheWordKeepsTheHeightOfItsLine() {
        let harness = PlayerHarness(test: self)
        func height<V: View>(_ view: V) -> CGFloat {
            UIHostingController(rootView: view.environment(harness.settings))
                .sizeThatFits(in: CGSize(width: 400, height: 400)).height
        }
        for still in [false, true] {
            harness.settings.reduceAnimation = still
            XCTAssertLessThanOrEqual(height(MixingLabel(compact: true)), height(Text("Artist").font(AppTheme.Typeface.bodySmall)) + 0.5)
            XCTAssertLessThanOrEqual(height(MixingLabel()), height(Text("Ag").font(.caption.weight(.semibold))) + 0.5)
        }
    }

    /// While two songs blend the fill reaches the end of the bar; otherwise it stops at the position.
    func testTheBarIsFullWhileMixing() {
        /// How bright the bar is at most, 0 to 255, at each of `places` along its width.
        func light(mixing: Bool, at places: [Double]) -> [UInt8] {
            let size = CGSize(width: 200, height: 40)
            let host = hostAndLayOut(
                PlayerThinSlider(value: 0.3, onChange: { _ in }, mixing: mixing, breathes: false)
                    .frame(width: size.width, height: size.height)
                    .background(Color.black),
                size: size
            )
            defer { host.view.window?.isHidden = true }
            // A window this low would otherwise hold the bar below the status bar, out of the picture.
            host.safeAreaRegions = []
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                _ = host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            guard let cg = image.cgImage else { XCTFail("the bar produced no image"); return places.map { _ in 0 } }
            var pixels = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            let context = CGContext(data: &pixels, width: cg.width, height: cg.height, bitsPerComponent: 8,
                                    bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return places.map { place in
                let column = Int(Double(cg.width) * place)
                return (0..<cg.height).map { pixels[($0 * cg.width + column) * 4] }.max() ?? 0
            }
        }
        let mixed = light(mixing: true, at: [0.15, 0.9])
        XCTAssertGreaterThan(mixed[0], 200, "the fill at its start")
        XCTAssertGreaterThan(mixed[1], 200, "the fill reaches the end")
        let plain = light(mixing: false, at: [0.15, 0.9])
        XCTAssertGreaterThan(plain[0], 200, "the fill up to the position")
        XCTAssertLessThan(plain[1], 200, "only the track beyond it")
        XCTAssertGreaterThan(plain[1], 30, "the track is drawn")
    }
}
