import AppKit
import Foundation

enum LaunchError: LocalizedError {
    case appNotFound(String)
    case invalidVariableNames([String])
    case terminateTimedOut(String)
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .appNotFound(let path):
            return "未找到目标应用：\(path)"
        case .invalidVariableNames(let keys):
            return "环境变量名不合法（仅允许字母、数字和下划线且不能以数字开头）：\(keys.joined(separator: ", "))"
        case .terminateTimedOut(let name):
            return "等待「\(name)」退出超时，请手动按 ⌘Q 退出后再重试。"
        case .launchFailed(let detail):
            return "启动失败：\(detail)"
        }
    }
}

struct LaunchOutcome: Sendable {
    let targetAppName: String
    let injectedVariableCount: Int
    let spawnedNewProcess: Bool
    let restartedExistingProcess: Bool
    let note: String
}

/// Scheme A Isolated Launcher:
/// - Injects environment variables ONLY into the target application process via NSWorkspace.OpenConfiguration.
/// - NEVER calls `launchctl setenv` (zero global session leakage to other apps).
/// - NEVER modifies the target `.app` bundle or Info.plist (100% preserves original code signature).
@MainActor
enum IsolatedLauncher {
    /// Finds currently running instances matching the profile's bundle identifier or bundle URL.
    static func runningInstances(for profile: AppEnvProfile) -> [NSRunningApplication] {
        let targetURL = URL(fileURLWithPath: profile.appPath).standardizedFileURL
        return NSWorkspace.shared.runningApplications.filter { app in
            if let bid = profile.bundleIdentifier, !bid.isEmpty, app.bundleIdentifier == bid {
                return true
            }
            if let appURL = app.bundleURL?.standardizedFileURL, appURL == targetURL {
                return true
            }
            return false
        }
    }

    /// Computes the isolated environment dictionary for the target process.
    /// Merges the current process's base environment with the profile's effective (global + per-app) variables.
    static func buildTargetEnvironment(
        for profile: AppEnvProfile,
        globalVariables: [GlobalEnvVariableItem] = [],
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = base
        for (key, value) in profile.effectiveEnvironmentMap(globalVariables: globalVariables) {
            env[key] = value
        }
        return env
    }

    /// Launches the target application with isolated environment variables.
    static func launch(
        profile: AppEnvProfile,
        globalVariables: [GlobalEnvVariableItem] = [],
        behaviorOverride: RunningAppBehavior? = nil
    ) async throws -> LaunchOutcome {
        let invalidKeys = profile.invalidEnabledKeys(globalVariables: globalVariables)
        if !invalidKeys.isEmpty {
            throw LaunchError.invalidVariableNames(invalidKeys)
        }

        let appURL = URL(fileURLWithPath: profile.appPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            throw LaunchError.appNotFound(appURL.path)
        }

        let behavior = behaviorOverride ?? profile.runningBehavior
        let activeVars = profile.effectiveEnvironmentMap(globalVariables: globalVariables)
        let existingApps = runningInstances(for: profile)
        var restartedExisting = false

        if !existingApps.isEmpty {
            switch behavior {
            case .promptRestart:
                for app in existingApps {
                    app.terminate()
                }
                let terminated = await waitForTermination(existingApps, timeoutSeconds: 8.0)
                if !terminated {
                    throw LaunchError.terminateTimedOut(profile.name)
                }
                restartedExisting = true
            case .spawnNewInstance:
                break
            case .activateOnly:
                existingApps.first?.activate()
                return LaunchOutcome(
                    targetAppName: profile.name,
                    injectedVariableCount: 0,
                    spawnedNewProcess: false,
                    restartedExistingProcess: false,
                    note: "「\(profile.name)」已在运行，已切换到前台（已有进程的环境变量不会被热更新）。"
                )
            }
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = (behavior == .spawnNewInstance)
        config.environment = buildTargetEnvironment(for: profile, globalVariables: globalVariables)

        do {
            _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            let note: String
            if restartedExisting {
                note = "已优雅重启「\(profile.name)」并仅向该进程注入 \(activeVars.count) 个环境变量（原应用签名零改动）。"
            } else if behavior == .spawnNewInstance && !existingApps.isEmpty {
                note = "已为「\(profile.name)」拉起独立新实例并注入 \(activeVars.count) 个环境变量。"
            } else {
                note = "已启动「\(profile.name)」并仅向该进程注入 \(activeVars.count) 个环境变量（原应用签名零改动）。"
            }
            return LaunchOutcome(
                targetAppName: profile.name,
                injectedVariableCount: activeVars.count,
                spawnedNewProcess: true,
                restartedExistingProcess: restartedExisting,
                note: note
            )
        } catch {
            throw LaunchError.launchFailed(error.localizedDescription)
        }
    }

    /// Generates a safe, copyable single-line macOS `open --env` command for terminal usage.
    static func shellCommand(
        for profile: AppEnvProfile,
        globalVariables: [GlobalEnvVariableItem] = [],
        includeNewInstanceFlag: Bool = false
    ) -> String {
        var parts = ["open"]
        if includeNewInstanceFlag || profile.runningBehavior == .spawnNewInstance {
            parts.append("-n")
        }
        let map = profile.effectiveEnvironmentMap(globalVariables: globalVariables)
        let sortedKeys = map.keys.sorted()
        for key in sortedKeys {
            let val = map[key] ?? ""
            parts.append("--env")
            parts.append(shellSingleQuote("\(key)=\(val)"))
        }
        parts.append("-a")
        parts.append(shellSingleQuote(profile.appPath))
        return parts.joined(separator: " ")
    }

    /// Generates a safe, copyable terminal command to remove only the generated standalone wrapper `.app`.
    static func uninstallShellCommand(wrapperPath: String) -> String {
        "rm -rf \(shellSingleQuote(wrapperPath))"
    }

    static func shellSingleQuote(_ raw: String) -> String {
        let escaped = raw.replacingOccurrences(of: "'", with: "'\"'\"'")
        return "'\(escaped)'"
    }

    private static func waitForTermination(_ apps: [NSRunningApplication], timeoutSeconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if apps.allSatisfy({ $0.isTerminated }) {
                return true
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        return apps.allSatisfy { $0.isTerminated }
    }
}
