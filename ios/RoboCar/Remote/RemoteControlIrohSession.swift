import Foundation
import UIKit
import IrohLib
import OSLog

extension Notification.Name {
    static let remotePeersChanged = Notification.Name("remotePeersChanged")
}

@MainActor
final class RemoteControlIrohSession {
    static let shared = RemoteControlIrohSession()
    static let alpn = Data("robocar-remote/1".utf8)
    private static let logger = Logger(subsystem: "com.robocar.iroh", category: "pairing")
    private static let sessionLogger = Logger(subsystem: "com.robocar.iroh", category: "session")

    nonisolated struct Packet: Codable, Sendable {
        var kind: String
        var payload: Data?
        var ticket: String?
        var name: String?
        var role: RemotePeerRole?
        var token: String?
        var lease: UInt64?
    }

    private(set) var store: RemotePeerStore?
    private(set) var role: RemotePeerRole = .controller
    private(set) var connectedPeer: RemotePeer?
    private(set) var status = "Not connected"
    private(set) var isRelay = false
    private(set) var invitation: RemotePairingInvitation?
    private(set) var sessionID = UUID()
    var onMessage: ((Data) -> Void)?
    var onVideo: ((Data) -> Void)?
    var onConnected: (() -> Void)?
    var onDisconnected: (() -> Void)?
    var onNeedsKeyframe: (() -> Void)?

    private var endpoint: Endpoint?
    private var starting: Task<Endpoint, Error>?
    private var accepting: Task<Void, Never>?
    private var connecting: Task<Void, Never>?
    private var connection: Connection?
    private var link: RemoteIrohLink?
    private var sessionTasks: [Task<Void, Never>] = []
    private var pending: [UUID: Connection] = [:]
    private var pendingPairings = Set<UUID>()
    private var generation = UUID()
    private var invitationDeadline: TimeInterval = 0
    private var pairingAttempt = UUID()
    private var retryAllowed = false
    private var reconnectPeerID: String?
    private var localDialInFlight = false
    private(set) var autoConnectSuppressed = false
    private var revoked = Set<String>()
    /// Paired devices that answered that they have no board connected, until they are seen again.
    private var boardless = Set<String>()
    private var handshakes = 0
    private var connectionAttempt = UUID()
    private let localDiscovery = RemoteLocalDiscovery()
    let modelSync = RobotModelSyncService()

    var isRunning: Bool { endpoint != nil || starting != nil }
    var isConnected: Bool { connectedPeer != nil }
    private var isReconnecting: Bool { retryAllowed && reconnectPeerID != nil }

    /// Why the brain being connected to hasn't answered, when it said so.
    private(set) var waitReason: String?
    /// Whether the current attempt was started by finding a paired device nearby, not by the user.
    private var dialIsAutomatic = false
    /// The brain being connected to, if it was the last one or the user chose it. Others are tried quietly.
    var connectingPeer: RemotePeer? {
        guard role == .controller, isReconnecting, !isConnected, let id = reconnectPeerID,
              !dialIsAutomatic || isLastBrain(id) else { return nil }
        return store?.peer(id)
    }
    /// Starting up, before the last brain can be looked for.
    var isPreparingReconnect: Bool {
        role == .controller && endpoint == nil && starting != nil && !autoConnectSuppressed && LastConnection.current == .brain
    }

    func isLastBrain(_ id: String) -> Bool { LastConnection.current != .board && store?.selectedHostID == id }

    func start(role: RemotePeerRole) {
        if self.role != role { stop() }
        self.role = role
        Task {
            do { _ = try await ready() }
            catch { publish(error.localizedDescription) }
        }
    }

    func ready() async throws -> Endpoint {
        if let endpoint { return endpoint }
        if let starting { return try await starting.value }
        if store == nil { store = try RemotePeerStore() }
        guard let store else { throw RemotePairingError.notPaired }
        let epoch = generation
        let secret = store.secret
        let task = Task {
            try await Endpoint.bind(options: EndpointOptions(
                preset: presetN0(), secretKey: secret, alpns: [Self.alpn]))
        }
        starting = task
        publish("Starting Iroh")
        do {
            let bound = try await task.value
            guard epoch == generation else {
                try? await bound.close()
                throw RemotePairingError.cancelled
            }
            endpoint = bound
            starting = nil
            localDiscovery.onDiscovered = { [weak self] id in self?.discoveredHost(id) }
            localDiscovery.start(endpoint: bound, advertising: true)
            modelSync.start(endpoint: bound, store: store, discovery: localDiscovery)
            publish(role == .robot ? "No controller connected" : "Choose a paired robot")
            accepting = Task { [weak self] in
                while !Task.isCancelled, let incoming = await bound.acceptNext() {
                    guard let self, self.generation == epoch else { break }
                    Self.logger.info("Incoming Iroh connection received")
                    guard self.handshakes < 4 else { try? await incoming.refuse(); continue }
                    self.handshakes += 1
                    let identifier = UUID()
                    Task { [weak self] in
                        defer { self?.handshakes -= 1 }
                        do {
                            let accepted = try await incoming.accept().connect()
                            guard let self, self.generation == epoch else {
                                try? accepted.close(errorCode: 1, reason: Data())
                                return
                            }
                            guard self.pending.count < 4 else {
                                try? accepted.close(errorCode: 1, reason: Data("Busy".utf8))
                                return
                            }
                            self.pending[identifier] = accepted
                            let timeout = self.deadline(accepted, seconds: 45)
                            defer {
                                timeout.cancel()
                                self.pending[identifier] = nil
                                self.pendingPairings.remove(identifier)
                                if self.connection !== accepted {
                                    try? accepted.close(errorCode: 0, reason: Data())
                                }
                            }
                            do {
                                try await self.accept(accepted, identifier: identifier, epoch: epoch, handshakeTimeout: timeout)
                            } catch {
                                Self.logger.error("Incoming handshake failed: \(error.localizedDescription, privacy: .public)")
                                if self.generation == epoch {
                                    self.publish("Incoming connection failed: \(error.localizedDescription)")
                                }
                                try? accepted.close(errorCode: 1, reason: Data(error.localizedDescription.prefix(256).utf8))
                            }
                        } catch {
                            Self.logger.error("Accepting Iroh connection failed: \(error.localizedDescription, privacy: .public)")
                            if let failed = self?.pending.removeValue(forKey: identifier) {
                                try? failed.close(errorCode: 1, reason: Data("Handshake rejected".utf8))
                            }
                        }
                    }
                }
            }
            return bound
        } catch {
            if epoch == generation { starting = nil }
            throw error
        }
    }

    func stop() {
        Self.logger.info("Stopping Iroh endpoint")
        generation = UUID()
        boardless.removeAll()
        modelSync.stop()
        localDiscovery.stop()
        cancelPairing()
        disconnect()
        accepting?.cancel()
        accepting = nil
        starting?.cancel()
        starting = nil
        let oldEndpoint = endpoint
        endpoint = nil
        Task { try? await oldEndpoint?.close() }
        publish("Remote connection stopped")
    }

    func showInvitation() async throws -> String {
        guard !isConnected else { throw RemotePairingError.busy }
        cancelPairing()
        let attempt = pairingAttempt
        let epoch = generation
        let endpoint = try await ready()
        publish("Preparing pairing connection")
        try await Self.withPairingTimeout {
            await endpoint.online()
        }
        guard epoch == generation, attempt == pairingAttempt, !Task.isCancelled, !isConnected else {
            throw RemotePairingError.cancelled
        }
        let value = try RemotePairingInvitation(
            ticket: EndpointTicket.fromAddr(addr: endpoint.addr()).description,
            name: UIDevice.current.name, role: role)
        invitation = value
        invitationDeadline = ProcessInfo.processInfo.systemUptime + 120
        return try value.encoded
    }

    func cancelPairing() {
        invitation = nil
        invitationDeadline = 0
        pairingAttempt = UUID()
        let identifiers = pendingPairings
        pendingPairings.removeAll()
        for identifier in identifiers {
            guard let pendingConnection = pending.removeValue(forKey: identifier), pendingConnection !== connection else { continue }
            Self.logger.info("Closing pending connection: pairing cancelled")
            try? pendingConnection.close(errorCode: 1, reason: Data("Cancelled".utf8))
        }
    }

    func pair(_ text: String) async throws {
        let endpoint = try await ready()
        let invite = try RemotePairingInvitation.decode(text, localID: endpoint.id().description, role: role)
        cancelPairing()
        let attempt = pairingAttempt
        let epoch = generation
        let identifier = UUID()
        Self.logger.info("Dialing scanned pairing invitation")
        publish("Connecting to \(invite.name)")
        let address = try EndpointTicket.fromString(str: invite.ticket).endpointAddr()
        let peerConnection = try await Self.withPairingTimeout {
            let connected = try await endpoint.connect(addr: address, alpn: Self.alpn)
            guard !Task.isCancelled else {
                try? connected.close(errorCode: 1, reason: Data("Cancelled".utf8))
                throw CancellationError()
            }
            return connected
        }
        guard epoch == generation, attempt == pairingAttempt, !Task.isCancelled else {
            try? peerConnection.close(errorCode: 1, reason: Data())
            throw RemotePairingError.cancelled
        }
        pending[identifier] = peerConnection
        pendingPairings.insert(identifier)
        let timeout = deadline(peerConnection, seconds: 45)
        defer {
            timeout.cancel()
            pending[identifier] = nil
            pendingPairings.remove(identifier)
            try? peerConnection.close(errorCode: 0, reason: Data())
        }
        let stream = try await peerConnection.openBi()
        try await Self.write(hello("pair", token: invite.token), to: stream.send())
        Self.logger.info("Pairing request sent; waiting for QR authorization")
        publish("Pairing with \(invite.name)")
        let response = try await Self.read(from: stream.recv())
        guard response.kind == "approved", attempt == pairingAttempt, epoch == generation else {
            throw RemotePairingError.cancelled
        }
        var peer = try validatedPeer(response, connection: peerConnection)
        guard peer.id == (try EndpointTicket.fromString(str: invite.ticket)).endpointAddr().id().description else {
            throw RemotePairingError.invalidInvitation
        }
        peer.confirmed = false
        try store?.remember(peer)
        try await Self.write(Packet(kind: "commit"), to: stream.send())
        let committed = try await Self.read(from: stream.recv())
        guard committed.kind == "paired", attempt == pairingAttempt, epoch == generation else {
            throw RemotePairingError.cancelled
        }
        try await Self.write(Packet(kind: "saved"), to: stream.send())
        let complete = try await Self.read(from: stream.recv())
        guard complete.kind == "complete", attempt == pairingAttempt, epoch == generation else {
            throw RemotePairingError.cancelled
        }
        try await Self.acknowledgePairingCompletion(send: stream.send(), receive: stream.recv())
        guard attempt == pairingAttempt, epoch == generation, !Task.isCancelled else {
            throw RemotePairingError.cancelled
        }
        peer.confirmed = true
        try store?.remember(peer)
        revoked.remove(peer.id)
        publish("Paired with \(peer.name)")
        modelSync.requestSync()
        if role == .controller, peer.role == .robot { connectToPeer(peer.id) }
    }

    func removePeer(_ id: String) throws {
        try store?.remove(id)
        modelSync.remove(id)
        revoked.insert(id)
        cancelPairing()
        if connectedPeer?.id == id || reconnectPeerID == id { disconnect(reason: "Pairing removed") }
        publish("Pairing removed")
    }

    /// Connects to the last brain, or to any paired robot seen on the LAN. Does nothing while the last connection was a board that may come back.
    func resumeAutomaticConnection() {
        guard role == .controller, !autoConnectSuppressed, !isConnected, !LastConnection.waitsForBoard, let store else { return }
        // Waiting for a device without a board gives way to one that may have it.
        if isReconnecting, !boardless.contains(reconnectPeerID ?? "") { return }
        let found = Set(localDiscovery.discoveredIDs)
        let candidates = store.peers.filter { !revoked.contains($0.id) && !boardless.contains($0.id) }.map(\.id)
        let last = LastConnection.current == .board ? nil : store.selectedHostID
        guard let id = Self.automaticTarget(selected: last, candidates: candidates, found: found) else { return }
        if isReconnecting, !found.contains(id) { return }
        Self.logger.info("Automatically connecting to paired host (\(found.contains(id) ? "on LAN" : "last selected", privacy: .public))")
        connectToPeer(id, automatic: true)
    }

    static func automaticTarget(selected: String?, candidates: [String], found: Set<String>) -> String? {
        let selected = selected.flatMap { candidates.contains($0) ? $0 : nil }
        return selected.flatMap { found.contains($0) ? $0 : nil }
            ?? candidates.first(where: found.contains) ?? selected
    }

    func connectToPeer(_ id: String, automatic: Bool = false) {
        if !automatic, self === Self.shared { ESP32BLEManager.shared.cancelReconnect() }
        guard !(retryAllowed && reconnectPeerID == id) else {
            if !automatic, dialIsAutomatic { dialIsAutomatic = false; notify() }
            return
        }
        disconnect()
        autoConnectSuppressed = false
        waitReason = nil
        dialIsAutomatic = automatic
        retryAllowed = true
        reconnectPeerID = id
        let attempt = connectionAttempt
        connecting = Task { [weak self] in
            var delay: UInt64 = 1
            var dials = 0
            while let self, !Task.isCancelled, self.retryAllowed {
                do {
                    try Task.checkCancellation()
                    let endpoint = try await self.ready()
                      guard !Task.isCancelled, attempt == self.connectionAttempt,
                          self.role == .controller, let peer = self.store?.peer(id),
                          !self.revoked.contains(id) else { throw RemotePairingError.notPaired }
                    let epoch = self.generation
                    self.publish("Connecting to \(peer.name)")
                    let identity = try EndpointId.fromString(s: id)
                    dials += 1
                    // Alternate Bonjour addresses with Iroh discovery so a stale LAN record cannot block fallback.
                    let localAddress = dials.isMultiple(of: 2) ? nil : self.localDiscovery.address(for: id)
                    let address = localAddress ?? EndpointAddr(id: identity, relayUrl: nil, addresses: [])
                    Self.logger.info("Dialing paired host using \(localAddress == nil ? "Iroh discovery" : "Bonjour addresses", privacy: .public)")
                    self.localDialInFlight = localAddress != nil
                    let peerConnection = try await Self.withPairingTimeout {
                        let connected = try await endpoint.connect(addr: address, alpn: Self.alpn)
                        guard !Task.isCancelled else {
                            try? connected.close(errorCode: 1, reason: Data("Cancelled".utf8))
                            throw CancellationError()
                        }
                        return connected
                    }
                    if attempt == self.connectionAttempt { self.localDialInFlight = false }
                    guard epoch == self.generation, attempt == self.connectionAttempt, self.retryAllowed, !Task.isCancelled else {
                        try? peerConnection.close(errorCode: 1, reason: Data())
                        return
                    }
                    let identifier = UUID()
                    self.pending[identifier] = peerConnection
                    let timeout = self.deadline(peerConnection, seconds: 10)
                    defer { timeout.cancel(); self.pending[identifier] = nil }
                    do {
                        let stream = try await peerConnection.openBi()
                        try await Self.write(self.hello("resume"), to: stream.send())
                        let response = try await Self.read(from: stream.recv())
                        if response.kind == "busy" { throw RemotePairingError.busy }
                        if response.kind == "noBoard" { throw RemotePairingError.noBoard }
                        if response.kind == "notPaired" { throw RemotePairingError.notPaired }
                        let verified = try self.validatedPeer(response, connection: peerConnection)
                        guard response.kind == "welcome", peerConnection.remoteId().description == id,
                            verified.role == .robot,
                              self.store?.peer(id) != nil, !self.revoked.contains(id), epoch == self.generation,
                            attempt == self.connectionAttempt, self.retryAllowed, !Task.isCancelled else { throw RemotePairingError.notPaired }
                        try await Self.write(Packet(kind: "ready"), to: stream.send())
                        guard attempt == self.connectionAttempt, epoch == self.generation,
                            self.store?.peer(id) != nil, !self.revoked.contains(id), !Task.isCancelled else {
                            throw RemotePairingError.cancelled
                        }
                        var refreshed = peer
                        refreshed.name = verified.name
                        refreshed.role = .robot
                        refreshed.ticket = verified.ticket
                        try self.store?.remember(refreshed)
                        try self.store?.selectHost(id)
                        self.activate(peerConnection, stream: stream, peer: refreshed)
                        return
                    } catch {
                        try? peerConnection.close(errorCode: 1, reason: Data())
                        throw error
                    }
                } catch let error as RemotePairingError {
                    guard attempt == self.connectionAttempt else { return }
                    self.localDialInFlight = false
                    switch error {
                    case .notPaired, .storage:
                        Self.logger.error("Reconnect stopped: \(error.localizedDescription, privacy: .public)")
                        self.retryAllowed = false
                        self.publish(error.localizedDescription)
                        return
                    case .noBoard:
                        guard !Task.isCancelled, self.retryAllowed else { return }
                        self.boardless.insert(id)
                        self.waitReason = "It has no robot connected right now."
                        self.publish("Waiting for \(self.store?.peer(id)?.name ?? "the robot") to connect its board")
                        self.resumeAutomaticConnection()
                        guard !Task.isCancelled else { return }
                        // Seeing it on the local network again retries at once.
                        try? await Task.sleep(nanoseconds: 15_000_000_000)
                    default:
                        guard !Task.isCancelled, self.retryAllowed else { return }
                        Self.logger.info("Reconnect attempt failed: \(error.localizedDescription, privacy: .public)")
                        self.waitReason = nil
                        if case .busy = error {
                            self.waitReason = "Another controller is using it."
                            self.publish("Robot busy. Reconnecting...")
                        } else { self.publish("Robot unavailable. Reconnecting...") }
                        try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                        delay = min(delay * 2, 15)
                    }
                } catch {
                    Self.logger.info("Reconnect attempt failed: \(error.localizedDescription, privacy: .public)")
                    guard !Task.isCancelled, attempt == self.connectionAttempt, self.retryAllowed else { return }
                    self.localDialInFlight = false
                    self.waitReason = nil
                    self.publish("Robot unavailable. Reconnecting...")
                    try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                    delay = min(delay * 2, 15)
                }
            }
        }
    }

    private func discoveredHost(_ id: String) {
        boardless.remove(id)
        guard store?.peer(id) != nil, !revoked.contains(id) else { return }
        if reconnectPeerID == id { restartPendingReconnect(for: id) }
        else { resumeAutomaticConnection() }
    }

    private func restartPendingReconnect(for id: String) {
        guard role == .controller, retryAllowed, reconnectPeerID == id,
              !isConnected, pending.isEmpty, !localDialInFlight else { return }
        Self.logger.info("Paired host discovered on LAN; restarting pending reconnect immediately")
        retryAllowed = false
        connectToPeer(id, automatic: dialIsAutomatic)
    }

    func disconnect(reason: String = "Disconnected", byUser: Bool = false) {
        if byUser { autoConnectSuppressed = true }
        sessionID = UUID()
        connectionAttempt = UUID()
        retryAllowed = false
        reconnectPeerID = nil
        localDialInFlight = false
        connecting?.cancel()
        connecting = nil
        for pendingConnection in pending.values {
            Self.logger.info("Closing pending connection: \(reason, privacy: .public)")
            try? pendingConnection.close(errorCode: 0, reason: Data(reason.utf8))
        }
        pending.removeAll()
        pendingPairings.removeAll()
        let wasConnected = connection != nil
        let old = connection
        connection = nil
        connectedPeer = nil
        sessionTasks.forEach { $0.cancel() }
        sessionTasks.removeAll()
        link?.cancel()
        link = nil
        try? old?.close(errorCode: 0, reason: Data(reason.utf8))
        if wasConnected { onDisconnected?() }
        publish(reason)
    }

    func sendMessage(_ data: Data) {
        guard isConnected else { return }
        link?.sendMessage(data)
    }

    func sendVideo(_ data: Data, keyframe: Bool) {
        guard isConnected, let link else { return }
        if link.sendVideo(data, keyframe: keyframe) { onNeedsKeyframe?() }
    }

    private func accept(_ incoming: Connection, identifier: UUID, epoch: UUID, handshakeTimeout: Task<Void, Never>? = nil) async throws {
        Self.logger.info("Incoming transport handshake established; waiting for request stream")
        let stream = try await incoming.acceptBi()
        let request = try await Self.read(from: stream.recv())
        if request.kind == "modelSync/1" {
            guard store?.peer(incoming.remoteId().description) != nil, !revoked.contains(incoming.remoteId().description) else {
                throw RemotePairingError.notPaired
            }
            handshakeTimeout?.cancel()
            pending[identifier] = nil
            try await modelSync.accept(incoming, stream: stream)
            return
        }
        Self.logger.info("Incoming request decoded: \(request.kind, privacy: .public)")
        var peer = try validatedPeer(request, connection: incoming)
        if request.kind == "pair" {
            pendingPairings.insert(identifier)
            let attempt = pairingAttempt
            guard let invitation, request.token == invitation.token,
                  ProcessInfo.processInfo.systemUptime < invitationDeadline else {
                throw RemotePairingError.expiredInvitation
            }
            self.invitation = nil
            invitationDeadline = 0
            publish("Pairing with \(peer.name)")
            Self.logger.info("Pairing authorized by active QR invitation")
            guard attempt == pairingAttempt, epoch == generation else { throw RemotePairingError.cancelled }
            try await Self.write(hello("approved"), to: stream.send())
            let commit = try await Self.read(from: stream.recv())
            guard commit.kind == "commit", attempt == pairingAttempt, epoch == generation else {
                throw RemotePairingError.cancelled
            }
            peer.confirmed = false
            try store?.remember(peer)
            try await Self.write(Packet(kind: "paired"), to: stream.send())
            let saved = try await Self.read(from: stream.recv())
            guard saved.kind == "saved", attempt == pairingAttempt, epoch == generation else {
                throw RemotePairingError.cancelled
            }
            peer.confirmed = true
            try store?.remember(peer)
            revoked.remove(peer.id)
            try await Self.sendPairingCompletion(send: stream.send(), receive: stream.recv())
            guard attempt == pairingAttempt, epoch == generation else { throw RemotePairingError.cancelled }
            publish("Paired with \(peer.name)")
            modelSync.requestSync()
            _ = await incoming.closed()
            if role == .controller, peer.role == .robot, epoch == generation, attempt == pairingAttempt,
               store?.peer(peer.id) != nil, !revoked.contains(peer.id) {
                connectToPeer(peer.id)
            }
            return
        }
        guard request.kind == "resume", peer.role == .controller,
              let trusted = store?.peer(peer.id), !revoked.contains(peer.id), epoch == generation else {
            try await Self.write(Packet(kind: "notPaired"), to: stream.send())
            throw RemotePairingError.notPaired
        }
        guard role == .robot else {
            // Paired, but the board isn't connected here right now. The controller keeps waiting for it.
            try await Self.write(Packet(kind: "noBoard"), to: stream.send())
            _ = await incoming.closed()
            return
        }
        if let existing = connection, existing !== incoming, connectedPeer?.id == peer.id {
            // The controller only re-dials after it dropped its side, so the old session is stale.
            Self.sessionLogger.info("Controller resumed on a new connection; replacing stale session")
            pending[identifier] = nil
            disconnect(reason: "Superseded")
        }
        guard connection == nil else {
            try await Self.write(Packet(kind: "busy"), to: stream.send())
            throw RemotePairingError.busy
        }
        connection = incoming
        do {
            try await Self.write(hello("welcome"), to: stream.send())
            let ready = try await Self.read(from: stream.recv())
            guard ready.kind == "ready", connection === incoming, store?.peer(peer.id) != nil,
                  !revoked.contains(peer.id), epoch == generation else { throw RemotePairingError.notPaired }
            var refreshed = trusted
            refreshed.name = peer.name
            refreshed.role = .controller
            refreshed.ticket = peer.ticket
            try store?.remember(refreshed)
            activate(incoming, stream: stream, peer: refreshed)
        } catch {
            if connection === incoming { disconnect(reason: "Connection failed") }
            throw error
        }
    }

    private func hello(_ kind: String, token: String? = nil) throws -> Packet {
        guard let endpoint else { throw RemotePairingError.cancelled }
        return Packet(kind: kind, ticket: try EndpointTicket.fromAddr(addr: endpoint.addr()).description,
                      name: String(UIDevice.current.name.prefix(32)), role: role, token: token)
    }

    private func validatedPeer(_ packet: Packet, connection: Connection) throws -> RemotePeer {
        guard let ticket = packet.ticket, let name = packet.name, let peerRole = packet.role,
              !name.isEmpty, name.utf8.count <= 128 else {
            throw RemotePairingError.invalidInvitation
        }
        let identifier = connection.remoteId().description
        guard try EndpointTicket.fromString(str: ticket).endpointAddr().id().description == identifier else {
            throw RemotePairingError.invalidInvitation
        }
        return RemotePeer(id: identifier, name: name, role: peerRole, ticket: ticket, pairedAt: Date())
    }

    private func activate(_ active: Connection, stream: BiStream, peer: RemotePeer) {
        sessionID = UUID()
        connection = active
        connectedPeer = peer
        if role == .controller { LastConnection.current = .brain }
        let link = RemoteIrohLink(connection: active, stream: stream, isRobot: role == .robot, events: .init(
            ready: { [weak self] in
                guard let self, self.connection === active else { return }
                self.onConnected?()
            },
            needsKeyframe: { [weak self] in
                guard let self, self.connection === active else { return }
                self.onNeedsKeyframe?()
            },
            relayChanged: { [weak self] relay in
                guard let self, self.connection === active, self.isRelay != relay else { return }
                self.isRelay = relay
                self.notify()
            },
            failed: { [weak self] _ in
                guard let self, self.connection === active else { return }
                let reason = active.closeReason() ?? "Connection lost"
                let removed = reason.contains("Pairing removed")
                self.lost(active, reason: removed ? "Pairing removed. Scan again." : "Connection lost", reconnect: !removed)
            },
            closed: { [weak self] reason in
                guard let self, self.connection === active else { return }
                let removed = reason.contains("Pairing removed")
                let explicit = reason.contains("Disconnected") || removed || reason.contains("Remote connection stopped")
                self.lost(active, reason: removed ? "Pairing removed. Scan again." : "Disconnected", reconnect: !explicit)
            }))
        self.link = link
        sessionTasks.append(Task { [weak self] in
            for await item in link.inbound {
                guard let self, self.link === link else { return }
                guard let peer = self.connectedPeer, self.store?.peer(peer.id) != nil, !self.revoked.contains(peer.id) else {
                    self.lost(active, reason: "Pairing removed. Scan again.", reconnect: false)
                    return
                }
                switch item {
                case .message(let data): self.onMessage?(data)
                case .video(let data): self.onVideo?(data)
                }
            }
        })
        link.start()
        publish(role == .robot ? "Controller connected: \(peer.name)" : "Connected to \(peer.name)")
    }

    private func lost(_ active: Connection, reason: String, reconnect: Bool) {
        guard connection === active else { return }
        let peer = connectedPeer
        let canRetry = reconnect && role == .controller && retryAllowed
        let relay = isRelay
        Self.sessionLogger.info("Session lost (\(reason, privacy: .public), relay: \(relay), retry: \(canRetry))")
        disconnect(reason: reason)
        if canRetry, let peer, store?.peer(peer.id) != nil, !revoked.contains(peer.id) {
            connectToPeer(peer.id, automatic: true)
        }
    }

    #if DEBUG
    static func runDiscoveryReconnectChecks() async {
        let session = RemoteControlIrohSession()
        session.retryAllowed = true
        session.reconnectPeerID = "paired-target"
        let oldAttempt = session.connectionAttempt
        session.connecting = Task { try? await Task.sleep(nanoseconds: 15_000_000_000) }
        let original = session.connecting!
        session.discoveredHost("unpaired")
        precondition(session.connectionAttempt == oldAttempt && !original.isCancelled)
        session.restartPendingReconnect(for: "other-target")
        precondition(session.connectionAttempt == oldAttempt && !original.isCancelled)
        session.restartPendingReconnect(for: "paired-target")
        precondition(original.isCancelled && session.connectionAttempt != oldAttempt)
        precondition(session.retryAllowed && session.reconnectPeerID == "paired-target")
        session.disconnect()
        let disconnectedAttempt = session.connectionAttempt
        session.restartPendingReconnect(for: "paired-target")
        precondition(session.connectionAttempt == disconnectedAttempt && session.connecting == nil)
        await original.value
        print("PASS: discovery immediately restarts the paired target, ignores strangers and explicit disconnect")

        precondition(automaticTarget(selected: "a", candidates: ["a", "b"], found: ["a", "b"]) == "a")
        precondition(automaticTarget(selected: "a", candidates: ["a", "b"], found: ["b"]) == "b")
        precondition(automaticTarget(selected: "a", candidates: ["a", "b"], found: []) == "a")
        precondition(automaticTarget(selected: nil, candidates: ["a", "b"], found: ["b", "x"]) == "b")
        precondition(automaticTarget(selected: "removed", candidates: ["a"], found: ["removed"]) == nil)
        precondition(automaticTarget(selected: nil, candidates: ["a"], found: ["x"]) == nil)
        let suppressed = RemoteControlIrohSession()
        suppressed.disconnect(byUser: true)
        precondition(suppressed.autoConnectSuppressed)
        suppressed.resumeAutomaticConnection()
        precondition(suppressed.connecting == nil)
        suppressed.disconnect()
        precondition(suppressed.autoConnectSuppressed)
        print("PASS: automatic target prefers reachable selected host, then any paired LAN host; user disconnect suppresses")
    }

    /// Two devices paired while both were controllers: the one without a board is waited for, and connects once it is the brain.
    static func runBoardChecks() async throws {
        let services = ["com.robocar.iroh.test.\(UUID().uuidString)", "com.robocar.iroh.test.\(UUID().uuidString)"]
        defer {
            for service in services {
                SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
            }
        }
        let last = LastConnection.current
        defer { LastConnection.current = last }
        precondition(LastConnection.waitsForBoard(last: .board, remembersBoard: true), "The board was last")
        precondition(LastConnection.waitsForBoard(last: nil, remembersBoard: true), "Set up before the last connection was kept")
        precondition(!LastConnection.waitsForBoard(last: .brain, remembersBoard: true), "A brain was last")
        precondition(!LastConnection.waitsForBoard(last: .board, remembersBoard: false), "The user disconnected the board")
        let first = RemoteControlIrohSession(), second = RemoteControlIrohSession()
        first.store = try RemotePeerStore(service: services[0])
        second.store = try RemotePeerStore(service: services[1])
        defer { first.stop(); second.stop() }
        let ends = (try await first.ready(), try await second.ready())
        func peer(_ endpoint: Endpoint, _ name: String) throws -> RemotePeer {
            RemotePeer(id: endpoint.id().description, name: name, role: .controller,
                       ticket: try EndpointTicket.fromAddr(addr: endpoint.addr()).description, pairedAt: Date())
        }
        let robot = try peer(ends.1, "Robot")
        try first.store?.remember(robot)
        try second.store?.remember(try peer(ends.0, "Controller"))
        func wait(_ what: String, _ done: () -> Bool) async {
            let end = Date().addingTimeInterval(25)
            while !done() {
                precondition(Date() < end, "Timed out: \(what). \(first.status) / \(second.status)")
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        first.connectToPeer(robot.id)
        await wait("answer without a board") { first.boardless.contains(robot.id) }
        precondition(!first.isConnected && first.isReconnecting, "Keeps waiting for the board")
        precondition(first.connectingPeer?.id == robot.id && first.waitReason != nil)
        second.start(role: .robot)
        await wait("connection to the brain") { first.isConnected && second.isConnected }
        precondition(LastConnection.current == .brain && first.isLastBrain(robot.id) && first.connectingPeer == nil)
        precondition(first.store?.peer(robot.id)?.role == .robot && first.store?.selectedHostID == robot.id)
        second.start(role: .controller)
        await wait("return to waiting") { !first.isConnected && first.boardless.contains(robot.id) }
        print("PASS: a paired device without a board is waited for, connects as the brain and is waited for again")
    }

    static func runPairingIsolationChecks() async throws {
        let server = try await Endpoint.bind(options: EndpointOptions(preset: presetMinimal(), alpns: [alpn]))
        let client = try await Endpoint.bind(options: EndpointOptions(preset: presetMinimal()))
        let accepting = Task {
            guard let incoming = await server.acceptNext() else { preconditionFailure("Missing test connection") }
            let accepted = try await incoming.accept().connect()
            let stream = try await accepted.acceptBi()
            let packet = try await read(from: stream.recv())
            try await write(packet, to: stream.send())
            _ = await accepted.closed()
        }
        let pendingConnection = try await withPairingTimeout {
            try await client.connect(addr: server.addr(), alpn: alpn)
        }
        let session = RemoteControlIrohSession()
        let identifier = UUID()
        session.pending[identifier] = pendingConnection
        session.cancelPairing()
        session.cancelPairing()
        precondition(session.pending[identifier] === pendingConnection)
        precondition(pendingConnection.closeReason() == nil)
        let stream = try await pendingConnection.openBi()
        try await write(Packet(kind: "resume-check"), to: stream.send())
        let response = try await withPairingTimeout { try await read(from: stream.recv()) }
        precondition(response.kind == "resume-check")
        session.connection = pendingConnection
        session.connectedPeer = RemotePeer(id: server.id().description, name: "Test robot", role: .robot,
                                          ticket: try EndpointTicket.fromAddr(addr: server.addr()).description, pairedAt: Date())
        do {
            _ = try await session.showInvitation()
            preconditionFailure("Generated a QR invitation while connected")
        } catch RemotePairingError.busy {}
        session.cancelPairing()
        precondition(pendingConnection.closeReason() == nil && session.isConnected && session.invitation == nil)
        session.connection = nil
        session.connectedPeer = nil
        session.pendingPairings.insert(identifier)
        session.cancelPairing()
        precondition(session.pending.isEmpty && session.pendingPairings.isEmpty)
        precondition(pendingConnection.closeReason() != nil)
        try await accepting.value
        try await client.close()
        try await server.close()
        print("PASS: no QR while connected; QR cancellation preserves reconnect and active transport, closes pairing only")
    }
    #endif

    enum PairingTimeout: LocalizedError {
        case elapsed

        var errorDescription: String? {
            "Pairing connection timed out. Keep both devices online and scan a fresh QR code."
        }
    }

    static func withPairingTimeout<Value: Sendable>(
        nanoseconds: UInt64 = 15_000_000_000,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let waiter = PairingWaiter<Value>()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                waiter.continuation = continuation
                waiter.operation = Task {
                    do { waiter.finish(.success(try await operation())) }
                    catch { waiter.finish(.failure(error)) }
                }
                waiter.timeout = Task {
                    do { try await Task.sleep(nanoseconds: nanoseconds) }
                    catch { return }
                    waiter.finish(.failure(PairingTimeout.elapsed))
                }
            }
        } onCancel: {
            Task { @MainActor in waiter.finish(.failure(CancellationError())) }
        }
    }

    private func deadline(_ connection: Connection, seconds: UInt64) -> Task<Void, Never> {
        Task {
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
            Self.logger.error("Closing connection: handshake timed out after \(seconds) seconds")
            try? connection.close(errorCode: 1, reason: Data("Handshake timed out".utf8))
        }
    }

    private func publish(_ text: String) { status = text; notify() }
    private func notify() { NotificationCenter.default.post(name: .remotePeersChanged, object: self) }

    static nonisolated func frame(_ packet: Packet) throws -> Data {
        let payload = try JSONEncoder().encode(packet)
        guard payload.count <= 8 * 1024 * 1024 else { throw RemotePairingError.invalidInvitation }
        var length = UInt32(payload.count).bigEndian
        var data = withUnsafeBytes(of: &length) { Data($0) }
        data.append(payload)
        return data
    }

    static nonisolated func write(_ packet: Packet, to stream: SendStream) async throws {
        try await stream.writeAll(buf: frame(packet))
    }

    static func sendPairingCompletion(send: SendStream, receive: RecvStream) async throws {
        try await write(Packet(kind: "complete"), to: send)
        let receipt = try await read(from: receive)
        guard receipt.kind == "receipt" else { throw RemotePairingError.invalidInvitation }
        try await send.finish()
    }

    static func acknowledgePairingCompletion(send: SendStream, receive: RecvStream) async throws {
        try await write(Packet(kind: "receipt"), to: send)
        let remaining = try await receive.read(sizeLimit: 1)
        guard remaining.isEmpty else { throw RemotePairingError.invalidInvitation }
    }

    static nonisolated func read(from stream: RecvStream, limit: Int = 16384) async throws -> Packet {
        let header = try await stream.readExact(size: 4)
        let length = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard length > 0, length <= limit else { throw RemotePairingError.invalidInvitation }
        return try JSONDecoder().decode(Packet.self, from: await stream.readExact(size: length))
    }
}

@MainActor
private final class PairingWaiter<Value: Sendable> {
    var continuation: CheckedContinuation<Value, Error>?
    var operation: Task<Void, Never>?
    var timeout: Task<Void, Never>?

    func finish(_ result: Result<Value, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        operation?.cancel()
        timeout?.cancel()
        operation = nil
        timeout = nil
        continuation.resume(with: result)
    }
}
