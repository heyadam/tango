import PaperEngine
import PaperModel
import Testing

@Suite struct PatchProfilerTests {
    @Test func capturesWorkAndResetsOnRecompile() throws {
        var graph = Graph()
        let loop = graph.add(PatchNode(kind: "loop"))
        let missing = graph.add(PatchNode(kind: "missing.extension"))
        let time = graph.add(PatchNode(kind: "time"))
        let runtime = Runtime(document: PaperModel.Document(graph: graph))
        var clock = 0.0
        let profiler = PatchProfiler { clock += 0.0001; return clock }
        runtime.patchProfiler = profiler
        for _ in 0..<5 { runtime.tick(dt: 1 / 60) }
        let sample = try #require(profiler.samples[loop])
        #expect(profiler.samples[missing]?.evaluations == 0)
        #expect(sample.frames == 5)
        #expect(sample.evaluations == 1)
        #expect(sample.maxRows == 3)
        #expect(sample.activeFrames == 0)
        #expect(abs(sample.averageMilliseconds - 0.1) < 0.0001)
        #expect(profiler.samples[time]?.activeFrames == 5)
        graph.add(PatchNode(kind: "transition"))
        runtime.update(document: PaperModel.Document(graph: graph))
        #expect(profiler.samples.isEmpty)
    }
}
