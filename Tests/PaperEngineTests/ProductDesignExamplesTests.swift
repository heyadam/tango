import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

/// Every one of the 10 product-design gallery examples responds to its hint's interaction
/// and settles cleanly at rest.
@Suite struct ProductDesignExamplesTests {
    let frame = 1.0 / 60.0

    func tap(_ runtime: Runtime, _ point: Point2) {
        runtime.send(.touchDown(point))
        runtime.tick(dt: frame)
        runtime.send(.touchUp(point))
    }

    func drag(_ runtime: Runtime, from start: Point2, to end: Point2, frames: Int = 12) {
        runtime.send(.touchDown(start))
        runtime.tick(dt: frame)
        for step in 1...frames {
            let t = Double(step) / Double(frames)
            runtime.send(.touchMoved(Point2(x: start.x + (end.x - start.x) * t,
                                            y: start.y + (end.y - start.y) * t)))
            runtime.tick(dt: frame)
        }
        runtime.send(.touchUp(end))
    }

    @Test func espressoDialInPresetsUpdateRatioNotesAndGlassFill() {
        let example = SampleDocuments.espressoDialIn()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)
        #expect(!runtime.needsAnotherFrame)
        #expect(runtime.resolved.find(example.ratioReadout)!.value(.text).textValue == "1 : 2.0")
        let initialHeight = runtime.resolved.find(example.espressoFill)!.size.height

        // Segmented Control is inside Controls Card (x=20, y=454) at local (20, 54), width 322 -> Lungo is right third.
        tap(runtime, Point2(x: 40 + 322 * 0.85, y: 454 + 54 + 16))
        runtime.settle(within: 4)
        #expect(runtime.resolved.find(example.ratioReadout)!.value(.text).textValue == "1 : 2.5")
        #expect(runtime.resolved.find(example.espressoFill)!.size.height > initialHeight + 10)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func focusTimerCountsDownWhileRunningAndSwitchesMode() {
        let example = SampleDocuments.focusTimer()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)
        #expect(!runtime.needsAnotherFrame)
        #expect(runtime.resolved.find(example.clockText)!.value(.text).textValue == "25:00")

        // Tap Start Focus button (y = 616..672).
        tap(runtime, Point2(x: 201, y: 644))
        runtime.advance(seconds: 2.2)
        #expect(runtime.resolved.find(example.clockText)!.value(.text).textValue == "24:57")
        #expect(runtime.resolved.find(example.startLabel)!.value(.text).textValue == "Pause")

        // Switch to Break mode (Segmented Control at x=56, y=162, width=290 -> right half).
        tap(runtime, Point2(x: 56 + 290 * 0.75, y: 178))
        runtime.settle(within: 4)
        #expect(runtime.resolved.find(example.clockText)!.value(.text).textValue == "05:00")
        #expect(!runtime.needsAnotherFrame)

        // Start Break and let the 5-minute session expire: stops automatically at 00:00 and rests.
        tap(runtime, Point2(x: 201, y: 644))
        runtime.tick(dt: 300.5)
        runtime.settle(within: 2)
        #expect(runtime.resolved.find(example.clockText)!.value(.text).textValue == "00:00")
        #expect(!runtime.bool(example.running, "on"))
        #expect(runtime.resolved.find(example.startLabel)!.value(.text).textValue == "Restart Break")
        #expect(!runtime.needsAnotherFrame)

        // Tapping Restart Break begins a fresh 5-minute countdown.
        tap(runtime, Point2(x: 201, y: 644))
        runtime.advance(seconds: 2.2)
        #expect(runtime.bool(example.running, "on"))
        #expect(runtime.resolved.find(example.clockText)!.value(.text).textValue == "04:57")
        #expect(runtime.resolved.find(example.startLabel)!.value(.text).textValue == "Pause")
    }

    @Test func boardingPassMorphsToGateScannerAndReturns() {
        let example = SampleDocuments.boardingPass()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)
        #expect(runtime.resolved.find(example.summaryScreen) != nil)
        #expect(runtime.resolved.find(example.scannerScreen) == nil)

        // Tap the Pass Card (y = 204..600).
        tap(runtime, Point2(x: 201, y: 380))
        runtime.settle(within: 3)
        #expect(runtime.resolved.find(example.scannerScreen) != nil)
        #expect(runtime.resolved.find(example.summaryScreen) == nil)

        // Tap Done button at top right (x = 402 - 20 - 76 = 306, y = 66..102).
        tap(runtime, Point2(x: 344, y: 84))
        runtime.settle(within: 3)
        #expect(runtime.resolved.find(example.summaryScreen) != nil)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func tipSplitRecalculatesPerPersonAndTipShareBar() {
        let example = SampleDocuments.tipSplit()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)
        #expect(runtime.resolved.find(example.perPersonText)!.value(.text).textValue == "$44.40")
        let initialBar = runtime.resolved.find(example.tipBar)!.size.width

        // Pick 25% tip (rightmost of 4 segments inside Split Controls at x=40, y=386+98=484, w=322).
        tap(runtime, Point2(x: 40 + 322 * 0.88, y: 500))
        runtime.settle(within: 3)
        #expect(runtime.resolved.find(example.perPersonText)!.value(.text).textValue == "$46.25")
        #expect(runtime.resolved.find(example.tipBar)!.size.width > initialBar + 4)

        // Tap Stepper minus (Stepper at screen x = 20 + 362 - 114 = 268, y = 386 + 164 = 550, size 94x32).
        tap(runtime, Point2(x: 290, y: 566))
        runtime.settle(within: 3)
        #expect(runtime.resolved.find(example.perPersonText)!.value(.text).textValue == "$61.67")
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func smartThermostatRespondsToButtonsAndDrag() {
        let example = SampleDocuments.smartThermostat()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)
        #expect(runtime.resolved.find(example.tempText)!.value(.text).textValue == "70°")

        // Tap + four times to enter Heating mode (plusButton at x = 201 + 36 = 237, y = 556, 68x68).
        for _ in 0..<4 {
            tap(runtime, Point2(x: 271, y: 590))
            runtime.advance(seconds: 0.05)
        }
        runtime.settle(within: 3)
        #expect(runtime.resolved.find(example.tempText)!.value(.text).textValue == "74°")
        #expect(runtime.resolved.find(example.modeText)!.value(.text).textValue == "HEATING TO 74°")

        // Drag down across the dial to cool down.
        drag(runtime, from: Point2(x: 201, y: 300), to: Point2(x: 201, y: 420))
        runtime.settle(within: 3)
        #expect(runtime.resolved.find(example.modeText)!.value(.text).textValue.hasPrefix("COOLING"))
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func languageDeckRevealsMeaningAndAdvancesMastery() {
        let example = SampleDocuments.languageDeck()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)
        #expect(runtime.resolved.find(example.kanjiText)!.value(.text).textValue == "木漏れ日")
        #expect(runtime.resolved.find(example.answerGroup)!.opacity < 0.05)

        // Tap card to reveal meaning.
        tap(runtime, Point2(x: 201, y: 360))
        runtime.settle(within: 3)
        #expect(runtime.resolved.find(example.answerGroup)!.opacity > 0.95)

        // Tap Got it (x = 20 + 189 + 86 = 295, y = 622 + 27 = 649).
        let barBefore = runtime.resolved.find(example.progressBar)!.size.width
        tap(runtime, Point2(x: 295, y: 649))
        runtime.settle(within: 3)
        #expect(runtime.resolved.find(example.kanjiText)!.value(.text).textValue == "侘寂")
        #expect(runtime.resolved.find(example.answerGroup)!.opacity < 0.05)
        #expect(runtime.resolved.find(example.progressBar)!.size.width > barBefore + 20)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func dailyHabitsCompletesAndCelebratesAtFourOfFour() {
        let example = SampleDocuments.dailyHabits()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)
        #expect(runtime.resolved.find(example.badgeText)!.value(.text).textValue == "25%")

        // Tap remaining three habit cards (indexes 1, 2, 3 at y = 264 + i * 98).
        for index in 1...3 {
            tap(runtime, Point2(x: 201, y: 264 + Double(index) * 98 + 42))
            runtime.advance(seconds: 0.05)
        }
        runtime.settle(within: 3)
        #expect(runtime.resolved.find(example.badgeText)!.value(.text).textValue == "Day Complete")
        #expect(runtime.resolved.find(example.progressBar)!.size.width > 315)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func soundEqualizerMorphsBandsAndCurveAcrossPresets() {
        let example = SampleDocuments.soundEqualizer()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)
        #expect(runtime.resolved.find(example.profileLabel)!.value(.text).textValue.hasPrefix("Bass Boost"))

        // Switch to Vocal (3rd of 4 segments at x=20, y=676, width=362).
        tap(runtime, Point2(x: 20 + 362 * 0.62, y: 692))
        runtime.settle(within: 4)
        #expect(runtime.resolved.find(example.profileLabel)!.value(.text).textValue.hasPrefix("Vocal"))
        let b2 = runtime.resolved.find(example.curveView)!.shader!.values["b2"]!.numberValue
        #expect(abs(b2 - 0.72) < 0.05)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func hotelBookingPicksSuitePushesSummaryAndAdjustsNights() {
        let example = SampleDocuments.hotelBooking()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)
        #expect(runtime.resolved.find(example.barPriceText)!.value(.text).textValue == "$320 / night")

        // Tap second suite (Cedar Loft, y = 152 + 144 = 296).
        tap(runtime, Point2(x: 201, y: 350))
        runtime.settle(within: 2)
        #expect(runtime.resolved.find(example.barPriceText)!.value(.text).textValue == "$410 / night")

        // Tap Reserve (inside Booking Bar at y = 616, button at x = 20 + 362 - 140 = 242, w=124).
        tap(runtime, Point2(x: 304, y: 656))
        runtime.settle(within: 3)
        #expect(runtime.resolved.find(example.summaryScreen) != nil)
        // 2 nights × $410 = $820 + 10% tax ($82) = $902.
        #expect(runtime.resolved.find(example.totalText)!.value(.text).textValue == "$902")

        // Tap Stepper plus (inside Summary Card at x = 20 + 362 - 116 = 266, y = 184 + 112 = 296, 94x32).
        tap(runtime, Point2(x: 338, y: 312))
        runtime.settle(within: 3)
        // 3 nights × $410 = $1230 + $123 = $1353.
        #expect(runtime.resolved.find(example.totalText)!.value(.text).textValue == "$1353")
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func holdToSendCancelsEarlyAndConfirmsOnFullHold() {
        let example = SampleDocuments.holdToSend()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)
        #expect(runtime.resolved.find(example.buttonLabel)!.value(.text).textValue == "Hold to Send $64")

        // Short tap cancels safely.
        let btn = Point2(x: 201, y: 558)
        runtime.send(.touchDown(btn))
        runtime.advance(seconds: 0.2)
        #expect(runtime.resolved.find(example.fillBar)!.size.width > 40)
        runtime.send(.touchUp(btn))
        runtime.settle(within: 3)
        #expect(!runtime.bool(example.confirmed, "on"))
        #expect(runtime.resolved.find(example.fillBar)!.size.width < 1)

        // Full 0.8s hold confirms transfer.
        runtime.send(.touchDown(btn))
        runtime.advance(seconds: 0.85)
        runtime.send(.touchUp(btn))
        runtime.settle(within: 3)
        #expect(runtime.bool(example.confirmed, "on"))
        #expect(runtime.resolved.find(example.buttonLabel)!.value(.text).textValue == "Sent $64.00")
        #expect(runtime.resolved.find(example.resetButton)!.opacity > 0.95)
        #expect(!runtime.needsAnotherFrame)
    }
}
