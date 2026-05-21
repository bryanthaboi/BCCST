import Foundation

enum ServiceState: String, Sendable {
    case unknown
    case healthy
    case running   // launchd alive but no deeper probe configured
    case degraded  // launchd alive but probe failed
    case down      // launchd missing PID
    case failed    // launchd present with non-zero last exit
}

extension ServiceState {
    var dot: String {
        switch self {
        case .unknown: return "⚪️"
        case .healthy: return "🟢"
        case .running: return "🟡"
        case .degraded: return "🟠"
        case .down:    return "🔴"
        case .failed:  return "❌"
        }
    }
    var label: String { rawValue }
}

struct ServiceStatus: Sendable {
    let service: ServiceConfig
    var state: ServiceState = .unknown
    var pid: Int? = nil
    var lastExitCode: Int? = nil
    var lastError: String? = nil
    var lastPingMs: Int? = nil
    var checkedAt: Date = Date()
    var resolvedMethod: HealthCheckType = .none
}
