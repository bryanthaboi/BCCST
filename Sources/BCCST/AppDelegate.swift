import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusItem: NSStatusItem!
    private var menu: NSMenu = NSMenu()
    private var config: BCCSTConfig = BCCSTConfig()
    private var statuses: [String: ServiceStatus] = [:]
    private var pollTask: Task<Void, Never>?
    private var configWatcher: DispatchSourceFileSystemObject?
    private let checker = HealthChecker()
    private let notifier = Notifier()
    private let configURL: URL = ConfigLocator.resolve()
    private var lastCheck: Date?

    func applicationDidFinishLaunching(_ notification: Notification) {
        ensureConfigExists()
        loadConfig()
        setupStatusItem()
        rebuildMenu()
        startPolling()
        watchConfig()
    }

    func applicationWillTerminate(_ notification: Notification) {
        pollTask?.cancel()
        configWatcher?.cancel()
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.title = config.menuBarTitle
            button.toolTip = "BCCST — Bois Club Custom Services Tracker"
        }
        statusItem.menu = menu
    }

    private func ensureConfigExists() {
        let fm = FileManager.default
        if fm.fileExists(atPath: configURL.path) { return }
        try? fm.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let seed = ConfigLocator.seedSource(), let data = try? Data(contentsOf: seed) {
            try? data.write(to: configURL)
            return
        }
        let stub = BCCSTConfig()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(stub) {
            try? data.write(to: configURL)
        }
    }

    private func loadConfig() {
        do {
            let data = try Data(contentsOf: configURL)
            let decoder = JSONDecoder()
            self.config = try decoder.decode(BCCSTConfig.self, from: data)
        } catch {
            fputs("[BCCST] Failed to load config at \(configURL.path): \(error)\n", stderr)
            if self.config.services.isEmpty {
                self.config = BCCSTConfig()
            }
        }
    }

    private func rebuildMenu() {
        let m = NSMenu()
        m.autoenablesItems = false

        let header = NSMenuItem(title: "Bois Club Custom Services", action: nil, keyEquivalent: "")
        header.isEnabled = false
        m.addItem(header)

        let summary = overallSummary()
        let summaryItem = NSMenuItem(title: summary.text, action: nil, keyEquivalent: "")
        summaryItem.isEnabled = false
        m.addItem(summaryItem)

        m.addItem(.separator())

        if config.services.isEmpty {
            let empty = NSMenuItem(title: "(no services configured — edit config.json)", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            m.addItem(empty)
        } else {
            for service in config.services {
                m.addItem(serviceItem(service: service, status: statuses[service.id]))
            }
        }

        m.addItem(.separator())

        let lastText: String
        if let lastCheck = lastCheck {
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss"
            lastText = "Last check: \(f.string(from: lastCheck))"
        } else {
            lastText = "Last check: (pending)"
        }
        let lastItem = NSMenuItem(title: lastText, action: nil, keyEquivalent: "")
        lastItem.isEnabled = false
        m.addItem(lastItem)

        let refresh = NSMenuItem(title: "Refresh now", action: #selector(refreshNow), keyEquivalent: "r")
        refresh.target = self
        m.addItem(refresh)

        let reload = NSMenuItem(title: "Reload config", action: #selector(reloadConfig), keyEquivalent: "l")
        reload.target = self
        m.addItem(reload)

        let edit = NSMenuItem(title: "Edit config.json…", action: #selector(editConfig), keyEquivalent: ",")
        edit.target = self
        m.addItem(edit)

        let revealConfig = NSMenuItem(title: "Reveal config in Finder", action: #selector(revealConfig), keyEquivalent: "")
        revealConfig.target = self
        m.addItem(revealConfig)

        if config.notifications?.pushcutUrl != nil {
            let test = NSMenuItem(title: "Send test Pushcut notification", action: #selector(sendTestNotification), keyEquivalent: "")
            test.target = self
            m.addItem(test)
        }

        m.addItem(.separator())
        let quit = NSMenuItem(title: "Quit BCCST", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        m.addItem(quit)

        self.menu = m
        statusItem?.menu = m
        applyBarTitle(summary: summary)
    }

    private struct Summary {
        let dot: String
        let text: String
    }

    private func overallSummary() -> Summary {
        let total = config.services.count
        if total == 0 {
            return Summary(dot: "⚪️", text: "No services configured")
        }
        let states = config.services.map { statuses[$0.id]?.state ?? .unknown }
        let healthy = states.filter { $0 == .healthy || $0 == .running }.count
        let bad = states.contains(where: { $0 == .down || $0 == .failed })
        let degraded = states.contains(where: { $0 == .degraded })
        let dot: String
        if bad { dot = "🔴" }
        else if degraded { dot = "🟠" }
        else if healthy == total { dot = "🟢" }
        else { dot = "⚪️" }
        return Summary(dot: dot, text: "\(healthy)/\(total) healthy")
    }

    private func applyBarTitle(summary: Summary) {
        guard let button = statusItem?.button else { return }
        if config.showOverallDot {
            button.title = "\(summary.dot) \(config.menuBarTitle)"
        } else {
            button.title = config.menuBarTitle
        }
    }

    private func serviceItem(service: ServiceConfig, status: ServiceStatus?) -> NSMenuItem {
        let state = status?.state ?? .unknown
        var parts: [String] = [state.dot]
        if let emoji = service.emoji, !emoji.isEmpty { parts.append(emoji) }
        parts.append(service.name)
        if let port = service.port {
            parts.append(":\(port)")
        }
        let item = NSMenuItem(title: parts.joined(separator: " "), action: nil, keyEquivalent: "")
        item.submenu = serviceSubmenu(service: service, status: status)
        return item
    }

    private func serviceSubmenu(service: ServiceConfig, status: ServiceStatus?) -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false

        let state = status?.state ?? .unknown
        let stateItem = NSMenuItem(title: "State: \(state.label)", action: nil, keyEquivalent: "")
        stateItem.isEnabled = false
        sub.addItem(stateItem)

        if let pid = status?.pid {
            let txt = pid > 0 ? "PID: \(pid)" : "PID: —"
            let it = NSMenuItem(title: txt, action: nil, keyEquivalent: "")
            it.isEnabled = false
            sub.addItem(it)
        }
        if let exit = status?.lastExitCode {
            let it = NSMenuItem(title: "Last exit: \(exit)", action: nil, keyEquivalent: "")
            it.isEnabled = false
            sub.addItem(it)
        }
        if let method = status?.resolvedMethod {
            let it = NSMenuItem(title: "Probe: \(method.rawValue)", action: nil, keyEquivalent: "")
            it.isEnabled = false
            sub.addItem(it)
        }
        if let ms = status?.lastPingMs {
            let it = NSMenuItem(title: "Ping: \(ms) ms", action: nil, keyEquivalent: "")
            it.isEnabled = false
            sub.addItem(it)
        }
        if let err = status?.lastError {
            let it = NSMenuItem(title: "Error: \(err)", action: nil, keyEquivalent: "")
            it.isEnabled = false
            sub.addItem(it)
        }

        sub.addItem(.separator())

        if let label = service.launchdLabel {
            let it = NSMenuItem(title: "launchd: \(label)", action: nil, keyEquivalent: "")
            it.isEnabled = false
            sub.addItem(it)
        }
        if let port = service.port {
            let host = service.host ?? "127.0.0.1"
            let it = NSMenuItem(title: "endpoint: \(host):\(port)", action: nil, keyEquivalent: "")
            it.isEnabled = false
            sub.addItem(it)
        }
        if let url = service.healthCheck?.url {
            let it = NSMenuItem(title: "health url: \(url)", action: nil, keyEquivalent: "")
            it.isEnabled = false
            sub.addItem(it)
        }
        if let desc = service.description {
            let it = NSMenuItem(title: desc, action: nil, keyEquivalent: "")
            it.isEnabled = false
            sub.addItem(it)
        }

        sub.addItem(.separator())

        if let label = service.launchdLabel {
            let restart = NSMenuItem(title: "Restart (launchctl kickstart -k)", action: #selector(performAction(_:)), keyEquivalent: "")
            restart.target = self
            restart.representedObject = ServiceAction(label: label, kind: .restart)
            sub.addItem(restart)

            let stop = NSMenuItem(title: "Stop", action: #selector(performAction(_:)), keyEquivalent: "")
            stop.target = self
            stop.representedObject = ServiceAction(label: label, kind: .stop)
            sub.addItem(stop)

            let start = NSMenuItem(title: "Start", action: #selector(performAction(_:)), keyEquivalent: "")
            start.target = self
            start.representedObject = ServiceAction(label: label, kind: .start)
            sub.addItem(start)
        }

        if let port = service.port {
            let host = service.host ?? "127.0.0.1"
            let it = NSMenuItem(title: "Open http://\(host):\(port)", action: #selector(openURL(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = "http://\(host):\(port)"
            sub.addItem(it)
        }

        if let wd = service.workingDirectory {
            let it = NSMenuItem(title: "Reveal working dir", action: #selector(revealPath(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = wd
            sub.addItem(it)
        }
        if let configs = service.configFiles {
            for cfg in configs {
                let it = NSMenuItem(title: "Open: \((cfg as NSString).lastPathComponent)", action: #selector(openPath(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = cfg
                sub.addItem(it)
            }
        }
        if let logs = service.logPaths {
            for log in logs {
                let it = NSMenuItem(title: "Tail log: \((log as NSString).lastPathComponent)", action: #selector(tailLog(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = log
                sub.addItem(it)
            }
        }

        return sub
    }

    private func startPolling() {
        pollTask?.cancel()
        let interval = max(2, config.pollIntervalSeconds)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollOnce()
                try? await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
            }
        }
    }

    private func pollOnce() async {
        let services = self.config.services
        let notifyCfg = self.config.notifications
        let recoveryEnabled = notifyCfg?.notifyOnRecovery ?? false

        // Snapshot previous states so we can detect transitions even after we mutate `statuses`.
        var previousStates: [String: ServiceState] = [:]
        for service in services {
            if let prev = self.statuses[service.id] {
                previousStates[service.id] = prev.state
            }
        }

        var freshStatuses: [String: ServiceStatus] = [:]
        await withTaskGroup(of: ServiceStatus.self) { group in
            for service in services {
                let c = checker
                group.addTask {
                    await c.check(service)
                }
            }
            for await status in group {
                freshStatuses[status.service.id] = status
                self.statuses[status.service.id] = status
            }
        }

        // Fire notifications for state transitions.
        for service in services {
            guard let newStatus = freshStatuses[service.id] else { continue }
            let kind = TransitionClassifier.classify(
                previousState: previousStates[service.id],
                newState: newStatus.state,
                recoveryEnabled: recoveryEnabled
            )
            if let kind = kind {
                let n = notifier
                let cfg = notifyCfg
                Task.detached {
                    await n.notify(kind: kind, service: service, status: newStatus, config: cfg)
                }
            }
        }

        self.lastCheck = Date()
        self.rebuildMenu()
    }

    @objc private func refreshNow() {
        Task { await self.pollOnce() }
    }

    @objc private func reloadConfig() {
        loadConfig()
        startPolling()
        Task { await self.pollOnce() }
    }

    @objc private func editConfig() {
        NSWorkspace.shared.open(configURL)
    }

    @objc private func revealConfig() {
        NSWorkspace.shared.activateFileViewerSelecting([configURL])
    }

    @objc private func openURL(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? String, let url = URL(string: s) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openPath(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? String else { return }
        let url = URL(fileURLWithPath: (s as NSString).expandingTildeInPath)
        NSWorkspace.shared.open(url)
    }

    @objc private func revealPath(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? String else { return }
        let url = URL(fileURLWithPath: (s as NSString).expandingTildeInPath)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func tailLog(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? String else { return }
        let expanded = (s as NSString).expandingTildeInPath
        let escaped = expanded.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let src = """
        tell application "Terminal"
            activate
            do script "tail -F \"\(escaped)\""
        end tell
        """
        if let script = NSAppleScript(source: src) {
            var err: NSDictionary?
            script.executeAndReturnError(&err)
        }
    }

    @objc private func performAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? ServiceAction else { return }
        Task { [weak self] in
            await action.perform()
            await self?.pollOnce()
        }
    }

    @objc private func sendTestNotification() {
        let cfg = self.config.notifications
        let n = self.notifier
        Task.detached {
            let ok = await n.notify(kind: .test, service: nil, status: nil, config: cfg)
            if !ok {
                await MainActor.run {
                    let alert = NSAlert()
                    alert.messageText = "BCCST"
                    alert.informativeText = "Pushcut notification not sent — check that notifications.enabled is true and notifications.pushcutUrl is set in config.json."
                    alert.runModal()
                }
            }
        }
    }

    private func watchConfig() {
        configWatcher?.cancel()
        let fd = open(configURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .extend, .attrib],
            queue: .main
        )
        src.setEventHandler { [weak self] in
            self?.reloadConfig()
            self?.watchConfig()
        }
        src.setCancelHandler {
            close(fd)
        }
        src.resume()
        configWatcher = src
    }
}

struct ServiceAction: Sendable {
    enum Kind: Sendable { case restart, stop, start }
    let label: String
    let kind: Kind

    func perform() async {
        let uid = getuid()
        let domain = "gui/\(uid)/\(label)"
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        switch kind {
        case .restart: task.arguments = ["kickstart", "-k", domain]
        case .stop:    task.arguments = ["kill", "SIGTERM", domain]
        case .start:   task.arguments = ["kickstart", domain]
        }
        task.standardOutput = Pipe()
        task.standardError = Pipe()
        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            fputs("[BCCST] action failed: \(error)\n", stderr)
        }
    }
}
