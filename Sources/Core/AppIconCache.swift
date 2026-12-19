import AppKit
import Foundation

/// Thread-safe, bounded LRU icon cache avoiding repeated LaunchServices / IconServices lookups
/// during SwiftUI list scrolling and keystroke re-renders.
final class AppIconCache: @unchecked Sendable {
    static let shared = AppIconCache()

    private let cache: NSCache<NSString, NSImage>
    private let lock = NSLock()
    private var hitCount: Int = 0
    private var missCount: Int = 0

    init(countLimit: Int = 256) {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = countLimit
        self.cache = c
    }

    func icon(forAppPath path: String) -> NSImage {
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            lock.lock()
            hitCount += 1
            lock.unlock()
            return cached
        }

        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: 64, height: 64)
        cache.setObject(image, forKey: key)
        lock.lock()
        missCount += 1
        lock.unlock()
        return image
    }

    func invalidate(forAppPath path: String) {
        cache.removeObject(forKey: path as NSString)
    }

    func clearAll() {
        cache.removeAllObjects()
        lock.lock()
        hitCount = 0
        missCount = 0
        lock.unlock()
    }

    func stats() -> (hits: Int, misses: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (hitCount, missCount)
    }
}
