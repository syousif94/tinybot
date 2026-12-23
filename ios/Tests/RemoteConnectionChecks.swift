import Foundation
import Security
import IrohLib
import os

@main
struct RemoteConnectionChecks {
    @MainActor
    static func main() async throws {
        let relayOnly = CommandLine.arguments.contains("--relay-only")
        let secret = SecretKey.generate().toBytes()
        let host = try await Endpoint.bind(options: EndpointOptions(preset: relayOnly ? presetN0() : presetMinimal(), secretKey: secret,
                                                                    alpns: [RemoteControlIrohSession.alpn]))
        let controller = try await Endpoint.bind(options: EndpointOptions(preset: relayOnly ? presetN0() : presetMinimal()))
        if relayOnly {
            try await RemoteControlIrohSession.withPairingTimeout { await host.online() }
            print("PASS: host relay ready")
        }
        let timeoutStarted = ProcessInfo.processInfo.systemUptime
        do {
            try await RemoteControlIrohSession.withPairingTimeout(nanoseconds: 20_000_000) {
                await withCheckedContinuation { continuation in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { continuation.resume() }
                }
            }
            fatalError("Uncancellable operation did not time out")
        } catch RemoteControlIrohSession.PairingTimeout.elapsed {}
        precondition(ProcessInfo.processInfo.systemUptime - timeoutStarted < 0.4)
        let success = try await RemoteControlIrohSession.withPairingTimeout { 42 }
        precondition(success == 42)
        print("PASS: pairing deadline returns without waiting for uncancellable work")
        let cancelledDial = Task {
            try await RemoteControlIrohSession.withPairingTimeout {
                await withCheckedContinuation { continuation in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { continuation.resume() }
                }
            }
        }
        await Task.yield()
        let cancelledAt = ProcessInfo.processInfo.systemUptime
        cancelledDial.cancel()
        do {
            try await cancelledDial.value
            fatalError("Cancelled dial completed successfully")
        } catch is CancellationError {}
        precondition(ProcessInfo.processInfo.systemUptime - cancelledAt < 0.4)
        print("PASS: cancelling a pending dial returns promptly")
        #if DEBUG
        await RemoteControlIrohSession.runDiscoveryReconnectChecks()
        #endif

        let record = RemoteLocalDiscovery.record(for: host.addr())!
        let discoveredTicket = RemoteLocalDiscovery.ticket(from: record)!
        let discoveredID = try EndpointTicket.fromString(str: discoveredTicket).endpointAddr().id()
        precondition(discoveredID == host.id())
        var invalid = NetService.dictionary(fromTXTRecord: record)
        invalid["id"] = Data(controller.id().description.utf8)
        precondition(RemoteLocalDiscovery.ticket(from: NetService.data(fromTXTRecord: invalid)) == nil)
        invalid = NetService.dictionary(fromTXTRecord: record)
        invalid["ticket0"] = nil
        precondition(RemoteLocalDiscovery.ticket(from: NetService.data(fromTXTRecord: invalid)) == nil)
        precondition(RemoteLocalDiscovery.ticket(from: Data(repeating: 0, count: 4097)) == nil)
        precondition(RemoteLocalDiscovery.record(for: EndpointAddr(id: host.id(), relayUrl: nil, addresses: [])) == nil)
        print("PASS: Bonjour ticket round trip and malformed/identity-mismatched records rejected")

        let advertiser = RemoteLocalDiscovery()
        let browser = RemoteLocalDiscovery()
        var localAddress: EndpointAddr?
        if CommandLine.arguments.contains("--bonjour") {
            browser.start(endpoint: controller, advertising: false)
            advertiser.start(endpoint: host, advertising: true)
            localAddress = try await RemoteControlIrohSession.withPairingTimeout {
                while true {
                    if let address = await browser.address(for: host.id().description) { return address }
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
            }
            print("PASS: live Bonjour advertisement discovered without QR or Internet lookup")
        }
        defer { advertiser.stop(); browser.stop() }
        let ticket = try EndpointTicket.fromAddr(addr: host.addr()).description
        let invitation = try RemotePairingInvitation(ticket: ticket, name: "Test robot", role: .robot)
        let parsed = try RemotePairingInvitation.decode(invitation.encoded, localID: controller.id().description, role: .controller)
        precondition(parsed.ticket == ticket && parsed.token == invitation.token)
        do {
            _ = try RemotePairingInvitation.decode(invitation.encoded, localID: host.id().description, role: .controller)
            fatalError("Self pairing accepted")
        } catch {}
        do {
            _ = try RemotePairingInvitation.decode(invitation.encoded, localID: controller.id().description,
                                                   role: .controller, now: Date().addingTimeInterval(RemotePairingInvitation.lifetime + 1))
            fatalError("Expired invitation accepted")
        } catch {}

        let service = "com.robocar.iroh.test.\(UUID().uuidString)"
        defer {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: service] as CFDictionary)
        }
        do {
            let store = try RemotePeerStore(service: service)
            let peer = RemotePeer(id: host.id().description, name: "Test robot", role: .robot, ticket: ticket, pairedAt: Date())
            try store.remember(peer)
            precondition(store.selectedHostID == nil)
            try store.selectHost(peer.id)
            let restored = try RemotePeerStore(service: service)
            precondition(restored.secret == store.secret && restored.peer(peer.id) == peer)
            precondition(restored.selectedHostID == peer.id)
            let otherPeer = RemotePeer(id: controller.id().description, name: "Other robot", role: .robot,
                                       ticket: try EndpointTicket.fromAddr(addr: controller.addr()).description, pairedAt: Date())
            try restored.remember(otherPeer)
            precondition(restored.selectedHostID == peer.id)
            try restored.remove(otherPeer.id)
            precondition(restored.selectedHostID == peer.id)
            var renamed = peer
            renamed.name = "Renamed robot"
            try restored.remember(renamed)
            precondition(restored.peer(peer.id)?.name == renamed.name && restored.selectedHostID == peer.id)
            try restored.remove(peer.id)
            let removed = try RemotePeerStore(service: service)
            precondition(removed.secret == store.secret && removed.peers.isEmpty && removed.selectedHostID == nil)
            print("PASS: Keychain last-connected selection, name refresh, persistence and removal")
        } catch RemotePairingError.storage(errSecMissingEntitlement) {
            print("SKIP: Keychain checks require a provisioned Catalyst app (-34018)")
        }

        let server = Task {
            guard let incoming = await host.acceptNext() else { fatalError("Missing incoming connection") }
            let connection = try await incoming.accept().connect()
            precondition(connection.remoteId() == controller.id())
            let stream = try await connection.acceptBi()
            let packet = try await RemoteControlIrohSession.read(from: stream.recv())
            precondition(packet.kind == "test" && packet.payload == Data("hello".utf8))
            try await RemoteControlIrohSession.write(packet, to: stream.send())
            try await RemoteControlIrohSession.sendPairingCompletion(send: stream.send(), receive: stream.recv())
            _ = await connection.closed()
        }
        let dialAddress = relayOnly
            ? EndpointAddr(id: host.id(), relayUrl: host.addr().relayUrl(), addresses: [])
            : (localAddress ?? host.addr())
        if relayOnly { precondition(dialAddress.relayUrl() != nil) }
        let connection = try await RemoteControlIrohSession.withPairingTimeout {
            try await controller.connect(addr: dialAddress, alpn: RemoteControlIrohSession.alpn)
        }
        if relayOnly { print("PASS: relay-only connection established") }
        precondition(connection.remoteId() == host.id())
        let stream = try await connection.openBi()
        try await RemoteControlIrohSession.write(.init(kind: "test", payload: Data("hello".utf8)), to: stream.send())
        let echoed = try await RemoteControlIrohSession.read(from: stream.recv())
        precondition(echoed.kind == "test" && echoed.payload == Data("hello".utf8))
        let complete = try await RemoteControlIrohSession.read(from: stream.recv())
        precondition(complete.kind == "complete")
        try await RemoteControlIrohSession.acknowledgePairingCompletion(send: stream.send(), receive: stream.recv())
        print("PASS: pairing completion is acknowledged before connection closes")
        try connection.close(errorCode: 0, reason: Data())
        try await server.value

        let stalledServer = Task {
            guard let incoming = await host.acceptNext() else { fatalError("Missing stalled connection") }
            let connection = try await incoming.accept().connect()
            _ = await connection.closed()
        }
        let stalled = try await RemoteControlIrohSession.withPairingTimeout {
            try await controller.connect(addr: dialAddress, alpn: RemoteControlIrohSession.alpn)
        }
        let lossyFailures = OSAllocatedUnfairLock(initialState: [String]())
        let lossyDrops = OSAllocatedUnfairLock(initialState: 0)
        let strictFailures = OSAllocatedUnfairLock(initialState: [String]())
        let chunk = RemoteControlIrohSession.Packet(kind: "video", payload: Data(count: 3 * 1024 * 1024))
        let lossy = RemoteIrohWriter(stream: try await stalled.openUni(), channel: "video", limit: 8 * 1024 * 1024,
                                     lossy: true, writeTimeout: 200_000_000,
                                     failed: { cause in lossyFailures.withLock { $0.append(cause) } },
                                     dropped: { lossyDrops.withLock { $0 += 1 } })
        for _ in 0..<3 { lossy.enqueue(chunk) }
        let strict = RemoteIrohWriter(stream: try await stalled.openUni(), channel: "control", limit: 16 * 1024 * 1024,
                                      lossy: false, writeTimeout: 200_000_000,
                                      failed: { cause in strictFailures.withLock { $0.append(cause) } })
        for _ in 0..<2 { strict.enqueue(chunk) }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let lossyResult = (lossyFailures.withLock { $0 }, lossyDrops.withLock { $0 })
        let strictResult = strictFailures.withLock { $0 }
        precondition(lossyResult.0.isEmpty && lossyResult.1 > 0, "lossy writer: \(lossyResult)")
        precondition(strictResult.contains("control write stalled"), "strict writer: \(strictResult)")
        lossy.cancel(); strict.cancel()
        try stalled.close(errorCode: 0, reason: Data())
        try await stalledServer.value
        print("PASS: stalled video/telemetry drop data without failing; stalled control fails the session")

        let linkServer = Task { () -> (Connection, BiStream) in
            guard let incoming = await host.acceptNext() else { fatalError("Missing link connection") }
            let connection = try await incoming.accept().connect()
            return (connection, try await connection.acceptBi())
        }
        let linkConnection = try await RemoteControlIrohSession.withPairingTimeout {
            try await controller.connect(addr: dialAddress, alpn: RemoteControlIrohSession.alpn)
        }
        let linkFailures = OSAllocatedUnfairLock(initialState: [String]())
        let delivered = OSAllocatedUnfairLock(initialState: 0)
        func events(_ side: String) -> RemoteIrohLink.Events {
            .init(ready: {}, needsKeyframe: {}, relayChanged: { _ in },
                  failed: { cause in linkFailures.withLock { $0.append("\(side): \(cause)") } },
                  closed: { reason in linkFailures.withLock { $0.append("\(side) closed: \(reason)") } })
        }
        let controllerLink = RemoteIrohLink(connection: linkConnection, stream: try await linkConnection.openBi(),
                                            isRobot: false, events: events("controller"))
        controllerLink.start()
        let (robotConnection, robotStream) = try await RemoteControlIrohSession.withPairingTimeout { try await linkServer.value }
        let robotLink = RemoteIrohLink(connection: robotConnection, stream: robotStream, isRobot: true, events: events("robot"))
        robotLink.start()
        let consumer = Task.detached {
            for await item in robotLink.inbound { if case .message = item { delivered.withLock { $0 += 1 } } }
        }
        // Block the main actor past the liveness timeout; heartbeats and leases must keep flowing.
        Thread.sleep(forTimeInterval: RemoteIrohLink.livenessTimeout + 2)
        try await Task.sleep(nanoseconds: 300_000_000)
        controllerLink.sendMessage(Data("drive".utf8))
        try await Task.sleep(nanoseconds: 500_000_000)
        let linkResult = (linkFailures.withLock { $0 }, delivered.withLock { $0 })
        precondition(linkResult.0.isEmpty && linkResult.1 == 1, "link across main stall: \(linkResult)")
        controllerLink.cancel(); robotLink.cancel(); consumer.cancel()
        try linkConnection.close(errorCode: 0, reason: Data())
        print("PASS: session heartbeats, leases and delivery survive a blocked main actor")

        let originalID = host.id()
        try await host.close()
        let restarted = try await Endpoint.bind(options: EndpointOptions(preset: presetMinimal(), secretKey: secret))
        precondition(restarted.id() == originalID)
        try await restarted.close()
        try await controller.close()
        print("PASS: QR validation, stable identity, authenticated Iroh framing round trip")
    }
}