import AppKit
import Foundation

/// Caches decoded `NSImage` instances for transcript snapshots, media chips, and agent cards
/// so SwiftUI body re-evaluations during token streaming do not repeatedly decode image bytes
/// on the main thread.
enum AssistantImageCache {
    private static let cache: NSCache<NSData, NSImage> = {
        let cache = NSCache<NSData, NSImage>()
        cache.countLimit = 96
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    static func image(for data: Data) -> NSImage? {
        let key = data as NSData
        if let hit = cache.object(forKey: key) { return hit }
        guard let decoded = NSImage(data: data) else { return nil }
        cache.setObject(decoded, forKey: key, cost: data.count)
        return decoded
    }
}
