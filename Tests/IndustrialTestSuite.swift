import AppKit
import Foundation

/// Industrial-grade production test harness covering:
/// 1. Adversarial security & shell-injection byte-for-byte verification
/// 2. Filename traversal / hidden-file / APFS 255-byte ceiling hardening
/// 3. 128-thread concurrent ProfileStore stress + zero temp-file leak + corrupt recovery
/// 4. High-scale benchmarks (100 profiles x 50 vars = 5,000 vars, 5,000-line .env parse)
/// 5. ARC zero-memory-leak verification (AppContainer, MainViewModel, RunningAppMonitor, ProfileStore, AppIconCache)
/// 6. Real child-process isolation vs sibling process isolation
@main
enum IndustrialTestRunner {
    static func main() {
        MainActor.assumeIsolated {
            let code = runAll()
            exit(code)
        }
    }

    @MainActor
    static func runAll() -> Int32 {
        var passed = 0
        var failed = 0

        func check(_ condition: Bool, _ label: String) {
            if condition {
                passed += 1
                print("  [PASS] \(label)")
            } else {
                failed += 1
                fputs("  [FAIL] \(label)\n", stderr)
            }
        }

        print("=== Industrial-Grade Production Test Suite ===")

        // MARK: 1. Adversarial POSIX Key & Shell Injection Verification
        let maliciousKeys = [
            "", " ", "1ABC", "A-B", "A.B", "A B", "A=B", "A\nB", "A\0B",
            "$(rm -rf /)", "`id`", "FOO;echo", "FOO|cat", "中文变量", "KEY\tTAB"
        ]
        for bad in maliciousKeys {
            check(!EnvKeyValidator.isValid(bad), "Rejects adversarial key: \(bad.debugDescription)")
        }

        let adversarialValues = [
            "simple",
            "it's a 'quoted' value",
            "$(touch /tmp/pwned) && `whoami`",
            "$HOME/${USER}; rm -rf / | cat",
            "line1\nline2\ttab\\backslash\"double\"",
            "中文路径/测试 🚀 = base64=="
        ]
        for rawVal in adversarialValues {
            let quoted = IsolatedLauncher.shellSingleQuote(rawVal)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = ["-c", "printf '%s' \(quoted)"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
            proc.waitUntilExit()
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
            check(proc.terminationStatus == 0 && output == rawVal, "Shell quoting byte-exact round-trip: \(rawVal.prefix(28).debugDescription)")
        }

        // MARK: 2. Filename Traversal, Control Chars, Hidden Files & 255-byte Ceiling
        let traversalName = WrapperGenerator.sanitizedWrapperFileName(for: "../../etc/passwd")
        check(!traversalName.contains("/") && !traversalName.hasPrefix("."), "Blocks path traversal: \(traversalName)")
        let hiddenName = WrapperGenerator.sanitizedWrapperFileName(for: "...secretApp")
        check(!hiddenName.hasPrefix(".") && hiddenName == "secretApp (Env).app", "Strips leading dots: \(hiddenName)")
        let controlName = WrapperGenerator.sanitizedWrapperFileName(for: "My\nApp\0Name\r\tTest")
        check(!controlName.contains("\n") && !controlName.contains("\0"), "Strips control chars: \(controlName)")
        let longInput = String(repeating: "A", count: 300)
        let longName = WrapperGenerator.sanitizedWrapperFileName(for: longInput)
        check(longName.utf8.count <= 200 && longName.hasSuffix(" (Env).app"), "Caps filename under APFS 255-byte limit (\(longName.utf8.count) bytes)")
        let blankName = WrapperGenerator.sanitizedWrapperFileName(for: "   ...///   ")
        check(blankName == "App (Env).app", "Falls back cleanly on all-illegal name")

        // MARK: 3. 128-Thread Concurrent Store Stress + Zero Temp File Leak + Corrupt Recovery
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("envlauncher-industrial-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let storeDir = tempRoot.appendingPathComponent("store", isDirectory: true)
        let configURL = storeDir.appendingPathComponent("profiles.json")
        let store = ProfileStore(fileURL: configURL)

        let baseProfile = AppEnvProfile(
            name: "StressApp",
            appPath: "/System/Applications/Calculator.app",
            bundleIdentifier: "com.apple.calculator",
            variables: [EnvVariableItem(key: "STRESS_VAR", value: "v0", isEnabled: true)]
        )
        let group = DispatchGroup()
        let q = DispatchQueue(label: "com.local.envlauncher.industrial.stress", attributes: .concurrent)
        for i in 0..<128 {
            group.enter()
            q.async {
                var cfg = EnvLauncherConfig(profiles: [baseProfile])
                cfg.profiles[0].name = "StressApp-\(i)"
                switch i % 4 {
                case 0:
                    try? store.save(cfg)
                case 1:
                    store.scheduleSave(cfg, debounceInterval: 0.02)
                case 2:
                    _ = store.load()
                default:
                    store.flushPendingSaves()
                }
                group.leave()
            }
        }
        group.wait()
        store.flushPendingSaves()

        let dirEntries = (try? FileManager.default.contentsOfDirectory(atPath: storeDir.path)) ?? []
        let leakedTemps = dirEntries.filter { $0.hasSuffix(".tmp") }
        check(leakedTemps.isEmpty, "128-thread concurrent stress leaves 0 .tmp files")
        let dirPerms = (try? FileManager.default.attributesOfItem(atPath: storeDir.path)[.posixPermissions] as? NSNumber)?.intValue
        let filePerms = (try? FileManager.default.attributesOfItem(atPath: configURL.path)[.posixPermissions] as? NSNumber)?.intValue
        check(dirPerms == 0o700 && filePerms == 0o600, "Directory (0700) & profiles.json (0600) permissions preserved after 128-thread stress")
        check(store.load().profiles.count == 1, "Config remains valid JSON after 128-thread stress")

        // Corrupt / 0-byte / binary garbage recovery
        for (label, payload) in [
            ("0-byte file", Data()),
            ("truncated JSON", Data("{\"profiles\":[".utf8)),
            ("binary garbage", Data([0xFF, 0xFE, 0x00, 0x01, 0x80]))
        ] {
            try? payload.write(to: configURL)
            let recovered = store.load()
            check(recovered.profiles.isEmpty, "Recovers safely from \(label)")
        }
        let corruptBackups = ((try? FileManager.default.contentsOfDirectory(atPath: storeDir.path)) ?? [])
            .filter { $0.contains(".corrupt-") }
        check(corruptBackups.count == 3, "Creates unique timestamped backup for each corrupt recovery (\(corruptBackups.count))")
        var allBackupsPrivate = true
        for b in corruptBackups {
            let p = (try? FileManager.default.attributesOfItem(atPath: storeDir.appendingPathComponent(b).path)[.posixPermissions] as? NSNumber)?.intValue
            if p != 0o600 { allBackupsPrivate = false }
        }
        check(allBackupsPrivate, "All corrupt backup files enforce 0600 permissions")

        // MARK: 4. High-Scale Performance Benchmarks (5,000 vars)
        var largeProfiles: [AppEnvProfile] = []
        largeProfiles.reserveCapacity(100)
        for pIdx in 0..<100 {
            var vars: [EnvVariableItem] = []
            vars.reserveCapacity(50)
            for vIdx in 0..<50 {
                vars.append(EnvVariableItem(key: "VAR_\(pIdx)_\(vIdx)", value: "value_\(pIdx)_\(vIdx)", isEnabled: true))
            }
            largeProfiles.append(AppEnvProfile(name: "App\(pIdx)", appPath: "/Applications/App\(pIdx).app", variables: vars))
        }
        let largeConfig = EnvLauncherConfig(profiles: largeProfiles)
        let largeStore = ProfileStore(fileURL: tempRoot.appendingPathComponent("large.json"))

        let tSave0 = CFAbsoluteTimeGetCurrent()
        try? largeStore.save(largeConfig)
        let saveMs = (CFAbsoluteTimeGetCurrent() - tSave0) * 1000.0
        check(saveMs < 150.0, String(format: "Save 100 profiles x 50 vars (5,000 vars) in %.2f ms (< 150 ms)", saveMs))

        let tLoad0 = CFAbsoluteTimeGetCurrent()
        let loadedLarge = largeStore.load()
        let loadMs = (CFAbsoluteTimeGetCurrent() - tLoad0) * 1000.0
        check(loadedLarge.profiles.count == 100 && loadMs < 150.0, String(format: "Load 5,000 vars in %.2f ms (< 150 ms)", loadMs))

        var envBlob = ""
        envBlob.reserveCapacity(200_000)
        for i in 0..<5_000 {
            envBlob += "export KEY_\(i)=\"val=\(i)_xyz\"\n"
        }
        let tParse0 = CFAbsoluteTimeGetCurrent()
        let parsedLarge = EnvBatchParser.parse(envBlob)
        let parseMs = (CFAbsoluteTimeGetCurrent() - tParse0) * 1000.0
        check(parsedLarge.count == 5_000 && parseMs < 100.0, String(format: "Parse 5,000-line .env block in %.2f ms (< 100 ms)", parseMs))

        // MARK: 5. ARC Zero-Memory-Leak Verification
        weak var weakContainer: AppContainer?
        weak var weakViewModel: MainViewModel?
        weak var weakMonitor: RunningAppMonitor?
        weak var weakStore: ProfileStore?
        weak var weakCache: AppIconCache?

        do {
            let localStore = ProfileStore(fileURL: tempRoot.appendingPathComponent("arc.json"))
            let localCache = AppIconCache(countLimit: 16)
            let container = AppContainer(store: localStore, iconCache: localCache, startWorkspaceObservers: true)
            weakContainer = container
            weakViewModel = container.viewModel
            weakMonitor = container.runningMonitor
            weakStore = localStore
            weakCache = localCache
            container.shutdown()
            container.shutdown() // Idempotency check
        }
        check(weakContainer == nil, "ARC zero-leak: AppContainer deallocated cleanly")
        check(weakViewModel == nil, "ARC zero-leak: MainViewModel deallocated cleanly")
        check(weakMonitor == nil, "ARC zero-leak: RunningAppMonitor deallocated cleanly")
        check(weakStore == nil, "ARC zero-leak: ProfileStore deallocated cleanly")
        check(weakCache == nil, "ARC zero-leak: AppIconCache deallocated cleanly")

        // MARK: 6. Real Subprocess Isolation (Target vs Sibling vs Host)
        let targetProfile = AppEnvProfile(
            name: "IsoTarget",
            appPath: "/usr/bin/env",
            variables: [EnvVariableItem(key: "ENVLAUNCHER_SECRET_ISO", value: "ONLY_TARGET_SEES_THIS", isEnabled: true)]
        )
        let targetEnv = IsolatedLauncher.buildTargetEnvironment(for: targetProfile)

        func runEnvProbe(env: [String: String]?) -> String {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/printenv")
            p.arguments = ["ENVLAUNCHER_SECRET_ISO"]
            if let env { p.environment = env }
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
            return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }

        let targetSeen = runEnvProbe(env: targetEnv)
        let siblingSeen = runEnvProbe(env: nil)
        check(targetSeen == "ONLY_TARGET_SEES_THIS", "Real target subprocess received isolated variable")
        check(siblingSeen.isEmpty, "Real sibling subprocess CANNOT read target variable (strict isolation)")
        check(ProcessInfo.processInfo.environment["ENVLAUNCHER_SECRET_ISO"] == nil, "Host process CANNOT read target variable")

        print("Industrial Test Summary: \(passed) passed, \(failed) failed")
        return failed == 0 ? 0 : 1
    }
}
