import CoreGraphics
import Foundation
import Testing
import PaperEngine
import PaperLink
import PaperModel
@testable import PaperEditor

/// What paired phones hold in the Mac's prototypes, and letting go of it.
@Suite struct PhoneInputsTests {
    private func input(
        _ kind: LinkMessage.Input.Kind, _ id: Int? = nil, x: Double? = 10, y: Double? = 20, text: String? = nil,
        prototype: String = "doc", width: Double = 402, height: Double = 874
    ) -> LinkMessage.Input {
        .init(prototype: prototype, kind: kind, id: id, x: x, y: y, text: text, width: width, height: height)
    }

    @Test func aPhonesFingersHaveIdsOfTheirOwn() {
        var inputs = PhoneInputs()
        // Not the mouse's 0 and 1, and not another phone's.
        #expect(inputs.receive(input(.touchBegan, 0), from: 0) == .touchBegan(id: 1000, Point2(x: 10, y: 20)))
        #expect(inputs.receive(input(.touchBegan, 0), from: 1) == .touchBegan(id: 2000, Point2(x: 10, y: 20)))
        #expect(PhoneInputs.isPhoneFinger(1000) && !PhoneInputs.isPhoneFinger(1))
        #expect(inputs.receive(input(.touchChanged, 0, x: 30), from: 0) == .touchChanged(id: 1000, Point2(x: 30, y: 20)))
        #expect(inputs.receive(input(.touchEnded, 0), from: 0) == .touchEnded(id: 1000, Point2(x: 10, y: 20)))
        // What a phone does not hold does not move or end.
        #expect(inputs.receive(input(.touchChanged, 0), from: 0) == nil)
        #expect(inputs.receive(input(.touchEnded, 5), from: 0) == nil)
        #expect(inputs.receive(input(.keyUp, text: "a"), from: 0) == nil)
        // A key repeating is pressed once.
        #expect(inputs.receive(input(.keyDown, text: "b"), from: 0) == .keyDown("b"))
        #expect(inputs.receive(input(.keyDown, text: "b"), from: 0) == nil)
    }

    @Test func eachPhoneLetsGoOfOnlyWhatItHeld() {
        var inputs = PhoneInputs()
        _ = inputs.receive(input(.touchBegan, 0), from: 0)
        _ = inputs.receive(input(.keyDown, text: "a"), from: 0)
        _ = inputs.receive(input(.touchBegan, 0), from: 1)
        // The second phone sends last; the first leaving still lets go of its own.
        _ = inputs.receive(input(.touchChanged, 0), from: 1)
        let first = inputs.release(phone: 0)
        #expect(first.map(\.event) == [.touchCancelled(id: 1000), .keyUp("a")])
        #expect(inputs.held.count == 1)
        #expect(inputs.release(phone: 0).isEmpty)
        #expect(inputs.release(phone: 1).map(\.event) == [.touchCancelled(id: 2000)])
    }

    @Test func aPrototypeThatClosesLetsGoOfWhatEveryPhoneHeldInIt() {
        var inputs = PhoneInputs()
        _ = inputs.receive(input(.touchBegan, 0, prototype: "one"), from: 0)
        _ = inputs.receive(input(.touchBegan, 1, prototype: "one"), from: 1)
        _ = inputs.receive(input(.touchBegan, 0, prototype: "two"), from: 0)
        let closed = inputs.release(prototype: "one")
        #expect(closed.map(\.prototype) == ["one", "one"])
        #expect(closed.map(\.event) == [.touchCancelled(id: 1000), .touchCancelled(id: 2001)])
        #expect(inputs.held.keys.map(\.prototype) == ["two"])
        // A release that comes later, from the phone, is not played twice.
        #expect(inputs.receive(input(.touchCancelled, 0, prototype: "one"), from: 0) == nil)
    }

    @Test func whatNoPhoneCouldSendIsNotPlayed() {
        #expect(PhoneInputs.event(input(.touchBegan, nil)) == nil)
        #expect(PhoneInputs.event(input(.touchBegan, 0, x: nil)) == nil)
        #expect(PhoneInputs.event(input(.touchBegan, 0, x: .nan)) == nil)
        #expect(PhoneInputs.event(input(.touchBegan, 0, x: 1e300)) == nil)
        #expect(PhoneInputs.event(input(.touchBegan, -1)) == nil)
        #expect(PhoneInputs.event(input(.touchBegan, PhoneInputs.fingerBase)) == nil)
        #expect(PhoneInputs.event(input(.text, text: nil)) == nil)
        #expect(PhoneInputs.event(input(.text, text: "hi")) == .text("hi"))
        #expect(PhoneInputs.screen(input(.submit)) == CGSize(width: 402, height: 874))
        #expect(PhoneInputs.screen(input(.submit, width: 1e-300)) == nil)
        #expect(PhoneInputs.screen(input(.submit, height: .infinity)) == nil)
        #expect(PhoneInputs.screen(input(.submit, width: 0)) == nil)
    }

    @Test func heldKeysAndByteLengthsAreCapped() {
        var inputs = PhoneInputs()
        for index in 0..<PhoneInputs.maxHeldKeys {
            let key = "k\(index)"
            #expect(inputs.receive(input(.keyDown, text: key), from: 0) == .keyDown(key))
        }
        // The 65th distinct key is rejected while 64 keys are already held.
        #expect(inputs.receive(input(.keyDown, text: "overflow"), from: 0) == nil)
        // Releasing an already-held key always works at the cap and frees a slot.
        #expect(inputs.receive(input(.keyUp, text: "k0"), from: 0) == .keyUp("k0"))
        #expect(inputs.receive(input(.keyDown, text: "after"), from: 0) == .keyDown("after"))

        // Disconnecting releases all 64 held keys and restores capacity for future presses.
        let released = inputs.release(phone: 0)
        #expect(released.count == PhoneInputs.maxHeldKeys)
        #expect(released.allSatisfy { if case .keyUp = $0.event { true } else { false } })
        #expect(inputs.receive(input(.keyDown, text: "reconnected"), from: 0) == .keyDown("reconnected"))

        // UTF-8 byte limits block single grapheme clusters inflated with combining marks.
        let combining = "a" + String(repeating: "\u{0301}", count: 64)
        #expect(combining.count == 1)
        #expect(combining.utf8.count > PhoneInputs.maxKeyBytes)
        #expect(PhoneInputs.event(input(.keyDown, text: combining)) == nil)
        #expect(PhoneInputs.event(input(.keyUp, text: combining)) == nil)

        let okText = String(repeating: "c", count: PhoneInputs.maxTextBytes)
        #expect(PhoneInputs.event(input(.text, text: okText)) == .text(okText))
        let overText = String(repeating: "c", count: PhoneInputs.maxTextBytes + 1)
        #expect(PhoneInputs.event(input(.text, text: overText)) == nil)
    }
}
