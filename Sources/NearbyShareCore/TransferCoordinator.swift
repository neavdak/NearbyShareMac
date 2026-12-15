import Foundation
import AppKit
import Combine
import Network

public enum TransferDirection: String, Codable, Sendable {
    case inbound = "Received"
    case outbound = "Sent"
}

public enum TransferEngineKind: String, Codable, Sendable {
    case quickShare = "Quick Share"
    case qrBridge = "QR Bridge"
}

public struct ActiveTransferItem: Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let peerName: String
    public let direction: TransferDirection
    public let engine: TransferEngineKind
    public var bytesCompleted: Int64
    public var totalBytes: Int64
    public var pinCode: String?
    public var statusText: String
    public let startedAt: Date

    public var fractionCompleted: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(bytesCompleted) / Double(totalBytes)))
    }

    public var speedText: String {
        let elapsed = max(0.25, Date().timeIntervalSince(startedAt))
        let bytesPerSec = Double(bytesCompleted) / elapsed
        let mbps = bytesPerSec / (1024 * 1024)
        return String(format: "%.1f MB/s", mbps)
    }
}

public struct TransferHistoryEntry: Identifiable, Sendable {
    public let id = UUID()
    public let title: String
    public let subtitle: String
    public let direction: TransferDirection
    public let engine: TransferEngineKind
    public let fileURL: URL?
    public let textContent: String?
    public let byteCount: Int64
    public let timestamp: Date
}

@MainActor
public final class TransferCoordinator: ObservableObject {
    private final class BridgeStateBox: @unchecked Sendable {
        private let lock = NSLock()
        var macName: String
        var destinationDirectory: URL
        var stagedFiles: [BridgeStagedFile] = []
        var stagedTexts: [BridgeSharedText] = []

        init(macName: String, destinationDirectory: URL) {
            self.macName = macName
            self.destinationDirectory = destinationDirectory
        }

        func read<T>(_ body: (BridgeStateBox) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body(self)
        }

        func write(_ body: (BridgeStateBox) -> Void) {
            lock.lock()
            body(self)
            lock.unlock()
        }
    }

    @Published public var deviceName: String {
        didSet {
            UserDefaults.standard.set(deviceName, forKey: Keys.deviceName)
            bridgeStateBox.write { $0.macName = deviceName }
            let updated = QuickShareIdentity(deviceName: deviceName, endpointId: identity.endpointId)
            identity = updated
            discoveryService.updateIdentity(updated)
        }
    }

    @Published public var destinationDirectory: URL {
        didSet {
            UserDefaults.standard.set(destinationDirectory.path, forKey: Keys.destinationPath)
            bridgeStateBox.write { $0.destinationDirectory = destinationDirectory }
        }
    }

    @Published public var autoAcceptQuickShare: Bool {
        didSet {
            UserDefaults.standard.set(autoAcceptQuickShare, forKey: Keys.autoAccept)
        }
    }

    @Published public var isDiscoverable: Bool = true {
        didSet {
            if isDiscoverable {
                discoveryService.startAdvertising()
            } else {
                discoveryService.stopAdvertising()
            }
        }
    }

    @Published public private(set) var discoveredDevices: [DiscoveredQuickShareDevice] = []
    @Published public private(set) var stagedFiles: [BridgeStagedFile] = [] {
        didSet { bridgeStateBox.write { $0.stagedFiles = stagedFiles } }
    }
    @Published public private(set) var stagedTexts: [BridgeSharedText] = [] {
        didSet { bridgeStateBox.write { $0.stagedTexts = stagedTexts } }
    }
    @Published public private(set) var activeTransfers: [ActiveTransferItem] = []
    @Published public private(set) var history: [TransferHistoryEntry] = []
    @Published public var pendingApproval: QuickShareApprovalRequest?

    @Published public private(set) var quickShareStatus: String = "Starting Quick Share..."
    @Published public private(set) var bleStatus: String = "Idle"
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var bridgeURLString: String = ""
    @Published public private(set) var usbAndroidDevice: ADBConnectedDevice?
    @Published public private(set) var usbBridgeActive: Bool = false
    @Published public private(set) var usbBridgeStatus: String = ""
    @Published public private(set) var usbBridgeURLString: String = ""
    @Published public var bannerError: String?

    private enum Keys {
        static let deviceName = "NearbyShareMac.deviceName"
        static let destinationPath = "NearbyShareMac.destinationPath"
        static let autoAccept = "NearbyShareMac.autoAcceptQuickShare"
        static let endpointId = "NearbyShareMac.endpointId"
    }

    private var identity: QuickShareIdentity
    private let discoveryService: QuickShareDiscoveryService
    private let bridgeStateBox: BridgeStateBox
    private var bridgeServer: WiFiBridgeServer!
    private var pathMonitor: NWPathMonitor?
    private let pathMonitorQueue = DispatchQueue(label: "com.nearbyshare.mac.pathmonitor")
    private var approvalContinuation: CheckedContinuation<Bool, Never>?
    private var temporaryZipURLs: [URL] = []
    private var activeBridgeUploadIds: [String: UUID] = [:]
    private var activeOutboundSessions: [UUID: OutboundQuickShareSession] = [:]
    private var usbTunnelPort: UInt16 = 0
    private var usbTunnelSerial: String?

    public init() {
        let savedName = UserDefaults.standard.string(forKey: Keys.deviceName)
            ?? (Host.current().localizedName ?? "Mac")
        let savedEndpointId = UserDefaults.standard.string(forKey: Keys.endpointId)
            ?? QuickShareIdentity.generateEndpointId()
        UserDefaults.standard.set(savedEndpointId, forKey: Keys.endpointId)

        let defaultDownloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        let resolvedDest: URL
        if let savedDest = UserDefaults.standard.string(forKey: Keys.destinationPath) {
            resolvedDest = URL(fileURLWithPath: savedDest, isDirectory: true)
        } else {
            resolvedDest = defaultDownloads
        }
        self.destinationDirectory = resolvedDest

        self.autoAcceptQuickShare = UserDefaults.standard.bool(forKey: Keys.autoAccept)
        self.deviceName = savedName

        let stateBox = BridgeStateBox(macName: savedName, destinationDirectory: resolvedDest)
        self.bridgeStateBox = stateBox

        let initialIdentity = QuickShareIdentity(deviceName: savedName, endpointId: savedEndpointId)
        self.identity = initialIdentity
        self.discoveryService = QuickShareDiscoveryService(identity: initialIdentity)

        let bridgeCallbacks = WiFiBridgeServer.Callbacks(
            getMacName: {
                stateBox.read { $0.macName }
            },
            getDestinationDirectory: {
                stateBox.read { $0.destinationDirectory }
            },
            getStagedFiles: {
                stateBox.read { $0.stagedFiles }
            },
            getSharedTexts: {
                stateBox.read { $0.stagedTexts }
            },
            onUploadProgress: { [weak self] fileName, received, total in
                Task { @MainActor in
                    self?.handleBridgeUploadProgress(fileName: fileName, received: received, total: total)
                }
            },
            onFileReceived: { [weak self] savedURL, bytes in
                Task { @MainActor in
                    self?.handleBridgeFileReceived(savedURL: savedURL, bytes: bytes)
                }
            },
            onFileDownloadedByPeer: { [weak self] stagedFile in
                Task { @MainActor in
                    self?.recordHistory(TransferHistoryEntry(
                        title: stagedFile.displayName,
                        subtitle: "Downloaded by Samsung via QR Bridge",
                        direction: .outbound,
                        engine: .qrBridge,
                        fileURL: stagedFile.url,
                        textContent: nil,
                        byteCount: stagedFile.size,
                        timestamp: Date()
                    ))
                }
            },
            onTextReceived: { [weak self] text in
                Task { @MainActor in
                    self?.copyToClipboard(text)
                    self?.recordHistory(TransferHistoryEntry(
                        title: String(text.prefix(80)),
                        subtitle: "Received text via QR Bridge (copied to clipboard)",
                        direction: .inbound,
                        engine: .qrBridge,
                        fileURL: nil,
                        textContent: text,
                        byteCount: Int64(text.utf8.count),
                        timestamp: Date()
                    ))
                }
            }
        )

        self.bridgeServer = WiFiBridgeServer(callbacks: bridgeCallbacks)
        wireDiscoveryCallbacks()
    }

    private func wireDiscoveryCallbacks() {
        discoveryService.onStatusMessage = { [weak self] msg in
            Task { @MainActor in self?.quickShareStatus = msg }
        }
        discoveryService.onBLEStatusChange = { [weak self] status in
            Task { @MainActor in self?.bleStatus = status }
        }
        discoveryService.onDevicesChanged = { [weak self] devices in
            Task { @MainActor in self?.discoveredDevices = devices }
        }
        discoveryService.onIncomingSocket = { [weak self] socket in
            Task { @MainActor in self?.startInboundSession(socket: socket) }
        }
    }

    public func startServices() {
        if isDiscoverable {
            discoveryService.startAdvertising()
        }
        discoveryService.startScanning(withBLEWake: true)
        isScanning = true

        do {
            try bridgeServer.start(port: 0)
            bridgeURLString = bridgeServer.bridgeURLString
        } catch {
            bannerError = "Failed to start Instant QR Bridge: \(error.localizedDescription)"
        }

        startPathMonitor()
        refreshUSBBridge()
    }

    public func shutdown() {
        pathMonitor?.cancel()
        pathMonitor = nil
        discoveryService.stopScanning()
        discoveryService.stopAdvertising()
        bridgeServer.stop()
        if let serial = usbTunnelSerial, usbTunnelPort > 0 {
            let port = usbTunnelPort
            Task.detached {
                await ADBUSBBridgeManager.removeReverseTunnel(serial: serial, port: port)
            }
        }
        for tempZip in temporaryZipURLs {
            try? FileManager.default.removeItem(at: tempZip)
        }
        temporaryZipURLs.removeAll()
    }

    private func startPathMonitor() {
        pathMonitor?.cancel()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let updatedURL = self.bridgeServer.bridgeURLString
                if !updatedURL.isEmpty, updatedURL != self.bridgeURLString {
                    self.bridgeURLString = updatedURL
                }
            }
        }
        monitor.start(queue: pathMonitorQueue)
        pathMonitor = monitor
    }

    public func refreshScan() {
        discoveryService.refreshScan()
        isScanning = true
        bridgeURLString = bridgeServer.bridgeURLString
        refreshUSBBridge()
    }

    public func stopScan() {
        discoveryService.stopScanning()
        isScanning = false
    }

    public func rotateBridgeToken() {
        bridgeServer.rotateToken()
        bridgeURLString = bridgeServer.bridgeURLString
        if usbBridgeActive {
            usbBridgeURLString = bridgeServer.loopbackBridgeURLString
        }
        refreshUSBBridge()
    }

    public func refreshUSBBridge() {
        Task { [weak self] in
            guard let self else { return }
            let port = self.bridgeServer.port
            guard port > 0 else { return }

            guard let device = await ADBUSBBridgeManager.detectConnectedDevice() else {
                self.usbAndroidDevice = nil
                self.usbBridgeActive = false
                self.usbBridgeURLString = ""
                self.usbBridgeStatus = ""
                self.usbTunnelSerial = nil
                self.usbTunnelPort = 0
                return
            }

            do {
                try await ADBUSBBridgeManager.setupReverseTunnel(serial: device.serial, port: port)
                self.usbAndroidDevice = device
                self.usbBridgeActive = true
                self.usbTunnelSerial = device.serial
                self.usbTunnelPort = port
                self.usbBridgeURLString = self.bridgeServer.loopbackBridgeURLString
                self.usbBridgeStatus = "USB Direct ready for \(device.displayName) (bypasses Wi-Fi router)"
            } catch {
                self.usbAndroidDevice = device
                self.usbBridgeActive = false
                self.usbBridgeURLString = ""
                self.usbBridgeStatus = error.localizedDescription
            }
        }
    }

    public func openBridgeOnUSBPhone() {
        Task { [weak self] in
            guard let self else { return }
            let port = self.bridgeServer.port
            guard port > 0 else {
                self.bannerError = "Bridge server is not running yet."
                return
            }

            do {
                guard let device = await ADBUSBBridgeManager.detectConnectedDevice() else {
                    self.usbAndroidDevice = nil
                    self.usbBridgeActive = false
                    self.usbBridgeURLString = ""
                    self.bannerError = "No USB-debugging Android phone detected. Unlock your phone and tap Allow on USB debugging."
                    return
                }

                try await ADBUSBBridgeManager.setupReverseTunnel(serial: device.serial, port: port)
                let targetURL = self.bridgeServer.loopbackBridgeURLString
                self.usbAndroidDevice = device
                self.usbBridgeActive = true
                self.usbTunnelSerial = device.serial
                self.usbTunnelPort = port
                self.usbBridgeURLString = targetURL
                self.usbBridgeStatus = "USB Direct ready for \(device.displayName) (bypasses Wi-Fi router)"
                try await ADBUSBBridgeManager.openURLOnDevice(serial: device.serial, urlString: targetURL)
            } catch {
                self.bannerError = "Could not open USB Bridge on phone: \(error.localizedDescription)"
            }
        }
    }

    public func stageURLs(_ urls: [URL]) {
        Task {
            for url in urls {
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }

                if isDir.boolValue {
                    if let zipped = await zipDirectory(url) {
                        addStagedFile(url: zipped, displayName: url.lastPathComponent + ".zip")
                    } else {
                        bannerError = "Could not archive folder \"\(url.lastPathComponent)\"."
                    }
                } else {
                    addStagedFile(url: url, displayName: url.lastPathComponent)
                }
            }
        }
    }

    private func addStagedFile(url: URL, displayName: String) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        if stagedFiles.contains(where: { $0.url == url }) {
            return
        }
        stagedFiles.append(BridgeStagedFile(url: url, displayName: displayName, size: size))
    }

    public func removeStagedFile(id: String) {
        stagedFiles.removeAll { $0.id == id }
    }

    public func stageText(_ rawText: String) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        stagedTexts.insert(BridgeSharedText(text: trimmed), at: 0)
    }

    public func removeStagedText(id: String) {
        stagedTexts.removeAll { $0.id == id }
    }

    public func clearStagedItems() {
        stagedFiles.removeAll()
        stagedTexts.removeAll()
    }

    public func stageClipboardText() {
        if let str = NSPasteboard.general.string(forType: .string) {
            stageText(str)
        }
    }

    private func zipDirectory(_ directoryURL: URL) async -> URL? {
        let zipURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nearby-folder-\(UUID().uuidString)")
            .appendingPathExtension("zip")

        let success: Bool = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                proc.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", directoryURL.path, zipURL.path]
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    continuation.resume(returning: proc.terminationStatus == 0)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }

        if success {
            temporaryZipURLs.append(zipURL)
            return zipURL
        }
        try? FileManager.default.removeItem(at: zipURL)
        return nil
    }

    public func sendStagedItems(to device: DiscoveredQuickShareDevice) {
        var payloads: [OutboundSharePayload] = stagedFiles.map { .file($0.url) }
        for textEntry in stagedTexts {
            let isURL = URL(string: textEntry.text)?.scheme?.hasPrefix("http") == true
            payloads.append(.text(title: isURL ? "Shared Link" : "Shared Text", content: textEntry.text, isURL: isURL))
        }
        guard !payloads.isEmpty else {
            bannerError = "Drop or select at least one file, folder, or text snippet before sending."
            return
        }

        let transferId = UUID()
        let totalBytes = stagedFiles.reduce(0) { $0 + $1.size }
            + stagedTexts.reduce(0) { $0 + Int64($1.text.utf8.count) }
        let titleSummary = stagedFiles.first?.displayName ?? stagedTexts.first?.text ?? "Quick Share Transfer"

        let item = ActiveTransferItem(
            id: transferId,
            title: payloads.count > 1 ? "\(titleSummary) +\(payloads.count - 1) more" : titleSummary,
            peerName: device.name,
            direction: .outbound,
            engine: .quickShare,
            bytesCompleted: 0,
            totalBytes: totalBytes,
            pinCode: nil,
            statusText: "Connecting to \(device.name)...",
            startedAt: Date()
        )
        activeTransfers.insert(item, at: 0)

        let session = OutboundQuickShareSession(
            host: device.host,
            candidateHosts: device.candidateHosts,
            port: device.port,
            identity: identity,
            peerName: device.name,
            peerIsContactsOnly: device.isContactsOnly,
            items: payloads,
            onPinReady: { [weak self] pin in
                Task { @MainActor in
                    self?.updateTransfer(id: transferId) { t in
                        t.pinCode = pin
                        t.statusText = "Waiting for \(device.name) to accept (PIN: \(pin))..."
                    }
                }
            },
            onProgress: { [weak self] progress in
                Task { @MainActor in
                    self?.updateTransfer(id: transferId) { t in
                        t.bytesCompleted = progress.bytesCompleted
                        t.totalBytes = progress.totalBytes
                        t.statusText = "Sending \(progress.currentItemName)..."
                    }
                }
            }
        )
        activeOutboundSessions[transferId] = session

        Task { [weak self] in
            do {
                let result = try await Task.detached {
                    try await session.run()
                }.value
                guard let self else { return }
                self.activeOutboundSessions.removeValue(forKey: transferId)
                self.activeTransfers.removeAll { $0.id == transferId }
                self.recordHistory(TransferHistoryEntry(
                    title: titleSummary,
                    subtitle: "Sent \(result.itemsSent) item(s) to \(result.peerName) via Quick Share",
                    direction: .outbound,
                    engine: .quickShare,
                    fileURL: nil,
                    textContent: nil,
                    byteCount: result.bytesSent,
                    timestamp: Date()
                ))
            } catch {
                guard let self else { return }
                self.activeOutboundSessions.removeValue(forKey: transferId)
                self.activeTransfers.removeAll { $0.id == transferId }
                self.bannerError = "Quick Share send failed: \(error.localizedDescription)"
            }
        }
    }

    public func cancelOutboundTransfer(id: UUID) {
        activeOutboundSessions[id]?.cancel()
        activeOutboundSessions.removeValue(forKey: id)
        activeTransfers.removeAll { $0.id == id }
    }

    private func startInboundSession(socket: POSIXSocket) {
        let transferId = UUID()
        let destDir = destinationDirectory
        let autoAccept = autoAcceptQuickShare

        let session = InboundQuickShareSession(
            socket: socket,
            destinationDirectory: destDir,
            onApprovalNeeded: { [weak self] request in
                guard let self else { return false }
                if autoAccept {
                    await MainActor.run {
                        self.activeTransfers.insert(ActiveTransferItem(
                            id: transferId,
                            title: request.attachments.first?.name ?? "Incoming Transfer",
                            peerName: request.peerName,
                            direction: .inbound,
                            engine: .quickShare,
                            bytesCompleted: 0,
                            totalBytes: request.totalBytes,
                            pinCode: request.pinCode,
                            statusText: "Receiving from \(request.peerName)...",
                            startedAt: Date()
                        ), at: 0)
                    }
                    return true
                }
                return await self.requestUserApproval(request, transferId: transferId)
            },
            onProgress: { [weak self] progress in
                Task { @MainActor in
                    self?.updateTransfer(id: transferId) { t in
                        t.bytesCompleted = progress.bytesCompleted
                        t.totalBytes = progress.totalBytes
                        t.statusText = "Receiving \(progress.currentItemName)..."
                    }
                }
            }
        )

        Task { [weak self] in
            do {
                let result = try await Task.detached {
                    try await session.run()
                }.value
                guard let self else { return }
                self.activeTransfers.removeAll { $0.id == transferId }
                for url in result.savedFiles {
                    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
                    self.recordHistory(TransferHistoryEntry(
                        title: url.lastPathComponent,
                        subtitle: "Received from \(result.peerName) via Quick Share",
                        direction: .inbound,
                        engine: .quickShare,
                        fileURL: url,
                        textContent: nil,
                        byteCount: size,
                        timestamp: Date()
                    ))
                }
                for textItem in result.receivedTexts {
                    self.copyToClipboard(textItem.content)
                    self.recordHistory(TransferHistoryEntry(
                        title: textItem.title.isEmpty ? String(textItem.content.prefix(80)) : textItem.title,
                        subtitle: "Received text from \(result.peerName) (copied to clipboard)",
                        direction: .inbound,
                        engine: .quickShare,
                        fileURL: nil,
                        textContent: textItem.content,
                        byteCount: Int64(textItem.content.utf8.count),
                        timestamp: Date()
                    ))
                }
            } catch {
                guard let self else { return }
                self.activeTransfers.removeAll { $0.id == transferId }
                if self.pendingApproval != nil {
                    self.resolvePendingApproval(accepted: false)
                }
                if case TransportError.endOfStream = error {
                    // Ignore empty TCP connection probes
                } else {
                    self.bannerError = "Quick Share receive failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private func requestUserApproval(_ request: QuickShareApprovalRequest, transferId: UUID) async -> Bool {
        if approvalContinuation != nil {
            resolvePendingApproval(accepted: false)
        }

        NSApp.activate(ignoringOtherApps: true)
        self.pendingApproval = request

        let accepted = await withCheckedContinuation { continuation in
            self.approvalContinuation = continuation
        }

        if accepted {
            let title = request.attachments.count > 1
                ? "\(request.attachments.first?.name ?? "Files") +\(request.attachments.count - 1) more"
                : (request.attachments.first?.name ?? "Incoming File")
            activeTransfers.insert(ActiveTransferItem(
                id: transferId,
                title: title,
                peerName: request.peerName,
                direction: .inbound,
                engine: .quickShare,
                bytesCompleted: 0,
                totalBytes: request.totalBytes,
                pinCode: request.pinCode,
                statusText: "Receiving from \(request.peerName)...",
                startedAt: Date()
            ), at: 0)
        }
        return accepted
    }

    public func resolvePendingApproval(accepted: Bool) {
        pendingApproval = nil
        let cont = approvalContinuation
        approvalContinuation = nil
        cont?.resume(returning: accepted)
    }

    private func handleBridgeUploadProgress(fileName: String, received: Int64, total: Int64) {
        if let existingId = activeBridgeUploadIds[fileName] {
            updateTransfer(id: existingId) { t in
                t.bytesCompleted = received
                t.totalBytes = max(total, received)
                t.statusText = "Uploading from Samsung..."
            }
        } else {
            let newId = UUID()
            activeBridgeUploadIds[fileName] = newId
            activeTransfers.insert(ActiveTransferItem(
                id: newId,
                title: fileName,
                peerName: "Samsung Browser",
                direction: .inbound,
                engine: .qrBridge,
                bytesCompleted: received,
                totalBytes: max(total, received),
                pinCode: nil,
                statusText: "Uploading from Samsung...",
                startedAt: Date()
            ), at: 0)
        }
    }

    private func handleBridgeFileReceived(savedURL: URL, bytes: Int64) {
        let name = savedURL.lastPathComponent
        if let activeId = activeBridgeUploadIds.removeValue(forKey: name) {
            activeTransfers.removeAll { $0.id == activeId }
        } else if let matching = activeTransfers.first(where: { $0.engine == .qrBridge && $0.direction == .inbound }) {
            activeBridgeUploadIds = activeBridgeUploadIds.filter { $0.value != matching.id }
            activeTransfers.removeAll { $0.id == matching.id }
        }

        recordHistory(TransferHistoryEntry(
            title: name,
            subtitle: "Received via Instant QR Bridge",
            direction: .inbound,
            engine: .qrBridge,
            fileURL: savedURL,
            textContent: nil,
            byteCount: bytes,
            timestamp: Date()
        ))
    }

    private func updateTransfer(id: UUID, mutate: (inout ActiveTransferItem) -> Void) {
        guard let idx = activeTransfers.firstIndex(where: { $0.id == id }) else { return }
        mutate(&activeTransfers[idx])
    }

    private func recordHistory(_ entry: TransferHistoryEntry) {
        history.insert(entry, at: 0)
        if history.count > 100 {
            history.removeLast(history.count - 100)
        }
    }

    public func chooseFilesToStage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Stage for Sharing"
        if panel.runModal() == .OK {
            stageURLs(panel.urls)
        }
    }

    public func chooseDestinationDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Save Received Files Here"
        if panel.runModal() == .OK, let url = panel.url {
            destinationDirectory = url
        }
    }

    public func openInFinder(url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func openItem(url: URL) {
        NSWorkspace.shared.open(url)
    }

    public func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
