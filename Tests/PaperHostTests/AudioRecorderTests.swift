import Foundation
import PaperEngine
import Testing
@testable import PaperHost

@Suite struct AudioRecorderTests {
    @Test func releasingDuringThePromptNeverStartsARecording() {
        var grant: (@MainActor @Sendable (Bool) -> Void)?
        var updates: [AIUpdate] = []
        let recorder = AudioRecorder(permission: { grant = $0 }, capture: { _ in
            Issue.record("A stale permission reply opened the microphone")
            return nil
        })
        let id = UUID()
        recorder.start(id) { updates.append($0) }
        #expect(recorder.stop(id) { updates.append($0) } == nil)
        grant?(true)
        #expect(updates == [.recording(false), .finished(text: "", picture: "")])
    }

    @Test func deniedPermissionReportsFailureWithoutStartingHardware() {
        var updates: [AIUpdate] = []
        let recorder = AudioRecorder(permission: { $0(false) }, capture: { _ in
            Issue.record("Denied permission opened the microphone")
            return nil
        })
        recorder.start(UUID()) { updates.append($0) }
        #expect(updates == [.failed(AudioRecorder.microphoneDenied)])
        #expect(recorder.recordingIDs.isEmpty)
    }

    @Test func shortAndCancelledCapturesDeleteTheirTemporaryFiles() throws {
        var lastFile: URL?
        var stops = 0
        var updates: [AIUpdate] = []
        var duration = 0.2
        let recorder = AudioRecorder(permission: { $0(true) }, capture: { file in
            lastFile = file
            FileManager.default.createFile(atPath: file.path, contents: Data())
            return {
                stops += 1
                return duration
            }
        })
        let id = UUID()
        recorder.start(id) { updates.append($0) }
        let file = try #require(lastFile)
        #expect(file.lastPathComponent == "transcribe-\(id.uuidString).m4a")
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(recorder.stop(id) { updates.append($0) } == nil)
        #expect(updates == [.recording(true), .recording(false), .finished(text: "", picture: "")])
        #expect(!FileManager.default.fileExists(atPath: file.path))

        duration = 2
        recorder.start(id) { updates.append($0) }
        recorder.cancel(id)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(stops == 2)
    }
}
