import Foundation

/// High-cohesion domain service tracking variable/inheritance snapshot diffs and coalescing
/// rapid inline edits into concise, secret-safe `OperationLogEntry` audit records.
@MainActor
final class OperationLogTracker {
    private struct LoggedVarState: Equatable {
        let value: String
        let flag: Bool
    }

    private var lastLoggedProfileVars: [UUID: [String: LoggedVarState]] = [:]
    private var lastLoggedGlobalVars: [String: LoggedVarState] = [:]
    private var lastLoggedInheritFlag: [UUID: Bool] = [:]
    private var diffLogWorkItem: DispatchWorkItem?

    /// Captures the current config state as the baseline snapshot without emitting log entries.
    func syncSnapshots(from config: EnvLauncherConfig) {
        var profileMap: [UUID: [String: LoggedVarState]] = [:]
        var inheritMap: [UUID: Bool] = [:]
        profileMap.reserveCapacity(config.profiles.count)
        inheritMap.reserveCapacity(config.profiles.count)

        for p in config.profiles {
            var vars: [String: LoggedVarState] = [:]
            vars.reserveCapacity(p.variables.count)
            for v in p.variables where v.isKeyValid {
                vars[v.trimmedKey] = LoggedVarState(value: v.value, flag: v.isEnabled)
            }
            profileMap[p.id] = vars
            inheritMap[p.id] = p.inheritGlobalVariables
        }

        var globalMap: [String: LoggedVarState] = [:]
        globalMap.reserveCapacity(config.globalVariables.count)
        for g in config.globalVariables where g.isKeyValid {
            globalMap[g.trimmedKey] = LoggedVarState(value: g.value, flag: g.applyToAll)
        }

        lastLoggedProfileVars = profileMap
        lastLoggedGlobalVars = globalMap
        lastLoggedInheritFlag = inheritMap
    }

    /// Coalesces rapid keystrokes into a single diff pass after `delay` seconds.
    func scheduleDiff(delay: TimeInterval = 1.2, perform: @escaping () -> Void) {
        diffLogWorkItem?.cancel()
        let work = DispatchWorkItem {
            perform()
        }
        diffLogWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func cancelPending() {
        diffLogWorkItem?.cancel()
        diffLogWorkItem = nil
    }

    /// Computes and appends concise audit entries for any variable or global-inheritance changes
    /// since the last baseline snapshot. Returns `true` if one or more entries were appended.
    @discardableResult
    func recordPendingDiffs(into config: inout EnvLauncherConfig) -> Bool {
        cancelPending()
        var changed = false

        // 1. Per-profile variable & inheritance diffs
        for p in config.profiles {
            if let oldInherit = lastLoggedInheritFlag[p.id], oldInherit != p.inheritGlobalVariables {
                config.appendOperationLog(
                    OperationLogEntry(
                        appName: p.name,
                        appPath: p.appPath,
                        action: .toggleGlobalVar,
                        summary: p.inheritGlobalVariables ? "开启继承全局统一生效变量" : "关闭继承全局统一生效变量"
                    )
                )
                changed = true
            }

            let oldVars = lastLoggedProfileVars[p.id] ?? [:]
            var newVars: [String: LoggedVarState] = [:]
            newVars.reserveCapacity(p.variables.count)
            for v in p.variables where v.isKeyValid {
                newVars[v.trimmedKey] = LoggedVarState(value: v.value, flag: v.isEnabled)
            }

            let addedKeys = newVars.keys.filter { oldVars[$0] == nil }.sorted()
            let removedKeys = oldVars.keys.filter { newVars[$0] == nil }.sorted()
            let updatedKeys = newVars.keys.filter { k in
                guard let old = oldVars[k], let cur = newVars[k] else { return false }
                return old != cur
            }.sorted()

            if !addedKeys.isEmpty {
                let effectiveCount = config.effectiveVariableCount(for: p)
                config.appendOperationLog(
                    OperationLogEntry(
                        appName: p.name,
                        appPath: p.appPath,
                        action: .addVariable,
                        summary: "新增 \(addedKeys.count) 个专属环境变量（当前共 \(effectiveCount) 项生效）",
                        variableKeys: addedKeys
                    )
                )
                changed = true
            }
            if !updatedKeys.isEmpty {
                config.appendOperationLog(
                    OperationLogEntry(
                        appName: p.name,
                        appPath: p.appPath,
                        action: .updateVariable,
                        summary: "更新或切换了 \(updatedKeys.count) 个专属环境变量",
                        variableKeys: updatedKeys
                    )
                )
                changed = true
            }
            if !removedKeys.isEmpty {
                config.appendOperationLog(
                    OperationLogEntry(
                        appName: p.name,
                        appPath: p.appPath,
                        action: .removeVariable,
                        summary: "移除 \(removedKeys.count) 个专属环境变量",
                        variableKeys: removedKeys
                    )
                )
                changed = true
            }
        }

        // 2. Global variable pool diffs
        var newGlobals: [String: LoggedVarState] = [:]
        newGlobals.reserveCapacity(config.globalVariables.count)
        var applyToAllCount = 0
        for g in config.globalVariables where g.isKeyValid {
            newGlobals[g.trimmedKey] = LoggedVarState(value: g.value, flag: g.applyToAll)
            if g.applyToAll { applyToAllCount += 1 }
        }

        let addedGlobals = newGlobals.keys.filter { lastLoggedGlobalVars[$0] == nil }.sorted()
        let removedGlobals = lastLoggedGlobalVars.keys.filter { newGlobals[$0] == nil }.sorted()
        let updatedGlobals = newGlobals.keys.filter { k in
            guard let old = lastLoggedGlobalVars[k], let cur = newGlobals[k] else { return false }
            return old != cur
        }.sorted()

        if !addedGlobals.isEmpty {
            config.appendOperationLog(
                OperationLogEntry(
                    appName: EnvLauncherConfig.globalAppLogName,
                    action: .addVariable,
                    summary: "新增 \(addedGlobals.count) 个全局环境变量",
                    variableKeys: addedGlobals
                )
            )
            changed = true
        }
        if !updatedGlobals.isEmpty {
            config.appendOperationLog(
                OperationLogEntry(
                    appName: EnvLauncherConfig.globalAppLogName,
                    action: .updateVariable,
                    summary: "更新或切换了 \(updatedGlobals.count) 个全局环境变量（全局生效 \(applyToAllCount) 项）",
                    variableKeys: updatedGlobals
                )
            )
            changed = true
        }
        if !removedGlobals.isEmpty {
            config.appendOperationLog(
                OperationLogEntry(
                    appName: EnvLauncherConfig.globalAppLogName,
                    action: .removeVariable,
                    summary: "移除 \(removedGlobals.count) 个全局环境变量",
                    variableKeys: removedGlobals
                )
            )
            changed = true
        }

        syncSnapshots(from: config)
        return changed
    }
}
