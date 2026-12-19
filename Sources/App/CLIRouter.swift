import Foundation

/// Handles non-GUI CLI subcommands (`--self-test`, `--help`, `--list`, `--launch`).
/// Returns an exit code if a CLI flag was handled, or `nil` to proceed with GUI startup.
enum CLIRouter {
    static func handleIfNeeded(arguments: [String]) -> Int32? {
        if arguments.contains("--self-test") {
            return MainActor.assumeIsolated {
                SelfTestRunner.runAll()
            }
        }

        if arguments.contains("--help") || arguments.contains("-h") {
            print("""
            EnvLauncher — macOS 单应用环境变量隔离启动器（方案 A：零全局污染、零破坏目标应用签名）

            用法:
              EnvLauncher                     启动图形界面
              EnvLauncher --list              列出已配置的应用及启用变量数量
              EnvLauncher --launch <名称>     按配置名或 UUID 隔离启动目标应用
              EnvLauncher --self-test         运行内置单元测试、并发压测与性能基准
              EnvLauncher --help              显示此帮助
            """)
            return 0
        }

        if arguments.contains("--list") {
            let config = ProfileStore().load()
            if config.profiles.isEmpty {
                print("暂无已配置的应用。")
            } else {
                for p in config.profiles {
                    let count = config.effectiveVariableCount(for: p)
                    print("- \(p.name) [\(count) vars] -> \(p.appPath)")
                }
            }
            return 0
        }

        if let launchFlagIdx = arguments.firstIndex(of: "--launch") {
            let nextIdx = arguments.index(after: launchFlagIdx)
            guard nextIdx < arguments.endIndex else {
                fputs("错误：--launch 需要提供配置名称或 UUID\n", stderr)
                return 1
            }
            let query = arguments[nextIdx]
            let config = ProfileStore().load()
            guard let matched = config.profiles.first(where: {
                $0.id.uuidString.caseInsensitiveCompare(query) == .orderedSame
                    || $0.name.caseInsensitiveCompare(query) == .orderedSame
            }) else {
                fputs("错误：未找到匹配的配置「\(query)」\n", stderr)
                return 1
            }

            let sem = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var exitCode: Int32 = 0
            Task { @MainActor in
                do {
                    let outcome = try await IsolatedLauncher.launch(
                        profile: matched,
                        globalVariables: config.globalVariables
                    )
                    print(outcome.note)
                    exitCode = 0
                } catch {
                    fputs("错误：\(error.localizedDescription)\n", stderr)
                    exitCode = 1
                }
                sem.signal()
            }
            sem.wait()
            return exitCode
        }

        return nil
    }
}
