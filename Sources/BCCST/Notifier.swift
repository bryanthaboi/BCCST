import Foundation

enum NotifyKind: Sendable {
    case down
    case recovery
    case test
}

actor Notifier {
    private var lastSentAt: [String: Date] = [:]

    /// Returns true if the notification was attempted (passed gating).
    @discardableResult
    func notify(
        kind: NotifyKind,
        service: ServiceConfig?,
        status: ServiceStatus?,
        config: NotificationConfig?
    ) async -> Bool {
        guard let cfg = config, cfg.enabled == true else { return false }
        guard let urlStr = cfg.pushcutUrl, let url = URL(string: urlStr) else { return false }

        // Throttle (skipped for test sends).
        if kind != .test, let service = service {
            let min = TimeInterval(cfg.minSecondsBetween ?? 60)
            if let last = lastSentAt[service.id], Date().timeIntervalSince(last) < min {
                return false
            }
        }

        let (title, text) = renderMessage(kind: kind, service: service, status: status, config: cfg)
        await send(url: url, title: title, text: text)

        if kind != .test, let service = service {
            lastSentAt[service.id] = Date()
        }
        return true
    }

    private func renderMessage(
        kind: NotifyKind,
        service: ServiceConfig?,
        status: ServiceStatus?,
        config: NotificationConfig
    ) -> (String, String) {
        let timeFormatter = DateFormatter()
        timeFormatter.dateFormat = "HH:mm:ss"
        let now = timeFormatter.string(from: Date())

        switch kind {
        case .down:
            let title = config.downTitle ?? "Service Down"
            let name = service?.name ?? "Unknown service"
            let state = status?.state.label ?? "down"
            var detail = "\(name) is \(state) at \(now)."
            if let err = status?.lastError, !err.isEmpty {
                detail += " (\(err))"
            }
            if let port = service?.port {
                detail += " port :\(port)"
            }
            return (title, detail)

        case .recovery:
            let title = config.recoveryTitle ?? "Service Recovered"
            let name = service?.name ?? "Unknown service"
            let state = status?.state.label ?? "healthy"
            var detail = "\(name) is back (\(state)) at \(now)."
            if let port = service?.port {
                detail += " port :\(port)"
            }
            return (title, detail)

        case .test:
            return ("BCCST Test", "Pushcut wiring is working. Sent at \(now).")
        }
    }

    private func send(url: URL, title: String, text: String) async {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: String] = ["title": title, "text": text]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        req.timeoutInterval = 5

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 5
        let session = URLSession(configuration: cfg)
        do {
            let (_, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                fputs("[BCCST] Pushcut returned HTTP \(http.statusCode)\n", stderr)
            }
        } catch {
            fputs("[BCCST] Pushcut send failed: \(error.localizedDescription)\n", stderr)
        }
    }
}

enum TransitionClassifier {
    /// Returns the notification kind a state transition implies, or nil if no notification should fire.
    /// - previousState: prior observed state, or nil if this is the first observation.
    /// - newState: freshly observed state.
    /// - recoveryEnabled: whether recovery notifications are enabled.
    static func classify(previousState: ServiceState?, newState: ServiceState, recoveryEnabled: Bool) -> NotifyKind? {
        // Suppress notifications on the very first observation of a service —
        // otherwise BCCST would page on every launch for whatever's already down.
        guard let previousState = previousState else { return nil }
        if previousState == newState { return nil }

        let downStates: Set<ServiceState> = [.down, .failed]
        let upStates: Set<ServiceState> = [.healthy, .running]

        if downStates.contains(newState) && !downStates.contains(previousState) {
            return .down
        }
        if recoveryEnabled && upStates.contains(newState) && downStates.contains(previousState) {
            return .recovery
        }
        return nil
    }
}
