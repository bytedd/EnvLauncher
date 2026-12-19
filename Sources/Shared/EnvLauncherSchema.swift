import Foundation

/// Zero-allocation POSIX environment variable key validator (`[A-Za-z_][A-Za-z0-9_]*`).
/// Scans UTF-8 bytes directly without `CharacterSet` / `NSString` bridging.
/// Shared between EnvLauncher and EnvLauncherShim to guarantee identical rules.
enum EnvKeyValidator {
    @inline(__always)
    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0B || byte == 0x0C
    }

    @inline(__always)
    static func isValid(_ rawKey: String) -> Bool {
        let utf8 = rawKey.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex

        while start < end && isASCIIWhitespace(utf8[start]) {
            utf8.formIndex(after: &start)
        }
        while end > start {
            let prev = utf8.index(before: end)
            if isASCIIWhitespace(utf8[prev]) {
                end = prev
            } else {
                break
            }
        }
        guard start < end else { return false }

        var idx = start
        var isFirst = true
        while idx < end {
            let byte = utf8[idx]
            let isAlpha = (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 95
            if isFirst {
                if !isAlpha { return false }
                isFirst = false
            } else {
                let isDigit = (byte >= 48 && byte <= 57)
                if !isAlpha && !isDigit { return false }
            }
            utf8.formIndex(after: &idx)
        }
        return true
    }
}

/// Strategy when the target app is already running when launched with new environment variables.
/// macOS LaunchServices only injects OpenConfiguration.environment into newly spawned processes.
enum RunningAppBehavior: String, Codable, CaseIterable, Identifiable, Sendable {
    case promptRestart = "prompt_restart"
    case spawnNewInstance = "spawn_new_instance"
    case activateOnly = "activate_only"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .promptRestart:
            return "提示退出后重启（推荐）"
        case .spawnNewInstance:
            return "强制启动新实例（-n）"
        case .activateOnly:
            return "仅唤起已有进程（不更新变量）"
        }
    }

    var summary: String {
        switch self {
        case .promptRestart:
            return "若目标软件已在运行，先优雅退出再带新环境变量重新启动，确保变量生效。"
        case .spawnNewInstance:
            return "保留原进程，额外拉起一个独立新实例并注入环境变量（适合支持多开的软件）。"
        case .activateOnly:
            return "仅在软件未运行时注入环境变量；若已在运行则直接切到前台。"
        }
    }
}

/// Single environment variable key-value entry bound to a specific application profile.
struct EnvVariableItem: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var key: String
    var value: String
    var isEnabled: Bool
    var isSecret: Bool
    var note: String

    init(
        id: UUID = UUID(),
        key: String = "",
        value: String = "",
        isEnabled: Bool = true,
        isSecret: Bool = false,
        note: String = ""
    ) {
        self.id = id
        self.key = key
        self.value = value
        self.isEnabled = isEnabled
        self.isSecret = isSecret
        self.note = note
    }

    var trimmedKey: String {
        key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isValidKey(_ rawKey: String) -> Bool {
        EnvKeyValidator.isValid(rawKey)
    }

    var isKeyValid: Bool {
        EnvKeyValidator.isValid(key)
    }
}

/// Shared environment variable stored in the Global Environment Variable Pool.
/// Never written to macOS global launchctl; only injected into target apps that
/// either inherit global-active variables (`applyToAll`) or explicitly select it.
struct GlobalEnvVariableItem: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var key: String
    var value: String
    /// When true, applies to all profiles whose `inheritGlobalVariables` is enabled.
    var applyToAll: Bool
    var isSecret: Bool
    var note: String

    init(
        id: UUID = UUID(),
        key: String = "",
        value: String = "",
        applyToAll: Bool = false,
        isSecret: Bool = false,
        note: String = ""
    ) {
        self.id = id
        self.key = key
        self.value = value
        self.applyToAll = applyToAll
        self.isSecret = isSecret
        self.note = note
    }

    var trimmedKey: String {
        key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isKeyValid: Bool {
        EnvKeyValidator.isValid(key)
    }
}

/// Per-application isolated environment configuration (Scheme A: per-app isolation, zero bundle mutation).
struct AppEnvProfile: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var appPath: String
    var bundleIdentifier: String?
    var variables: [EnvVariableItem]
    var runningBehavior: RunningAppBehavior
    var wrapperPath: String?
    var updatedAt: Date
    /// Whether this app automatically inherits global variables marked `applyToAll`.
    var inheritGlobalVariables: Bool
    /// Specific global variable IDs explicitly enabled for this app (even if `applyToAll` is false).
    var selectedGlobalVariableIds: [UUID]

    enum CodingKeys: String, CodingKey {
        case id, name, appPath, bundleIdentifier, variables, runningBehavior, wrapperPath, updatedAt
        case inheritGlobalVariables, selectedGlobalVariableIds
    }

    init(
        id: UUID = UUID(),
        name: String,
        appPath: String,
        bundleIdentifier: String? = nil,
        variables: [EnvVariableItem] = [],
        runningBehavior: RunningAppBehavior = .promptRestart,
        wrapperPath: String? = nil,
        updatedAt: Date = Date(),
        inheritGlobalVariables: Bool = true,
        selectedGlobalVariableIds: [UUID] = []
    ) {
        self.id = id
        self.name = name
        self.appPath = appPath
        self.bundleIdentifier = bundleIdentifier
        self.variables = variables
        self.runningBehavior = runningBehavior
        self.wrapperPath = wrapperPath
        self.updatedAt = updatedAt
        self.inheritGlobalVariables = inheritGlobalVariables
        self.selectedGlobalVariableIds = selectedGlobalVariableIds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.appPath = try container.decode(String.self, forKey: .appPath)
        self.bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        self.variables = try container.decodeIfPresent([EnvVariableItem].self, forKey: .variables) ?? []
        self.runningBehavior = try container.decodeIfPresent(RunningAppBehavior.self, forKey: .runningBehavior) ?? .promptRestart
        self.wrapperPath = try container.decodeIfPresent(String.self, forKey: .wrapperPath)
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        self.inheritGlobalVariables = try container.decodeIfPresent(Bool.self, forKey: .inheritGlobalVariables) ?? true
        self.selectedGlobalVariableIds = try container.decodeIfPresent([UUID].self, forKey: .selectedGlobalVariableIds) ?? []
    }

    /// Enabled, valid app-specific environment variables in declaration order (later entries override earlier duplicates).
    func activeEnvironmentMap() -> [String: String] {
        var result: [String: String] = [:]
        result.reserveCapacity(variables.count)
        for item in variables where item.isEnabled && item.isKeyValid {
            result[item.trimmedKey] = item.value
        }
        return result
    }

    /// Resolves effective environment variables combining global pool + app-specific entries.
    /// Precedence (highest wins):
    /// 1. App-specific enabled variables (`profile.variables`)
    /// 2. Global variables explicitly selected for this app (`profile.selectedGlobalVariableIds`)
    /// 3. Global variables marked `applyToAll` (when `profile.inheritGlobalVariables` is true)
    func effectiveEnvironmentMap(globalVariables: [GlobalEnvVariableItem]) -> [String: String] {
        var result: [String: String] = [:]
        result.reserveCapacity(variables.count + globalVariables.count)

        if inheritGlobalVariables {
            for item in globalVariables where item.applyToAll && item.isKeyValid {
                result[item.trimmedKey] = item.value
            }
        }

        if !selectedGlobalVariableIds.isEmpty {
            let selectedSet = Set(selectedGlobalVariableIds)
            for item in globalVariables where selectedSet.contains(item.id) && item.isKeyValid {
                result[item.trimmedKey] = item.value
            }
        }

        for item in variables where item.isEnabled && item.isKeyValid {
            result[item.trimmedKey] = item.value
        }

        return result
    }

    /// Enabled variables (app-specific and active global) that have invalid POSIX key names.
    func invalidEnabledKeys(globalVariables: [GlobalEnvVariableItem] = []) -> [String] {
        var invalid: [String] = []
        let selectedSet = Set(selectedGlobalVariableIds)
        for item in globalVariables {
            let applies = (inheritGlobalVariables && item.applyToAll) || selectedSet.contains(item.id)
            let k = item.trimmedKey
            if applies && !k.isEmpty && !item.isKeyValid {
                invalid.append(k)
            }
        }
        for item in variables {
            let k = item.trimmedKey
            if item.isEnabled && !k.isEmpty && !item.isKeyValid {
                invalid.append(k)
            }
        }
        return invalid
    }

    var enabledVariableCount: Int {
        var count = 0
        for item in variables where item.isEnabled && item.isKeyValid {
            count += 1
        }
        return count
    }

    /// Counts distinct effective variable keys without allocating/copying variable values.
    func effectiveVariableCount(globalVariables: [GlobalEnvVariableItem]) -> Int {
        var keys = Set<String>()
        keys.reserveCapacity(variables.count + globalVariables.count)
        if inheritGlobalVariables {
            for item in globalVariables where item.applyToAll && item.isKeyValid {
                keys.insert(item.trimmedKey)
            }
        }
        if !selectedGlobalVariableIds.isEmpty {
            let selectedSet = Set(selectedGlobalVariableIds)
            for item in globalVariables where selectedSet.contains(item.id) && item.isKeyValid {
                keys.insert(item.trimmedKey)
            }
        }
        for item in variables where item.isEnabled && item.isKeyValid {
            keys.insert(item.trimmedKey)
        }
        return keys.count
    }
}

/// Categorized action type for the persistent operation audit log.
enum OperationLogAction: String, Codable, Equatable, Sendable {
    case addApp = "add_app"
    case removeApp = "remove_app"
    case addVariable = "add_variable"
    case updateVariable = "update_variable"
    case removeVariable = "remove_variable"
    case batchImport = "batch_import"
    case toggleGlobalVar = "toggle_global_var"
    case launchApp = "launch_app"
    case generateWrapper = "generate_wrapper"
    case dockAction = "dock_action"

    var displayName: String {
        switch self {
        case .addApp: return "添加应用"
        case .removeApp: return "移除应用"
        case .addVariable: return "新增变量"
        case .updateVariable: return "更新变量"
        case .removeVariable: return "删除变量"
        case .batchImport: return "批量导入"
        case .toggleGlobalVar: return "全局变量变更"
        case .launchApp: return "隔离启动"
        case .generateWrapper: return "启动副本"
        case .dockAction: return "程序坞变更"
        }
    }
}

/// Single timestamped entry in the persistent operation log (stores key names only, never secret values).
struct OperationLogEntry: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var timestamp: Date
    var appName: String
    var appPath: String?
    var action: OperationLogAction
    var summary: String
    var variableKeys: [String]

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        appName: String,
        appPath: String? = nil,
        action: OperationLogAction,
        summary: String,
        variableKeys: [String] = []
    ) {
        self.id = id
        self.timestamp = timestamp
        self.appName = appName
        self.appPath = appPath
        self.action = action
        self.summary = summary
        self.variableKeys = variableKeys
    }
}

/// Root persisted configuration file schema (backward-compatible with schemaVersion 1 & 2).
struct EnvLauncherConfig: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 2
    static let maxOperationLogCount = 300
    static let globalAppLogName = "全局环境变量"

    var schemaVersion: Int
    var defaultWrapperDirectory: String
    var globalVariables: [GlobalEnvVariableItem]
    var profiles: [AppEnvProfile]
    var operationLogs: [OperationLogEntry]

    enum CodingKeys: String, CodingKey {
        case schemaVersion, defaultWrapperDirectory, globalVariables, profiles, operationLogs
    }

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        defaultWrapperDirectory: String = EnvLauncherPaths.defaultWrapperDirectory.path,
        globalVariables: [GlobalEnvVariableItem] = [],
        profiles: [AppEnvProfile] = [],
        operationLogs: [OperationLogEntry] = []
    ) {
        self.schemaVersion = schemaVersion
        self.defaultWrapperDirectory = defaultWrapperDirectory
        self.globalVariables = globalVariables
        self.profiles = profiles
        self.operationLogs = Array(operationLogs.prefix(Self.maxOperationLogCount))
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.defaultWrapperDirectory = try container.decodeIfPresent(String.self, forKey: .defaultWrapperDirectory)
            ?? EnvLauncherPaths.defaultWrapperDirectory.path
        self.globalVariables = try container.decodeIfPresent([GlobalEnvVariableItem].self, forKey: .globalVariables) ?? []
        self.profiles = try container.decodeIfPresent([AppEnvProfile].self, forKey: .profiles) ?? []
        let decodedLogs = try container.decodeIfPresent([OperationLogEntry].self, forKey: .operationLogs) ?? []
        self.operationLogs = Array(decodedLogs.prefix(Self.maxOperationLogCount))
    }

    mutating func appendOperationLog(_ entry: OperationLogEntry) {
        operationLogs.insert(entry, at: 0)
        if operationLogs.count > Self.maxOperationLogCount {
            operationLogs.removeLast(operationLogs.count - Self.maxOperationLogCount)
        }
    }

    func filteredOperationLogs(appName: String? = nil, query: String = "") -> [OperationLogEntry] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return operationLogs.filter { entry in
            if let appName, !appName.isEmpty, entry.appName != appName {
                return false
            }
            if !trimmedQuery.isEmpty {
                let matchesSummary = entry.summary.localizedCaseInsensitiveContains(trimmedQuery)
                let matchesApp = entry.appName.localizedCaseInsensitiveContains(trimmedQuery)
                let matchesKeys = entry.variableKeys.contains { $0.localizedCaseInsensitiveContains(trimmedQuery) }
                return matchesSummary || matchesApp || matchesKeys
            }
            return true
        }
    }

    func effectiveEnvironmentMap(for profile: AppEnvProfile) -> [String: String] {
        profile.effectiveEnvironmentMap(globalVariables: globalVariables)
    }

    func effectiveVariableCount(for profile: AppEnvProfile) -> Int {
        profile.effectiveVariableCount(globalVariables: globalVariables)
    }
}

/// Embedded configuration inside each generated standalone wrapper `.app`.
struct WrapperLauncherPayload: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var profileId: UUID
    var profileName: String
    var targetAppPath: String
    var targetBundleIdentifier: String?
    var fallbackVariables: [String: String]
    var runningBehavior: RunningAppBehavior
    var centralConfigPath: String

    init(
        schemaVersion: Int = 1,
        profileId: UUID,
        profileName: String,
        targetAppPath: String,
        targetBundleIdentifier: String?,
        fallbackVariables: [String: String],
        runningBehavior: RunningAppBehavior,
        centralConfigPath: String
    ) {
        self.schemaVersion = schemaVersion
        self.profileId = profileId
        self.profileName = profileName
        self.targetAppPath = targetAppPath
        self.targetBundleIdentifier = targetBundleIdentifier
        self.fallbackVariables = fallbackVariables
        self.runningBehavior = runningBehavior
        self.centralConfigPath = centralConfigPath
    }
}

/// Discovered macOS application descriptor.
struct DiscoveredApp: Identifiable, Hashable, Sendable {
    var id: String { path }
    var name: String
    var path: String
    var bundleIdentifier: String?
}

/// Canonical user-scoped paths (never touches system directories or target app bundles).
enum EnvLauncherPaths {
    static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("EnvLauncher", isDirectory: true)
    }

    static var configFileURL: URL {
        appSupportDirectory.appendingPathComponent("profiles.json")
    }

    static var defaultWrapperDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("EnvLaunchers", isDirectory: true)
    }
}

/// Parser for `.env` / `export KEY=VALUE` batch paste blocks.
enum EnvBatchParser {
    struct ParsedEntry: Equatable, Sendable {
        let key: String
        let value: String
    }

    static func parse(_ rawText: String) -> [ParsedEntry] {
        var results: [ParsedEntry] = []
        rawText.enumerateLines { rawLine, _ in
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { return }
            if line.hasPrefix("export ") {
                line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            }
            guard let eqIdx = line.firstIndex(of: "=") else { return }
            let key = String(line[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            if (value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2)
                || (value.hasPrefix("'") && value.hasSuffix("'") && value.count >= 2) {
                value = String(value.dropFirst().dropLast())
            }
            guard EnvKeyValidator.isValid(key) else { return }
            results.append(ParsedEntry(key: key, value: value))
        }
        return results
    }
}
