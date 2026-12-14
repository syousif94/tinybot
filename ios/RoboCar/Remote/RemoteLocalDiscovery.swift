import Foundation
import IrohLib
import OSLog

@MainActor
final class RemoteLocalDiscovery: NSObject, NetServiceDelegate, NetServiceBrowserDelegate {
    static let serviceType = "_robocar-remote._udp."
    private static let logger = Logger(subsystem: "com.robocar.iroh", category: "discovery")
    var onDiscovered: ((String) -> Void)?
    private var publisher: NetService?
    private var browser: NetServiceBrowser?
    private var services: [NetService] = []
    private var tickets: [NetService: String] = [:]
    private var refresh: Task<Void, Never>?
    private var retries: [ObjectIdentifier: Task<Void, Never>] = [:]

    func start(endpoint: Endpoint, advertising: Bool) {
        stop()
        if advertising {
            refresh = Task { [weak self] in
                while !Task.isCancelled {
                    self?.advertise(Self.canonical(endpoint.addr()))
                    do { try await Task.sleep(nanoseconds: 2_000_000_000) }
                    catch { return }
                }
            }
        }
        startBrowsing()
    }

    private func startBrowsing() {
        browser?.delegate = nil
        browser?.stop()
        let browser = NetServiceBrowser()
        self.browser = browser
        browser.delegate = self
        browser.searchForServices(ofType: Self.serviceType, inDomain: "local.")
    }

    func stop() {
        refresh?.cancel()
        refresh = nil
        retries.values.forEach { $0.cancel() }
        retries.removeAll()
        publisher?.delegate = nil
        publisher?.stop()
        publisher = nil
        browser?.delegate = nil
        browser?.stop()
        browser = nil
        for service in services {
            service.delegate = nil
            service.stopMonitoring()
            service.stop()
        }
        services.removeAll()
        tickets.removeAll()
    }

    var discoveredIDs: [String] {
        tickets.values.compactMap { try? EndpointTicket.fromString(str: $0).endpointAddr().id().description }
    }

    func address(for id: String) -> EndpointAddr? {
        for ticket in tickets.values {
            if let address = try? EndpointTicket.fromString(str: ticket).endpointAddr(),
               address.id().description == id { return address }
        }
        return nil
    }

    /// Private IPv4 first so the advertised port and TXT record stay stable between refreshes.
    static func canonical(_ address: EndpointAddr) -> EndpointAddr {
        let sorted = address.directAddresses().sorted { (rank($0), $0) < (rank($1), $1) }
        return EndpointAddr(id: address.id(), relayUrl: address.relayUrl(), addresses: sorted)
    }

    private static func rank(_ socket: String) -> Int {
        if socket.hasPrefix("[") { return 2 }
        let octets = socket.split(separator: ".").prefix(2).compactMap { Int($0) }
        guard octets.count == 2 else { return 1 }
        let isPrivate = octets[0] == 10 || (octets[0] == 192 && octets[1] == 168)
            || (octets[0] == 172 && (16...31).contains(octets[1]))
        return isPrivate ? 0 : 1
    }

    static func record(for address: EndpointAddr) -> Data? {
        guard !address.directAddresses().isEmpty,
              let ticket = try? EndpointTicket.fromAddr(addr: address).description,
              ticket.utf8.count <= 3000 else { return nil }
        let bytes = Array(ticket.utf8)
        var fields = ["v": Data("1".utf8), "id": Data(address.id().description.utf8)]
        let count = (bytes.count + 199) / 200
        fields["count"] = Data(String(count).utf8)
        for index in 0..<count {
            fields["ticket\(index)"] = Data(bytes[(index * 200)..<min(bytes.count, (index + 1) * 200)])
        }
        return NetService.data(fromTXTRecord: fields)
    }

    static func ticket(from data: Data) -> String? {
        guard data.count <= 4096 else { return nil }
        let fields = NetService.dictionary(fromTXTRecord: data)
        guard fields["v"] == Data("1".utf8),
              let idData = fields["id"], let id = String(data: idData, encoding: .utf8),
              let countData = fields["count"], let countText = String(data: countData, encoding: .utf8),
              let count = Int(countText), (1...15).contains(count) else { return nil }
        var bytes = Data()
        for index in 0..<count {
            guard let part = fields["ticket\(index)"], !part.isEmpty, part.count <= 200 else { return nil }
            bytes.append(part)
        }
        guard let ticket = String(data: bytes, encoding: .utf8),
              let address = try? EndpointTicket.fromString(str: ticket).endpointAddr(),
              address.id().description == id, !address.directAddresses().isEmpty else { return nil }
        return ticket
    }

    private func advertise(_ address: EndpointAddr) {
        guard let record = Self.record(for: address),
              let socket = address.directAddresses().first,
              let port = URLComponents(string: "udp://\(socket)")?.port,
              (1...65535).contains(port) else { return }
        if publisher?.port != port {
            publisher?.delegate = nil
            publisher?.stop()
            let service = NetService(domain: "local.", type: Self.serviceType,
                                     name: String(address.id().description.prefix(32)), port: Int32(port))
            publisher = service
            service.delegate = self
            service.setTXTRecord(record)
            service.publish()
        } else if publisher?.txtRecordData() != record {
            publisher?.setTXTRecord(record)
        }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard browser === self.browser, services.count < 64, !services.contains(service) else { return }
        services.append(service)
        service.delegate = self
        service.startMonitoring()
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        guard browser === self.browser, let index = services.firstIndex(of: service) else { return }
        let removed = services.remove(at: index)
        tickets[removed] = nil
        retries.removeValue(forKey: ObjectIdentifier(removed))?.cancel()
        removed.delegate = nil
        removed.stopMonitoring()
        removed.stop()
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        if let data = sender.txtRecordData() { netService(sender, didUpdateTXTRecord: data) }
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        Self.logger.info("Bonjour resolve failed: \(String(describing: errorDict), privacy: .public)")
        retry(sender, after: 3) { [weak self] in
            guard let self, self.services.contains(sender), self.tickets[sender] == nil else { return }
            sender.resolve(withTimeout: 5)
        }
    }

    func netService(_ sender: NetService, didUpdateTXTRecord data: Data) {
        guard services.contains(sender) else { return }
        guard let ticket = Self.ticket(from: data) else { tickets[sender] = nil; return }
        guard tickets[sender] != ticket else { return }
        Self.logger.info("Bonjour \(self.tickets[sender] == nil ? "found" : "updated", privacy: .public) \(sender.name, privacy: .public)")
        tickets[sender] = ticket
        if let address = try? EndpointTicket.fromString(str: ticket).endpointAddr() {
            onDiscovered?(address.id().description)
        }
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        Self.logger.error("Bonjour publication failed: \(String(describing: errorDict), privacy: .public)")
        if sender === publisher { sender.stop(); publisher = nil }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        Self.logger.error("Bonjour browsing unavailable: \(String(describing: errorDict), privacy: .public)")
        retry(browser, after: 5) { [weak self] in
            guard let self, self.browser === browser else { return }
            self.startBrowsing()
        }
    }

    private func retry(_ owner: AnyObject, after seconds: UInt64, _ action: @escaping @MainActor () -> Void) {
        let key = ObjectIdentifier(owner)
        retries[key]?.cancel()
        retries[key] = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            self?.retries[key] = nil
            action()
        }
    }
}