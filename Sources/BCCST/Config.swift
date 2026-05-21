import Foundation

struct BCCSTConfig: Codable, Sendable {
    var pollIntervalSeconds: Int = 10
    var menuBarTitle: String = "BCCST"
    var showOverallDot: Bool = true
    var services: [ServiceConfig] = []
    var notifications: NotificationConfig?

    enum CodingKeys: String, CodingKey {
        case pollIntervalSeconds
        case menuBarTitle
        case showOverallDot
        case services
        case notifications
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.pollIntervalSeconds = (try? c.decode(Int.self, forKey: .pollIntervalSeconds)) ?? 10
        self.menuBarTitle = (try? c.decode(String.self, forKey: .menuBarTitle)) ?? "BCCST"
        self.showOverallDot = (try? c.decode(Bool.self, forKey: .showOverallDot)) ?? true
        self.services = (try? c.decode([ServiceConfig].self, forKey: .services)) ?? []
        self.notifications = try? c.decode(NotificationConfig.self, forKey: .notifications)
    }

    init(pollIntervalSeconds: Int = 10, menuBarTitle: String = "BCCST", showOverallDot: Bool = true, services: [ServiceConfig] = [], notifications: NotificationConfig? = nil) {
        self.pollIntervalSeconds = pollIntervalSeconds
        self.menuBarTitle = menuBarTitle
        self.showOverallDot = showOverallDot
        self.services = services
        self.notifications = notifications
    }
}

struct NotificationConfig: Codable, Sendable {
    /// Master switch.
    var enabled: Bool?
    /// Pushcut webhook URL (full URL, including notification name in the path).
    /// Example: https://api.pushcut.io/<token>/notifications/Service%20Down
    var pushcutUrl: String?
    /// If true, also notify when a service recovers (down → healthy). Default: false.
    var notifyOnRecovery: Bool?
    /// Per-service throttle; skip if last notification for this service was within N seconds.
    /// Default: 60.
    var minSecondsBetween: Int?
    /// Optional override for the title sent to Pushcut on a down transition.
    /// Default: "Service Down"
    var downTitle: String?
    /// Optional override for the title sent on recovery.
    /// Default: "Service Recovered"
    var recoveryTitle: String?
}

struct ServiceConfig: Codable, Sendable, Identifiable {
    var id: String
    var name: String
    var emoji: String?
    var launchdLabel: String?
    var host: String?
    var port: Int?
    var healthCheck: HealthCheckConfig?
    var workingDirectory: String?
    var configFiles: [String]?
    var logPaths: [String]?
    var description: String?

    enum CodingKeys: String, CodingKey {
        case id, name, emoji, launchdLabel, host, port
        case healthCheck, workingDirectory, configFiles, logPaths, description
    }
}

struct HealthCheckConfig: Codable, Sendable {
    var type: HealthCheckType?
    var url: String?
    var expectStatus: Int?
    var timeoutSeconds: Double?
}

enum HealthCheckType: String, Codable, Sendable {
    case auto
    case launchd
    case tcp
    case http
    case none
}

enum ConfigLocator {
    /// Returns the editable user config path. The app always reads/writes here.
    /// - $BCCST_CONFIG overrides (supports ~)
    /// - Otherwise: ~/.config/bccst/config.json
    static func resolve() -> URL {
        if let envPath = ProcessInfo.processInfo.environment["BCCST_CONFIG"], !envPath.isEmpty {
            return URL(fileURLWithPath: (envPath as NSString).expandingTildeInPath)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".config/bccst/config.json")
    }

    /// Returns a read-only seed config used the first time BCCST runs.
    /// Looked up in order: bundle resource, executable-adjacent file.
    static func seedSource() -> URL? {
        let fm = FileManager.default
        if let resourcePath = Bundle.main.resourcePath {
            let bundled = URL(fileURLWithPath: resourcePath).appendingPathComponent("config.json")
            if fm.fileExists(atPath: bundled.path) { return bundled }
        }
        let execURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        let adjacent = execURL.deletingLastPathComponent().appendingPathComponent("config.json")
        if fm.fileExists(atPath: adjacent.path) { return adjacent }
        return nil
    }
}
