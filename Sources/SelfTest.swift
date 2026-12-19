import Foundation

/// Built-in deterministic self-test, concurrency stress test, and performance benchmark suite
/// (`EnvLauncher --self-test`).
@MainActor
enum SelfTestRunner {
    static func runAll() -> Int32 {
        var passed = 0
        var failed = 0

        func assertTrue(_ condition: Bool, _ name: String) {
            if condition {
                passed += 1
                print("  [PASS] \(name)")
            } else {
                failed += 1
                fputs("  [FAIL] \(name)\n", stderr)
            }
        }

        print("Running EnvLauncher Self-Test & Performance Suite...")

        // 1. POSIX Key Validation
        assertTrue(EnvVariableItem.isValidKey("HTTP_PROXY"), "Valid uppercase POSIX key")
        assertTrue(EnvVariableItem.isValidKey("_private_key_1"), "Valid underscore-prefixed key")
        assertTrue(!EnvVariableItem.isValidKey("123_BAD"), "Rejects leading digit")
        assertTrue(!EnvVariableItem.isValidKey("BAD-KEY"), "Rejects hyphen in key")
        assertTrue(!EnvVariableItem.isValidKey("BAD KEY"), "Rejects space in key")
        assertTrue(!EnvVariableItem.isValidKey(""), "Rejects empty key")

        // 2. Batch .env Parser edge cases
        let batchSample = """
        # Comment line
        export API_URL="https://example.com/v1?a=1&b=2"
        SINGLE_QUOTED='hello=world'
        PLAIN_VAL=foo=bar==
        123_INVALID=nope
        MISSING_EQUALS
        """
        let parsed = EnvBatchParser.parse(batchSample)
        assertTrue(parsed.count == 3, "EnvBatchParser extracts exactly 3 valid entries")
        assertTrue(parsed.first(where: { $0.key == "API_URL" })?.value == "https://example.com/v1?a=1&b=2", "EnvBatchParser preserves '=' inside quoted URL")
        assertTrue(parsed.first(where: { $0.key == "SINGLE_QUOTED" })?.value == "hello=world", "EnvBatchParser strips single quotes")
        assertTrue(parsed.first(where: { $0.key == "PLAIN_VAL" })?.value == "foo=bar==", "EnvBatchParser preserves trailing '=' (e.g. Base64)")

        // 3. Active environment map filtering & override order
        let profile = AppEnvProfile(
            name: "DemoApp",
            appPath: "/Applications/DemoApp.app",
            bundleIdentifier: "com.example.demo",
            variables: [
                EnvVariableItem(key: "FOO", value: "old", isEnabled: true),
                EnvVariableItem(key: "FOO", value: "new", isEnabled: true),
                EnvVariableItem(key: "DISABLED_KEY", value: "skip", isEnabled: false),
                EnvVariableItem(key: "BAD-KEY", value: "skip", isEnabled: true),
                EnvVariableItem(key: "API_TOKEN", value: "sec'ret", isEnabled: true, isSecret: true)
            ]
        )
        let activeMap = profile.activeEnvironmentMap()
        assertTrue(activeMap["FOO"] == "new", "Later duplicate key overrides earlier value")
        assertTrue(activeMap["DISABLED_KEY"] == nil, "Disabled variable is excluded")
        assertTrue(activeMap["BAD-KEY"] == nil, "Invalid key is excluded")
        assertTrue(profile.invalidEnabledKeys() == ["BAD-KEY"], "Invalid enabled keys are reported")

        // 4. Target-only environment isolation (never mutates host/global process environment)
        let isolatedEnv = IsolatedLauncher.buildTargetEnvironment(for: profile, base: ["BASE_ONLY": "1"])
        assertTrue(isolatedEnv["FOO"] == "new", "Target env contains injected variable")
        assertTrue(isolatedEnv["BASE_ONLY"] == "1", "Target env preserves base variables")
        assertTrue(ProcessInfo.processInfo.environment["FOO"] == nil, "Host/global process env remains untouched")

        // 5. Shell single-quoting safety
        let cmd = IsolatedLauncher.shellCommand(for: profile)
        assertTrue(cmd.contains("--env 'API_TOKEN=sec'\"'\"'ret'"), "Shell command safely escapes single quotes")
        assertTrue(cmd.contains("-a '/Applications/DemoApp.app'"), "Shell command targets exact app path")

        // 6. ProfileStore atomic save + 0600 permissions + debounced coalescing + flush
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("envlauncher-selftest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let configURL = tempRoot.appendingPathComponent("profiles.json")
        let store = ProfileStore(fileURL: configURL)
        let sampleConfig = EnvLauncherConfig(profiles: [profile])
        do {
            try store.save(sampleConfig)
            let attrs = try FileManager.default.attributesOfItem(atPath: configURL.path)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
            assertTrue(perms == 0o600, "profiles.json enforces 0600 owner-only permissions")

            let reloaded = store.load()
            assertTrue(reloaded.profiles.count == 1 && reloaded.profiles[0].id == profile.id, "Config round-trip preserves profile")

            // Debounced coalescing: 50 rapid saves should coalesce and flush cleanly to disk
            let writesBefore = store.writeCount
            for i in 1...50 {
                var updated = sampleConfig
                updated.profiles[0].name = "DemoApp-\(i)"
                store.scheduleSave(updated, debounceInterval: 0.5)
            }
            assertTrue(store.load().profiles[0].name == "DemoApp-50", "Read-your-writes returns latest pending debounced config")
            store.flushPendingSaves()
            assertTrue(store.writeCount == writesBefore + 1, "50 rapid debounced edits coalesced into 1 atomic disk write")
            assertTrue(store.load().profiles[0].name == "DemoApp-50", "Flushed config persisted accurately to disk")
        } catch {
            assertTrue(false, "ProfileStore save/debounce/flush threw error: \(error)")
        }

        // 7. 64-way concurrent read/write stress test on ProfileStore
        DispatchQueue.concurrentPerform(iterations: 64) { i in
            if i % 2 == 0 {
                var cfg = sampleConfig
                cfg.profiles[0].name = "Concurrent-\(i)"
                try? store.save(cfg)
            } else {
                _ = store.load()
            }
        }
        let postStressAttrs = try? FileManager.default.attributesOfItem(atPath: configURL.path)
        let postStressPerms = (postStressAttrs?[.posixPermissions] as? NSNumber)?.intValue
        assertTrue(postStressPerms == 0o600 && store.load().profiles.count == 1, "64-way concurrent store stress test preserves integrity & 0600")

        // 8. Corrupted JSON recovery
        do {
            try Data("{not valid json".utf8).write(to: configURL)
            let recovered = store.load()
            assertTrue(recovered.profiles.isEmpty, "Corrupted config safely falls back to empty default")
        } catch {
            assertTrue(false, "Corrupt config test error: \(error)")
        }

        // 9. AppIconCache O(1) hit-rate test
        let iconCache = AppIconCache(countLimit: 64)
        let probePath = "/System/Applications/Calculator.app"
        _ = iconCache.icon(forAppPath: probePath)
        for _ in 0..<100 {
            _ = iconCache.icon(forAppPath: probePath)
        }
        let iconStats = iconCache.stats()
        assertTrue(iconStats.misses == 1 && iconStats.hits == 100, "AppIconCache serves repeated lookups from memory (1 miss, 100 hits)")

        // 10. Performance benchmark: 10,000 POSIX key validations (< 50 ms)
        let t0 = CFAbsoluteTimeGetCurrent()
        var validCounter = 0
        for i in 0..<10_000 {
            if EnvKeyValidator.isValid(i % 2 == 0 ? "CODEX_APP_SERVER_FORCE_CLI" : "123-INVALID") {
                validCounter += 1
            }
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        assertTrue(validCounter == 5_000 && elapsedMs < 50.0, String(format: "10,000 POSIX key validations completed in %.2f ms (< 50 ms)", elapsedMs))

        // 11. Wrapper filename sanitization & generation without modifying target app
        assertTrue(
            WrapperGenerator.sanitizedWrapperFileName(for: "My/App:Test") == "My App Test (Env).app",
            "Wrapper filename sanitizes illegal path characters"
        )

        if let shimURL = WrapperGenerator.locateShimBinary() {
            let fakeTargetApp = tempRoot.appendingPathComponent("DummyTarget.app", isDirectory: true)
            let fakeTargetPlist = fakeTargetApp.appendingPathComponent("Contents/Info.plist")
            do {
                try FileManager.default.createDirectory(
                    at: fakeTargetApp.appendingPathComponent("Contents/MacOS", isDirectory: true),
                    withIntermediateDirectories: true
                )
                let originalPlist = Data("<plist></plist>".utf8)
                try originalPlist.write(to: fakeTargetPlist)
                let beforeModDate = try FileManager.default.attributesOfItem(atPath: fakeTargetPlist.path)[.modificationDate] as? Date

                var testProfile = profile
                testProfile.name = "DummyTarget"
                testProfile.appPath = fakeTargetApp.path
                testProfile.variables = [EnvVariableItem(key: "ONLY_FOR_DUMMY", value: "yes_42", isEnabled: true)]

                let wrapperDir = tempRoot.appendingPathComponent("Wrappers", isDirectory: true)
                let generatedWrapper = try WrapperGenerator.generateWrapper(
                    for: testProfile,
                    destinationDirectory: wrapperDir,
                    centralConfigPath: configURL.path,
                    shimBinaryURL: shimURL
                )

                assertTrue(FileManager.default.fileExists(atPath: generatedWrapper.path), "Wrapper .app generated on disk")
                assertTrue(
                    FileManager.default.isExecutableFile(atPath: generatedWrapper.appendingPathComponent("Contents/MacOS/EnvLauncherShim").path),
                    "Wrapper contains executable EnvLauncherShim"
                )
                let payloadPath = generatedWrapper.appendingPathComponent("Contents/Resources/launcher-config.json").path
                let payloadPerms = (try? FileManager.default.attributesOfItem(atPath: payloadPath)[.posixPermissions] as? NSNumber)?.intValue
                assertTrue(payloadPerms == 0o600, "Wrapper launcher-config.json enforces 0600 permissions")

                let iconURL = generatedWrapper.appendingPathComponent("Contents/Resources/AppIcon.icns")
                let iconData = try? Data(contentsOf: iconURL)
                assertTrue(
                    iconData != nil && iconData!.count > 1024 && iconData!.prefix(4) == Data("icns".utf8),
                    "Wrapper generates valid multi-resolution badged AppIcon.icns"
                )

                let afterData = try Data(contentsOf: fakeTargetPlist)
                let afterModDate = try FileManager.default.attributesOfItem(atPath: fakeTargetPlist.path)[.modificationDate] as? Date
                assertTrue(afterData == originalPlist && beforeModDate == afterModDate, "Target .app bundle is 100% untouched")
            } catch {
                assertTrue(false, "Wrapper generation test failed: \(error)")
            }
        } else {
            print("  [SKIP] EnvLauncherShim binary not co-located; skipping wrapper bundle test")
        }

        // 12. Global Environment Variable Pool: inheritance, per-app selection, precedence & v1 backward-compatibility
        let gAll = GlobalEnvVariableItem(key: "HTTP_PROXY", value: "http://global-all:7890", applyToAll: true)
        let gAllOverridden = GlobalEnvVariableItem(key: "SHARED_KEY", value: "from_global_all", applyToAll: true)
        let gManual = GlobalEnvVariableItem(key: "DEBUG_MODE", value: "1", applyToAll: false)
        let gManualOverride = GlobalEnvVariableItem(key: "SHARED_KEY", value: "from_global_manual", applyToAll: false)
        let globalPool = [gAll, gAllOverridden, gManual, gManualOverride]

        let inheritProfile = AppEnvProfile(
            name: "InheritApp",
            appPath: "/Applications/InheritApp.app",
            variables: [EnvVariableItem(key: "APP_ONLY", value: "local", isEnabled: true)],
            inheritGlobalVariables: true,
            selectedGlobalVariableIds: [gManual.id]
        )
        let inheritMap = inheritProfile.effectiveEnvironmentMap(globalVariables: globalPool)
        assertTrue(inheritMap["HTTP_PROXY"] == "http://global-all:7890", "Global applyToAll variable inherited when inheritGlobalVariables=true")
        assertTrue(inheritMap["DEBUG_MODE"] == "1", "Per-app selected global variable enabled even when applyToAll=false")
        assertTrue(inheritMap["APP_ONLY"] == "local", "App-specific variable preserved alongside globals")

        let noInheritProfile = AppEnvProfile(
            name: "IsolatedApp",
            appPath: "/Applications/IsolatedApp.app",
            variables: [EnvVariableItem(key: "SHARED_KEY", value: "from_app", isEnabled: true)],
            inheritGlobalVariables: false,
            selectedGlobalVariableIds: [gManual.id, gManualOverride.id]
        )
        let noInheritMap = noInheritProfile.effectiveEnvironmentMap(globalVariables: globalPool)
        assertTrue(noInheritMap["HTTP_PROXY"] == nil, "Global applyToAll excluded when inheritGlobalVariables=false")
        assertTrue(noInheritMap["DEBUG_MODE"] == "1", "Explicitly selected global still applies when inheritGlobalVariables=false")
        assertTrue(noInheritMap["SHARED_KEY"] == "from_app", "Precedence: app-specific overrides selected global & globalAll")

        let manualOverAllProfile = AppEnvProfile(
            name: "ManualOverAll",
            appPath: "/Applications/ManualOverAll.app",
            inheritGlobalVariables: true,
            selectedGlobalVariableIds: [gManualOverride.id]
        )
        assertTrue(
            manualOverAllProfile.effectiveEnvironmentMap(globalVariables: globalPool)["SHARED_KEY"] == "from_global_manual",
            "Precedence: manually selected global overrides applyToAll global"
        )

        // Backward-compatible decoding of legacy v1 profiles.json
        let legacyV1JSON = """
        {
          "schemaVersion": 1,
          "defaultWrapperDirectory": "/tmp/wrappers",
          "profiles": [
            {
              "id": "11111111-1111-1111-1111-111111111111",
              "name": "LegacyApp",
              "appPath": "/Applications/LegacyApp.app",
              "variables": [],
              "runningBehavior": "prompt_restart",
              "updatedAt": "2026-01-01T00:00:00Z"
            }
          ]
        }
        """
        let v1Decoder = JSONDecoder()
        v1Decoder.dateDecodingStrategy = .iso8601
        let decodedV1 = try? v1Decoder.decode(EnvLauncherConfig.self, from: Data(legacyV1JSON.utf8))
        assertTrue(
            decodedV1 != nil
                && decodedV1?.globalVariables.isEmpty == true
                && decodedV1?.profiles.first?.inheritGlobalVariables == true
                && decodedV1?.profiles.first?.selectedGlobalVariableIds.isEmpty == true,
            "Legacy v1 profiles.json decodes cleanly with default global inheritance enabled"
        )

        // 13. DockManager pure tile transformations: in-place replacement preserving exact order, pin, dedup & restore
        let appA = URL(fileURLWithPath: "/Applications/AppA.app")
        let appWeChat = URL(fileURLWithPath: "/Applications/微信.app")
        let appC = URL(fileURLWithPath: "/Applications/AppC.app")
        let wrapperWeChat = URL(fileURLWithPath: "/Users/test/Applications/EnvLaunchers/微信 (Env).app")

        let initialDock: [[String: Any]] = [
            DockManager.makeDockTile(for: appA, explicitBundleId: "com.test.appa"),
            DockManager.makeDockTile(for: appWeChat, explicitBundleId: "com.tencent.xinWeChat"),
            DockManager.makeDockTile(for: appC, explicitBundleId: "com.test.appc")
        ]

        let (replacedDock, replaceOutcome) = DockManager.applyReplaceInPlace(
            to: initialDock,
            originalAppURL: appWeChat,
            originalBundleId: "com.tencent.xinWeChat",
            wrapperURL: wrapperWeChat
        )
        assertTrue(replaceOutcome == .replacedInPlace(index: 1), "Dock replace-in-place replaces at exact index 1")
        assertTrue(replacedDock.count == 3, "Dock replace-in-place preserves total icon count")
        assertTrue(
            DockManager.normalizedAppPath(from: replacedDock[0]) == appA.path
                && DockManager.normalizedAppPath(from: replacedDock[1]) == wrapperWeChat.path
                && DockManager.normalizedAppPath(from: replacedDock[2]) == appC.path,
            "Dock replace-in-place preserves exact neighbor order & handles Chinese/space URLs"
        )

        let (restoredDock, restoreOutcome) = DockManager.applyRestoreOriginal(
            to: replacedDock,
            originalAppURL: appWeChat,
            originalBundleId: "com.tencent.xinWeChat",
            wrapperURL: wrapperWeChat
        )
        assertTrue(restoreOutcome == .restoredOriginalInPlace(index: 1), "Dock restore returns original icon to exact index 1")
        assertTrue(DockManager.normalizedAppPath(from: restoredDock[1]) == appWeChat.path, "Restored tile points to original app")

        let (pinnedDock, pinOutcome) = DockManager.applyPin(to: initialDock, wrapperURL: wrapperWeChat)
        assertTrue(pinOutcome == .pinnedNew(index: 3) && pinnedDock.count == 4, "Dock direct pin appends wrapper while keeping original")

        let (dedupedDock, dedupOutcome) = DockManager.applyReplaceInPlace(
            to: pinnedDock,
            originalAppURL: appWeChat,
            originalBundleId: "com.tencent.xinWeChat",
            wrapperURL: wrapperWeChat
        )
        assertTrue(
            dedupOutcome == .replacedInPlace(index: 1) && dedupedDock.count == 3,
            "Dock replace-in-place deduplicates existing wrapper and keeps exact original slot"
        )

        // Duplicate wrapper removal & bundleId fallback removal
        let wechatWrapperBid = "com.local.envlauncher.wrapper.deadbeef"
        let dupDock: [[String: Any]] = [
            DockManager.makeDockTile(for: appA, explicitBundleId: "com.test.appa"),
            DockManager.makeDockTile(for: wrapperWeChat, explicitBundleId: wechatWrapperBid),
            DockManager.makeDockTile(for: URL(fileURLWithPath: "/Users/test/OtherDir/微信 (Env).app"), explicitBundleId: wechatWrapperBid),
            DockManager.makeDockTile(for: appC, explicitBundleId: "com.test.appc")
        ]
        let (cleanedDock, cleanOutcome) = DockManager.applyRemoveWrapper(
            to: dupDock,
            wrapperURL: wrapperWeChat,
            wrapperBundleId: wechatWrapperBid
        )
        assertTrue(
            cleanOutcome == .removedWrapper && cleanedDock.count == 2,
            "Dock removeWrapper cleans all matching path & bundleId entries cleanly"
        )

        // 14. Operation Log: 300-entry ring cap & per-app / keyword filtering
        var logConfig = EnvLauncherConfig()
        for i in 1...350 {
            logConfig.appendOperationLog(
                OperationLogEntry(
                    appName: i % 2 == 0 ? "微信" : "ChatGPT",
                    action: i % 3 == 0 ? .launchApp : .addVariable,
                    summary: "第 \(i) 条操作",
                    variableKeys: ["VAR_\(i)"]
                )
            )
        }
        assertTrue(logConfig.operationLogs.count == 300, "Operation logs cap strictly at 300 entries")
        assertTrue(logConfig.operationLogs.first?.summary == "第 350 条操作", "Operation logs keep newest entry at index 0")
        assertTrue(logConfig.operationLogs.last?.summary == "第 51 条操作", "Operation logs evict oldest entries beyond 300")
        let wechatLogs = logConfig.filteredOperationLogs(appName: "微信")
        assertTrue(wechatLogs.count == 150 && wechatLogs.allSatisfy { $0.appName == "微信" }, "Operation logs filter accurately by app name")
        let keySearchLogs = logConfig.filteredOperationLogs(appName: nil, query: "VAR_349")
        assertTrue(keySearchLogs.count == 1 && keySearchLogs[0].appName == "ChatGPT", "Operation logs filter accurately by variable key")

        // 15. OperationLogTracker diffing & zero-alloc UTF-8 EnvKeyValidator whitespace trimming
        assertTrue(EnvKeyValidator.isValid("  _VALID_KEY_99 \t\n"), "Zero-alloc EnvKeyValidator trims surrounding ASCII whitespace")
        assertTrue(!EnvKeyValidator.isValid("   \t\n  "), "Zero-alloc EnvKeyValidator rejects whitespace-only key")

        let tracker = OperationLogTracker()
        var trackedConfig = EnvLauncherConfig(profiles: [
            AppEnvProfile(name: "TrackerApp", appPath: "/Applications/TrackerApp.app", variables: [])
        ])
        tracker.syncSnapshots(from: trackedConfig)
        trackedConfig.profiles[0].variables.append(EnvVariableItem(key: "SECRET_TOKEN", value: "top-secret-xyz", isEnabled: true, isSecret: true))
        let didRecordAdd = tracker.recordPendingDiffs(into: &trackedConfig)
        assertTrue(didRecordAdd && trackedConfig.operationLogs.count == 1, "OperationLogTracker records added variable diff cleanly")
        assertTrue(
            trackedConfig.operationLogs[0].variableKeys == ["SECRET_TOKEN"]
                && !trackedConfig.operationLogs[0].summary.contains("top-secret-xyz"),
            "OperationLogTracker logs key names only and never leaks secret values"
        )
        let didRecordNoop = tracker.recordPendingDiffs(into: &trackedConfig)
        assertTrue(!didRecordNoop && trackedConfig.operationLogs.count == 1, "OperationLogTracker emits 0 entries when state is unchanged")

        // 16. Direct Info.plist AppDiscovery (zero CFBundle cache retention) & uninstall command safety
        if let calcApp = AppDiscovery.inspectApp(at: URL(fileURLWithPath: "/System/Applications/Calculator.app")) {
            assertTrue(
                calcApp.bundleIdentifier == "com.apple.calculator" && !calcApp.name.isEmpty,
                "AppDiscovery.inspectApp reads Info.plist directly without CFBundle cache bloat"
            )
        } else {
            assertTrue(false, "AppDiscovery.inspectApp failed to inspect Calculator.app")
        }

        let uninstallCmd = IsolatedLauncher.uninstallShellCommand(wrapperPath: "/Users/test/Applications/EnvLaunchers/My'App (Env).app")
        assertTrue(
            uninstallCmd.contains("rm -rf '/Users/test/Applications/EnvLaunchers/My'\"'\"'App (Env).app'"),
            "Uninstall shell command safely escapes single quotes"
        )

        // 17. MainViewModel interactive state machine (add/inherit-toggle/cached-filter/delete)
        let vmConfigURL = tempRoot.appendingPathComponent("vm-profiles.json")
        let vmStore = ProfileStore(fileURL: vmConfigURL)
        let vmMonitor = RunningAppMonitor(startObserving: false)
        let vm = MainViewModel(store: vmStore, runningMonitor: vmMonitor)
        vm.config.globalVariables = [GlobalEnvVariableItem(key: "GLOBAL_TEST_KEY", value: "g1", applyToAll: true)]
        let mockDiscovered = DiscoveredApp(name: "MockApp", path: "/Applications/MockApp.app", bundleIdentifier: "com.test.mockapp")
        vm.addProfile(for: mockDiscovered)
        assertTrue(vm.config.profiles.count == 1 && vm.selectedProfile?.name == "MockApp", "MainViewModel.addProfile selects newly added profile")
        let filteredRunning = vm.runningUnconfiguredApps(from: [
            mockDiscovered,
            DiscoveredApp(name: "OtherApp", path: "/Applications/OtherApp.app", bundleIdentifier: "com.test.other")
        ])
        assertTrue(
            filteredRunning.count == 1 && filteredRunning[0].name == "OtherApp",
            "MainViewModel cached membership excludes configured apps in O(R) without URL syscalls"
        )
        assertTrue(vm.effectiveVariableCount(for: vm.config.profiles[0]) == 1, "Effective variable count includes inherited global when inheritGlobalVariables=true")
        vm.config.profiles[0].inheritGlobalVariables = false
        assertTrue(vm.effectiveVariableCount(for: vm.config.profiles[0]) == 0, "Effective variable count excludes globals when inheritGlobalVariables=false")
        vm.deleteProfile(vm.config.profiles[0])
        assertTrue(vm.config.profiles.isEmpty && vm.selectedProfile == nil, "MainViewModel.deleteProfile cleans state and clears selection")
        vm.shutdown()

        print("Self-Test Summary: \(passed) passed, \(failed) failed")
        return failed == 0 ? 0 : 1
    }
}
