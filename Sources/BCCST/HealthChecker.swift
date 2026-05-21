import Foundation
import Network

actor HealthChecker {

    func check(_ service: ServiceConfig) async -> ServiceStatus {
        var status = ServiceStatus(service: service)

        let (pid, exit) = launchdInfo(label: service.launchdLabel)
        status.pid = pid
        status.lastExitCode = exit

        let method = resolveMethod(for: service)
        status.resolvedMethod = method

        let start = DispatchTime.now()

        switch method {
        case .launchd, .none, .auto:
            status.state = launchdState(label: service.launchdLabel, pid: pid, exit: exit)

        case .tcp:
            if let port = service.port {
                let host = service.host ?? "127.0.0.1"
                let timeout = service.healthCheck?.timeoutSeconds ?? 3.0
                let ok = await tcpProbe(host: host, port: port, timeout: timeout)
                if ok {
                    status.state = .healthy
                } else if let pid = pid, pid > 0 {
                    status.state = .degraded
                    status.lastError = "tcp \(host):\(port) refused"
                } else {
                    status.state = .down
                    status.lastError = "tcp \(host):\(port) refused"
                }
            }

        case .http:
            if let urlStr = service.healthCheck?.url, let url = URL(string: urlStr) {
                let expect = service.healthCheck?.expectStatus
                let timeout = service.healthCheck?.timeoutSeconds ?? 3.0
                let result = await httpProbe(url: url, expected: expect, timeout: timeout)
                switch result {
                case .ok:
                    status.state = .healthy
                case .bad(let msg):
                    status.lastError = msg
                    if let pid = pid, pid > 0 {
                        status.state = .degraded
                    } else {
                        status.state = .down
                    }
                }
            }
        }

        let elapsedNs = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
        status.lastPingMs = Int(Double(elapsedNs) / 1_000_000.0)
        status.checkedAt = Date()
        return status
    }

    private func resolveMethod(for service: ServiceConfig) -> HealthCheckType {
        let explicit = service.healthCheck?.type ?? .auto
        switch explicit {
        case .auto:
            if service.healthCheck?.url != nil { return .http }
            if service.port != nil { return .tcp }
            if service.launchdLabel != nil { return .launchd }
            return .none
        default:
            return explicit
        }
    }

    private func launchdState(label: String?, pid: Int?, exit: Int?) -> ServiceState {
        guard label != nil else { return .unknown }
        if let pid = pid, pid > 0 { return .running }
        if let exit = exit, exit != 0 { return .failed }
        return .down
    }

    private func launchdInfo(label: String?) -> (pid: Int?, exit: Int?) {
        guard let label = label else { return (nil, nil) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = ["list", label]
        let out = Pipe()
        let err = Pipe()
        task.standardOutput = out
        task.standardError = err
        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            return (nil, nil)
        }
        if task.terminationStatus != 0 {
            return (nil, nil)
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8) ?? ""
        var pid: Int? = nil
        var exitCode: Int? = nil
        for raw in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("\"PID\"") {
                pid = parsePlistIntegerValue(line)
            } else if line.hasPrefix("\"LastExitStatus\"") {
                exitCode = parsePlistIntegerValue(line)
            }
        }
        return (pid, exitCode)
    }

    private func parsePlistIntegerValue(_ line: String) -> Int? {
        guard let eq = line.firstIndex(of: "="), let semi = line.lastIndex(of: ";") else { return nil }
        let after = line.index(after: eq)
        guard after <= semi else { return nil }
        let raw = line[after..<semi].trimmingCharacters(in: .whitespaces)
        return Int(raw)
    }

    private func tcpProbe(host: String, port: Int, timeout: Double) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { return false }
        let probe = TCPProbe(host: host, port: nwPort, timeout: timeout)
        return await probe.run()
    }

    private enum HttpResult {
        case ok
        case bad(String)
    }

    private func httpProbe(url: URL, expected: Int?, timeout: Double) async -> HttpResult {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = timeout
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: cfg)
        do {
            let (_, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .bad("no http response")
            }
            if let expected = expected {
                return http.statusCode == expected ? .ok : .bad("status \(http.statusCode)")
            }
            return (200..<300).contains(http.statusCode) ? .ok : .bad("status \(http.statusCode)")
        } catch {
            return .bad(error.localizedDescription)
        }
    }
}

private final class TCPProbe: @unchecked Sendable {
    private let host: String
    private let port: NWEndpoint.Port
    private let timeout: Double
    private let lock = NSLock()
    private var resumed = false
    private var continuation: CheckedContinuation<Bool, Never>?
    private var connection: NWConnection?

    init(host: String, port: NWEndpoint.Port, timeout: Double) {
        self.host = host
        self.port = port
        self.timeout = timeout
    }

    func run() async -> Bool {
        await withCheckedContinuation { cont in
            self.continuation = cont
            let conn = NWConnection(host: NWEndpoint.Host(self.host), port: self.port, using: .tcp)
            self.connection = conn
            conn.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:    self?.finish(true)
                case .failed, .cancelled: self?.finish(false)
                default: break
                }
            }
            conn.start(queue: DispatchQueue.global(qos: .utility))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + self.timeout) { [weak self] in
                self?.finish(false)
            }
        }
    }

    private func finish(_ value: Bool) {
        lock.lock()
        let go = !resumed
        if go { resumed = true }
        let cont = self.continuation
        if go { self.continuation = nil }
        let conn = self.connection
        lock.unlock()
        if go {
            conn?.cancel()
            cont?.resume(returning: value)
        }
    }
}
