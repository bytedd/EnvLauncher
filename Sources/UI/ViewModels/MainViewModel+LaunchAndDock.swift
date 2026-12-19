import AppKit
import Foundation

/// Standalone wrapper lifecycle, Dock pinning, Finder reveal, and CLI command helpers.
@MainActor
extension MainViewModel {
    // MARK: - Wrapper Lifecycle (Primary Switch)

    func setWrapperEnabled(_ enabled: Bool) {
        if enabled {
            generateWrapperForSelected()
        } else {
            disableWrapperForSelected()
        }
    }

    func disableWrapperForSelected() {
        guard let idx = selectedProfileIndex else { return }
        let profile = config.profiles[idx]
        let existingWrapperPath = profile.wrapperPath

        let wrapperBundleId = DockManager.wrapperBundleIdentifier(for: profile.id)
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var removedFromDock = false
            let fallbackURL = URL(fileURLWithPath: existingWrapperPath ?? "")
            let dockState = DockManager.inspectStatus(
                originalAppPath: profile.appPath,
                originalBundleId: profile.bundleIdentifier,
                wrapperPath: existingWrapperPath,
                wrapperBundleId: wrapperBundleId
            )
            if dockState.isWrapperPinned {
                let outcome = try? DockManager.removeWrapperFromDock(
                    wrapperURL: fallbackURL,
                    wrapperBundleId: wrapperBundleId
                )
                removedFromDock = (outcome == .removedWrapper)
            }
            if let wp = existingWrapperPath, !wp.isEmpty, FileManager.default.fileExists(atPath: wp) {
                try? FileManager.default.removeItem(at: URL(fileURLWithPath: wp))
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.isBusy = false
                if let currentIdx = self.config.profiles.firstIndex(where: { $0.id == profile.id }) {
                    self.config.profiles[currentIdx].wrapperPath = nil
                    self.config.profiles[currentIdx].updatedAt = Date()
                }
                self.logOperation(
                    appName: profile.name,
                    appPath: profile.appPath,
                    action: .generateWrapper,
                    summary: removedFromDock ? "关闭并移除启动副本（已同步清理程序坞图标）" : "关闭并移除启动副本"
                )
                self.flushNow()
                self.refreshDiskStatusCache()
            }
        }
    }

    func generateWrapperForSelected() {
        guard let idx = selectedProfileIndex else { return }
        flushNow()
        let profile = config.profiles[idx]
        let globalsSnapshot = config.globalVariables
        let effectiveKeys = profile.effectiveEnvironmentMap(globalVariables: globalsSnapshot).keys.sorted()
        let destination = URL(fileURLWithPath: config.defaultWrapperDirectory, isDirectory: true)
        let centralPath = store.storagePath

        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let wrapperURL = try WrapperGenerator.generateWrapper(
                    for: profile,
                    globalVariables: globalsSnapshot,
                    destinationDirectory: destination,
                    centralConfigPath: centralPath
                )
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isBusy = false
                    if let currentIdx = self.config.profiles.firstIndex(where: { $0.id == profile.id }) {
                        self.config.profiles[currentIdx].wrapperPath = wrapperURL.path
                        self.config.profiles[currentIdx].updatedAt = Date()
                    }
                    self.logOperation(
                        appName: profile.name,
                        appPath: profile.appPath,
                        action: .generateWrapper,
                        summary: "生成/更新启动副本 \(wrapperURL.lastPathComponent)（含 \(effectiveKeys.count) 个生效变量）",
                        variableKeys: effectiveKeys
                    )
                    self.flushNow()
                    self.refreshDiskStatusCache()
                }
            } catch {
                DispatchQueue.main.async {
                    self?.isBusy = false
                    self?.setBanner(.error, error.localizedDescription)
                }
            }
        }
    }

    // MARK: - Dock Pinning Toggle (Pin to End / Remove Launch Copy, Leaves Original Untouched)

    func toggleSelectedWrapperInDock() {
        guard let idx = selectedProfileIndex else { return }
        let profile = config.profiles[idx]
        guard let existingPath = profile.wrapperPath,
              !existingPath.isEmpty,
              FileManager.default.fileExists(atPath: existingPath) else {
            refreshDiskStatusCache()
            return
        }

        flushNow()
        let wrapperURL = URL(fileURLWithPath: existingPath)
        let wrapperBundleId = DockManager.wrapperBundleIdentifier(for: profile.id)
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let currentDock = DockManager.inspectStatus(
                    originalAppPath: profile.appPath,
                    originalBundleId: profile.bundleIdentifier,
                    wrapperPath: existingPath,
                    wrapperBundleId: wrapperBundleId
                )
                let outcome: DockActionOutcome
                if currentDock.isWrapperPinned {
                    outcome = try DockManager.removeWrapperFromDock(
                        wrapperURL: wrapperURL,
                        wrapperBundleId: wrapperBundleId
                    )
                } else {
                    outcome = try DockManager.pinWrapperToDock(wrapperURL: wrapperURL)
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isBusy = false
                    switch outcome {
                    case .pinnedNew(let position):
                        self.logOperation(
                            appName: profile.name,
                            appPath: profile.appPath,
                            action: .dockAction,
                            summary: "将启动副本添加到程序坞第 \(position + 1) 位（保留原应用图标）"
                        )
                        self.flushNow()
                    case .removedWrapper:
                        self.logOperation(
                            appName: profile.name,
                            appPath: profile.appPath,
                            action: .dockAction,
                            summary: "将启动副本从程序坞移除（保留启动副本文件与原应用图标）"
                        )
                        self.flushNow()
                    default:
                        break
                    }
                    self.refreshDiskStatusCache()
                }
            } catch {
                DispatchQueue.main.async {
                    self?.isBusy = false
                    self?.setBanner(.error, error.localizedDescription)
                }
            }
        }
    }

    // MARK: - Finder & Terminal Command Helpers

    func revealWrapperInFinder() {
        guard let path = selectedProfile?.wrapperPath, FileManager.default.fileExists(atPath: path) else {
            refreshDiskStatusCache()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func copyCLICommand() {
        guard let profile = selectedProfile else { return }
        flushNow()
        let cmd = IsolatedLauncher.shellCommand(for: profile, globalVariables: config.globalVariables)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
    }

    func copyUninstallCLICommand() {
        guard let profile = selectedProfile else { return }
        let targetPath: String
        if let wp = profile.wrapperPath, !wp.isEmpty {
            targetPath = wp
        } else {
            let defaultDir = URL(fileURLWithPath: config.defaultWrapperDirectory, isDirectory: true)
            targetPath = defaultDir.appendingPathComponent(WrapperGenerator.sanitizedWrapperFileName(for: profile.name)).path
        }
        let cmd = IsolatedLauncher.uninstallShellCommand(wrapperPath: targetPath)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
    }
}
