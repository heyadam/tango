import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

/// The patches a design tool is made of: they pass their value on untouched, whatever
/// their range says, and the curve and picker read their own inputs.
@Suite struct ControlPatchTests {
    @Test func everyControlIsRegisteredAsAControl() {
        for kind in PatchKind.controls {
            let definition = PatchRegistry.standard.definition(kind)
            #expect(definition?.category == .control, "\(kind)")
        }
        let registered = PatchRegistry.standard.library.filter { $0.category == .control }.map(\.kind)
        #expect(Set(registered) == PatchKind.controls)
    }

    @Test func aSliderPassesItsValueOnWithoutClampingIt() {
        var rig = Rig()
        let slider = rig.add(PatchKind.slider, ["value": .number(7), "min": .number(0), "max": .number(1)])
        let runtime = Runtime(document: rig.document)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.number(slider, "value") == 7)
    }

    @Test func aPickerGivesTheIndexOfItsChoiceAndOffersItsOptions() throws {
        var rig = Rig()
        let picker = rig.add(PatchKind.picker, ["value": .text("Large"), "options": .text("Compact, Regular , Large")])
        let missing = rig.add(PatchKind.picker, ["value": .text("Huge"), "options": .text("Compact, Large")])
        let runtime = Runtime(document: rig.document)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.number(picker, "index") == 2)
        #expect(runtime.outputValue(PortRef(node: picker, port: "value"))?.textValue == "Large")
        #expect(runtime.number(missing, "index") == -1)

        let node = try #require(rig.document.graph.nodes.first { $0.id == picker })
        #expect(PatchRegistry.standard.ports(for: node).input("value")?.options == ["Compact", "Regular", "Large"])
    }

    @Test func aPadGivesItsPointAndBothNumbers() {
        var rig = Rig()
        let pad = rig.add(PatchKind.pad, ["value": .point(Point2(x: 3, y: -2))])
        let runtime = Runtime(document: rig.document)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.number(pad, "x") == 3)
        #expect(runtime.number(pad, "y") == -2)
    }

    @Test func aBezierRunsFromStartToEndAndFollowsItsHandles() throws {
        let ease = try #require(CubicBezier("cubic-bezier(0.42, 0, 0.58, 1)"))
        #expect(ease.apply(0) == 0)
        #expect(ease.apply(1) == 1)
        #expect(abs(ease.apply(0.5) - 0.5) < 1e-4)
        #expect(ease.apply(0.25) < 0.25)
        #expect(ease.apply(0.75) > 0.75)
        // A handle past 1 overshoots.
        let back = CubicBezier(x1: 0.3, y1: 1.6, x2: 0.6, y2: 1)
        #expect((0...20).map { back.apply(Double($0) / 20) }.max()! > 1)
        // Linear handles give a straight line.
        let linear = CubicBezier(x1: 0.25, y1: 0.25, x2: 0.75, y2: 0.75)
        #expect(abs(linear.apply(0.3) - 0.3) < 1e-4)
        #expect(CubicBezier(ease.text) == ease)
        #expect(CubicBezier("Ease In") == nil)
        #expect(CubicBezier("cubic-bezier(1, 2, 3)") == nil)
        #expect(CubicBezier("cubic-bezier(nan, 0, 1, 1)") == nil)
    }

    @Test func aBezierTakesNoNumberThatIsNotOne() {
        let wild = CubicBezier(x1: .nan, y1: .infinity, x2: -.infinity, y2: .greatestFiniteMagnitude)
        for x in [Double.nan, -1, 0, 0.3, 0.7, 1, 2, .infinity] {
            #expect(wild.apply(x).isFinite)
        }
    }

    @Test func aCurveEditorDrivesAnEasing() {
        var rig = Rig()
        let curve = rig.add(PatchKind.curve, ["x1": .number(0.9), "y1": .number(0), "x2": .number(1), "y2": .number(0.1)])
        let easing = rig.add("easing", ["duration": .number(1)])
        let target = rig.add("value", type: .number, ["value": .number(0)])
        rig.connect(curve, "curve", easing, "curve")
        rig.connect(target, "value", easing, "target")
        let runtime = Runtime(document: rig.document)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValue(PortRef(node: curve, port: "curve"))?.textValue == "cubic-bezier(0.9, 0, 1, 0.1)")
        var document = rig.document
        document.graph.nodes = document.graph.nodes.map { node in
            var node = node
            if node.id == target { node.inputs["value"] = .number(1) }
            return node
        }
        runtime.update(document: document)
        runtime.advance(seconds: 0.5)
        // Such a late curve has barely started halfway through; Ease In Out would be at 0.5.
        #expect(runtime.number(easing, "value") < 0.1)
        runtime.advance(seconds: 0.6)
        #expect(runtime.number(easing, "value") == 1)
    }

    @Test func namedCurvesStillWork() {
        #expect(EasingCurve.function(for: "Linear")(0.3) == 0.3)
        #expect(EasingCurve.function(for: "nonsense")(0.5) == EasingCurve.easeInOut.apply(0.5))
    }
}

/// The controls for designs with AI in them.
@Suite struct AIControlPatchTests {
    @Test func samplesAreLinesOrPiecesBetweenRules() {
        #expect(PatchKind.samples("One\n\n Two \nThree") == ["One", "Two", "Three"])
        #expect(PatchKind.samples("First line\nstill first\n---\nSecond\n ---\n\nThird") == ["First line\nstill first", "Second", "Third"])
        #expect(PatchKind.samples("").isEmpty)
    }

    @Test func sampleInputsGoRoundPastEitherEnd() {
        var rig = Rig()
        let samples = rig.add(PatchKind.samples, ["samples": .text("A\nB\nC"), "index": .number(4)])
        let back = rig.add(PatchKind.samples, ["samples": .text("A\nB\nC"), "index": .number(-1)])
        let empty = rig.add(PatchKind.samples, ["samples": .text(""), "index": .number(.greatestFiniteMagnitude)])
        let runtime = Runtime(document: rig.document)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValue(PortRef(node: samples, port: "value"))?.textValue == "B")
        #expect(runtime.number(samples, "index") == 1)
        #expect(runtime.number(samples, "count") == 3)
        #expect(runtime.outputValue(PortRef(node: back, port: "value"))?.textValue == "C")
        #expect(runtime.outputValue(PortRef(node: empty, port: "value"))?.textValue == "")
        #expect(runtime.number(empty, "count") == 0)
    }

    @Test func aPressedButtonPulsesOnceAndNothingElseFiresIt() {
        var rig = Rig()
        let button = rig.add(PatchKind.button)
        let toggle = rig.add("switch")
        rig.connect(button, "pressed", toggle, "flip")
        let runtime = Runtime(document: rig.document)
        runtime.advance(seconds: 0.1)
        #expect(!runtime.bool(toggle, "on"))
        runtime.press(control: button)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.bool(toggle, "on"))
        runtime.advance(seconds: 0.2)
        // One press, one flip.
        #expect(runtime.bool(toggle, "on"))
        runtime.press(control: button)
        runtime.advance(seconds: 0.1)
        #expect(!runtime.bool(toggle, "on"))
        // A press for something that is not there is nothing.
        runtime.press(control: UUID())
        #expect(!runtime.bool(toggle, "on"))
    }

    @Test func aMonitorPassesOnWhatItIsGivenAsItIs() {
        var rig = Rig()
        let monitor = rig.add(PatchKind.monitor, type: .json, ["value": .object(["title": .text("Hi")])])
        let text = rig.add(PatchKind.monitor, ["value": .text("streaming…")])
        let runtime = Runtime(document: rig.document)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValue(PortRef(node: monitor, port: "value")) == .object(["title": .text("Hi")]))
        #expect(runtime.outputValue(PortRef(node: text, port: "value"))?.textValue == "streaming…")
    }
}

/// What Codex's second review found in the controls for AI, held.
@Suite struct AIControlReviewTests {
    @Test func aPressWakesTheHost() {
        var rig = Rig()
        let button = rig.add(PatchKind.button)
        let runtime = Runtime(document: rig.document)
        runtime.advance(seconds: 0.1)
        final class Count: @unchecked Sendable { var wakes = 0 }
        let count = Count()
        runtime.onWake = { count.wakes += 1 }
        runtime.press(control: button)
        #expect(count.wakes == 1)
        #expect(runtime.needsAnotherFrame)
    }

    @Test func aMonitorCarriesListsAndPulsesAndSamplesTakeAnyLineEnding() throws {
        let definition = try #require(PatchRegistry.standard.definition(PatchKind.monitor))
        #expect(definition.genericTypes.contains(.array) && definition.genericTypes.contains(.pulse))
        #expect(PatchKind.samples("One\r\nstill one\r\n---\r\nTwo") == ["One\nstill one", "Two"])
        #expect(PatchKind.samples("A\rB") == ["A", "B"])
    }
}
