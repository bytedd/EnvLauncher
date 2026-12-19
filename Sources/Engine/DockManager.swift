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

    static func inspectStatus(
        originalAppPath: String,
        originalBundleId: String?,
        wrapperPath: String?
    ) -> ProfileDockStatus {
        guard let tiles = readPersistentApps() else { return .empty }
        return inspectStatus(
            in: tiles,
            originalAppPath: originalAppPath,
            originalBundleId: originalBundleId,
            wrapperPath: wrapperPath
        )
    }

    static func inspectStatus(
        in tiles: [[String: Any]],
        originalAppPath: String,
        originalBundleId: String?,
        wrapperPath: String?
    ) -> ProfileDockStatus {
        let origIdx = findTileIndex(in: tiles, appPath: originalAppPath, bundleId: originalBundleId)
        let wrapIdx: Int?
        if let wp = wrapperPath, !wp.isEmpty {
            wrapIdx = findTileIndex(in: tiles, appPath: wp, bundleId: nil)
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

    /// Removes the wrapper `.app` from the permanent Dock.
    static func removeWrapperFromDock(wrapperURL: URL) throws -> DockActionOutcome {
        guard let tiles = readPersistentApps() else {
            throw DockManagerError.readDockPreferencesFailed
        }
        let (updated, outcome) = applyRemoveWrapper(to: tiles, wrapperURL: wrapperURL.standardizedFileURL)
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
        wrapperURL: URL
    ) -> ([[String: Any]], DockActionOutcome) {
        var updated = tiles
        guard let wrapIdx = findTileIndex(in: updated, appPath: wrapperURL.path, bundleId: nil) else {
            return (tiles, .notPresent)
        }
        updated.remove(at: wrapIdx)
        return (updated, .removedWrapper)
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
        guard let tileData = tile["tile-data"] as? [String: Any],
              let fileData = tileData["file-data"] as? [String: Any],
              let rawURLString = fileData["_CFURLString"] as? String else {
            return nil
        }
        if let url = URL(string: rawURLString), url.isFileURL {
            return standardizePath(url.path)
        }
        return standardizePath(rawURLString)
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
        let targetPath = standardizePath(appPath)
        // First pass: exact standardized path match (most precise)
        for (idx, tile) in tiles.enumerated() {
            if let tilePath = normalizedAppPath(from: tile), tilePath == targetPath {
                return idx
            }
        }
        // Second pass: bundle identifier fallback (handles symlinked paths like /System/Cryptexes or /Applications)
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
        var path = URL(fileURLWithPath: raw).standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    // MARK: - CFPreferences I/O & Dock Restart

    private static func readPersistentApps() -> [[String: Any]]? {
        CFPreferencesAppSynchronize(dockDomain)
        guard let raw = CFPreferencesCopyAppValue(persistentAppsKey, dockDomain) else {
            return []
        }
        return raw as? [[String: Any]]
    }

    private static func writePersistentAppsAndRestartDock(_ tiles: [[String: Any]]) throws {
        CFPreferencesSetAppValue(persistentAppsKey, tiles as CFPropertyList, dockDomain)
        guard CFPreferencesAppSynchronize(dockDomain) else {
            throw DockManagerError.writeDockPreferencesFailed
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["Dock"]
        let errPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errPipe
        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(process.terminationStatus)"
                throw DockManagerError.dockRestartFailed(errMsg)
            }
        } catch let error as DockManagerError {
            throw error
        } catch {
            throw DockManagerError.dockRestartFailed(error.localizedDescription)
        }
    }
}
