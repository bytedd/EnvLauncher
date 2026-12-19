import AppKit
import Foundation

if let cliExitCode = CLIRouter.handleIfNeeded(arguments: Array(CommandLine.arguments.dropFirst())) {
    exit(cliExitCode)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
