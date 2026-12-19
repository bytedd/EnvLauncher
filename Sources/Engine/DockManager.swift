import AppKit
import Foundation

enum DockManagerError: LocalizedError {
    case appMissing(String)
    case readDockPreferencesFailed
    case writeDockPreferencesFailed
    case dockRestartFailed(String)

    var errorDescription: String? {
        switch self {
        case .appMissing(let path):
            return "应用路径不存在：\(path)"
        case .readDockPreferencesFailed:
            return "无法读取 macOS 程序坞配置（com.apple.dock）。"
        case .writeDockPreferencesFailed:
            return "写入 macOS 程序坞配置（com.apple.dock）失败。"
        case .dockRestartFailed(let detail):
            return "程序坞配置已写入，但刷新 Dock 失败：\(detail)"
        }
    }
}

/// Current Dock pin state for a profile's original app and its generated wrapper.
struct ProfileDockStatus: Equatable, Sendable {
    let originalPinnedIndex: Int?
    let wrapperPinnedIndex: Int?

    var isOriginalPinned: Bool { originalPinnedIndex != nil }
    var isWrapperPinned: Bool { wrapperPinnedIndex != nil }

    static let empty = ProfileDockStatus(originalPinnedIndex: nil, wrapperPinnedIndex: nil)
}

enum DockActionOutcome: Equatable, Sendable {
    case pinnedNew(index: Int)
    case alreadyPinned(index: Int)
    case replacedInPlace(index: Int)
    case originalNotPinnedAppendedNew(index: Int)
    case restoredOriginalInPlace(index: Int)
    case removedWrapper
    case notPresent
}

/// Manages permanent macOS Dock entries (`com.apple.dock` -> `persistent-apps`) via CFPreferences
/// so edits survive `cfprefsd` caching and preserve exact icon ordering.
enum DockManager {
    private static let dockDomain = "com.apple.dock" as CFString
    private static let persistentAppsKey = "persistent-apps" as CFString

    // MARK: - Live Inspection

    /// Reads the current permanent Dock tiles once from `cfprefsd` so callers inspecting
    /// multiple profiles perform 1 IPC roundtrip instead of N.
    static func readCurrentTiles() -> [[String: Any]] {
        readPersistentApps() ?? []
    }

    static func wrapperBundleIdentifier(for profileId: UUID) -> String {
        let suffix = profileId.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        return "com.local.envlauncher.wrapper.\(suffix)"
    }

    static func inspectStatus(
        originalAppPath: String,
        originalBundleId: String?,
        wrapperPath: String?,
        wrapperBundleId: String? = nil
    ) -> ProfileDockStatus {
        guard let tiles = readPersistentApps() else { return .empty }
        return inspectStatus(
            in: tiles,
            originalAppPath: originalAppPath,
            originalBundleId: originalBundleId,
            wrapperPath: wrapperPath,
            wrapperBundleId: wrapperBundleId
        )
    }

    static func inspectStatus(
        in tiles: [[String: Any]],
        originalAppPath: String,
        originalBundleId: String?,
        wrapperPath: String?,
        wrapperBundleId: String? = nil
    ) -> ProfileDockStatus {
        let origIdx = findTileIndex(in: tiles, appPath: originalAppPath, bundleId: originalBundleId)
        let wrapIdx: Int?
        if let wp = wrapperPath, !wp.isEmpty {
            wrapIdx = findTileIndex(in: tiles, appPath: wp, bundleId: wrapperBundleId)
        } else if let wbid = wrapperBundleId, !wbid.isEmpty {
            wrapIdx = findTileIndex(in: tiles, appPath: "", bundleId: wbid)
        } else {
            wrapIdx = nil
        }
        return ProfileDockStatus(originalPinnedIndex: origIdx, wrapperPinnedIndex: wrapIdx)
    }

    // MARK: - Live Operations

    /// Pins the wrapper `.app` to the end of the permanent Dock without removing the original app icon.
    static func pinWrapperToDock(wrapperURL: URL) throws -> DockActionOutcome {
        let standardized = wrapperURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else {
            throw DockManagerError.appMissing(standardized.path)
        }
        guard let tiles = readPersistentApps() else {
            throw DockManagerError.readDockPreferencesFailed
        }
        let (updated, outcome) = applyPin(to: tiles, wrapperURL: standardized)
        switch outcome {
        case .alreadyPinned:
            return outcome
        default:
            try writePersistentAppsAndRestartDock(updated)
            return outcome
        }
    }

    /// Replaces the original app's permanent Dock icon with the wrapper `.app` at the exact same index.
    /// If the original app is not currently pinned in the Dock, appends the wrapper to the Dock.
    static func replaceOriginalInDock(
        originalAppURL: URL,
        originalBundleId: String?,
        wrapperURL: URL
    ) throws -> DockActionOutcome {
        let stdWrapper = wrapperURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: stdWrapper.path) else {
            throw DockManagerError.appMissing(stdWrapper.path)
        }
        guard let tiles = readPersistentApps() else {
            throw DockManagerError.readDockPreferencesFailed
        }
        let (updated, outcome) = applyReplaceInPlace(
            to: tiles,
            originalAppURL: originalAppURL.standardizedFileURL,
            originalBundleId: originalBundleId,
            wrapperURL: stdWrapper
        )
        try writePersistentAppsAndRestartDock(updated)
        return outcome
    }

    /// Restores the original app icon back into the exact Dock position currently occupied by the wrapper.
    static func restoreOriginalInDock(
        originalAppURL: URL,
        originalBundleId: String?,
        wrapperURL: URL
    ) throws -> DockActionOutcome {
        let stdOrig = originalAppURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: stdOrig.path) else {
            throw DockManagerError.appMissing(stdOrig.path)
        }
        guard let tiles = readPersistentApps() else {
            throw DockManagerError.readDockPreferencesFailed
        }
        let (updated, outcome) = applyRestoreOriginal(
            to: tiles,
            originalAppURL: stdOrig,
            originalBundleId: originalBundleId,
            wrapperURL: wrapperURL.standardizedFileURL
        )
        if outcome == .notPresent {
            return outcome
        }
        try writePersistentAppsAndRestartDock(updated)
        return outcome
    }

    /// Removes all matching wrapper `.app` entries from the permanent Dock (matched by path or wrapper bundle ID).
    static func removeWrapperFromDock(wrapperURL: URL, wrapperBundleId: String? = nil) throws -> DockActionOutcome {
        guard let tiles = readPersistentApps() else {
            throw DockManagerError.readDockPreferencesFailed
        }
        let (updated, outcome) = applyRemoveWrapper(
            to: tiles,
            wrapperURL: wrapperURL.standardizedFileURL,
            wrapperBundleId: wrapperBundleId
        )
        if outcome == .notPresent {
            return outcome
        }
        try writePersistentAppsAndRestartDock(updated)
        return outcome
    }

    // MARK: - Pure Tile Transformations (Deterministic & Unit-Testable)

    static func applyPin(
        to tiles: [[String: Any]],
        wrapperURL: URL
    ) -> ([[String: Any]], DockActionOutcome) {
        if let existing = findTileIndex(in: tiles, appPath: wrapperURL.path, bundleId: nil) {
            return (tiles, .alreadyPinned(index: existing))
        }
        var updated = tiles
        updated.append(makeDockTile(for: wrapperURL))
        return (updated, .pinnedNew(index: updated.count - 1))
    }

    static func applyReplaceInPlace(
        to tiles: [[String: Any]],
        originalAppURL: URL,
        originalBundleId: String?,
        wrapperURL: URL
    ) -> ([[String: Any]], DockActionOutcome) {
        var updated = tiles
        let newTile = makeDockTile(for: wrapperURL)

        let origIdx = findTileIndex(in: updated, appPath: originalAppURL.path, bundleId: originalBundleId)
        let existingWrapIdx = findTileIndex(in: updated, appPath: wrapperURL.path, bundleId: nil)

        if let origIdx {
            var targetIdx = origIdx
            if let existingWrapIdx, existingWrapIdx != origIdx {
                updated.remove(at: existingWrapIdx)
                if existingWrapIdx < origIdx {
                    targetIdx -= 1
                }
            }
            updated[targetIdx] = newTile
            return (updated, .replacedInPlace(index: targetIdx))
        }

        // Original app is not pinned in the permanent Dock
        if let existingWrapIdx {
            updated[existingWrapIdx] = newTile
            return (updated, .alreadyPinned(index: existingWrapIdx))
        }

        updated.append(newTile)
        return (updated, .originalNotPinnedAppendedNew(index: updated.count - 1))
    }

    static func applyRestoreOriginal(
        to tiles: [[String: Any]],
        originalAppURL: URL,
        originalBundleId: String?,
        wrapperURL: URL
    ) -> ([[String: Any]], DockActionOutcome) {
        var updated = tiles
        guard let wrapIdx = findTileIndex(in: updated, appPath: wrapperURL.path, bundleId: nil) else {
            return (tiles, .notPresent)
        }

        if findTileIndex(in: updated, appPath: originalAppURL.path, bundleId: originalBundleId) != nil {
            // Original is already pinned elsewhere; just remove the wrapper
            updated.remove(at: wrapIdx)
            return (updated, .removedWrapper)
        }

        updated[wrapIdx] = makeDockTile(for: originalAppURL, explicitBundleId: originalBundleId)
        return (updated, .restoredOriginalInPlace(index: wrapIdx))
    }

    static func applyRemoveWrapper(
        to tiles: [[String: Any]],
        wrapperURL: URL,
        wrapperBundleId: String? = nil
    ) -> ([[String: Any]], DockActionOutcome) {
        let targetPath = standardizePath(wrapperURL.path)
        var removedAny = false
        let updated = tiles.filter { tile in
            let pathMatches = !targetPath.isEmpty && normalizedAppPath(from: tile) == targetPath
            let bundleMatches: Bool
            if let wbid = wrapperBundleId, !wbid.isEmpty, let tileBid = bundleIdentifier(from: tile) {
                bundleMatches = (tileBid == wbid)
            } else {
                bundleMatches = false
            }
            if pathMatches || bundleMatches {
                removedAny = true
                return false
            }
            return true
        }
        return removedAny ? (updated, .removedWrapper) : (tiles, .notPresent)
    }

    // MARK: - Tile Helpers

    static func makeDockTile(for appURL: URL, explicitBundleId: String? = nil) -> [String: Any] {
        let standardized = appURL.standardizedFileURL
        var urlString = standardized.absoluteString
        if !urlString.hasSuffix("/") {
            urlString += "/"
        }
        let label = standardized.deletingPathExtension().lastPathComponent
        var tileData: [String: Any] = [
            "file-data": [
                "_CFURLString": urlString,
                "_CFURLStringType": 15
            ],
            "file-label": label,
            "file-type": 41
        ]
        if let bid = explicitBundleId ?? Bundle(url: standardized)?.bundleIdentifier, !bid.isEmpty {
            tileData["bundle-identifier"] = bid
        }
        return [
            "tile-data": tileData,
            "tile-type": "file-tile"
        ]
    }

    static func normalizedAppPath(from tile: [String: Any]) -> String? {
        guard let tileData = tile["tile-data"] as? [String: Any] else { return nil }
        if let fileData = tileData["file-data"] as? [String: Any],
           let rawURLString = fileData["_CFURLString"] as? String {
            if let url = URL(string: rawURLString), url.isFileURL {
                return standardizePath(url.path)
            }
            if rawURLString.hasPrefix("file://") {
                let stripped = String(rawURLString.dropFirst("file://".count))
                return standardizePath(stripped.removingPercentEncoding ?? stripped)
            }
            return standardizePath(rawURLString.removingPercentEncoding ?? rawURLString)
        }
        // Fallback: resolve Dock's own bookmark data (`book`) if `_CFURLString` is absent
        if let bookmarkData = tileData["book"] as? Data {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withoutUI, .withoutMounting],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                return standardizePath(resolved.path)
            }
        }
        return nil
    }

    static func bundleIdentifier(from tile: [String: Any]) -> String? {
        guard let tileData = tile["tile-data"] as? [String: Any] else { return nil }
        return tileData["bundle-identifier"] as? String
    }

    static func findTileIndex(
        in tiles: [[String: Any]],
        appPath: String,
        bundleId: String?
    ) -> Int? {
        if !appPath.isEmpty {
            let targetPath = standardizePath(appPath)
            // First pass: exact standardized path match (most precise)
            for (idx, tile) in tiles.enumerated() {
                if let tilePath = normalizedAppPath(from: tile), tilePath == targetPath {
                    return idx
                }
            }
        }
        // Second pass: bundle identifier fallback (handles symlinked, renamed, or NFD/NFC paths)
        if let bundleId, !bundleId.isEmpty {
            for (idx, tile) in tiles.enumerated() {
                if let tileBid = bundleIdentifier(from: tile), tileBid == bundleId {
                    return idx
                }
            }
        }
        return nil
    }

    private static func standardizePath(_ raw: String) -> String {
        var path = URL(fileURLWithPath: raw).standardizedFileURL.path.precomposedStringWithCanonicalMapping
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    // MARK: - CFPreferences I/O & Dock Restart

    private static func readPersistentApps() -> [[String: Any]]? {
        CFPreferencesSynchronize(dockDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard let raw = CFPreferencesCopyValue(
            persistentAppsKey,
            dockDomain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) else {
            return []
        }
        return raw as? [[String: Any]]
    }

    private static func writePersistentAppsAndRestartDock(_ tiles: [[String: Any]]) throws {
        CFPreferencesSetValue(
            persistentAppsKey,
            tiles as CFPropertyList,
            dockDomain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        guard CFPreferencesSynchronize(dockDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw DockManagerError.writeDockPreferencesFailed
        }

        // Record existing Dock PIDs, then force-terminate (SIGKILL) so Dock cannot flush
        // its in-memory dirty tile cache back to cfprefsd during SIGTERM shutdown and
        // overwrite our edit. launchd immediately respawns a clean Dock instance.
        let oldDockApps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
        let oldPIDs = Set(oldDockApps.map { $0.processIdentifier })
        var killedAny = false
        for app in oldDockApps {
            if app.forceTerminate() {
                killedAny = true
            }
        }
        if !killedAny {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            process.arguments = ["-9", "Dock"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
        }

        // Wait briefly for launchd to spawn the fresh Dock instance (new PID) so rapid
        // subsequent clicks never race against a mid-restart Dock.
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            let currentDockApps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
            if let fresh = currentDockApps.first(where: { !oldPIDs.contains($0.processIdentifier) }),
               fresh.isFinishedLaunching {
                Thread.sleep(forTimeInterval: 0.12)
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        CFPreferencesSynchronize(dockDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
}
