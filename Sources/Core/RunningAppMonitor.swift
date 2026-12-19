import AppKit
import Foundation

/// Event-driven monitor tracking currently running macOS applications in O(1) lookup sets
/// and exposing live user-facing (`.regular`) running apps for the sidebar.
/// Zero polling — coalesces burst NSWorkspace launch/terminate notifications and suppresses
/// redundant SwiftUI publications when the running app set has not changed.
@MainActor
final class RunningAppMonitor: ObservableObject {
    @Published private(set) var runningBundleIDs: Set<String> = []
    @Published private(set) var runningBundlePaths: Set<String> = []
    @Published private(set) var runningRegularApps: [DiscoveredApp] = []

    private var observers: [NSObjectProtocol] = []
    private var coalescedRefreshWorkItem: DispatchWorkItem?

    init(startObserving: Bool = true) {
        refreshSnapshot()
        if startObserving {
            attachObservers()
        }
    }

    func isRunning(profile: AppEnvProfile) -> Bool {
        if let bid = profile.bundleIdentifier, !bid.isEmpty, runningBundleIDs.contains(bid) {
            return true
        }
        // Fast-path O(1) lookup without main-thread URL standardization syscalls.
        if runningBundlePaths.contains(profile.appPath) {
            return true
        }
        if profile.appPath.contains("..") || profile.appPath.hasSuffix("/") {
            let standardized = URL(fileURLWithPath: profile.appPath).standardizedFileURL.path
            return runningBundlePaths.contains(standardized)
        }
        return false
    }

    func refreshSnapshot() {
        coalescedRefreshWorkItem?.cancel()
        coalescedRefreshWorkItem = nil

        let runningApps = NSWorkspace.shared.runningApplications
        var ids = Set<String>()
        var paths = Set<String>()
        var seenRegularPaths = Set<String>()
        var regularApps: [DiscoveredApp] = []
        ids.reserveCapacity(runningApps.count)
        paths.reserveCapacity(runningApps.count)

        let selfBundleId = Bundle.main.bundleIdentifier
        let selfPath = Bundle.main.bundleURL.standardizedFileURL.path

        for app in runningApps {
            if let bid = app.bundleIdentifier, !bid.isEmpty {
                ids.insert(bid)
            }
            guard let bundleURL = app.bundleURL?.standardizedFileURL else { continue }
            let path = bundleURL.path
            paths.insert(path)

            // Collect regular user-facing apps for the sidebar (exclude EnvLauncher itself)
            guard app.activationPolicy == .regular,
                  bundleURL.pathExtension.lowercased() == "app" else { continue }
            if let selfBundleId, app.bundleIdentifier == selfBundleId { continue }
            if path == selfPath { continue }
            guard seenRegularPaths.insert(path).inserted else { continue }

            let name = app.localizedName
                ?? bundleURL.deletingPathExtension().lastPathComponent
            regularApps.append(
                DiscoveredApp(
                    name: name,
                    path: path,
                    bundleIdentifier: app.bundleIdentifier
                )
            )
        }

        regularApps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        // Diff-before-publish: avoid triggering SwiftUI re-renders when background helpers churn.
        if runningBundleIDs != ids {
            runningBundleIDs = ids
        }
        if runningBundlePaths != paths {
            runningBundlePaths = paths
        }
        if runningRegularApps != regularApps {
            runningRegularApps = regularApps
        }
    }

    func stop() {
        coalescedRefreshWorkItem?.cancel()
        coalescedRefreshWorkItem = nil
        let nc = NSWorkspace.shared.notificationCenter
        for token in observers {
            nc.removeObserver(token)
        }
        observers.removeAll()
    }

    private func scheduleCoalescedRefresh() {
        coalescedRefreshWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshSnapshot()
        }
        coalescedRefreshWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func attachObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let launchToken = nc.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleCoalescedRefresh()
            }
        }
        let termToken = nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleCoalescedRefresh()
            }
        }
        observers = [launchToken, termToken]
    }
}
