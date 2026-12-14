import Foundation
import IrohLib

@MainActor
final class RobotModelSyncService {
    struct Frame: Codable {
        var kind: String
        var ids: [String]?
        var revision: RobotModelRevision?
        var hash: String?
        var size: Int?
        var bytes: Data?
    }

    private(set) var status = "Waiting for paired devices"
    private var connections: [String: Connection] = [:]
    private var loops: [String: Task<Void, Never>] = [:]
    private var endpoint: Endpoint?
    private var store: RemotePeerStore?
    private var discovery: RemoteLocalDiscovery?
    private var observer: NSObjectProtocol?
    private var dirty = Set<String>()
    private var libraryOverride: RobotModelLibrary?
    private var library: RobotModelLibrary { libraryOverride ?? RobotModelStorage.library }
    #if DEBUG
    private var testPeers = Set<String>()
    #endif

    private func trusted(_ id: String) -> Bool {
        #if DEBUG
        if testPeers.contains(id) { return true }
        #endif
        return store?.peer(id) != nil
    }

    func start(endpoint: Endpoint, store: RemotePeerStore, discovery: RemoteLocalDiscovery) {
        self.endpoint = endpoint
        self.store = store
        self.discovery = discovery
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .robotModelLibraryChanged, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.requestSync() }
            }
        }
        requestSync()
    }

    func stop() {
        loops.values.forEach { $0.cancel() }
        loops.removeAll()
        connections.values.forEach { try? $0.close(errorCode: 0, reason: Data("Sync stopped".utf8)) }
        connections.removeAll()
        endpoint = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    func remove(_ id: String) {
        loops.removeValue(forKey: id)?.cancel()
        if let connection = connections.removeValue(forKey: id) {
            try? connection.close(errorCode: 1, reason: Data("Pairing removed".utf8))
        }
        dirty.remove(id)
    }

    func requestSync() {
        guard let endpoint, let store else { return }
        for peer in store.peers {
            dirty.insert(peer.id)
            guard loops[peer.id] == nil else { continue }
            loops[peer.id] = Task { [weak self] in
                while let self, !Task.isCancelled, self.endpoint === endpoint, self.store?.peer(peer.id) != nil {
                    if self.connections[peer.id] == nil {
                        do {
                            let identity = try EndpointId.fromString(s: peer.id)
                            let address = self.discovery?.address(for: peer.id)
                                ?? EndpointAddr(id: identity, relayUrl: nil, addresses: [])
                            let connection = try await RemoteControlIrohSession.withPairingTimeout {
                                let connection = try await endpoint.connect(addr: address, alpn: RemoteControlIrohSession.alpn)
                                if Task.isCancelled { try? connection.close(errorCode: 1, reason: Data()); throw CancellationError() }
                                return connection
                            }
                            guard !Task.isCancelled, self.endpoint === endpoint, self.store?.peer(peer.id) != nil else {
                                try? connection.close(errorCode: 1, reason: Data()); return
                            }
                            guard self.connections[peer.id] == nil else {
                                try? connection.close(errorCode: 0, reason: Data()); continue
                            }
                            self.connections[peer.id] = connection
                            self.dirty.remove(peer.id)
                            do {
                                let stream = try await connection.openBi()
                                try await RemoteControlIrohSession.write(.init(kind: "modelSync/1"), to: stream.send())
                                try await self.exchange(connection, stream: stream, initiator: true)
                                self.status = "Synced with \(peer.name)"
                            } catch { self.status = "Sync with \(peer.name): \(error.localizedDescription)" }
                            if self.connections[peer.id] === connection { self.connections[peer.id] = nil }
                            try? connection.close(errorCode: 0, reason: Data())
                        } catch { self.status = "Waiting for \(peer.name)" }
                    }
                    do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
                }
            }
        }
    }

    func accept(_ connection: Connection, stream: BiStream) async throws {
        let id = connection.remoteId().description
        guard let endpoint, trusted(id), connections.count < 8 else { throw RemotePairingError.notPaired }
        if let existing = connections[id] {
            guard endpoint.id().description > id else { throw RemotePairingError.busy }
            try? existing.close(errorCode: 0, reason: Data("Duplicate sync".utf8))
        }
        connections[id] = connection
        defer { if connections[id] === connection { connections[id] = nil } }
        try await exchange(connection, stream: stream, initiator: false)
        status = "Model library synced"
    }

    private func exchange(_ connection: Connection, stream: BiStream, initiator: Bool) async throws {
        let timeout = Task {
            do { try await Task.sleep(nanoseconds: 300_000_000_000) } catch { return }
            try? connection.close(errorCode: 1, reason: Data("Sync timeout".utf8))
        }
        defer { timeout.cancel() }
        try library.migrate()
        if initiator {
            try await sendChanges(connection, stream: stream)
            try await receiveChanges(connection, stream: stream)
            try await RemoteControlIrohSession.acknowledgePairingCompletion(send: stream.send(), receive: stream.recv())
            try await stream.send().finish()
        } else {
            try await receiveChanges(connection, stream: stream)
            try await sendChanges(connection, stream: stream)
            let receipt = try await RemoteControlIrohSession.read(from: stream.recv())
            guard receipt.kind == "receipt" else { throw RemotePairingError.invalidInvitation }
            try await stream.send().finish()
            _ = try await stream.recv().read(sizeLimit: 1)
        }
    }

    private func check(_ connection: Connection) throws {
        guard !Task.isCancelled, endpoint != nil, trusted(connection.remoteId().description) else {
            throw RemotePairingError.notPaired
        }
    }

    private func send(_ frame: Frame, stream: SendStream, connection: Connection) async throws {
        try check(connection)
        let data = try JSONEncoder().encode(frame)
        guard data.count <= 12 * 1024 * 1024 else { throw RemotePairingError.invalidInvitation }
        var size = UInt32(data.count).bigEndian
        try await stream.writeAll(buf: withUnsafeBytes(of: &size) { Data($0) } + data)
    }

    private func read(_ stream: RecvStream, connection: Connection) async throws -> Frame {
        try check(connection)
        let header = try await stream.readExact(size: 4)
        let size = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard size > 0, size <= 12 * 1024 * 1024 else { throw RemotePairingError.invalidInvitation }
        let data = try await stream.readExact(size: size)
        try check(connection)
        return try JSONDecoder().decode(Frame.self, from: data)
    }

    private func sendChanges(_ connection: Connection, stream: BiStream) async throws {
        let inventory = try await read(stream.recv(), connection: connection)
        guard inventory.kind == "inventory", let ids = inventory.ids, ids.count <= 20000,
              ids.allSatisfy(RobotModelRevision.validID) else { throw RemotePairingError.invalidInvitation }
        var known = Set(ids)
        var remaining = try library.revisions().filter { !known.contains($0.id) }
        while !remaining.isEmpty {
            guard let index = remaining.firstIndex(where: { Set($0.parents).isSubset(of: known) }) else {
                throw RobotRigError.invalid("Incomplete revision history")
            }
            let revision = remaining.remove(at: index)
            try await send(Frame(kind: "revision", revision: revision), stream: stream.send(), connection: connection)
            let request = try await read(stream.recv(), connection: connection)
            guard request.kind == "assetNeeded" || request.kind == "assetPresent" else { throw RemotePairingError.invalidInvitation }
            if request.kind == "assetNeeded" {
                let url = try library.assetURL(revision.document.assetHash)
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size >= 20, size <= 100 * 1024 * 1024 else { throw RobotRigError.invalid("Invalid GLB size") }
                try await send(Frame(kind: "asset", hash: revision.document.assetHash, size: size), stream: stream.send(), connection: connection)
                var sent = 0
                while sent < size {
                    let data = try handle.read(upToCount: min(64 * 1024, size - sent)) ?? Data()
                    guard !data.isEmpty else { throw RobotRigError.invalid("Truncated model asset") }
                    try await send(Frame(kind: "chunk", bytes: data), stream: stream.send(), connection: connection)
                    sent += data.count
                }
            }
            let receipt = try await read(stream.recv(), connection: connection)
            guard receipt.kind == "stored" else { throw RemotePairingError.invalidInvitation }
            known.insert(revision.id)
        }
        try await send(Frame(kind: "done"), stream: stream.send(), connection: connection)
    }

    private func receiveChanges(_ connection: Connection, stream: BiStream) async throws {
        try await send(Frame(kind: "inventory", ids: try library.revisions().map(\.id)), stream: stream.send(), connection: connection)
        var transferred = 0
        for _ in 0...20000 {
            let frame = try await read(stream.recv(), connection: connection)
            if frame.kind == "done" { return }
            guard frame.kind == "revision", let revision = frame.revision else { throw RemotePairingError.invalidInvitation }
            try revision.validate()
            let hash = revision.document.assetHash
            let present = try library.isDeleted(revision.documentID) || library.isRevisionDeleted(revision.id) || library.containsAsset(hash)
            try await send(Frame(kind: present ? "assetPresent" : "assetNeeded"), stream: stream.send(), connection: connection)
            if !present {
                let header = try await read(stream.recv(), connection: connection)
                guard header.kind == "asset", header.hash == hash, let size = header.size,
                      size >= 20, size <= 100 * 1024 * 1024, transferred + size <= 512 * 1024 * 1024 else {
                    throw RobotRigError.invalid("Model transfer size limit exceeded")
                }
                let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                FileManager.default.createFile(atPath: temporary.path, contents: nil)
                defer { try? FileManager.default.removeItem(at: temporary) }
                let handle = try FileHandle(forWritingTo: temporary)
                defer { try? handle.close() }
                var received = 0
                while received < size {
                    let chunk = try await read(stream.recv(), connection: connection)
                    guard chunk.kind == "chunk", let bytes = chunk.bytes, !bytes.isEmpty,
                          bytes.count <= 64 * 1024, received + bytes.count <= size else { throw RemotePairingError.invalidInvitation }
                    try handle.write(contentsOf: bytes)
                    received += bytes.count
                }
                try handle.synchronize()
                let data = try Data(contentsOf: temporary, options: .mappedIfSafe)
                try RobotModelStorage.validateGLB(data)
                try library.installAsset(data, hash: hash)
                transferred += size
            }
            try check(connection)
            try library.insert(revision)
            try await send(Frame(kind: "stored"), stream: stream.send(), connection: connection)
        }
        throw RobotRigError.invalid("Too many model revisions")
    }

    #if DEBUG
    static func runChecks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ModelSyncChecks-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = RobotModelSyncService()
        let second = RobotModelSyncService()
        first.libraryOverride = RobotModelLibrary(root: root.appendingPathComponent("first"))
        second.libraryOverride = RobotModelLibrary(root: root.appendingPathComponent("second"))
        let host = try await Endpoint.bind(options: EndpointOptions(preset: presetMinimal(), alpns: [RemoteControlIrohSession.alpn]))
        let client = try await Endpoint.bind(options: EndpointOptions(preset: presetMinimal(), alpns: [RemoteControlIrohSession.alpn]))
        first.endpoint = client
        second.endpoint = host
        first.testPeers = [host.id().description]
        second.testPeers = [client.id().description]
        var json = Data("{\"asset\":{\"version\":\"2.0\"},\"scenes\":[{}],\"scene\":0}".utf8)
        while json.count % 4 != 0 { json.append(32) }
        var model = Data()
        for value: UInt32 in [0x46546C67, 2, UInt32(20 + json.count), UInt32(json.count), 0x4E4F534A] {
            var littleEndian = value.littleEndian
            model.append(withUnsafeBytes(of: &littleEndian) { Data($0) })
        }
        model.append(json)
        try RobotModelStorage.validateGLB(model)
        let hash = RobotModelRevision.digest(model)
        try first.library.installAsset(model, hash: hash)
        let base = try first.library.commit(RobotRigDocument(assetHash: hash), parent: nil, name: "Fixture", author: "First")
        func reconcile() async throws {
            let accepting = Task {
                guard let incoming = await host.acceptNext() else { throw RemotePairingError.cancelled }
                let connection = try await incoming.accept().connect()
                defer { try? connection.close(errorCode: 0, reason: Data()) }
                let stream = try await connection.acceptBi()
                let hello = try await RemoteControlIrohSession.read(from: stream.recv())
                guard hello.kind == "modelSync/1" else { throw RemotePairingError.invalidInvitation }
                try await second.accept(connection, stream: stream)
            }
            let connection = try await client.connect(addr: host.addr(), alpn: RemoteControlIrohSession.alpn)
            do {
                let stream = try await connection.openBi()
                try await RemoteControlIrohSession.write(.init(kind: "modelSync/1"), to: stream.send())
                try await first.exchange(connection, stream: stream, initiator: true)
                try? connection.close(errorCode: 0, reason: Data())
                try await accepting.value
            } catch {
                try? connection.close(errorCode: 1, reason: Data())
                accepting.cancel()
                throw error
            }
        }
        try await reconcile()
        let received = try second.library.revisions()
        precondition(received.map(\.id) == [base.id])
        let transferred = try Data(contentsOf: second.library.assetURL(hash))
        precondition(transferred == model)
        var left = base.document
        left.millimetersPerModelUnit = 2
        var right = base.document
        right.millimetersPerModelUnit = 3
        let leftVersion = try first.library.commit(left, parent: base, name: "Fixture", author: "First")
        let rightVersion = try second.library.commit(right, parent: base, name: "Fixture", author: "Second")
        try await reconcile()
        try await reconcile()
        for library in [first.library, second.library] {
            let all = try library.revisions()
            precondition(all.count == 3)
            precondition(Set(RobotModelRevision.heads(all).map(\.id)) == Set([leftVersion.id, rightVersion.id]))
        }
        let archive = try RobotModelArchive.export(leftVersion, library: first.library)
        defer { try? FileManager.default.removeItem(at: archive.deletingLastPathComponent()) }
        let imported = RobotModelLibrary(root: root.appendingPathComponent("archive"))
        let selected = try RobotModelArchive.importFile(archive, library: imported)
        _ = try RobotModelArchive.importFile(archive, library: imported)
        let archiveRevisions = try imported.revisions()
        precondition(selected.id == leftVersion.id && archiveRevisions.count == 2)
        try await host.close()
        try await client.close()
        print("PASS: real QUIC initial GLB/document sync, bidirectional conflicts, repeat sync deduplication, portable archive round-trip")
    }
    #endif
}