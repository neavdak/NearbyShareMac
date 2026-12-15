import Foundation

public enum OutboundSharePayload: Sendable {
    case file(URL)
    case text(title: String, content: String, isURL: Bool)
}

public struct OutboundTransferResult: Sendable {
    public let peerName: String
    public let pinCode: String
    public let bytesSent: Int64
    public let itemsSent: Int
}

public final class OutboundQuickShareSession: @unchecked Sendable {
    private static let fileChunkSize = 512 * 1024

    private let host: String
    private let candidateHosts: [String]
    private let port: UInt16
    private let identity: QuickShareIdentity
    private let peerName: String
    private let peerIsContactsOnly: Bool
    private let items: [OutboundSharePayload]
    private let onPinReady: @Sendable (String) -> Void
    private let onProgress: @Sendable (QuickShareTransferProgress) -> Void

    private var transport: QuickShareFramingSocket?

    public init(
        host: String,
        candidateHosts: [String]? = nil,
        port: UInt16,
        identity: QuickShareIdentity,
        peerName: String,
        peerIsContactsOnly: Bool = false,
        items: [OutboundSharePayload],
        onPinReady: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (QuickShareTransferProgress) -> Void
    ) {
        self.host = host
        self.candidateHosts = candidateHosts ?? [host]
        self.port = port
        self.identity = identity
        self.peerName = peerName
        self.peerIsContactsOnly = peerIsContactsOnly
        self.items = items
        self.onPinReady = onPinReady
        self.onProgress = onProgress
    }

    public func cancel() {
        transport?.close()
    }

    public func run() async throws -> OutboundTransferResult {
        let socket = try await QuickShareFramingSocket.connect(hosts: candidateHosts, port: port)
        self.transport = socket
        defer { socket.close() }

        var stage = "connecting"
        do {
            stage = "sending CONNECTION_REQUEST"
            let connRequest = OfflineFrame(
                v1: OfflineV1Frame(
                    type: .connectionRequest,
                    connectionRequest: ConnectionRequestFrame(
                        endpointId: identity.endpointId,
                        endpointName: identity.endpointInfo.deviceName,
                        endpointInfo: identity.endpointInfo.encode(),
                        mediums: [ConnectionRequestFrame.mediumWifiLan]
                    )
                )
            )
            try await socket.sendFrame(connRequest.encode())

            let handshake = Ukey2Handshake(role: .client)
            try await socket.sendFrame(handshake.makeClientInit())

            stage = "UKEY2 SERVER_INIT"
            let serverInitBytes = try await socket.readFrame()
            let (clientFinishBytes, keys) = try handshake.handleServerInit(serverInitBytes)
            stage = "UKEY2 CLIENT_FINISH"
            try await socket.sendFrame(clientFinishBytes)

            let channel = D2DSecureChannel(keys: keys)

            stage = "plaintext CONNECTION_RESPONSE"
            let connResponse = OfflineFrame(
                v1: OfflineV1Frame(
                    type: .connectionResponse,
                    connectionResponse: OfflineConnectionResponseFrame(status: 0, response: .accept)
                )
            )
            try await socket.sendFrame(connResponse.encode())

            let peerConnRespBytes = try await socket.readFrame()
            let peerConnResp = try OfflineFrame.decode(from: peerConnRespBytes)
            guard peerConnResp.v1?.type == .connectionResponse else {
                throw TransportError.protocolViolation("Peer did not return plaintext CONNECTION_RESPONSE.")
            }
            if peerConnResp.v1?.connectionResponse?.response == .reject {
                throw TransportError.protocolViolation("Samsung rejected the initial connection request.")
            }

            stage = "PAIRED_KEY_ENCRYPTION / PAIRED_KEY_RESULT"
            let ourPairedKey = SharingFrame(
                v1: SharingV1Frame(
                    type: .pairedKeyEncryption,
                    pairedKeyEncryption: PairedKeyEncryptionFrame()
                )
            )
            try await SharingWireHelper.sendSharingFrame(ourPairedKey, via: socket, channel: channel)

            var fileMetadatas: [FileMetadata] = []
            var textMetadatas: [TextMetadata] = []
            var fileEntries: [(payloadId: Int64, url: URL, size: Int64, name: String)] = []
            var textEntries: [(payloadId: Int64, data: Data, title: String)] = []
            var totalBytes: Int64 = 0

            for item in items {
                let payloadId = RandomBytes.positiveInt64()
                let attachmentId = RandomBytes.positiveInt64()
                switch item {
                case .file(let url):
                    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                    let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                    let (fileType, mime) = SharingWireHelper.classifyFile(url: url)
                    let name = url.lastPathComponent
                    fileMetadatas.append(FileMetadata(
                        name: name,
                        type: fileType,
                        payloadId: payloadId,
                        size: size,
                        mimeType: mime,
                        id: attachmentId
                    ))
                    fileEntries.append((payloadId, url, size, name))
                    totalBytes += max(0, size)

                case .text(let title, let content, let isURL):
                    let data = Data(content.utf8)
                    let size = Int64(data.count)
                    textMetadatas.append(TextMetadata(
                        textTitle: title,
                        type: isURL ? .url : .text,
                        payloadId: payloadId,
                        size: size,
                        id: attachmentId
                    ))
                    textEntries.append((payloadId, data, title))
                    totalBytes += max(0, size)
                }
            }

            var receivedPairedKeyEncryption = false
            var receivedPairedKeyResult = false
            var sentIntroduction = false
            var acceptedByPeer = false
            var bytesBuffers: [Int64: Data] = [:]
            var keepAliveTask: Task<Void, Never>?
            defer { keepAliveTask?.cancel() }

            func sendIntroductionIfReady() async throws {
                guard !sentIntroduction, receivedPairedKeyEncryption, receivedPairedKeyResult else { return }
                sentIntroduction = true
                stage = "waiting for Accept on Samsung"
                onPinReady(keys.pinCode)
                let intro = SharingFrame(
                    v1: SharingV1Frame(
                        type: .introduction,
                        introduction: IntroductionFrame(fileMetadata: fileMetadatas, textMetadata: textMetadatas)
                    )
                )
                try await SharingWireHelper.sendSharingFrame(intro, via: socket, channel: channel)

                keepAliveTask = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 4_500_000_000)
                        if Task.isCancelled { break }
                        let ka = OfflineFrame(v1: OfflineV1Frame(type: .keepAlive, keepAlive: KeepAliveFrame(ack: false)))
                        do {
                            try await socket.sendEncryptedOfflineFrame(ka, channel: channel)
                        } catch {
                            break
                        }
                    }
                }
            }

            while !acceptedByPeer {
                let encrypted = try await socket.readFrame()
                let plain = try channel.decrypt(encrypted)
                let offline = try OfflineFrame.decode(from: plain)
                guard let v1 = offline.v1 else { continue }

                switch v1.type {
                case .keepAlive:
                    if v1.keepAlive?.ack == false {
                        let ack = OfflineFrame(v1: OfflineV1Frame(type: .keepAlive, keepAlive: KeepAliveFrame(ack: true)))
                        try await SharingWireHelper.sendEncryptedOfflineFrame(ack, via: socket, channel: channel)
                    }

                case .bandwidthUpgradeNegotiation:
                    break

                case .disconnection:
                    throw TransportError.endOfStream

                case .payloadTransfer:
                    guard let transfer = v1.payloadTransfer,
                          transfer.packetType == .data,
                          let header = transfer.payloadHeader,
                          let chunk = transfer.payloadChunk,
                          header.type == .bytes else {
                        continue
                    }

                    var buffer = bytesBuffers[header.id] ?? Data()
                    if !chunk.body.isEmpty {
                        buffer.append(chunk.body)
                        bytesBuffers[header.id] = buffer
                    }
                    guard chunk.isLastChunk else { continue }
                    let fullPayload = bytesBuffers.removeValue(forKey: header.id) ?? Data()

                    let sharing = try SharingFrame.decode(from: fullPayload)
                    guard let sv1 = sharing.v1 else { continue }

                    switch sv1.type {
                    case .pairedKeyEncryption:
                        receivedPairedKeyEncryption = true
                        let pkr = SharingFrame(
                            v1: SharingV1Frame(
                                type: .pairedKeyResult,
                                pairedKeyResult: PairedKeyResultFrame(status: .unable)
                            )
                        )
                        try await SharingWireHelper.sendSharingFrame(pkr, via: socket, channel: channel)
                        try await sendIntroductionIfReady()

                    case .pairedKeyResult:
                        receivedPairedKeyResult = true
                        try await sendIntroductionIfReady()

                    case .certificateInfo:
                        break

                    case .response:
                        guard let status = sv1.connectionResponse?.status else { continue }
                        if status == .accept {
                            acceptedByPeer = true
                        } else if status == .reject {
                            throw TransportError.protocolViolation("\(peerName) declined the transfer.")
                        } else {
                            throw TransportError.protocolViolation("Peer returned transfer error status \(status.rawValue).")
                        }

                    case .cancel:
                        throw TransportError.cancelled

                    case .introduction, .unknown:
                        break
                    }

                default:
                    break
                }
            }
            keepAliveTask?.cancel()

            stage = "streaming files"
            var totalSent: Int64 = 0

            for textEntry in textEntries {
                try await SharingWireHelper.sendBytesPayload(
                    textEntry.data,
                    payloadId: textEntry.payloadId,
                    via: socket,
                    channel: channel
                )
                totalSent += Int64(textEntry.data.count)
                onProgress(QuickShareTransferProgress(
                    bytesCompleted: totalSent,
                    totalBytes: max(totalBytes, totalSent),
                    currentItemName: textEntry.title.isEmpty ? "Shared Text" : textEntry.title
                ))
            }

            for fileEntry in fileEntries {
                let handle = try FileHandle(forReadingFrom: fileEntry.url)
                defer { try? handle.close() }

                let header = PayloadHeader(
                    id: fileEntry.payloadId,
                    type: .file,
                    totalSize: fileEntry.size,
                    fileName: fileEntry.name
                )
                var offset: Int64 = 0

                while true {
                    let chunkData = try handle.read(upToCount: Self.fileChunkSize) ?? Data()
                    if chunkData.isEmpty {
                        break
                    }
                    let frame = PayloadTransferFrame(
                        packetType: .data,
                        payloadHeader: header,
                        payloadChunk: PayloadChunk(flags: 0, offset: offset, body: chunkData)
                    )
                    let offline = OfflineFrame(v1: OfflineV1Frame(type: .payloadTransfer, payloadTransfer: frame))
                    try await SharingWireHelper.sendEncryptedOfflineFrame(offline, via: socket, channel: channel)

                    offset += Int64(chunkData.count)
                    totalSent += Int64(chunkData.count)
                    onProgress(QuickShareTransferProgress(
                        bytesCompleted: totalSent,
                        totalBytes: max(totalBytes, totalSent),
                        currentItemName: fileEntry.name
                    ))
                }

                let endFrame = PayloadTransferFrame(
                    packetType: .data,
                    payloadHeader: header,
                    payloadChunk: PayloadChunk(flags: PayloadChunk.flagLastChunk, offset: fileEntry.size, body: Data())
                )
                let endOffline = OfflineFrame(v1: OfflineV1Frame(type: .payloadTransfer, payloadTransfer: endFrame))
                try await SharingWireHelper.sendEncryptedOfflineFrame(endOffline, via: socket, channel: channel)
            }

            let disconnect = OfflineFrame(
                v1: OfflineV1Frame(
                    type: .disconnection,
                    disconnection: DisconnectionFrame(requestSafeToDisconnect: true, ackSafeToDisconnect: false)
                )
            )
            try? await SharingWireHelper.sendEncryptedOfflineFrame(disconnect, via: socket, channel: channel)

            // Wait up to ~1.2s for Samsung One UI 7+ safe-disconnect ACK or EOF before closing socket.
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    while !Task.isCancelled {
                        do {
                            let enc = try await socket.readFrame()
                            let dec = try channel.decrypt(enc)
                            let frame = try OfflineFrame.decode(from: dec)
                            if frame.v1?.type == .disconnection {
                                break
                            }
                        } catch {
                            break
                        }
                    }
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                }
                await group.next()
                group.cancelAll()
            }
            socket.shutdownWrite()

            return OutboundTransferResult(
                peerName: peerName,
                pinCode: keys.pinCode,
                bytesSent: totalSent,
                itemsSent: items.count
            )
        } catch TransportError.endOfStream {
            if stage != "streaming files" {
                throw TransportError.protocolViolation(
                    "Samsung closed the connection during \(stage). Ensure your Samsung phone is unlocked with Quick Share set to 'Everyone' (tap Done to apply), click Scan & Wake, and try again."
                )
            }
            throw TransportError.endOfStream
        }
    }
}
