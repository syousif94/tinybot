//
//  RemoteControlClientService.swift
//  RoboCar
//

import Foundation
import UIKit

final class RemoteControlClientService: NSObject {
    var onStatusChanged: ((String) -> Void)?
    var onMessage: ((RemoteMessage) -> Void)?
    var onVideoFrameImage: ((UIImage) -> Void)?
    var onVideoFrameSize: ((CGSize) -> Void)?
    var onConnected: (() -> Void)?
    var onDisconnected: (() -> Void)?

        private let transport = RemoteControlIrohSession.shared
        private let video = RemoteVideoCodec()
        private var sequence: UInt64 = 0
        var isConnected: Bool { transport.role == .controller && transport.isConnected }

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(statusChanged), name: .remotePeersChanged, object: nil)
    }

    func start(videoView: RemoteVideoView) {
        transport.start(role: .controller)
        video.view = videoView
        video.onFrame = { [weak self] size in self?.onVideoFrameSize?(size) }
        transport.onMessage = { [weak self] data in
            guard let message = try? JSONDecoder().decode(RemoteMessage.self, from: data) else { return }
            RemoteCommsLog.shared.record(message, outgoing: false)
            self?.onMessage?(message)
        }
        transport.onVideo = { [weak self] data in self?.video.display(data) }
        transport.onConnected = { [weak self, weak transport] in
            let peer = transport?.connectedPeer
            RemoteConnectionHistory.shared.connected(to: peer)
            RemoteCommsLog.shared.note("Connected to \(peer?.name ?? "robot")")
            self?.onConnected?()
        }
        transport.onDisconnected = { [weak self] in
            RemoteConnectionHistory.shared.disconnected()
            RemoteCommsLog.shared.note("Disconnected")
            self?.video.reset()
            self?.onDisconnected?()
        }
        transport.onNeedsKeyframe = nil
    }

    func connect(to peer: RemotePeer) { transport.connectToPeer(peer.id) }

    func connectSelectedHost() {
        Task {
            do {
                _ = try await transport.ready()
                transport.resumeAutomaticConnection()
            } catch { onStatusChanged?(error.localizedDescription) }
        }
    }

    func disconnect(sendStop: Bool = true) {
        transport.disconnect()
        video.reset()
    }

    func sendDrive(x: Float, y: Float) {
        var message = RemoteMessage(type: "drive")
        message.x = x
        message.y = y
        send(message)
    }

    func sendStopDrive() {
        send(RemoteMessage(type: "stopDrive"))
    }

    func sendNLCommand(_ text: String, commandID: UUID, modelAccess: AIModelAccess? = nil) {
        var message = RemoteMessage(type: "nlCommand")
        message.nlCommand = text
        message.modelAccess = modelAccess
        message.commandID = commandID
        send(message)
    }

    func sendStopNLCommand(commandID: UUID) {
        var message = RemoteMessage(type: "stopNLCommand")
        message.commandID = commandID
        send(message)
    }

    func restartVideo() {
        guard isConnected else { return }
        video.reset()
        send(RemoteMessage(type: "restartVideo"))
    }

    func send(_ message: RemoteMessage) {
        guard isConnected else { return }
        var outbound = message
        outbound.seq = sequence
        outbound.ts = Date().timeIntervalSince1970
        sequence += 1
        guard let data = try? JSONEncoder().encode(outbound) else { return }
        RemoteCommsLog.shared.record(outbound, outgoing: true)
        transport.sendMessage(data)
    }

    @objc private func statusChanged() { onStatusChanged?(transport.status) }
}
