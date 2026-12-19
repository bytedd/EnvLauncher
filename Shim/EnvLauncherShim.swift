import AppKit
import Foundation

// Compiled together with Sources/Shared/EnvLauncherSchema.swift — single source of truth for schema & validation.

@main
enum EnvLauncherShimMain {
    static func main() {
        let cliArgs = Array(CommandLine.arguments.dropFirst())
        let resourceURL = Bundle.main.resourceURL
        guard let configURL = resourceURL?.appendingPathComponent("launcher-config.json"),
              let payloadData = try? Data(contentsOf: configURL),
              let payload = try? JSONDecoder().decode(WrapperLauncherPayload.self, from: payloadData) else {
            reportError(title: "EnvLauncher 启动器配置缺失", message: "未找到 launcher-config.json，请在 EnvLauncher 中重新生成该独立启动器。")
            exit(1)
        }

        let resolved = resolveEffectiveSettings(from: payload)
        let targetURL = URL(fileURLWithPath: resolved.appPath).standardizedFileURL

        if cliArgs.contains("--print-resolved") {
            let summary: [String: Any] = [
                "name": resolved.name,
                "targetAppPath": targetURL.path,
                "runningBehavior": resolved.behavior.rawValue,
                "injectedVariables": resolved.env
            ]
            if let json = try? JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys]),
               let str = String(data: json, encoding: .utf8) {
                print(str)
                exit(0)
            }
            exit(1)
        }

        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            reportError(title: "找不到目标软件", message: "目标路径不存在：\n\(targetURL.path)")
            exit(1)
        }

        let running = NSWorkspace.shared.runningApplications.filter { app in
            if let bid = resolved.bundleId, !bid.isEmpty, app.bundleIdentifier == bid {
                return true
            }
            if let url = app.bundleURL?.standardizedFileURL, url == targetURL {
                return true
            }
            return false
        }

        if !running.isEmpty {
            switch resolved.behavior {
            case .activateOnly:
                running.first?.activate()
                exit(0)
            case .promptRestart:
                for app in running {
                    app.terminate()
                }
                let deadline = Date().addingTimeInterval(8.0)
                while Date() < deadline && !running.allSatisfy({ $0.isTerminated }) {
                    Thread.sleep(forTimeInterval: 0.1)
                }
                if !running.allSatisfy({ $0.isTerminated }) {
                    reportError(title: "无法自动重启「\(resolved.name)」", message: "目标软件未在 8 秒内退出，请先手动按 ⌘Q 退出后再双击启动器。")
                    exit(1)
                }
            case .spawnNewInstance:
                break
            }
        }

        // Merge base environment with target-only isolated variables (zero global launchctl pollution).
        var targetEnv = ProcessInfo.processInfo.environment
        for (k, v) in resolved.env where EnvKeyValidator.isValid(k) {
            targetEnv[k] = v
        }

        let openConfig = NSWorkspace.OpenConfiguration()
        openConfig.activates = true
        openConfig.createsNewApplicationInstance = (resolved.behavior == .spawnNewInstance)
        openConfig.environment = targetEnv

        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var launchError: Error?

        NSWorkspace.shared.openApplication(at: targetURL, configuration: openConfig) { _, error in
            launchError = error
            semaphore.signal()
        }

        _ = semaphore.wait(timeout: .now() + 15.0)

        if let launchError {
            reportError(title: "启动「\(resolved.name)」失败", message: launchError.localizedDescription)
            exit(1)
        }

        exit(0)
    }

    private static func reportError(title: String, message: String) {
        if ProcessInfo.processInfo.environment["ENVLAUNCHER_NO_UI"] == "1" {
            fputs("\(title): \(message)\n", stderr)
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "确定")
        alert.runModal()
    }

    private static func resolveEffectiveSettings(
        from payload: WrapperLauncherPayload
    ) -> (appPath: String, bundleId: String?, env: [String: String], behavior: RunningAppBehavior, name: String) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if !payload.centralConfigPath.isEmpty,
           let data = try? Data(contentsOf: URL(fileURLWithPath: payload.centralConfigPath)),
           let central = try? decoder.decode(EnvLauncherConfig.self, from: data),
           let matched = central.profiles.first(where: { $0.id == payload.profileId }) {
            return (
                matched.appPath,
                matched.bundleIdentifier,
                central.effectiveEnvironmentMap(for: matched),
                matched.runningBehavior,
                matched.name
            )
        }

        return (
            payload.targetAppPath,
            payload.targetBundleIdentifier,
            payload.fallbackVariables,
            payload.runningBehavior,
            payload.profileName
        )
    }
}
