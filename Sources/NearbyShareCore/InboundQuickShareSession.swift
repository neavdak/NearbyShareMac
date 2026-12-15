import Foundation

public struct InboundTransferResult: Sendable {
    public let peerName: String
    public let peerDeviceType: QuickShareDeviceType
    public let pinCode: String
    public let savedFiles: [URL]
    public let receivedTexts: [(title: String, content: String, type: SharingTextType)]
}

public final class InboundQuickShareSession: @unchecked Sendable {
    private struct ActiveFileState {
        let metadata: FileMetadata
        let tempURL: URL
        let handle: FileHandle
        var bytesWritten: Int64 = 0
        var completed = false
    }

    private final class TransferStateBox: @unchecked Sendable {
        private let lock = NSLock()
        var activeFiles: [Int64: ActiveFileState] = [:]
        var approvalResult: Bool?

        func withLock<T>(_ body: (TransferStateBox) throws -> T) rethrows -> T {
            lock.lock()
            defer { lock.unlock() }
            return try body(self)
        }
    }

    private let transport: QuickShareFramingSocket
    private let destinationDirectory: URL
    private let onApprovalNeeded: @Sendable (QuickShareApprovalRequest) async -> Bool
    private let onProgress: @Sendable (QuickShareTransferProgress) -> Void

    public init(
        socket: POSIXSocket,
        destinationDirectory: URL,
        onApprovalNeeded: @escaping @Sendable (QuickShareApprovalRequest) async -> Bool,
        onProgress: @escaping @Sendable (QuickShareTransferProgress) -> Void
    ) {
        self.transport = QuickShareFramingSocket(socket: socket)
        self.destinationDirectory = destinationDirectory
        self.onApprovalNeeded = onApprovalNeeded
        self.onProgress = onProgress
    }

    public func run() async throws -> InboundTransferResult {
        defer { transport.close() }

        var stage = "reading CONNECTION_REQUEST"
        var receivedAnyFrame = false
        do {
            let reqBytes = try await transport.readFrame()
            receivedAnyFrame = true
            let reqFrame = try OfflineFrame.decode(from: reqBytes)
            guard reqFrame.v1?.type == .connectionRequest, let connReq = reqFrame.v1?.connectionRequest else {
                throw TransportError.protocolViolation("Expected CONNECTION_REQUEST frame.")
            }

            let peerEndpointInfo = EndpointInfo.decode(from: connReq.endpointInfo)
            let peerName = peerEndpointInfo.deviceName.isEmpty
                ? (connReq.endpointName.isEmpty ? "Samsung / Android Device" : connReq.endpointName)
                : peerEndpointInfo.deviceName

            stage = "UKEY2 handshake"
            let handshake = Ukey2Handshake(role: .server)
            let clientInitBytes = try await transport.readFrame()
            let serverInitBytes = try handshake.handleClientInit(clientInitBytes)
            try await transport.sendFrame(serverInitBytes)

            let clientFinishBytes = try await transport.readFrame()
            let keys = try handshake.handleClientFinish(clientFinishBytes)
            let channel = D2DSecureChannel(keys: keys)

            stage = "CONNECTION_RESPONSE"
            let responseFrame = OfflineFrame(
                v1: OfflineV1Frame(
                    type: .connectionResponse,
                    connectionResponse: OfflineConnectionResponseFrame(status: 0, response: .accept)
                )
            )
            try await transport.sendFrame(responseFrame.encode())

            let peerConnRespBytes = try await transport.readFrame()
            let peerConnResp = try OfflineFrame.decode(from: peerConnRespBytes)
            guard peerConnResp.v1?.type == .connectionResponse else {
                throw TransportError.protocolViolation("Expected plaintext CONNECTION_RESPONSE frame.")
            }

            stage = "PAIRED_KEY / INTRODUCTION"
            let ourPairedKey = SharingFrame(
                v1: SharingV1Frame(
                    type: .pairedKeyEncryption,
                    pairedKeyEncryption: PairedKeyEncryptionFrame()
                )
            )
            try await SharingWireHelper.sendSharingFrame(ourPairedKey, via: transport, channel: channel)

            var bytesBuffers: [Int64: Data] = [:]
            let stateBox = TransferStateBox()
            var expectedFileIds: Set<Int64> = []
            var expectedTextsByPayloadId: [Int64: TextMetadata] = [:]
            var completedFiles: [URL] = []
            var receivedTexts: [(title: String, content: String, type: SharingTextType)] = []
            var totalExpectedBytes: Int64 = 0
            var totalReceivedBytes: Int64 = 0
            var approvalTask: Task<Void, Never>?

            defer {
                approvalTask?.cancel()
                stateBox.withLock { box in
                    for state in box.activeFiles.values where !state.completed {
                        try? state.handle.close()
                        try? FileManager.default.removeItem(at: state.tempURL)
                    }
                }
            }

            while true {
                let encryptedFrame = try await transport.readFrame()
                let plaintextBytes = try channel.decrypt(encryptedFrame)
                let offlineFrame = try OfflineFrame.decode(from: plaintextBytes)
                guard let v1 = offlineFrame.v1 else { continue }

                switch v1.type {
                case .keepAlive:
                    if v1.keepAlive?.ack == false {
                        let ack = OfflineFrame(v1: OfflineV1Frame(type: .keepAlive, keepAlive: KeepAliveFrame(ack: true)))
                        try await SharingWireHelper.sendEncryptedOfflineFrame(ack, via: transport, channel: channel)
                    }

                case .bandwidthUpgradeNegotiation:
                    break

                case .disconnection:
                    if v1.disconnection?.requestSafeToDisconnect == true {
                        let ackDisconnect = OfflineFrame(
                            v1: OfflineV1Frame(
                                type: .disconnection,
                                disconnection: DisconnectionFrame(requestSafeToDisconnect: false, ackSafeToDisconnect: true)
                            )
                        )
                        try? await SharingWireHelper.sendEncryptedOfflineFrame(ackDisconnect, via: transport, channel: channel)
                    }
                    if !expectedFileIds.isEmpty || !expectedTextsByPayloadId.isEmpty {
                        throw TransportError.endOfStream
                    }
                    return InboundTransferResult(
                        peerName: peerName,
                        peerDeviceType: peerEndpointInfo.deviceType,
                        pinCode: keys.pinCode,
                        savedFiles: completedFiles,
                        receivedTexts: receivedTexts
                    )

                case .payloadTransfer:
                    guard let transfer = v1.payloadTransfer,
                          transfer.packetType == .data,
                          let header = transfer.payloadHeader,
                          let chunk = transfer.payloadChunk else {
                        if v1.payloadTransfer?.packetType == .control,
                           v1.payloadTransfer?.controlMessage?.event == PayloadControlMessage.eventPayloadCanceled {
                            throw TransportError.cancelled
                        }
                        continue
                    }

                    if header.type == .bytes {
                        var buffer = bytesBuffers[header.id] ?? Data()
                        if !chunk.body.isEmpty {
                            buffer.append(chunk.body)
                            bytesBuffers[header.id] = buffer
                        }

                        guard chunk.isLastChunk else { continue }
                        let fullPayload = bytesBuffers.removeValue(forKey: header.id) ?? Data()

                        if let textMeta = expectedTextsByPayloadId.removeValue(forKey: header.id) {
                            let textContent = String(data: fullPayload, encoding: .utf8) ?? ""
                            receivedTexts.append((title: textMeta.textTitle, content: textContent, type: textMeta.type))
                            totalReceivedBytes += Int64(fullPayload.count)
                            onProgress(QuickShareTransferProgress(
                                bytesCompleted: totalReceivedBytes,
                                totalBytes: max(totalExpectedBytes, totalReceivedBytes),
                                currentItemName: textMeta.textTitle.isEmpty ? "Shared Text" : textMeta.textTitle
                            ))
                        } else {
                            let sharing = try SharingFrame.decode(from: fullPayload)
                            guard let sv1 = sharing.v1 else { continue }

                            switch sv1.type {
                            case .pairedKeyEncryption:
                                let resultFrame = SharingFrame(
                                    v1: SharingV1Frame(
                                        type: .pairedKeyResult,
                                        pairedKeyResult: PairedKeyResultFrame(status: .unable)
                                    )
                                )
                                try await SharingWireHelper.sendSharingFrame(resultFrame, via: transport, channel: channel)

                            case .pairedKeyResult, .certificateInfo:
                                break

                            case .cancel:
                                throw TransportError.cancelled

                            case .introduction:
                                guard let intro = sv1.introduction else { continue }
                                var previews: [QuickShareAttachmentPreview] = []

                                for file in intro.fileMetadata {
                                    expectedFileIds.insert(file.payloadId)
                                    totalExpectedBytes += max(0, file.size)
                                    previews.append(QuickShareAttachmentPreview(
                                        id: file.payloadId,
                                        name: file.name,
                                        size: file.size,
                                        mimeType: file.mimeType,
                                        isText: false
                                    ))
                                }
                                for text in intro.textMetadata {
                                    expectedTextsByPayloadId[text.payloadId] = text
                                    totalExpectedBytes += max(0, text.size)
                                    previews.append(QuickShareAttachmentPreview(
                                        id: text.payloadId,
                                        name: text.textTitle.isEmpty ? "Text Snippet" : text.textTitle,
                                        size: text.size,
                                        mimeType: "text/plain",
                                        isText: true
                                    ))
                                }

                                let request = QuickShareApprovalRequest(
                                    peerName: peerName,
                                    peerDeviceType: peerEndpointInfo.deviceType,
                                    pinCode: keys.pinCode,
                                    attachments: previews
                                )

                                let fileMetas = intro.fileMetadata
                                approvalTask = Task {
                                    let accepted = await onApprovalNeeded(request)
                                    if accepted {
                                        do {
                                            try stateBox.withLock { box in
                                                for fileMeta in fileMetas {
                                                    let tempURL = FileManager.default.temporaryDirectory
                                                        .appendingPathComponent("nearby-\(UUID().uuidString).part")
                                                    FileManager.default.createFile(atPath: tempURL.path, contents: nil)
                                                    let handle = try FileHandle(forWritingTo: tempURL)
                                                    box.activeFiles[fileMeta.payloadId] = ActiveFileState(
                                                        metadata: fileMeta,
                                                        tempURL: tempURL,
                                                        handle: handle
                                                    )
                                                }
                                                box.approvalResult = true
                                            }
                                            stage = "receiving files"
                                            let acceptFrame = SharingFrame(
                                                v1: SharingV1Frame(
                                                    type: .response,
                                                    connectionResponse: SharingConnectionResponseFrame(status: .accept)
                                                )
                                            )
                                            try await SharingWireHelper.sendSharingFrame(acceptFrame, via: transport, channel: channel)
                                        } catch {
                                            transport.close()
                                        }
                                    } else {
                                        stateBox.withLock { $0.approvalResult = false }
                                        let rejectFrame = SharingFrame(
                                            v1: SharingV1Frame(
                                                type: .response,
                                                connectionResponse: SharingConnectionResponseFrame(status: .reject)
                                            )
                                        )
                                        try? await SharingWireHelper.sendSharingFrame(rejectFrame, via: transport, channel: channel)
                                        transport.close()
                                    }
                                }

                            case .response, .unknown:
                                break
                            }
                        }

                    } else if header.type == .file {
                        stage = "receiving files"
                        if let task = approvalTask, stateBox.withLock({ $0.approvalResult }) == nil {
                            await task.value
                        }
                        let approvedAndState: (Bool?, ActiveFileState?) = stateBox.withLock { box in
                            (box.approvalResult, box.activeFiles[header.id])
                        }
                        guard approvedAndState.0 != false, var fileState = approvedAndState.1 else {
                            throw TransportError.cancelled
                        }

                        if !chunk.body.isEmpty {
                            try fileState.handle.seek(toOffset: UInt64(max(0, chunk.offset)))
                            try fileState.handle.write(contentsOf: chunk.body)
                            fileState.bytesWritten += Int64(chunk.body.count)
                            totalReceivedBytes += Int64(chunk.body.count)
                            stateBox.withLock { $0.activeFiles[header.id] = fileState }

                            onProgress(QuickShareTransferProgress(
                                bytesCompleted: totalReceivedBytes,
                                totalBytes: max(totalExpectedBytes, totalReceivedBytes),
                                currentItemName: fileState.metadata.name
                            ))
                        }

                        if chunk.isLastChunk {
                            try fileState.handle.synchronize()
                            try fileState.handle.close()
                            fileState.completed = true
                            stateBox.withLock { $0.activeFiles[header.id] = fileState }

                            try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
                            let finalURL = FileDestinationResolver.uniqueURL(
                                in: destinationDirectory,
                                fileName: fileState.metadata.name
                            )
                            try FileManager.default.moveItem(at: fileState.tempURL, to: finalURL)
                            completedFiles.append(finalURL)
                            expectedFileIds.remove(header.id)
                        }
                    }

                    if (stateBox.withLock { $0.approvalResult == true }) && expectedFileIds.isEmpty && expectedTextsByPayloadId.isEmpty {
                        return InboundTransferResult(
                            peerName: peerName,
                            peerDeviceType: peerEndpointInfo.deviceType,
                            pinCode: keys.pinCode,
                            savedFiles: completedFiles,
                            receivedTexts: receivedTexts
                        )
                    }

                default:
                    break
                }
            }
        } catch TransportError.endOfStream {
            if !receivedAnyFrame {
                throw TransportError.endOfStream
            }
            throw TransportError.protocolViolation("Peer closed connection during \(stage).")
        }
    }
}
