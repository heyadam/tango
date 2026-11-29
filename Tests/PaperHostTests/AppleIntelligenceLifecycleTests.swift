import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperHost

/// What runs for each request to Apple's models: a request sent again replaces what ran,
/// a cancel always clears it, and nothing outlives the host.
@MainActor
@Suite struct AppleIntelligenceLifecycleTests {
    /// Waits, a turn of the main actor at a time, until `condition` holds.
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func aRequestSentAgainReplacesTheOneBefore() async {
        let apple = AppleIntelligence()
        let id = UUID()
        var firstCancelled = false, firstEnded = false
        apple.run(id) {
            try? await Task.sleep(for: .seconds(60))
            firstCancelled = Task.isCancelled
            firstEnded = true
        }
        var release: CheckedContinuation<Void, Never>?
        var secondEnded = false
        apple.run(id) {
            await withCheckedContinuation { release = $0 }
            secondEnded = true
        }
        await waitUntil { firstEnded && release != nil }
        #expect(firstCancelled)
        // The run it replaced ended without clearing the new one.
        #expect(apple.isRunning(id))
        #expect(apple.isBusy)
        release?.resume()
        await waitUntil { secondEnded && !apple.isRunning(id) }
        #expect(secondEnded)
        #expect(!apple.isBusy)
    }

    @Test func aRunThatEndsEarlyStillClearsItself() async {
        let apple = AppleIntelligence()
        let id = UUID()
        var ran = false
        apple.run(id) { ran = true }
        await waitUntil { ran && !apple.isRunning(id) }
        #expect(!apple.isBusy)
    }

    @Test func cancellingStopsTheRunAndForgetsIt() async {
        let apple = AppleIntelligence()
        let id = UUID()
        var cancelled = false
        apple.run(id) {
            try? await Task.sleep(for: .seconds(60))
            cancelled = Task.isCancelled
        }
        apple.cancel(id)
        #expect(!apple.isRunning(id))
        await waitUntil { cancelled }
        #expect(cancelled)
        #expect(!apple.isBusy)
    }

    @Test func nothingOutlivesTheHost() async {
        var apple: AppleIntelligence? = AppleIntelligence()
        var cancelled = false
        apple?.run(UUID()) {
            try? await Task.sleep(for: .seconds(60))
            cancelled = Task.isCancelled
        }
        apple = nil
        await waitUntil { cancelled }
        #expect(cancelled)
    }

    /// Generate Object treats a missing picture as Generate Text does: an error only when
    /// there are no words to go on.
    @Test func anObjectWithAMissingPictureAndNoWordsFails() {
        let apple = AppleIntelligence()
        var updates: [AIUpdate] = []
        apple.deliver = { _, update in updates.append(update) }
        var request = AIRequest(task: .object, model: AIRequest.onDevice, prompt: "", fields: "title: text")
        request.picture = "nowhere"
        apple.handle(request)
        let expected = AppleIntelligence.unavailable ?? "The picture in Image could not be found."
        #expect(updates == [.failed(expected)])
        #expect(!apple.isBusy)
    }
}
