import Foundation

/// Composition root assembling infrastructure services and coordinating clean shutdown.
@MainActor
final class AppContainer {
    let store: ProfileStore
    let iconCache: AppIconCache
    let runningMonitor: RunningAppMonitor
    let viewModel: MainViewModel

    init(
        store: ProfileStore = ProfileStore(),
        iconCache: AppIconCache = .shared,
        startWorkspaceObservers: Bool = true
    ) {
        self.store = store
        self.iconCache = iconCache
        let monitor = RunningAppMonitor(startObserving: startWorkspaceObservers)
        self.runningMonitor = monitor
        self.viewModel = MainViewModel(
            store: store,
            iconCache: iconCache,
            runningMonitor: monitor
        )
    }

    /// Flushes all pending operation logs and debounced disk writes, and detaches system observers cleanly.
    func shutdown() {
        viewModel.shutdown()
        runningMonitor.stop()
        store.flushPendingSaves()
    }
}
