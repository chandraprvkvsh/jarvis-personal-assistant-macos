import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)     // menu bar agent: no Dock icon
    let controller = AppController(args: Array(CommandLine.arguments.dropFirst()))
    app.delegate = controller
    withExtendedLifetime(controller) { app.run() }
}
