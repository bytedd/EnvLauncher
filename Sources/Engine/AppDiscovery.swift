import Foundation

/// Scans standard macOS application directories without blocking the main thread.
/// Reads `Contents/Info.plist` directly instead of instantiating `Foundation.Bundle(url:)`
/// so scanning 150+ apps never permanently retains entries in the process-wide `CFBundle` cache.
enum AppDiscovery {
    static func scanInstalledApps() -> [DiscoveredApp] {
        let fm = FileManager.default
        let homeApps = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Applications", isDirectory: true)
        let searchRoots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            homeApps,
            URL(fileURLWithPath: "/System/Applications", isDirectory: true)
        ]

        let excludedWrapperDir = EnvLauncherPaths.defaultWrapperDirectory.standardizedFileURL.path
        var seenPaths = Set<String>()
        var results: [DiscoveredApp] = []
        results.reserveCapacity(128)

        for root in searchRoots where fm.fileExists(atPath: root.path) {
            collectApps(
                in: root,
                depth: 0,
                maxDepth: 2,
                excludedWrapperDir: excludedWrapperDir,
                fm: fm,
                seen: &seenPaths,
                into: &results
            )
        }

        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func inspectApp(at url: URL) -> DiscoveredApp? {
        let standardized = url.standardizedFileURL
        guard standardized.pathExtension.lowercased() == "app",
              FileManager.default.fileExists(atPath: standardized.path) else {
            return nil
        }
        return inspectVerifiedApp(at: standardized)
    }

    /// Lightweight Info.plist metadata inspection without `CFBundle` cache retention.
    private static func inspectVerifiedApp(at standardizedURL: URL) -> DiscoveredApp {
        let plistURL = standardizedURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist", isDirectory: false)
        let plist = NSDictionary(contentsOf: plistURL) as? [String: Any]

        let displayName = (plist?["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (plist?["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? standardizedURL.deletingPathExtension().lastPathComponent
        let bundleId = (plist?["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        return DiscoveredApp(
            name: displayName,
            path: standardizedURL.path,
            bundleIdentifier: bundleId
        )
    }

    private static func collectApps(
        in directory: URL,
        depth: Int,
        maxDepth: Int,
        excludedWrapperDir: String,
        fm: FileManager,
        seen: inout Set<String>,
        into results: inout [DiscoveredApp]
    ) {
        guard depth <= maxDepth else { return }
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for item in entries {
            let standardized = item.standardizedFileURL
            let path = standardized.path
            // Skip our own generated wrapper directory to avoid recursive confusion.
            if path == excludedWrapperDir {
                continue
            }
            if standardized.pathExtension.lowercased() == "app" {
                guard seen.insert(path).inserted else { continue }
                results.append(inspectVerifiedApp(at: standardized))
            } else if depth < maxDepth {
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                if values?.isDirectory == true && values?.isPackage != true {
                    collectApps(
                        in: item,
                        depth: depth + 1,
                        maxDepth: maxDepth,
                        excludedWrapperDir: excludedWrapperDir,
                        fm: fm,
                        seen: &seen,
                        into: &results
                    )
                }
            }
        }
    }
}
