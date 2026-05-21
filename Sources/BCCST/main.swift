import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory) // menu bar app — no dock icon, no main window

    let delegate = AppDelegate()
    app.delegate = delegate

    app.run()
}
