import Foundation

/// Thread-safe, atomic JSON persistence store with strict 0700/0600 permissions,
/// debounced asynchronous background writes (eliminating main-thread disk I/O on keystrokes),
/// and synchronous `flushPendingSaves()` for zero data loss on launch or app termination.
final class ProfileStore: @unchecked Sendable {
    private let fileURL: URL
    private let ioQueue: DispatchQueue
    private let stateLock = NSLock()
    private var pendingConfig: EnvLauncherConfig?
    private var pendingWorkItem: DispatchWorkItem?
    private var completedWriteCount: Int = 0
    // Owned exclusively by `ioQueue` so ISO-8601 formatters & codec state are reused across writes.
    private let jsonEncoder: JSONEncoder
    private let jsonDecoder: JSONDecoder

    init(fileURL: URL = EnvLauncherPaths.configFileURL) {
        self.fileURL = fileURL
        self.ioQueue = DispatchQueue(label: "com.local.envlauncher.profilestore.io", qos: .utility)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.jsonEncoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.jsonDecoder = decoder
    }

    var storagePath: String {
        fileURL.path
    }

    var writeCount: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return completedWriteCount
    }

    func load() -> EnvLauncherConfig {
        // If an in-memory debounced write is queued, return it directly for read-your-writes consistency.
        stateLock.lock()
        if let pending = pendingConfig {
            stateLock.unlock()
            return pending
        }
        stateLock.unlock()

        return ioQueue.sync {
            readFromDiskLocked()
        }
    }

    /// Coalesces rapid edits (e.g., typing in TextFields) into a single background atomic write.
    func scheduleSave(_ config: EnvLauncherConfig, debounceInterval: TimeInterval = 0.25, onError: (@Sendable (Error) -> Void)? = nil) {
        stateLock.lock()
        pendingConfig = config
        pendingWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            guard let snapshot = self.pendingConfig else {
                self.stateLock.unlock()
                return
            }
            self.pendingConfig = nil
            self.pendingWorkItem = nil
            self.stateLock.unlock()

            do {
                try self.writeToDiskLocked(snapshot)
            } catch {
                onError?(error)
            }
        }
        pendingWorkItem = workItem
        stateLock.unlock()

        ioQueue.asyncAfter(deadline: .now() + debounceInterval, execute: workItem)
    }

    /// Immediate synchronous atomic write (used for CLI, tests, or explicit persistence).
    func save(_ config: EnvLauncherConfig) throws {
        stateLock.lock()
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        pendingConfig = nil
        stateLock.unlock()

        try ioQueue.sync {
            try writeToDiskLocked(config)
        }
    }

    /// Synchronously drains any queued debounced write before launch, wrapper generation, or app exit.
    func flushPendingSaves() {
        stateLock.lock()
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        let snapshot = pendingConfig
        pendingConfig = nil
        stateLock.unlock()

        guard let snapshot else { return }
        ioQueue.sync {
            try? writeToDiskLocked(snapshot)
        }
    }

    // MARK: - Serialized Disk I/O (must execute on ioQueue)

    private func readFromDiskLocked() -> EnvLauncherConfig {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return EnvLauncherConfig()
        }
        do {
            let data = try Data(contentsOf: fileURL)
            return try jsonDecoder.decode(EnvLauncherConfig.self, from: data)
        } catch {
            let backupURL = fileURL.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6))")
            try? FileManager.default.copyItem(at: fileURL, to: backupURL)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
            return EnvLauncherConfig()
        }
    }

    private func writeToDiskLocked(_ config: EnvLauncherConfig) throws {
        let dir = fileURL.deletingLastPathComponent()
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }

        let data = try jsonEncoder.encode(config)

        let tempURL = dir.appendingPathComponent(".profiles.\(UUID().uuidString).tmp")
        defer {
            if fm.fileExists(atPath: tempURL.path) {
                try? fm.removeItem(at: tempURL)
            }
        }
        fm.createFile(atPath: tempURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try data.write(to: tempURL, options: [])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)

        if fm.fileExists(atPath: fileURL.path) {
            _ = try fm.replaceItemAt(fileURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: fileURL)
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)

        stateLock.lock()
        completedWriteCount += 1
        stateLock.unlock()
    }
}
