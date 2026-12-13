import Foundation
import PaperGallery
import PaperModel
@testable import PaperEngine
import PaperScriptQuickJS
import Testing

/// QuickJS's memory over a long run: what scripts hold must level off, not grow with every
/// frame (a value not given back would).
@Suite(.serialized) struct MemoryTests {
    @Test(arguments: ["forecast", "chat", "player"])
    func memoryLevelsOffOverALongRun(_ id: String) throws {
        let document = try #require(Gallery.item(id)).load().document
        try Engines.with(Engines.quickJS) {
            let runtime = Runtime(document: document)
            runtime.aiHandler = { [unowned runtime] request in
                if request.phase == .send { runtime.update(ai: request.id, .failed("No model answers here.")) }
            }
            let encoder = FrameEncoder()
            var samples: [Int] = []
            for tick in 0..<12_000 {
                FramesTests.input(at: tick % 300, into: runtime)
                runtime.tick(dt: 1 / 60)
                _ = encoder.encode(runtime.resolved, wantsFrame: runtime.needsAnotherFrame)
                if tick % 2_000 == 1_999 { samples.append(QuickJSEngine.allocatedMemory) }
            }
            print("\(id): QuickJS holds \(samples.map { "\($0 / 1024) KB" }.joined(separator: ", ")) every 2000 frames")
            let settled = try #require(samples.dropFirst().first)
            #expect(samples.last! < settled + 512 * 1024, "\(id) grows: \(samples)")
        }
    }

    @Test func everythingIsGivenBackWithTheContext() {
        let before = QuickJSEngine.allocatedMemory
        do {
            let context = QuickJSEngine().makeContext()!
            let kept = context.evaluate("var big = []; for (var i = 0; i < 10000; i++) big.push({ i: i, s: 'x' + i }); big")
            #expect(kept?.isArray == true)
            #expect(QuickJSEngine.allocatedMemory > before + 100_000)
        }
        // Other suites run beside this one, with contexts of their own: allow for them.
        #expect(QuickJSEngine.allocatedMemory < before + 100_000)
    }

    @Test func aScriptCannotTakeMoreThanItsShare() {
        let context = QuickJSEngine().makeContext()!
        var thrown: [String] = []
        context.exceptionHandler = { thrown.append($0.message) }
        context.evaluate("var hoard = []; while (true) hoard.push(new Array(100000).fill(1.5));")
        print("out of memory: \(thrown)")
        #expect(thrown.count == 1)
        #expect(QuickJSEngine.allocatedMemory < QuickJSEngine.totalMemory)
        // It can carry on once it lets go.
        #expect(context.evaluate("hoard = null; 1 + 1")?.toDouble() == 2)
    }

    @Test func recursionEndsInAnErrorNotACrash() {
        let context = QuickJSEngine().makeContext()!
        var thrown: [String] = []
        context.exceptionHandler = { thrown.append($0.message) }
        let depth = context.evaluate("var depth = 0; function down() { depth++; down(); } try { down(); } catch (e) {} depth")?.toDouble() ?? 0
        print("recursion depth: \(depth)")
        // A test thread has 512 KB of stack: less than `stackSize` is left for scripts.
        #expect(depth > 200)
        context.evaluate("function again() { again(); } again()")
        #expect(thrown.first?.contains("RangeError") == true)
    }
}
