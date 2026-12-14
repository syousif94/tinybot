import Foundation
import IrohLib
import os

/// Data plane for one authenticated session. Reads, heartbeats, liveness and writes run off the main actor
/// so UI or ARKit stalls cannot starve the connection; only decoded messages hop to the main actor.
nonisolated final class RemoteIrohLink: @unchecked Sendable {
    typealias Packet = RemoteControlIrohSession.Packet

    enum Inbound: Sendable {
        case message(Data)
        case video(Data)
    }

    struct Events: Sendable {
        var ready: @MainActor @Sendable () -> Void
        var needsKeyframe: @MainActor @Sendable () -> Void
        var relayChanged: @MainActor @Sendable (Bool) -> Void
        var failed: @MainActor @Sendable (String) -> Void
        var closed: @MainActor @Sendable (String) -> Void
    }

    private struct State {
        var lastReceived = ProcessInfo.processInfo.systemUptime
        var lease: UInt64 = 0
        var waitingForKeyframe = true
        var telemetry: RemoteIrohWriter?
        var video: RemoteIrohWriter?
        var tasks: [Task<Void, Never>] = []
        var finished = false
    }

    static let livenessTimeout: TimeInterval = 8
    private static let logger = Logger(subsystem: "com.robocar.iroh", category: "session")

    let connection: Connection
    let inbound: AsyncStream<Inbound>
    private let inbox: AsyncStream<Inbound>.Continuation
    private let stream: BiStream
    private let isRobot: Bool
    private let events: Events
    private let control: RemoteIrohWriter
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(connection: Connection, stream: BiStream, isRobot: Bool, events: Events) {
        self.connection = connection
        self.stream = stream
        self.isRobot = isRobot
        self.events = events
        (inbound, inbox) = AsyncStream.makeStream(of: Inbound.self)
        let failure = FailureRelay()
        control = RemoteIrohWriter(stream: stream.send(), channel: "control", limit: 128 * 1024, lossy: false,
                                   writeTimeout: UInt64(Self.livenessTimeout * 1_000_000_000),
                                   failed: { failure.fail($0) })
        failure.link = self
    }

    func start() {
        spawn { [self] in await read(stream.recv(), channel: "control") }
        spawn { [self] in await setUpChannels() }
        spawn { [self] in await heartbeat() }
        spawn { [self] in
            let reason = await connection.closed()
            guard finish() else { return }
            Self.logger.error("Session closed by transport: \(reason, privacy: .public)")
            Task { @MainActor in events.closed(reason) }
        }
    }

    func cancel() {
        let (tasks, telemetry, video) = state.withLock { state in
            state.finished = true
            defer { state.tasks.removeAll() }
            return (state.tasks, state.telemetry, state.video)
        }
        tasks.forEach { $0.cancel() }
        control.cancel(); telemetry?.cancel(); video?.cancel()
        inbox.finish()
    }

    func sendMessage(_ data: Data) {
        let (lease, telemetry) = state.withLock { ($0.lease, $0.telemetry) }
        let packet = Packet(kind: "message", payload: data, lease: lease)
        if isRobot { telemetry?.enqueue(packet) } else { control.enqueue(packet) }
    }

    /// Returns true when the encoder should produce a keyframe.
    func sendVideo(_ data: Data, keyframe: Bool) -> Bool {
        guard let video = state.withLock({ $0.video }) else { return false }
        if state.withLock({ $0.waitingForKeyframe }) && !keyframe { return true }
        var needsKeyframe = false
        if video.queuedBytes > 512 * 1024 {
            video.dropQueued()
            state.withLock { $0.waitingForKeyframe = true }
            needsKeyframe = true
            if !keyframe { return true }
        }
        if keyframe { state.withLock { $0.waitingForKeyframe = false } }
        video.enqueue(Packet(kind: "video", payload: data))
        return needsKeyframe
    }

    fileprivate func fail(_ cause: String) {
        guard finish() else { return }
        Self.logger.error("Session failed: \(cause, privacy: .public); close reason: \(self.connection.closeReason() ?? "none", privacy: .public)")
        Task { @MainActor in events.failed(cause) }
    }

    private func finish() -> Bool {
        state.withLock { state in
            guard !state.finished else { return false }
            state.finished = true
            return true
        }
    }

    private func spawn(_ operation: @escaping @Sendable () async -> Void) {
        let task = Task<Void, Never>.detached { await operation() }
        let cancelled = state.withLock { state in
            if !state.finished { state.tasks.append(task) }
            return state.finished
        }
        if cancelled { task.cancel() }
    }

    private func setUpChannels() async {
        do {
            if isRobot {
                let telemetryStream = try await connection.openUni()
                try await RemoteControlIrohSession.write(Packet(kind: "telemetry"), to: telemetryStream)
                let videoStream = try await connection.openUni()
                try await RemoteControlIrohSession.write(Packet(kind: "video"), to: videoStream)
                let failure = FailureRelay()
                failure.link = self
                let telemetry = RemoteIrohWriter(stream: telemetryStream, channel: "telemetry", limit: 8 * 1024 * 1024,
                                                 lossy: true, writeTimeout: 4_000_000_000, failed: { failure.fail($0) })
                let video = RemoteIrohWriter(stream: videoStream, channel: "video", limit: 4 * 1024 * 1024,
                                             lossy: true, writeTimeout: 2_000_000_000, failed: { failure.fail($0) }) { [weak self] in
                    guard let self else { return }
                    self.state.withLock { $0.waitingForKeyframe = true }
                    Task { @MainActor in self.events.needsKeyframe() }
                }
                let installed = state.withLock { state in
                    guard !state.finished else { return false }
                    state.telemetry = telemetry
                    state.video = video
                    return true
                }
                guard installed else { telemetry.cancel(); video.cancel(); return }
                Task { @MainActor in events.ready() }
            } else {
                Task { @MainActor in events.ready() }
                var channels = Set<String>()
                for _ in 0..<2 {
                    let incoming = try await connection.acceptUni()
                    let header = try await RemoteControlIrohSession.read(from: incoming)
                    guard ["telemetry", "video"].contains(header.kind), channels.insert(header.kind).inserted else {
                        throw RemotePairingError.invalidInvitation
                    }
                    spawn { [self] in await read(incoming, channel: header.kind) }
                }
            }
        } catch {
            if !Task.isCancelled { fail("stream setup: \(error.localizedDescription)") }
        }
    }

    private func read(_ stream: RecvStream, channel: String) async {
        do {
            while !Task.isCancelled {
                let packet = try await RemoteControlIrohSession.read(from: stream, limit: channel == "control" ? 128 * 1024 : 8 * 1024 * 1024)
                let now = ProcessInfo.processInfo.systemUptime
                state.withLock { $0.lastReceived = max($0.lastReceived, now) }
                switch (channel, packet.kind) {
                case ("control", "heartbeat"):
                    if !isRobot { state.withLock { $0.lease = packet.lease ?? 0 } }
                case ("control", "message") where isRobot:
                    guard let issued = packet.lease, let data = packet.payload else { continue }
                    let nowMs = UInt64(now * 1000)
                    guard issued <= nowMs, nowMs - issued < 750 else { continue }
                    inbox.yield(.message(data))
                case ("telemetry", "message") where !isRobot:
                    if let data = packet.payload { inbox.yield(.message(data)) }
                case ("video", "video") where !isRobot:
                    if let data = packet.payload { inbox.yield(.video(data)) }
                default:
                    throw RemotePairingError.invalidInvitation
                }
            }
        } catch {
            if !Task.isCancelled { fail("\(channel) read: \(error.localizedDescription)") }
        }
    }

    private func heartbeat() async {
        var lastTick = ProcessInfo.processInfo.systemUptime
        var relay: Bool?
        while !Task.isCancelled {
            let now = ProcessInfo.processInfo.systemUptime
            let stall = now - lastTick - 0.25
            lastTick = now
            let (lastReceived, lease) = state.withLock { state in
                // A suspended process (background, App Nap) could not read either; don't count that time.
                if stall > 1 { state.lastReceived += stall }
                if isRobot { state.lease = UInt64(now * 1000) }
                return (state.lastReceived, state.lease)
            }
            if stall > 1 { Self.logger.info("Heartbeat delayed \(String(format: "%.1f", stall), privacy: .public)s") }
            let paths = connection.paths()
            if now - lastReceived > Self.livenessTimeout {
                let summary = paths.map { "\($0.isSelected ? "*" : "")\($0.isRelay ? "relay" : $0.remoteAddr) rtt \($0.rttMs)ms" }
                fail(String(format: "no packets for %.1fs; paths: ", now - lastReceived) + summary.joined(separator: ", "))
                return
            }
            control.enqueue(Packet(kind: "heartbeat", lease: lease))
            let selectedRelay = paths.first { $0.isSelected }?.isRelay ?? false
            if relay != selectedRelay {
                relay = selectedRelay
                Task { @MainActor in events.relayChanged(selectedRelay) }
            }
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
        }
    }
}

/// Lets writers created before `self` is fully initialized report failures back to the link.
nonisolated private final class FailureRelay: @unchecked Sendable {
    weak var link: RemoteIrohLink?
    func fail(_ cause: String) { link?.fail(cause) }
}

/// Ordered, thread-safe stream writer. Lossy writers drop queued data on stalls/overflow instead of failing.
nonisolated final class RemoteIrohWriter: @unchecked Sendable {
    typealias Packet = RemoteControlIrohSession.Packet

    private struct State {
        var queue: [Packet] = []
        var queuedBytes = 0
        var draining = false
        var cancelled = false
        var task: Task<Void, Never>?
    }

    private static let logger = Logger(subsystem: "com.robocar.iroh", category: "session")
    private let stream: SendStream
    private let channel: String
    private let limit: Int
    private let lossy: Bool
    private let writeTimeout: UInt64
    private let failed: @Sendable (String) -> Void
    private let dropped: @Sendable () -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())

    var queuedBytes: Int { state.withLock { $0.queuedBytes } }

    init(stream: SendStream, channel: String, limit: Int, lossy: Bool, writeTimeout: UInt64,
         failed: @escaping @Sendable (String) -> Void, dropped: @escaping @Sendable () -> Void = {}) {
        self.stream = stream
        self.channel = channel
        self.limit = limit
        self.lossy = lossy
        self.writeTimeout = writeTimeout
        self.failed = failed
        self.dropped = dropped
    }

    // Approximates the framed size (base64 payload + JSON envelope) without encoding on the caller's thread.
    private static func estimate(_ packet: Packet) -> Int { (packet.payload?.count ?? 0) * 4 / 3 + 256 }

    func enqueue(_ packet: Packet) {
        let size = Self.estimate(packet)
        enum Outcome { case queued(start: Bool), overflow, droppedQueue(start: Bool), ignored }
        let outcome: Outcome = state.withLock { state in
            guard !state.cancelled else { return .ignored }
            var cleared = false
            if state.queuedBytes + size > limit {
                guard lossy else { return .overflow }
                state.queue.removeAll()
                state.queuedBytes = 0
                cleared = true
                guard size <= limit else { return .droppedQueue(start: false) }
            }
            state.queue.append(packet)
            state.queuedBytes += size
            let start = !state.draining
            state.draining = true
            return cleared ? .droppedQueue(start: start) : .queued(start: start)
        }
        switch outcome {
        case .ignored: return
        case .overflow: failed("\(channel) queue overflow")
        case .queued(let start):
            if start { startDraining() }
        case .droppedQueue(let start):
            Self.logger.info("\(self.channel, privacy: .public) queue overflow; dropped queued data")
            dropped()
            if start { startDraining() }
        }
    }

    func dropQueued() {
        state.withLock { $0.queue.removeAll(); $0.queuedBytes = 0 }
    }

    func cancel() {
        let task = state.withLock { state in
            state.cancelled = true
            state.queue.removeAll()
            state.queuedBytes = 0
            return state.task
        }
        task?.cancel()
    }

    private func startDraining() {
        let task = Task.detached { [self] in await drain() }
        let cancelled = state.withLock { state in
            state.task = task
            return state.cancelled
        }
        if cancelled { task.cancel() }
    }

    private func next() -> Packet? {
        state.withLock { state in
            guard !state.cancelled, !state.queue.isEmpty else {
                state.draining = false
                return nil
            }
            let packet = state.queue.removeFirst()
            state.queuedBytes = max(0, state.queuedBytes - Self.estimate(packet))
            return packet
        }
    }

    private func drain() async {
        while !Task.isCancelled, let packet = next() {
            guard let data = try? RemoteControlIrohSession.frame(packet) else {
                if lossy { continue }
                stop()
                failed("\(channel) frame too large")
                return
            }
            let timeout = Task.detached { [self] in
                do { try await Task.sleep(nanoseconds: writeTimeout) } catch { return }
                if lossy {
                    Self.logger.info("\(self.channel, privacy: .public) write stalled; dropping queued data")
                    dropQueued()
                    dropped()
                } else {
                    failed("\(channel) write stalled")
                }
            }
            do {
                try await stream.writeAll(buf: data)
                timeout.cancel()
            } catch {
                timeout.cancel()
                stop()
                if !Task.isCancelled { failed("\(channel) write: \(error.localizedDescription)") }
                return
            }
        }
    }

    private func stop() { state.withLock { $0.draining = false; $0.cancelled = true } }
}
