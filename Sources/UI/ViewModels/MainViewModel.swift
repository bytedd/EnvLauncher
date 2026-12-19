import AppKit
import Foundation
import SwiftUI

/// Primary UI state coordinator for EnvLauncher.
/// Delegates operation diffing to `OperationLogTracker`, persistence to `ProfileStore`,
/// and wrapper/Dock/CLI workflows to `MainViewModel+LaunchAndDock.swift`.
@MainActor
final class MainViewModel: ObservableObject {
    @Published var config: EnvLauncherConfig
    @Published var sidebarSelection: SidebarSelection? {
        didSet {
            recordPendingVariableDiffs()
        }
    }
    @Published var installedApps: [DiscoveredApp] = []
    @Published var isScanningApps: Bool = false
    @Published var isBusy: Bool = false
    @Published var banner: StatusBanner?
    @Published var showingAppPicker: Bool = false
    @Published var showingBatchImport: Bool = false
    @Published var showingOperationLogs: Bool = false
    @Published var sidebarScrollTopToken: UUID = UUID()
    @Published var batchImportTarget: BatchImportTarget = .selectedProfile
    @Published var batchImportText: String = ""
    @Published private(set) var diskStatusByProfileId: [UUID: ProfileDiskStatus] = [:]
    @Published private(set) var dockStatusByProfileId: [UUID: ProfileDockStatus] = [:]

    let store: ProfileStore
    let iconCache: AppIconCache
    let runningMonitor: RunningAppMonitor
    let logTracker: OperationLogTracker

    private var bannerDismissWorkItem: DispatchWorkItem?
    private var diskRefreshGeneration: UInt64 = 0
    private var hasScannedInstalledApps: Bool = false

    // Cached membership sets rebuilt only when profiles are loaded/added/removed,
    // avoiding per-keystroke URL standardization syscalls during SwiftUI sidebar re-renders.
    private var configuredPathSet: Set<String> = []
    private var configuredBundleIDSet: Set<String> = []

    init(
        store: ProfileStore = ProfileStore(),
        iconCache: AppIconCache = .shared,
        runningMonitor: RunningAppMonitor? = nil,
        logTracker: OperationLogTracker? = nil
    ) {
        self.store = store
        self.iconCache = iconCache
        self.runningMonitor = runningMonitor ?? RunningAppMonitor()
        self.logTracker = logTracker ?? OperationLogTracker()

        let loaded = store.load()
        self.config = loaded
        if let firstId = loaded.profiles.first?.id {
            self.sidebarSelection = .profile(firstId)
        } else {
            self.sidebarSelection = nil
        }
        rebuildConfiguredMembershipCache()
        self.logTracker.syncSnapshots(from: loaded)
        refreshDiskStatusCache()
    }

    // MARK: - Derived Selection & Counts

    var selectedProfileId: UUID? {
        get {
            if case .profile(let id) = sidebarSelection { return id }
            return nil
        }
        set {
            sidebarSelection = newValue.map { .profile($0) }
        }
    }

    var isShowingGlobalVariables: Bool {
        sidebarSelection == .globalVariables
    }

    var globalApplyToAllCount: Int {
        var count = 0
        for g in config.globalVariables where g.applyToAll && g.isKeyValid {
            count += 1
        }
        return count
    }

    var validGlobalVariableCount: Int {
        var count = 0
        for g in config.globalVariables where g.isKeyValid {
            count += 1
        }
        return count
    }

    /// Currently running user-facing apps that are not yet in `config.profiles` (zero URL allocation).
    func runningUnconfiguredApps(from runningApps: [DiscoveredApp]) -> [DiscoveredApp] {
        runningApps.filter { app in
            if configuredPathSet.contains(app.path) { return false }
            if let bid = app.bundleIdentifier, !bid.isEmpty, configuredBundleIDSet.contains(bid) { return false }
            return true
        }
    }

    var selectedProfileIndex: Int? {
        guard let selectedProfileId else { return nil }
        return config.profiles.firstIndex(where: { $0.id == selectedProfileId })
    }

    var selectedProfile: AppEnvProfile? {
        guard let idx = selectedProfileIndex else { return nil }
        return config.profiles[idx]
    }

    func effectiveVariableCount(for profile: AppEnvProfile) -> Int {
        config.effectiveVariableCount(for: profile)
    }

    func diskStatus(for profile: AppEnvProfile) -> ProfileDiskStatus {
        diskStatusByProfileId[profile.id] ?? ProfileDiskStatus(appExists: true, wrapperExists: false)
    }

    func dockStatus(for profile: AppEnvProfile) -> ProfileDockStatus {
        dockStatusByProfileId[profile.id] ?? .empty
    }

    func isRunning(_ profile: AppEnvProfile) -> Bool {
        runningMonitor.isRunning(profile: profile)
    }

    func iconForApp(path: String) -> NSImage {
        iconCache.icon(forAppPath: path)
    }

    private func rebuildConfiguredMembershipCache() {
        var paths = Set<String>()
        var bundleIDs = Set<String>()
        paths.reserveCapacity(config.profiles.count)
        bundleIDs.reserveCapacity(config.profiles.count)
        for p in config.profiles {
            paths.insert(URL(fileURLWithPath: p.appPath).standardizedFileURL.path)
            if let bid = p.bundleIdentifier, !bid.isEmpty {
                bundleIDs.insert(bid)
            }
        }
        configuredPathSet = paths
        configuredBundleIDSet = bundleIDs
    }

    // MARK: - Background Disk & Dock Status Refresh (Single cfprefsd IPC + Generation Guard)

    func refreshDiskStatusCache() {
        diskRefreshGeneration &+= 1
        let generation = diskRefreshGeneration
        let profilesSnapshot = config.profiles

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fm = FileManager.default
            // Single cfprefsd IPC read for all profiles (O(1) IPC instead of O(N))
            let dockTiles = DockManager.readCurrentTiles()
            var diskMap: [UUID: ProfileDiskStatus] = [:]
            var dockMap: [UUID: ProfileDockStatus] = [:]
            diskMap.reserveCapacity(profilesSnapshot.count)
            dockMap.reserveCapacity(profilesSnapshot.count)

            for p in profilesSnapshot {
                let appOK = fm.fileExists(atPath: p.appPath)
                let wrapperOK: Bool
                if let wp = p.wrapperPath, !wp.isEmpty {
                    wrapperOK = fm.fileExists(atPath: wp)
                } else {
                    wrapperOK = false
                }
                diskMap[p.id] = ProfileDiskStatus(appExists: appOK, wrapperExists: wrapperOK)
                dockMap[p.id] = DockManager.inspectStatus(
                    in: dockTiles,
                    originalAppPath: p.appPath,
                    originalBundleId: p.bundleIdentifier,
                    wrapperPath: wrapperOK ? p.wrapperPath : nil,
                    wrapperBundleId: wrapperOK ? DockManager.wrapperBundleIdentifier(for: p.id) : nil
                )
            }

            DispatchQueue.main.async {
                guard let self, self.diskRefreshGeneration == generation else { return }
                if self.diskStatusByProfileId != diskMap {
                    self.diskStatusByProfileId = diskMap
                }
                if self.dockStatusByProfileId != dockMap {
                    self.dockStatusByProfileId = dockMap
                }
            }
        }
    }

    /// Lazily scans installed macOS applications only when the App Picker is opened.
    func refreshInstalledAppsIfNeeded() {
        guard !hasScannedInstalledApps else { return }
        refreshInstalledApps()
    }

    func refreshInstalledApps() {
        guard !isScanningApps else { return }
        isScanningApps = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let apps = AppDiscovery.scanInstalledApps()
            DispatchQueue.main.async {
                guard let self else { return }
                self.installedApps = apps
                self.hasScannedInstalledApps = true
                self.isScanningApps = false
            }
        }
    }

    // MARK: - Operation Log Management

    func flushAndOpenOperationLogs() {
        recordPendingVariableDiffs()
        showingOperationLogs = true
    }

    func clearOperationLogs() {
        config.operationLogs.removeAll()
        schedulePersist()
        setBanner(.info, "已清空操作记录。")
    }

    func logOperation(
        appName: String,
        appPath: String? = nil,
        action: OperationLogAction,
        summary: String,
        variableKeys: [String] = []
    ) {
        config.appendOperationLog(
            OperationLogEntry(
                appName: appName,
                appPath: appPath,
                action: action,
                summary: summary,
                variableKeys: variableKeys
            )
        )
    }

    func recordPendingVariableDiffs() {
        if logTracker.recordPendingDiffs(into: &config) {
            schedulePersist()
        }
    }

    // MARK: - Profile Management

    func addProfile(for app: DiscoveredApp) {
        if let existing = config.profiles.first(where: { $0.appPath == app.path }) {
            sidebarSelection = .profile(existing.id)
            setBanner(.info, "「\(existing.name)」已在配置列表中，已为你定位到该应用。")
            return
        }
        let profile = AppEnvProfile(
            name: app.name,
            appPath: app.path,
            bundleIdentifier: app.bundleIdentifier,
            variables: [EnvVariableItem(key: "", value: "", isEnabled: true)]
        )
        config.profiles.insert(profile, at: 0)
        rebuildConfiguredMembershipCache()
        logOperation(
            appName: profile.name,
            appPath: profile.appPath,
            action: .addApp,
            summary: "添加应用到隔离启动配置"
        )
        logTracker.syncSnapshots(from: config)
        sidebarSelection = .profile(profile.id)
        sidebarScrollTopToken = UUID()
        diskStatusByProfileId[profile.id] = ProfileDiskStatus(appExists: true, wrapperExists: false)
        schedulePersist()
        refreshDiskStatusCache()
        setBanner(.success, "已添加「\(profile.name)」，配置环境变量后即可生成启动副本。")
    }

    func browseAndAddApp() {
        let panel = NSOpenPanel()
        panel.title = "选择要配置环境变量的 macOS 应用 (.app)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if panel.runModal() == .OK, let url = panel.url, let app = AppDiscovery.inspectApp(at: url) {
            addProfile(for: app)
        }
    }

    func deleteProfile(_ profile: AppEnvProfile) {
        recordPendingVariableDiffs()
        let removedKeys = profile.variables.filter { $0.isKeyValid }.map { $0.trimmedKey }
        config.profiles.removeAll { $0.id == profile.id }
        rebuildConfiguredMembershipCache()
        diskStatusByProfileId.removeValue(forKey: profile.id)
        dockStatusByProfileId.removeValue(forKey: profile.id)
        logOperation(
            appName: profile.name,
            appPath: profile.appPath,
            action: .removeApp,
            summary: "移除应用配置（原含 \(removedKeys.count) 个专属变量）",
            variableKeys: removedKeys
        )
        logTracker.syncSnapshots(from: config)
        if selectedProfileId == profile.id {
            sidebarSelection = config.profiles.first.map { .profile($0.id) }
        }
        schedulePersist()
        setBanner(.info, "已移除配置「\(profile.name)」（不会删除原软件，也不会影响系统全局环境）。")
    }

    // MARK: - Per-App & Global Variable Management

    func addVariableToSelected() {
        guard let idx = selectedProfileIndex else { return }
        config.profiles[idx].variables.append(EnvVariableItem())
        config.profiles[idx].updatedAt = Date()
        schedulePersist()
    }

    func removeVariable(id: UUID) {
        guard let idx = selectedProfileIndex else { return }
        let profile = config.profiles[idx]
        if let removed = profile.variables.first(where: { $0.id == id }), removed.isKeyValid {
            logOperation(
                appName: profile.name,
                appPath: profile.appPath,
                action: .removeVariable,
                summary: "删除专属环境变量 \(removed.trimmedKey)",
                variableKeys: [removed.trimmedKey]
            )
        }
        config.profiles[idx].variables.removeAll { $0.id == id }
        config.profiles[idx].updatedAt = Date()
        logTracker.syncSnapshots(from: config)
        schedulePersist()
    }

    func addGlobalVariable() {
        config.globalVariables.append(GlobalEnvVariableItem(applyToAll: false))
        schedulePersist()
    }

    func removeGlobalVariable(id: UUID) {
        if let removed = config.globalVariables.first(where: { $0.id == id }), removed.isKeyValid {
            logOperation(
                appName: EnvLauncherConfig.globalAppLogName,
                action: .removeVariable,
                summary: "删除全局环境变量 \(removed.trimmedKey)",
                variableKeys: [removed.trimmedKey]
            )
        }
        config.globalVariables.removeAll { $0.id == id }
        for idx in config.profiles.indices {
            config.profiles[idx].selectedGlobalVariableIds.removeAll { $0 == id }
        }
        logTracker.syncSnapshots(from: config)
        schedulePersist()
    }

    func openBatchImport(for target: BatchImportTarget) {
        batchImportTarget = target
        batchImportText = ""
        showingBatchImport = true
    }

    func importBatchVariablesFromText() {
        let entries = EnvBatchParser.parse(batchImportText)
        guard !entries.isEmpty else {
            setBanner(.warning, "未解析到有效的 KEY=VALUE 行，请检查格式。")
            batchImportText = ""
            showingBatchImport = false
            return
        }

        let importedKeys = entries.map { $0.key }
        switch batchImportTarget {
        case .selectedProfile:
            guard let idx = selectedProfileIndex else { return }
            for entry in entries {
                if let existingIdx = config.profiles[idx].variables.firstIndex(where: { $0.trimmedKey == entry.key }) {
                    config.profiles[idx].variables[existingIdx].value = entry.value
                    config.profiles[idx].variables[existingIdx].isEnabled = true
                } else {
                    config.profiles[idx].variables.append(
                        EnvVariableItem(key: entry.key, value: entry.value, isEnabled: true)
                    )
                }
            }
            config.profiles[idx].variables.removeAll { $0.trimmedKey.isEmpty && $0.value.isEmpty }
            config.profiles[idx].updatedAt = Date()
            let p = config.profiles[idx]
            logOperation(
                appName: p.name,
                appPath: p.appPath,
                action: .batchImport,
                summary: "批量导入 \(entries.count) 个专属环境变量（当前共 \(effectiveVariableCount(for: p)) 项生效）",
                variableKeys: importedKeys
            )
            logTracker.syncSnapshots(from: config)
            schedulePersist()
            setBanner(.success, "已导入 \(entries.count) 个环境变量到当前应用。")

        case .globalVariables:
            for entry in entries {
                if let existingIdx = config.globalVariables.firstIndex(where: { $0.trimmedKey == entry.key }) {
                    config.globalVariables[existingIdx].value = entry.value
                } else {
                    config.globalVariables.append(
                        GlobalEnvVariableItem(key: entry.key, value: entry.value, applyToAll: false)
                    )
                }
            }
            config.globalVariables.removeAll { $0.trimmedKey.isEmpty && $0.value.isEmpty }
            logOperation(
                appName: EnvLauncherConfig.globalAppLogName,
                action: .batchImport,
                summary: "批量导入 \(entries.count) 个变量到全局环境变量池",
                variableKeys: importedKeys
            )
            logTracker.syncSnapshots(from: config)
            schedulePersist()
            setBanner(.success, "已导入 \(entries.count) 个变量到全局环境变量池。")
        }

        batchImportText = ""
        showingBatchImport = false
    }

    // MARK: - Persistence & Lifecycle

    /// Debounced save triggered on keystrokes — zero main-thread disk I/O.
    func saveCurrentChangesDebounced() {
        if let idx = selectedProfileIndex {
            config.profiles[idx].updatedAt = Date()
        }
        logTracker.scheduleDiff { [weak self] in
            self?.recordPendingVariableDiffs()
        }
        schedulePersist()
    }

    /// Immediate flush before wrapper generation or Dock operations so latest edits are on disk.
    func flushNow() {
        recordPendingVariableDiffs()
        if let idx = selectedProfileIndex {
            config.profiles[idx].updatedAt = Date()
        }
        do {
            try store.save(config)
        } catch {
            setBanner(.error, "保存配置失败：\(error.localizedDescription)")
        }
    }

    /// Cancels pending UI timers and flushes any unsaved variable diffs prior to process termination.
    func shutdown() {
        bannerDismissWorkItem?.cancel()
        bannerDismissWorkItem = nil
        recordPendingVariableDiffs()
    }

    func schedulePersist() {
        let snapshot = config
        store.scheduleSave(snapshot) { [weak self] error in
            DispatchQueue.main.async {
                self?.setBanner(.error, "后台保存配置失败：\(error.localizedDescription)")
            }
        }
    }

    func setBanner(_ style: BannerStyle, _ message: String) {
        bannerDismissWorkItem?.cancel()
        bannerDismissWorkItem = nil
        let next = StatusBanner(style: style, message: message)
        banner = next
        if style == .info || style == .success {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.banner == next else { return }
                self.banner = nil
            }
            bannerDismissWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: work)
        }
    }
}
