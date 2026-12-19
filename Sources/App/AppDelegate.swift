import AppKit
import SwiftUI

/// macOS application lifecycle coordinator managing the primary window,
/// standard menu bar shortcuts, traffic-light midline alignment, and input focus resignation.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private let container = AppContainer()
    private var mouseDownMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        installFocusResignMonitor()

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "EnvLauncher"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.minSize = NSSize(width: 860, height: 560)

        // Measure the exact vertical center of the native macOS traffic light buttons so
        // the app title, sidebar toggle, and Operation Log button share the exact same horizontal midline.
        let trafficLightMidYFromTop: CGFloat
        if let closeBtn = win.standardWindowButton(.closeButton),
           let superview = closeBtn.superview {
            let rectInWindow = superview.convert(closeBtn.frame, to: nil)
            trafficLightMidYFromTop = win.frame.height - rectInWindow.midY
        } else {
            trafficLightMidYFromTop = 16
        }
        let exactToolbarHeight = max(32, round(trafficLightMidYFromTop * 2))

        let contentView = ContentView(
            viewModel: container.viewModel,
            runningMonitor: container.runningMonitor,
            toolbarHeight: exactToolbarHeight
        )
        let hostingController = NSHostingController(rootView: contentView)

        win.contentViewController = hostingController
        win.center()
        win.delegate = self
        win.makeKeyAndOrderFront(nil)
        self.window = win

        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        container.runningMonitor.refreshSnapshot()
        container.viewModel.refreshDiskStatusCache()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let monitor = mouseDownMonitor {
            NSEvent.removeMonitor(monitor)
            mouseDownMonitor = nil
        }
        container.shutdown()
    }

    /// Installs a lightweight local mouse monitor so clicking outside editable text inputs
    /// cleanly resigns first responder and clears the macOS focus ring.
    private func installFocusResignMonitor() {
        mouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard let win = event.window else { return event }
            let isEditingText = (win.firstResponder is NSTextView) || (win.firstResponder is NSTextField)
            guard isEditingText else { return event }

            let rootView = win.contentView?.superview ?? win.contentView
            let hitView = rootView?.hitTest(event.locationInWindow)
            if !Self.isInsideEditableTextInput(hitView) {
                win.makeFirstResponder(nil)
            }
            return event
        }
    }

    private static func isInsideEditableTextInput(_ view: NSView?) -> Bool {
        var current = view
        while let v = current {
            if let tv = v as? NSTextView, tv.isEditable {
                return true
            }
            if let tf = v as? NSTextField, tf.isEditable {
                return true
            }
            current = v.superview
        }
        return false
    }

    /// Builds standard macOS App, Edit, and Window menus so ⌘C/⌘V/⌘X/⌘A/⌘Z/⌘W/⌘Q work natively.
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "隐藏 EnvLauncher", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(
            withTitle: "隐藏其他",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 EnvLauncher", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }
}
