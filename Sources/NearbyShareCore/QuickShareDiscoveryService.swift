import Foundation
import CoreBluetooth
import Darwin

public struct DiscoveredQuickShareDevice: Identifiable, Equatable, Sendable {
    public let id: String
    public let serviceName: String
    public let name: String
    public let deviceType: QuickShareDeviceType
    public let host: String
    public let candidateHosts: [String]
    public let port: UInt16
    public let isContactsOnly: Bool
    public let lastSeen: Date

    public init(
        id: String,
        serviceName: String,
        name: String,
        deviceType: QuickShareDeviceType,
        host: String,
        candidateHosts: [String]? = nil,
        port: UInt16,
        isContactsOnly: Bool = false,
        lastSeen: Date = Date()
    ) {
        self.id = id
        self.serviceName = serviceName
        self.name = name
        self.deviceType = deviceType
        self.host = host
        self.candidateHosts = candidateHosts ?? [host]
        self.port = port
        self.isContactsOnly = isContactsOnly
        self.lastSeen = lastSeen
    }
}

public final class BLEWakeBeacon: NSObject, CBPeripheralManagerDelegate {
    private var peripheralManager: CBPeripheralManager?
    private var wantsAdvertising = false
    private let stateCallback: (String) -> Void

    public static var canSafelyUseCoreBluetooth: Bool {
        Bundle.main.bundlePath.hasSuffix(".app")
            && Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil
    }

    public init(onStatusChange: @escaping (String) -> Void) {
        self.stateCallback = onStatusChange
        super.init()
    }

    public func startWakingPeers() {
        guard Self.canSafelyUseCoreBluetooth else {
            stateCallback("BLE wake unavailable outside signed .app bundle")
            return
        }
        wantsAdvertising = true
        if peripheralManager == nil {
            peripheralManager = CBPeripheralManager(delegate: self, queue: .main)
        } else {
            updateAdvertisingState()
        }
    }

    public func stopWakingPeers() {
        wantsAdvertising = false
        peripheralManager?.stopAdvertising()
        stateCallback("Idle")
    }

    public func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        updateAdvertisingState()
    }

    private func updateAdvertisingState() {
        guard let peripheralManager else { return }
        guard wantsAdvertising else {
            peripheralManager.stopAdvertising()
            return
        }

        switch peripheralManager.state {
        case .poweredOn:
            let triggerPrefix = Data([
                0xFC, 0x12, 0x8E, 0x01, 0x42,
                0x00, 0x00, 0x00, 0x00, 0x00,
                0x00, 0x00, 0x00, 0x00
            ])
            let payload = triggerPrefix + RandomBytes.generate(count: 2)
            let localName = Base64URL.encode(payload)
            let advertisementData: [String: Any] = [
                CBAdvertisementDataServiceUUIDsKey: [CBUUID(string: "FE2C")],
                CBAdvertisementDataLocalNameKey: localName
            ]
            peripheralManager.startAdvertising(advertisementData)
            stateCallback("Broadcasting Quick Share BLE wake pulse (0xFE2C)")
        case .unauthorized:
            stateCallback("Bluetooth permission denied (enable in System Settings)")
        case .poweredOff:
            stateCallback("Bluetooth is off")
        case .unsupported:
            stateCallback("Bluetooth LE unsupported")
        default:
            stateCallback("Preparing Bluetooth...")
        }
    }
}

public final class QuickShareDiscoveryService: NSObject, NetServiceDelegate, NetServiceBrowserDelegate {
    private var identity: QuickShareIdentity
    private var tcpListener: POSIXTCPListener?
    private var advertisedService: NetService?
    private var browser: NetServiceBrowser?
    private var resolvingServices: [String: NetService] = [:]
    private var monitoredServices: [String: NetService] = [:]
    private var discoveredById: [String: DiscoveredQuickShareDevice] = [:]
    private lazy var bleBeacon = BLEWakeBeacon { [weak self] status in
        DispatchQueue.main.async {
            self?.onBLEStatusChange?(status)
        }
    }

    public var onIncomingSocket: ((POSIXSocket) -> Void)?
    public var onDevicesChanged: (([DiscoveredQuickShareDevice]) -> Void)?
    public var onStatusMessage: ((String) -> Void)?
    public var onBLEStatusChange: ((String) -> Void)?

    public private(set) var listeningPort: UInt16 = 0
    public private(set) var isAdvertising = false
    public private(set) var isScanning = false

    public init(identity: QuickShareIdentity) {
        self.identity = identity
        super.init()
    }

    public func updateIdentity(_ newIdentity: QuickShareIdentity) {
        let wasAdvertising = isAdvertising
        let wasScanning = isScanning
        if wasAdvertising { stopAdvertising() }
        self.identity = newIdentity
        if wasAdvertising { startAdvertising() }
        if wasScanning { refreshScan() }
    }

    public func startAdvertising() {
        do {
            if tcpListener == nil {
                let listener = try POSIXTCPListener(port: 0)
                self.listeningPort = listener.port
                listener.startAccepting { [weak self] socket in
                    self?.onIncomingSocket?(socket)
                }
                self.tcpListener = listener
            }

            advertisedService?.stop()
            let service = NetService(
                domain: "local.",
                type: QuickShareIdentity.serviceType,
                name: identity.mdnsServiceName,
                port: Int32(listeningPort)
            )
            let txt = NetService.data(fromTXTRecord: [
                "n": Data(identity.encodedEndpointInfoBase64URL.utf8)
            ])
            service.setTXTRecord(txt)
            service.delegate = self
            service.schedule(in: .main, forMode: .common)
            service.publish(options: [])
            self.advertisedService = service
            self.isAdvertising = true
            onStatusMessage?("Visible to Samsung Quick Share on port \(listeningPort)")
        } catch {
            onStatusMessage?("Failed to start Quick Share receiver: \(error.localizedDescription)")
        }
    }

    public func stopAdvertising() {
        advertisedService?.stop()
        advertisedService = nil
        tcpListener?.stop()
        tcpListener = nil
        listeningPort = 0
        isAdvertising = false
        onStatusMessage?("Hidden from Quick Share")
    }

    public func startScanning(withBLEWake: Bool = true) {
        stopScanning()
        isScanning = true
        discoveredById.removeAll()
        onDevicesChanged?([])

        let browser = NetServiceBrowser()
        browser.delegate = self
        browser.schedule(in: .main, forMode: .common)
        browser.searchForServices(ofType: QuickShareIdentity.serviceType, inDomain: "local.")
        self.browser = browser

        if withBLEWake {
            bleBeacon.startWakingPeers()
        }
    }

    public func refreshScan() {
        startScanning(withBLEWake: true)
    }

    public func stopScanning() {
        browser?.stop()
        browser = nil
        for svc in resolvingServices.values {
            svc.stop()
        }
        resolvingServices.removeAll()
        for svc in monitoredServices.values {
            svc.stopMonitoring()
        }
        monitoredServices.removeAll()
        bleBeacon.stopWakingPeers()
        isScanning = false
    }

    public func netServiceDidPublish(_ sender: NetService) {
        onStatusMessage?("Visible as \"\(identity.endpointInfo.deviceName)\" (mDNS port \(sender.port))")
    }

    public func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        if sender === advertisedService {
            onStatusMessage?("mDNS publish error: \(errorDict)")
        }
    }

    public func netServiceDidResolveAddress(_ sender: NetService) {
        guard sender !== advertisedService else { return }
        resolvingServices.removeValue(forKey: sender.name)

        let peerEndpointId = QuickShareIdentity.decodeServiceInstanceName(sender.name) ?? sender.name
        if peerEndpointId == identity.endpointId {
            return
        }

        guard let (hosts, port) = Self.extractHostsAndPort(from: sender), let primaryHost = hosts.first else {
            return
        }

        var (deviceName, deviceType, isContactsOnly, hasExplicitName) = Self.parsePeerInfo(from: sender.txtRecordData())
        if !hasExplicitName, let hostLabel = Self.friendlyHostName(from: sender.hostName) {
            deviceName = hostLabel
        }
        let device = DiscoveredQuickShareDevice(
            id: peerEndpointId,
            serviceName: sender.name,
            name: deviceName,
            deviceType: deviceType,
            host: primaryHost,
            candidateHosts: hosts,
            port: port,
            isContactsOnly: isContactsOnly
        )
        // Deduplicate stale mDNS endpoint IDs sharing the same peer IP.
        let staleKeys = discoveredById.filter { $0.value.host == primaryHost && $0.key != peerEndpointId }.map(\.key)
        for staleKey in staleKeys {
            if let old = discoveredById.removeValue(forKey: staleKey),
               let monitored = monitoredServices.removeValue(forKey: old.serviceName) {
                monitored.stopMonitoring()
            }
        }
        discoveredById[peerEndpointId] = device
        monitoredServices[sender.name] = sender
        sender.startMonitoring()
        onDevicesChanged?(discoveredById.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
    }

    public func netService(_ sender: NetService, didUpdateTXTRecord data: Data) {
        guard sender !== advertisedService else { return }
        let peerEndpointId = QuickShareIdentity.decodeServiceInstanceName(sender.name) ?? sender.name
        guard var existing = discoveredById[peerEndpointId] else { return }
        var (deviceName, deviceType, isContactsOnly, hasExplicitName) = Self.parsePeerInfo(from: data)
        if !hasExplicitName, let hostLabel = Self.friendlyHostName(from: sender.hostName) {
            deviceName = hostLabel
        }
        existing = DiscoveredQuickShareDevice(
            id: peerEndpointId,
            serviceName: existing.serviceName,
            name: deviceName,
            deviceType: deviceType,
            host: existing.host,
            candidateHosts: existing.candidateHosts,
            port: existing.port,
            isContactsOnly: isContactsOnly
        )
        discoveredById[peerEndpointId] = existing
        onDevicesChanged?(discoveredById.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
    }

    private static func parsePeerInfo(from txtData: Data?) -> (String, QuickShareDeviceType, Bool, Bool) {
        var deviceName = "Samsung Galaxy / Android"
        var deviceType: QuickShareDeviceType = .phone
        var isContactsOnly = false
        var hasExplicitName = false
        if let txtData {
            let txtDict = NetService.dictionary(fromTXTRecord: txtData)
            if let nData = txtDict["n"],
               let nString = String(data: nData, encoding: .utf8),
               let rawInfo = Base64URL.decode(nString) {
                let info = EndpointInfo.decode(from: rawInfo)
                deviceName = info.deviceName
                deviceType = info.deviceType
                isContactsOnly = info.isHiddenOrContactsOnly
                hasExplicitName = info.hasExplicitName
            }
        }
        return (deviceName, deviceType, isContactsOnly, hasExplicitName)
    }

    private static func friendlyHostName(from rawHostName: String?) -> String? {
        guard var host = rawHostName?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty else {
            return nil
        }
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasSuffix(".local") { host.removeLast(".local".count) }
        if host.isEmpty || host.allSatisfy({ $0.isNumber || $0 == "." || $0 == ":" }) {
            return nil
        }
        // Ignore pure hex/UUID Android randomized mDNS hostnames.
        let nonHyphen = host.replacingOccurrences(of: "-", with: "")
        if nonHyphen.count >= 8 && nonHyphen.allSatisfy({ $0.isHexDigit }) {
            return nil
        }
        return host.replacingOccurrences(of: "-", with: " ")
    }

    public func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        guard sender !== advertisedService else { return }
        resolvingServices.removeValue(forKey: sender.name)
    }

    public func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        onStatusMessage?("mDNS browse error: \(errorDict)")
    }

    public func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        let peerId = QuickShareIdentity.decodeServiceInstanceName(service.name)
        if peerId == identity.endpointId {
            return
        }
        service.delegate = self
        service.schedule(in: .main, forMode: .common)
        resolvingServices[service.name] = service
        service.resolve(withTimeout: 8.0)
    }

    public func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        let peerId = QuickShareIdentity.decodeServiceInstanceName(service.name) ?? service.name
        discoveredById.removeValue(forKey: peerId)
        resolvingServices.removeValue(forKey: service.name)
        if let monitored = monitoredServices.removeValue(forKey: service.name) {
            monitored.stopMonitoring()
        }
        if !moreComing {
            onDevicesChanged?(discoveredById.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
        }
    }

    private static func extractHostsAndPort(from service: NetService) -> ([String], UInt16)? {
        guard let addresses = service.addresses, service.port > 0 else { return nil }
        var ipv4Hosts: [String] = []
        var ipv6Hosts: [String] = []
        var resolvedPort: UInt16 = 0

        for addrData in addresses {
            let result: (String, UInt16, Bool)? = addrData.withUnsafeBytes { rawPtr in
                guard let sa = rawPtr.baseAddress?.assumingMemoryBound(to: sockaddr.self) else { return nil }
                if sa.pointee.sa_family == sa_family_t(AF_INET) {
                    var sin = rawPtr.baseAddress!.assumingMemoryBound(to: sockaddr_in.self).pointee
                    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN))
                    let host = String(cString: buf)
                    let port = UInt16(bigEndian: sin.sin_port)
                    return (host, port, true)
                } else if sa.pointee.sa_family == sa_family_t(AF_INET6) {
                    var sin6 = rawPtr.baseAddress!.assumingMemoryBound(to: sockaddr_in6.self).pointee
                    var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                    inet_ntop(AF_INET6, &sin6.sin6_addr, &buf, socklen_t(INET6_ADDRSTRLEN))
                    var host = String(cString: buf)
                    if sin6.sin6_scope_id > 0 && host.hasPrefix("fe80:") {
                        host += "%\(sin6.sin6_scope_id)"
                    }
                    let port = UInt16(bigEndian: sin6.sin6_port)
                    return (host, port, false)
                }
                return nil
            }
            if let (host, port, isIPv4) = result, port > 0 {
                if resolvedPort == 0 { resolvedPort = port }
                if isIPv4 {
                    if !ipv4Hosts.contains(host) { ipv4Hosts.append(host) }
                } else {
                    if !ipv6Hosts.contains(host) { ipv6Hosts.append(host) }
                }
            }
        }
        let combined = ipv4Hosts + ipv6Hosts
        guard !combined.isEmpty, resolvedPort > 0 else { return nil }
        return (combined, resolvedPort)
    }
}
