import Foundation

public struct PhoneAlert: Equatable, Sendable {
    public let target: NotificationTarget
    public let pairing: String

    public init?(payload: [AnyHashable: Any]) {
        let remote = (payload["omb"] ?? payload["body"]) as? [String: Any]
        if payload["aps"] != nil && remote == nil { return nil }
        let fields = remote ?? payload.reduce(into: [String: Any]()) { result, entry in
            if let key = entry.key as? String { result[key] = entry.value }
        }
        if remote != nil, fields["v"] as? Int != 1 { return nil }
        guard let pairing = fields["pairing"] as? String,
              let bot = fields["botId"] as? String, let thread = fields["threadId"] as? String,
              [pairing, bot, thread].allSatisfy({ $0.range(of: #"^[a-zA-Z0-9_-]{1,120}$"#, options: .regularExpression) != nil }),
              let target = NotificationTarget(botId: bot, threadId: thread) else { return nil }
        self.pairing = pairing
        self.target = target
    }
}

public struct PushResult: Decodable, Sendable {
    public let push: String
    public let relay: String?
    public internal(set) var failureAlerts = false

    private enum CodingKeys: String, CodingKey { case push, relay }
}

public struct PairedSessions: Decodable, Sendable {
    public struct Device: Decodable, Identifiable, Sendable {
        public let id: String
        public let label: String
        public let lastSeenAt: Double
        public let scopes: [String]
    }
    public let current: String?
    public let sessions: [Device]
}
