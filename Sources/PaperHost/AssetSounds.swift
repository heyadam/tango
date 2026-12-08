import AVFAudio
import Foundation

/// Plays a document sound from its original bytes on either host. A second trigger
/// restarts the same clip, while a different clip can play alongside it.
public final class AssetSounds {
    private var playing: [String: AVAudioPlayer] = [:]

    public init() {}

    /// Returns false when the device should handle a built-in sound name.
    public func play(_ name: String, volume: Double, assets: [String: Data]) -> Bool {
        guard let data = assets[name] else { return false }
        playing.removeValue(forKey: name)?.stop()
        playing = playing.filter { $0.value.isPlaying }
        if let player = try? AVAudioPlayer(data: data) {
            player.volume = Float(volume)
            if player.play() { playing[name] = player }
        }
        return true
    }

    public func stop() {
        for player in playing.values { player.stop() }
        playing.removeAll()
    }
}
