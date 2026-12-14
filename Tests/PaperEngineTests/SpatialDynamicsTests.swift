import Foundation
import PaperModel
import Testing
@testable import PaperEngine

@Suite struct SpatialDynamicsTests {
    private func vector(_ x: Double, _ y: Double, _ z: Double) -> Value { .array([.number(x), .number(y), .number(z)]) }

    @Test func aFallingBodySleepsOnTheFloorAndWakesWithAKick() throws {
        var doc = PaperModel.Document()
        let floor = doc.graph.add(PatchNode(kind: "collider3D"))
        let ball = doc.graph.add(PatchNode(kind: "rigidBody3D", inputs: ["start": vector(0,2,0)]))
        let kick = doc.graph.add(PatchNode(kind: "force3D", inputs: ["strength": .number(3)]))
        let button = doc.graph.add(PatchNode(kind: PatchKind.button))
        doc.graph.connect(from: .init(node: button, port: "pressed"), to: .init(node: kick, port: "apply"))
        doc.graph.connect(from: .init(node: kick, port: "impulse"), to: .init(node: ball, port: "impulse"))
        doc.graph.connect(from: .init(node: floor, port: "colliders"), to: .init(node: ball, port: "colliders"))
        let runtime = Runtime(document: doc)
        func read(_ port: String) -> Value? { runtime.outputValue(.init(node: ball, port: port)) }
        func simulate(_ step: Double) -> [Double] {
            runtime.restart()
            var hits: [Double] = []
            for _ in 0..<600 {
                runtime.tick(dt: step)
                if read("hit") == .pulse(true) { hits.append(read("impact")?.numberValue ?? 0) }
                if !runtime.needsAnotherFrame { break }
            }
            return hits
        }
        let impacts = simulate(1/60)
        #expect(impacts.count > 1)
        #expect(impacts == simulate(1/120))
        #expect(!runtime.needsAnotherFrame)
        #expect(read("y") == .number(0.5))
        #expect(read("touching") == .bool(true))
        #expect(read("normal") == vector(0,1,0))
        runtime.press(control: button)
        runtime.tick(dt: 1/60)
        #expect((read("y")?.numberValue ?? 0) > 0.5)
        #expect(runtime.settle(within: 3))
    }

    @Test(arguments: [0.0, 1.0 / 144])
    func aSleepingBodyRechecksTheFloorAfterAShortFrame(_ dt: Double) throws {
        var doc = PaperModel.Document()
        let floor = doc.graph.add(PatchNode(kind: "collider3D"))
        let ball = doc.graph.add(PatchNode(kind: "rigidBody3D", inputs: ["start": vector(0,0.5,0)]))
        doc.graph.connect(from: .init(node: floor, port: "colliders"), to: .init(node: ball, port: "colliders"))
        let runtime = Runtime(document: doc)
        #expect(runtime.settle(within: 1))
        doc.graph.update(floor) { $0.inputs["center"] = vector(0,-1,0) }
        runtime.update(document: doc)
        runtime.tick(dt: dt)
        #expect(runtime.needsAnotherFrame)
        #expect(runtime.settle(within: 3, step: 1.0 / 144))
        #expect(runtime.outputValue(.init(node: ball, port: "y")) == .number(-0.5))
    }

    @Test func restingBodiesWithDifferentStepRemaindersCanSleepTogether() {
        var doc = PaperModel.Document()
        let loop = doc.graph.add(PatchNode(kind: "loop", inputs: ["count": .number(1)]))
        let floor = doc.graph.add(PatchNode(kind: "collider3D"))
        let ball = doc.graph.add(PatchNode(kind: "rigidBody3D", inputs: ["start": vector(0,0.5,0)]))
        doc.graph.connect(from: .init(node: floor, port: "colliders"), to: .init(node: ball, port: "colliders"))
        doc.graph.connect(from: .init(node: loop, port: "index"), to: .init(node: ball, port: "friction"))
        let runtime = Runtime(document: doc)
        runtime.tick(dt: 1.0 / 240)
        doc.graph.update(loop) { $0.inputs["count"] = .number(2) }
        runtime.update(document: doc)
        #expect(runtime.settle(within: 0.2, step: 1.0 / 240))
        #expect(runtime.outputValues(.init(node: ball, port: "touching")) == [.bool(true), .bool(true)])
    }

    @Test(arguments: ["Box", "Sphere", "Capsule"])
    func contactBeginsOnlyOnce(_ shape: String) throws {
        var doc = PaperModel.Document()
        let surface = doc.graph.add(PatchNode(kind: "collider3D", inputs: ["shape": .text(shape)]))
        let probe = doc.graph.add(PatchNode(kind: "collision3D", inputs: ["position": vector(0.75,0,0), "velocity": vector(-4,0,0)]))
        doc.graph.connect(from: .init(node: surface, port: "colliders"), to: .init(node: probe, port: "colliders"))
        let runtime = Runtime(document: doc)
        func read(_ port: String) -> Value? { runtime.outputValue(.init(node: probe, port: port)) }
        runtime.tick(dt: 0)
        #expect(read("hit") == .pulse(true) && read("impact") == .number(4))
        #expect(read("normal") == vector(1,0,0))
        runtime.tick(dt: 1/60)
        #expect(read("hit") == .pulse(false))
        doc.graph.update(probe) { $0.inputs["position"] = vector(10,0,0) }
        runtime.update(document: doc)
        runtime.tick(dt: 1/60)
        #expect(read("touching") == .bool(false))
    }

    @Test func constraintAttractionAndNoiseAreDeterministic() {
        var doc = PaperModel.Document()
        let hinge = doc.graph.add(PatchNode(kind: "constraint3D", inputs: ["mode": .text("Hinge"), "position": vector(2,0,4)]))
        let pull = doc.graph.add(PatchNode(kind: "attractor3D", inputs: ["position": vector(2,0,0)]))
        let noise = doc.graph.add(PatchNode(kind: "noise3D", inputs: ["point": vector(0.3,0.5,-1)]))
        let runtime = Runtime(document: doc)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: hinge, port: "position")) == vector(1,0,0))
        let force = runtime.outputValue(.init(node: pull, port: "force"))?.arrayValue.first
        #expect((force?.numberValue ?? 0) < 0)
        let port = PortRef(node: noise, port: "value")
        let sample = runtime.outputValue(port)
        #expect(abs(sample?.numberValue ?? 2) <= 1)
        runtime.restart()
        runtime.tick(dt: 1)
        #expect(runtime.outputValue(port) == sample)
    }
}

extension SpatialDynamicsTests {
    @Test func modelPlaybackSleepsAtTheEndAndSeeksWhilePaused() {
        var doc = PaperModel.Document()
        let node = doc.graph.add(PatchNode(kind: "modelAnimation", inputs: ["duration": .number(2)]))
        let runtime = Runtime(document: doc)
        func output(_ name: String) -> Value? { runtime.outputValue(.init(node: node, port: name)) }
        runtime.tick(dt: 0)
        for _ in 0..<8 { runtime.tick(dt: 0.125) }
        #expect(output("progress") == .number(0.5))
        for _ in 0..<8 { runtime.tick(dt: 0.125) }
        #expect(output("finished") == .pulse(true))
        #expect(runtime.settle(within: 0.2))
        #expect(output("progress") == .number(1))
        doc.graph.update(node) { $0.inputs = ["play": .bool(false), "seek": .number(0.25)] }
        runtime.update(document: doc)
        runtime.tick(dt: 0)
        #expect(output("progress") == .number(0.25))
        #expect(!runtime.needsAnotherFrame)
    }
}
