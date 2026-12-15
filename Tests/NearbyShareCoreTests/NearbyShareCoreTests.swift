import XCTest
import CryptoKit
import Foundation
@testable import NearbyShareCore

final class NearbyShareCoreTests: XCTestCase {

    // 1. Protobuf codec roundtrip, negative Int64 two's-complement varints, and unknown field skipping
    func testProtobufCodecRoundtripAndNegativeInt64AndUnknownFields() throws {
        let negativePayloadId: Int64 = -7_123_456_789_012_345_678
        let attachmentId: Int64 = -42

        let fileMeta = FileMetadata(
            name: "Galaxy_S25_Photo.jpg",
            type: .image,
            payloadId: negativePayloadId,
            size: 4_194_304,
            mimeType: "image/jpeg",
            id: attachmentId
        )

        // Append extra unknown fields of wire types 0, 1, 2, 5 to simulate newer Android versions
        var writer = ProtobufWriter()
        writer.writeInt64(999, fieldNumber: 20)
        writer.writeFixed64(0x1122334455667788, fieldNumber: 21)
        writer.writeString("unknown-extra-field", fieldNumber: 22)
        writer.writeFixed32(0xAABBCCDD, fieldNumber: 23)

        let decoded = try FileMetadata.decode(from: fileMeta.encode() + writer.data)
        XCTAssertEqual(decoded.name, "Galaxy_S25_Photo.jpg")
        XCTAssertEqual(decoded.type, .image)
        XCTAssertEqual(decoded.payloadId, negativePayloadId)
        XCTAssertEqual(decoded.size, 4_194_304)
        XCTAssertEqual(decoded.mimeType, "image/jpeg")
        XCTAssertEqual(decoded.id, attachmentId)

        // Check PayloadChunk exact field numbers (flags=1, offset=2, body=3)
        let chunk = PayloadChunk(flags: 1, offset: 65536, body: Data("chunk-data".utf8))
        let decodedChunk = try PayloadChunk.decode(from: chunk.encode())
        XCTAssertEqual(decodedChunk, chunk)
        XCTAssertTrue(decodedChunk.isLastChunk)

        // Check ConnectionRequestFrame encodes mediums on field 6 (not field 5) and keeps keepAlive values
        let connReq = ConnectionRequestFrame(
            endpointId: "MAC1",
            endpointName: "Mac",
            endpointInfo: Data([0x06]),
            mediums: [ConnectionRequestFrame.mediumWifiLan]
        )
        let encodedConnReq = connReq.encode()
        let rawFields = try ProtobufReader.readAllFields(from: encodedConnReq)
        XCTAssertTrue(rawFields.contains(where: { $0.number == 6 && $0.wireType == .varint && $0.int32Value == ConnectionRequestFrame.mediumWifiLan }))
        XCTAssertFalse(rawFields.contains(where: { $0.number == 5 }))
        let decodedConnReq = try ConnectionRequestFrame.decode(from: encodedConnReq)
        XCTAssertEqual(decodedConnReq.mediums, [ConnectionRequestFrame.mediumWifiLan])
        XCTAssertEqual(decodedConnReq.keepAliveIntervalMillis, 5000)
        XCTAssertEqual(decodedConnReq.keepAliveTimeoutMillis, 30000)

        // Check OfflineConnectionResponseFrame encodes response on field 3, os_info=4, multiplex=5, safeToDisconnect=7
        let connResp = OfflineConnectionResponseFrame(status: 0, response: .accept)
        let encodedConnResp = connResp.encode()
        let respFields = try ProtobufReader.readAllFields(from: encodedConnResp)
        XCTAssertFalse(respFields.contains(where: { $0.number == 2 }))
        XCTAssertTrue(respFields.contains(where: { $0.number == 3 && $0.wireType == .varint && $0.int32Value == 1 }))
        XCTAssertTrue(respFields.contains(where: { $0.number == 4 && $0.wireType == .lengthDelimited }))
        XCTAssertTrue(respFields.contains(where: { $0.number == 5 && $0.wireType == .varint && $0.int32Value == 0 }))
        XCTAssertTrue(respFields.contains(where: { $0.number == 7 && $0.wireType == .varint && $0.int32Value == 1 }))
        let decodedConnResp = try OfflineConnectionResponseFrame.decode(from: encodedConnResp)
        XCTAssertEqual(decodedConnResp.response, .accept)
        XCTAssertEqual(decodedConnResp.osInfo?.type, OsInfo.osTypeAndroid)
        XCTAssertEqual(decodedConnResp.multiplexSocketBitmask, 0)
        XCTAssertEqual(decodedConnResp.safeToDisconnectVersion, 1)

        // Check PairedKeyEncryptionFrame defaults to 72-byte signedData
        let pke = PairedKeyEncryptionFrame()
        XCTAssertEqual(pke.signedData.count, 72)
        XCTAssertEqual(pke.secretIdHash.count, 6)
    }

    // 2. EndpointInfo and 10-byte mDNS service instance name roundtrip
    func testEndpointInfoAndMDNSServiceNameRoundtrip() throws {
        let identity = QuickShareIdentity(deviceName: "Tom's MacBook Pro", endpointId: "S25A", deviceType: .laptop)
        XCTAssertEqual(identity.endpointId, "S25A")

        let decodedId = QuickShareIdentity.decodeServiceInstanceName(identity.mdnsServiceName)
        XCTAssertEqual(decodedId, "S25A")

        let encodedInfo = identity.endpointInfo.encode()
        let decodedInfo = EndpointInfo.decode(from: encodedInfo)
        XCTAssertEqual(decodedInfo.deviceName, "Tom's MacBook Pro")
        XCTAssertEqual(decodedInfo.deviceType, .laptop)
        XCTAssertEqual(decodedInfo.randomSalt, identity.endpointInfo.randomSalt)
        XCTAssertFalse(decodedInfo.isHiddenOrContactsOnly)

        let compactSamsungInfo = EndpointInfo.decode(from: Data([0x32] + [UInt8](repeating: 0xAA, count: 16)))
        XCTAssertTrue(compactSamsungInfo.isCompactSamsung)
        XCTAssertFalse(compactSamsungInfo.isHiddenOrContactsOnly)

        let hiddenInfo = EndpointInfo.decode(from: Data([0x02] + [UInt8](repeating: 0, count: 16)))
        XCTAssertTrue(hiddenInfo.isHiddenOrContactsOnly)

        // Sanitization & unique file resolver check
        XCTAssertEqual(FileDestinationResolver.sanitizeFileName("../evil/path/photo.png"), "photo.png")
    }

    // 3. UKEY2 P256_SHA512 handshake, matching PIN, D2DSecureChannel encryption & tamper rejection
    func testUkey2HandshakePINAndD2DSecureChannel() throws {
        let client = Ukey2Handshake(role: .client)
        let server = Ukey2Handshake(role: .server)

        let m1 = client.makeClientInit()
        let m2 = try server.handleClientInit(m1)
        let (m3, clientKeys) = try client.handleServerInit(m2)
        let serverKeys = try server.handleClientFinish(m3)

        XCTAssertEqual(clientKeys.authString, serverKeys.authString)
        XCTAssertEqual(clientKeys.pinCode, serverKeys.pinCode)
        XCTAssertEqual(clientKeys.pinCode.count, 4)
        XCTAssertEqual(clientKeys.encryptKey, serverKeys.decryptKey)
        XCTAssertEqual(clientKeys.decryptKey, serverKeys.encryptKey)
        XCTAssertEqual(clientKeys.sendHmacKey, serverKeys.recvHmacKey)
        XCTAssertEqual(clientKeys.recvHmacKey, serverKeys.sendHmacKey)

        // Signed BigInteger P-256 coordinate edge cases (MSB set & leading zero)
        let highBitCoord = Data([0x9A] + [UInt8](repeating: 0x11, count: 31))
        let encodedHigh = Ukey2Handshake.encodeSignedBigEndianCoordinate(highBitCoord)
        XCTAssertEqual(encodedHigh.count, 33)
        XCTAssertEqual(encodedHigh.first, 0x00)
        XCTAssertEqual(try Ukey2Handshake.decodeSignedBigEndianCoordinate(encodedHigh), highBitCoord)

        let lowCoord = Data([0x00, 0x00, 0x7F] + [UInt8](repeating: 0x22, count: 29))
        let encodedLow = Ukey2Handshake.encodeSignedBigEndianCoordinate(lowCoord)
        XCTAssertEqual(encodedLow.count, 30)
        XCTAssertEqual(try Ukey2Handshake.decodeSignedBigEndianCoordinate(encodedLow), lowCoord)

        // D2DSecureChannel bidirectional encrypt/decrypt & tamper detection
        let clientChannel = D2DSecureChannel(keys: clientKeys)
        let serverChannel = D2DSecureChannel(keys: serverKeys)

        let msg1 = Data("hello-quick-share-1".utf8)
        let sealed1 = try clientChannel.encrypt(msg1)
        XCTAssertEqual(try serverChannel.decrypt(sealed1), msg1)

        let msg2 = Data("hello-quick-share-2".utf8)
        let sealed2 = try serverChannel.encrypt(msg2)

        // Tamper signature byte
        var tampered = sealed2
        tampered[tampered.count - 1] ^= 0xFF
        XCTAssertThrowsError(try clientChannel.decrypt(tampered)) { error in
            XCTAssertEqual(error as? Ukey2Error, .invalidSignature)
        }

        // Valid sealed2 still decrypts on client at seq=1 because tampered failed before incrementing recvSeq
        XCTAssertEqual(try clientChannel.decrypt(sealed2), msg2)

        // Replay of sealed2 fails sequence check
        XCTAssertThrowsError(try clientChannel.decrypt(sealed2))
    }

    // 4. Full real-TCP loopback Quick Share transfer (2 binary files incl. 1.5 MB multi-chunk + URL text)
    func testFullQuickShareLoopbackMultiFileAndTextTransfer() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("qs-loopback-\(UUID().uuidString)", isDirectory: true)
        let srcDir = tempRoot.appendingPathComponent("src", isDirectory: true)
        let dstDir = tempRoot.appendingPathComponent("dst", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fileA = srcDir.appendingPathComponent("clip_video.bin")
        let dataA = RandomBytes.generate(count: 1_572_864) // 1.5 MB -> multiple 512 KiB chunks
        try dataA.write(to: fileA)

        let fileB = srcDir.appendingPathComponent("notes.txt")
        let dataB = Data("Samsung Galaxy S25 Ultra <-> MacBook Pro".utf8)
        try dataB.write(to: fileB)

        let listener = try POSIXTCPListener(bindHost: "127.0.0.1", port: 0)
        let serverPinBox = LockedBox<String?>(nil)
        let clientPinBox = LockedBox<String?>(nil)
        let acceptedSocketBox = LockedBox<CheckedContinuation<POSIXSocket, Error>?>(nil)
        defer {
            listener.stop()
            if let leaked = acceptedSocketBox.take() {
                leaked.resume(throwing: TransportError.endOfStream)
            }
        }

        let inboundTask = Task<InboundTransferResult, Error> {
            let socket: POSIXSocket = try await withCheckedThrowingContinuation { cont in
                acceptedSocketBox.set(cont)
                listener.startAccepting { sock in
                    if let pending = acceptedSocketBox.take() {
                        pending.resume(returning: sock)
                    } else {
                        sock.close()
                    }
                }
            }
            let session = InboundQuickShareSession(
                socket: socket,
                destinationDirectory: dstDir,
                onApprovalNeeded: { request in
                    serverPinBox.set(request.pinCode)
                    return true
                },
                onProgress: { _ in }
            )
            return try await session.run()
        }

        let senderIdentity = QuickShareIdentity(deviceName: "Galaxy S25 Ultra", endpointId: "GALX", deviceType: .phone)
        let outbound = OutboundQuickShareSession(
            host: "127.0.0.1",
            port: listener.port,
            identity: senderIdentity,
            peerName: "Mac",
            items: [
                .file(fileA),
                .file(fileB),
                .text(title: "Shared Link", content: "https://example.com/share", isURL: true)
            ],
            onPinReady: { pin in
                clientPinBox.set(pin)
            },
            onProgress: { _ in }
        )

        let outboundResult = try await outbound.run()
        let inboundResult = try await inboundTask.value

        XCTAssertNotNil(serverPinBox.get())
        XCTAssertEqual(serverPinBox.get(), clientPinBox.get())
        XCTAssertEqual(outboundResult.pinCode, inboundResult.pinCode)
        XCTAssertEqual(inboundResult.savedFiles.count, 2)
        XCTAssertEqual(inboundResult.receivedTexts.count, 1)
        XCTAssertEqual(inboundResult.receivedTexts.first?.content, "https://example.com/share")

        let savedA = inboundResult.savedFiles.first { $0.lastPathComponent == "clip_video.bin" }
        let savedB = inboundResult.savedFiles.first { $0.lastPathComponent == "notes.txt" }
        XCTAssertNotNil(savedA)
        XCTAssertNotNil(savedB)

        let recvDataA = try Data(contentsOf: savedA!)
        let recvDataB = try Data(contentsOf: savedB!)
        XCTAssertEqual(Data(SHA256.hash(data: recvDataA)), Data(SHA256.hash(data: dataA)))
        XCTAssertEqual(recvDataB, dataB)
    }

    // 5. Instant QR Wi-Fi Bridge HTTP server upload, download, text, and token auth test
    func testWiFiBridgeServerUploadDownloadAndText() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("qr-bridge-test-\(UUID().uuidString)", isDirectory: true)
        let macStagedDir = tempRoot.appendingPathComponent("staged", isDirectory: true)
        let macDownloadsDir = tempRoot.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: macStagedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: macDownloadsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let macOutFile = macStagedDir.appendingPathComponent("mac_export.bin")
        let macOutData = RandomBytes.generate(count: 640_000)
        try macOutData.write(to: macOutFile)
        let stagedItem = BridgeStagedFile(url: macOutFile, displayName: "mac_export.bin", size: Int64(macOutData.count))

        let receivedFiles = LockedBox<[URL]>([])
        let receivedTexts = LockedBox<[String]>([])

        let server = WiFiBridgeServer(
            bindHost: "127.0.0.1",
            callbacks: WiFiBridgeServer.Callbacks(
                getMacName: { "Test Mac" },
                getDestinationDirectory: { macDownloadsDir },
                getStagedFiles: { [stagedItem] },
                getSharedTexts: { [BridgeSharedText(text: "Mac Link")] },
                onUploadProgress: { _, _, _ in },
                onFileReceived: { url, _ in
                    receivedFiles.mutate { $0.append(url) }
                },
                onFileDownloadedByPeer: { _ in },
                onTextReceived: { txt in
                    receivedTexts.mutate { $0.append(txt) }
                }
            )
        )
        try server.start(port: 0)
        defer { server.stop() }

        let token = server.token
        let baseURL = "http://127.0.0.1:\(server.port)"

        // Unauthorized request -> 403
        let badURL = URL(string: "\(baseURL)/api/state?t=wrongtoken")!
        let (_, badResp) = try await URLSession.shared.data(from: badURL)
        XCTAssertEqual((badResp as? HTTPURLResponse)?.statusCode, 403)

        // Upload 1.2 MB binary file (Samsung -> Mac)
        let phoneData = RandomBytes.generate(count: 1_200_000)
        var uploadReq = URLRequest(url: URL(string: "\(baseURL)/api/upload?t=\(token)&name=samsung_vid.mp4&size=\(phoneData.count)")!)
        uploadReq.httpMethod = "POST"
        uploadReq.httpBody = phoneData
        let (_, uploadResp) = try await URLSession.shared.data(for: uploadReq)
        XCTAssertEqual((uploadResp as? HTTPURLResponse)?.statusCode, 200)

        let savedURL = try XCTUnwrap(receivedFiles.get().first)
        let savedData = try Data(contentsOf: savedURL)
        XCTAssertEqual(Data(SHA256.hash(data: savedData)), Data(SHA256.hash(data: phoneData)))

        // Download staged file (Mac -> Samsung)
        let dlURL = URL(string: "\(baseURL)/api/download/\(stagedItem.id)?t=\(token)")!
        let (dlData, dlResp) = try await URLSession.shared.data(from: dlURL)
        XCTAssertEqual((dlResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(Data(SHA256.hash(data: dlData)), Data(SHA256.hash(data: macOutData)))

        // Text upload (Samsung -> Mac)
        var textReq = URLRequest(url: URL(string: "\(baseURL)/api/text?t=\(token)")!)
        textReq.httpMethod = "POST"
        textReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        textReq.httpBody = try JSONSerialization.data(withJSONObject: ["text": "Hello from Galaxy!"])
        let (_, textResp) = try await URLSession.shared.data(for: textReq)
        XCTAssertEqual((textResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(receivedTexts.get(), ["Hello from Galaxy!"])
    }

    // 6. Loopback URL helper for USB Direct Bridge
    func testWiFiBridgeLoopbackURLAndStateEndpoint() async throws {
        let server = WiFiBridgeServer(
            bindHost: "127.0.0.1",
            callbacks: WiFiBridgeServer.Callbacks(
                getMacName: { "Loopback Mac" },
                getDestinationDirectory: { FileManager.default.temporaryDirectory },
                getStagedFiles: { [] },
                getSharedTexts: { [] },
                onUploadProgress: { _, _, _ in },
                onFileReceived: { _, _ in },
                onFileDownloadedByPeer: { _ in },
                onTextReceived: { _ in }
            )
        )
        try server.start(port: 0)
        defer { server.stop() }

        let expectedPrefix = "http://127.0.0.1:\(server.port)/?t=\(server.token)"
        XCTAssertEqual(server.loopbackBridgeURLString, expectedPrefix)

        let stateURL = URL(string: "http://127.0.0.1:\(server.port)/api/state?t=\(server.token)")!
        let (data, resp) = try await URLSession.shared.data(from: stateURL)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 200)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(json?["macName"] as? String, "Loopback Mac")
    }

    // 7. Multi-host connect fallback from unreachable host to working listener
    func testPOSIXSocketConnectFallbackAcrossCandidateHosts() async throws {
        let listener = try POSIXTCPListener(bindHost: "127.0.0.1", port: 0)
        defer { listener.stop() }

        let accepted = LockedBox<Bool>(false)
        listener.startAccepting { sock in
            accepted.set(true)
            sock.close()
        }

        // 192.0.2.1 (TEST-NET-1) is unreachable; fallback should quickly connect to 127.0.0.1.
        let socket = try await POSIXSocket.connect(
            hosts: ["192.0.2.1", "127.0.0.1"],
            port: listener.port,
            timeoutPerHost: 0.4
        )
        socket.close()

        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(accepted.get())
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func mutate(_ block: (inout T) -> Void) {
        lock.lock()
        block(&value)
        lock.unlock()
    }
}

private extension LockedBox {
    func take<U>() -> U? where T == U? {
        lock.lock()
        defer { lock.unlock() }
        let current = value
        value = nil
        return current
    }
}
