import Foundation

extension Notification.Name {
    static let remoteConnectionHistoryChanged = Notification.Name("RemoteConnectionHistoryChanged")
    static let remoteCommsLogChanged = Notification.Name("RemoteCommsLogChanged")
}

/// When paired robots connected and disconnected, newest first, kept across launches.
final class RemoteConnectionHistory {
    struct Entry: Codable, Equatable {
        let peerID: String
        let name: String
        let connected: Bool
        let date: Date
    }

    static let shared = RemoteConnectionHistory()
    private static let key = "RemoteControl.connectionHistory"
    private static let limit = 100
    private(set) var entries: [Entry]
    private var current: (id: String, name: String)?

    init() {
        entries = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    func connected(to peer: RemotePeer?) {
        guard let peer else { return }
        current = (peer.id, peer.name)
        add(Entry(peerID: peer.id, name: peer.name, connected: true, date: Date()))
    }

    func disconnected() {
        guard let current else { return }
        self.current = nil
        add(Entry(peerID: current.id, name: current.name, connected: false, date: Date()))
    }

    /// The last time each robot connected.
    func lastConnected(_ peerID: String) -> Date? {
        entries.first { $0.peerID == peerID && $0.connected }?.date
    }

    func clear() {
        entries = []
        save()
    }

    private func add(_ entry: Entry) {
        entries.insert(entry, at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        save()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: Self.key)
        NotificationCenter.default.post(name: .remoteConnectionHistoryChanged, object: self)
    }
}

/// Messages exchanged with the robot during this launch, newest first.
final class RemoteCommsLog {
    struct Entry {
        let date: Date
        let outgoing: Bool
        let type: String
        let summary: String
        /// Periodic state the robot streams, or a repeating drive command.
        let telemetry: Bool
    }

    static let shared = RemoteCommsLog()
    private static let limit = 1000
    private static let telemetryTypes: Set<String> = [
        "status", "servoPositions", "servoAxisStatus", "personBoxes", "meshAnchors", "mapState", "gridUpdate", "gridReset", "webrtcSignal", "drive"
    ]
    private(set) var entries: [Entry] = []
    private var notifyPending = false

    func record(_ message: RemoteMessage, outgoing: Bool) {
        entries.insert(Entry(date: Date(), outgoing: outgoing, type: message.type, summary: Self.summary(message),
                             telemetry: Self.telemetryTypes.contains(message.type)), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        scheduleNotify()
    }

    func note(_ text: String) {
        entries.insert(Entry(date: Date(), outgoing: false, type: "connection", summary: text, telemetry: false), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        scheduleNotify()
    }

    func clear() {
        entries = []
        NotificationCenter.default.post(name: .remoteCommsLogChanged, object: self)
    }

    /// Telemetry arrives many times a second, so observers hear about it at most four times a second.
    private func scheduleNotify() {
        guard !notifyPending else { return }
        notifyPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.notifyPending = false
            NotificationCenter.default.post(name: .remoteCommsLogChanged, object: self)
        }
    }

    private static func summary(_ message: RemoteMessage) -> String {
        var parts: [String] = []
        if let x = message.x, let y = message.y { parts.append(String(format: "x %.2f y %.2f", x, y)) }
        if let state = message.navState { parts.append(state) }
        if let id = message.id { parts.append("servo \(id)") }
        if let from = message.from, let to = message.to { parts.append("IDs \(from)–\(to)") }
        if let position = message.position { parts.append("position \(position)") }
        if let ids = message.servoIDs { parts.append(ids.isEmpty ? "no servos" : "\(ids.count) servos: " + ids.map(String.init).joined(separator: ", ")) }
        if let positions = message.servoPositions { parts.append("\(positions.count) positions") }
        if let command = message.nlCommand { parts.append("“\(command)”") }
        // Only the provider's name: the key in `modelAccess` never reaches the log.
        if let access = message.modelAccess { parts.append("via \(access.label)") }
        if let text = message.message, !text.isEmpty { parts.append(text) }
        if let connected = message.bleConnected { parts.append(connected ? "BLE connected" : "BLE disconnected") }
        if let waypoints = message.routeWaypoints { parts.append("\(waypoints.count) waypoints") }
        let joined = parts.joined(separator: " · ")
        return joined.count > 160 ? String(joined.prefix(160)) + "…" : joined
    }
}
