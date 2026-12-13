import Foundation

// MARK: - UKEY2 Messages

public enum Ukey2MessageType: Int32, Equatable, Sendable {
    case unknown = 0
    case alert = 1
    case clientInit = 2
    case serverInit = 3
    case clientFinish = 4
}

public enum Ukey2HandshakeCipher: Int32, Equatable, Sendable {
    case reserved = 0
    case p256Sha512 = 100
    case curve25519Sha512 = 200
}

public struct Ukey2Message: Equatable, Sendable {
    public var messageType: Ukey2MessageType
    public var messageData: Data

    public init(messageType: Ukey2MessageType, messageData: Data) {
        self.messageType = messageType
        self.messageData = messageData
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(messageType.rawValue, fieldNumber: 1)
        writer.writeBytes(messageData, fieldNumber: 2)
        return writer.data
    }

    public static func decode(from data: Data) throws -> Ukey2Message {
        var type: Ukey2MessageType = .unknown
        var payload = Data()
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: type = Ukey2MessageType(rawValue: field.int32Value) ?? .unknown
            case 2: payload = field.dataValue
            default: break
            }
        }
        return Ukey2Message(messageType: type, messageData: payload)
    }
}

public struct Ukey2CipherCommitment: Equatable, Sendable {
    public var handshakeCipher: Ukey2HandshakeCipher
    public var commitment: Data

    public init(handshakeCipher: Ukey2HandshakeCipher, commitment: Data) {
        self.handshakeCipher = handshakeCipher
        self.commitment = commitment
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(handshakeCipher.rawValue, fieldNumber: 1)
        writer.writeBytes(commitment, fieldNumber: 2)
        return writer.data
    }

    public static func decode(from data: Data) throws -> Ukey2CipherCommitment {
        var cipher: Ukey2HandshakeCipher = .reserved
        var commitment = Data()
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: cipher = Ukey2HandshakeCipher(rawValue: field.int32Value) ?? .reserved
            case 2: commitment = field.dataValue
            default: break
            }
        }
        return Ukey2CipherCommitment(handshakeCipher: cipher, commitment: commitment)
    }
}

public struct Ukey2ClientInit: Equatable, Sendable {
    public var version: Int32
    public var random: Data
    public var cipherCommitments: [Ukey2CipherCommitment]
    public var nextProtocol: String

    public init(
        version: Int32 = 1,
        random: Data = RandomBytes.generate(count: 32),
        cipherCommitments: [Ukey2CipherCommitment],
        nextProtocol: String = "AES_256_CBC-HMAC_SHA256"
    ) {
        self.version = version
        self.random = random
        self.cipherCommitments = cipherCommitments
        self.nextProtocol = nextProtocol
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(version, fieldNumber: 1)
        writer.writeBytes(random, fieldNumber: 2)
        for commitment in cipherCommitments {
            writer.writeMessage(commitment.encode(), fieldNumber: 3)
        }
        writer.writeString(nextProtocol, fieldNumber: 4)
        return writer.data
    }

    public static func decode(from data: Data) throws -> Ukey2ClientInit {
        var version: Int32 = 1
        var random = Data()
        var commitments: [Ukey2CipherCommitment] = []
        var nextProtocol = ""
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: version = field.int32Value
            case 2: random = field.dataValue
            case 3: commitments.append(try Ukey2CipherCommitment.decode(from: field.dataValue))
            case 4: nextProtocol = field.stringValue ?? ""
            default: break
            }
        }
        return Ukey2ClientInit(version: version, random: random, cipherCommitments: commitments, nextProtocol: nextProtocol)
    }
}

public struct Ukey2ServerInit: Equatable, Sendable {
    public var version: Int32
    public var random: Data
    public var handshakeCipher: Ukey2HandshakeCipher
    public var publicKey: Data

    public init(
        version: Int32 = 1,
        random: Data = RandomBytes.generate(count: 32),
        handshakeCipher: Ukey2HandshakeCipher = .p256Sha512,
        publicKey: Data
    ) {
        self.version = version
        self.random = random
        self.handshakeCipher = handshakeCipher
        self.publicKey = publicKey
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(version, fieldNumber: 1)
        writer.writeBytes(random, fieldNumber: 2)
        writer.writeInt32(handshakeCipher.rawValue, fieldNumber: 3)
        writer.writeBytes(publicKey, fieldNumber: 4)
        return writer.data
    }

    public static func decode(from data: Data) throws -> Ukey2ServerInit {
        var version: Int32 = 1
        var random = Data()
        var cipher: Ukey2HandshakeCipher = .reserved
        var publicKey = Data()
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: version = field.int32Value
            case 2: random = field.dataValue
            case 3: cipher = Ukey2HandshakeCipher(rawValue: field.int32Value) ?? .reserved
            case 4: publicKey = field.dataValue
            default: break
            }
        }
        return Ukey2ServerInit(version: version, random: random, handshakeCipher: cipher, publicKey: publicKey)
    }
}

public struct Ukey2ClientFinished: Equatable, Sendable {
    public var publicKey: Data

    public init(publicKey: Data) {
        self.publicKey = publicKey
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeBytes(publicKey, fieldNumber: 1)
        return writer.data
    }

    public static func decode(from data: Data) throws -> Ukey2ClientFinished {
        var publicKey = Data()
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: publicKey = field.dataValue
            default: break
            }
        }
        return Ukey2ClientFinished(publicKey: publicKey)
    }
}

public struct EcP256PublicKey: Equatable, Sendable {
    public var x: Data
    public var y: Data

    public init(x: Data, y: Data) {
        self.x = x
        self.y = y
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeBytes(x, fieldNumber: 1)
        writer.writeBytes(y, fieldNumber: 2)
        return writer.data
    }

    public static func decode(from data: Data) throws -> EcP256PublicKey {
        var x = Data()
        var y = Data()
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: x = field.dataValue
            case 2: y = field.dataValue
            default: break
            }
        }
        return EcP256PublicKey(x: x, y: y)
    }
}

public enum PublicKeyType: Int32, Equatable, Sendable {
    case unknown = 0
    case ecP256 = 1
    case rsa2048 = 2
}

public struct GenericPublicKey: Equatable, Sendable {
    public var type: PublicKeyType
    public var ecP256PublicKey: EcP256PublicKey?

    public init(type: PublicKeyType = .ecP256, ecP256PublicKey: EcP256PublicKey?) {
        self.type = type
        self.ecP256PublicKey = ecP256PublicKey
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(type.rawValue, fieldNumber: 1)
        if let ecKey = ecP256PublicKey {
            writer.writeMessage(ecKey.encode(), fieldNumber: 2)
        }
        return writer.data
    }

    public static func decode(from data: Data) throws -> GenericPublicKey {
        var type: PublicKeyType = .unknown
        var ecKey: EcP256PublicKey?
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: type = PublicKeyType(rawValue: field.int32Value) ?? .unknown
            case 2: ecKey = try EcP256PublicKey.decode(from: field.dataValue)
            default: break
            }
        }
        return GenericPublicKey(type: type, ecP256PublicKey: ecKey)
    }
}

// MARK: - SecureMessage & DeviceToDeviceMessage

public struct GcmMetadata: Equatable, Sendable {
    public static let deviceToDeviceMessageType: Int32 = 13

    public var type: Int32
    public var version: Int32

    public init(type: Int32 = GcmMetadata.deviceToDeviceMessageType, version: Int32 = 1) {
        self.type = type
        self.version = version
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(type, fieldNumber: 1)
        writer.writeInt32(version, fieldNumber: 2)
        return writer.data
    }

    public static func decode(from data: Data) throws -> GcmMetadata {
        var type: Int32 = 0
        var version: Int32 = 0
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: type = field.int32Value
            case 2: version = field.int32Value
            default: break
            }
        }
        return GcmMetadata(type: type, version: version)
    }
}

public struct SecureMessageHeader: Equatable, Sendable {
    public static let sigSchemeHmacSha256: Int32 = 1
    public static let encSchemeAes256Cbc: Int32 = 2

    public var signatureScheme: Int32
    public var encryptionScheme: Int32
    public var iv: Data
    public var publicMetadata: Data

    public init(
        signatureScheme: Int32 = SecureMessageHeader.sigSchemeHmacSha256,
        encryptionScheme: Int32 = SecureMessageHeader.encSchemeAes256Cbc,
        iv: Data,
        publicMetadata: Data = GcmMetadata().encode()
    ) {
        self.signatureScheme = signatureScheme
        self.encryptionScheme = encryptionScheme
        self.iv = iv
        self.publicMetadata = publicMetadata
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(signatureScheme, fieldNumber: 1)
        writer.writeInt32(encryptionScheme, fieldNumber: 2)
        writer.writeBytes(iv, fieldNumber: 5)
        writer.writeBytes(publicMetadata, fieldNumber: 6)
        return writer.data
    }

    public static func decode(from data: Data) throws -> SecureMessageHeader {
        var sig: Int32 = 0
        var enc: Int32 = 0
        var iv = Data()
        var meta = Data()
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: sig = field.int32Value
            case 2: enc = field.int32Value
            case 5: iv = field.dataValue
            case 6: meta = field.dataValue
            default: break
            }
        }
        return SecureMessageHeader(signatureScheme: sig, encryptionScheme: enc, iv: iv, publicMetadata: meta)
    }
}

public struct HeaderAndBody: Equatable, Sendable {
    public var header: SecureMessageHeader
    public var body: Data

    public init(header: SecureMessageHeader, body: Data) {
        self.header = header
        self.body = body
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeMessage(header.encode(), fieldNumber: 1)
        writer.writeBytes(body, fieldNumber: 2)
        return writer.data
    }

    public static func decode(from data: Data) throws -> HeaderAndBody {
        var header: SecureMessageHeader?
        var body = Data()
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: header = try SecureMessageHeader.decode(from: field.dataValue)
            case 2: body = field.dataValue
            default: break
            }
        }
        guard let header else {
            throw ProtobufError.malformedField(1)
        }
        return HeaderAndBody(header: header, body: body)
    }
}

public struct SecureMessage: Equatable, Sendable {
    public var headerAndBody: Data
    public var signature: Data

    public init(headerAndBody: Data, signature: Data) {
        self.headerAndBody = headerAndBody
        self.signature = signature
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeBytes(headerAndBody, fieldNumber: 1)
        writer.writeBytes(signature, fieldNumber: 2)
        return writer.data
    }

    public static func decode(from data: Data) throws -> SecureMessage {
        var headerAndBody = Data()
        var signature = Data()
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: headerAndBody = field.dataValue
            case 2: signature = field.dataValue
            default: break
            }
        }
        return SecureMessage(headerAndBody: headerAndBody, signature: signature)
    }
}

public struct DeviceToDeviceMessage: Equatable, Sendable {
    public var message: Data
    public var sequenceNumber: Int32

    public init(message: Data, sequenceNumber: Int32) {
        self.message = message
        self.sequenceNumber = sequenceNumber
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeBytes(message, fieldNumber: 1)
        writer.writeInt32(sequenceNumber, fieldNumber: 2)
        return writer.data
    }

    public static func decode(from data: Data) throws -> DeviceToDeviceMessage {
        var message = Data()
        var seq: Int32 = 0
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: message = field.dataValue
            case 2: seq = field.int32Value
            default: break
            }
        }
        return DeviceToDeviceMessage(message: message, sequenceNumber: seq)
    }
}

// MARK: - Nearby Connections OfflineFrame

public enum OfflineV1FrameType: Int32, Equatable, Sendable {
    case unknown = 0
    case connectionRequest = 1
    case connectionResponse = 2
    case payloadTransfer = 3
    case bandwidthUpgradeNegotiation = 4
    case keepAlive = 5
    case disconnection = 6
}

public struct ConnectionRequestFrame: Equatable, Sendable {
    public static let mediumWifiLan: Int32 = 5

    public var endpointId: String
    public var endpointName: String
    public var endpointInfo: Data
    public var nonce: Int32?
    public var mediums: [Int32]
    public var keepAliveIntervalMillis: Int32?
    public var keepAliveTimeoutMillis: Int32?

    public init(
        endpointId: String,
        endpointName: String,
        endpointInfo: Data,
        nonce: Int32? = nil,
        mediums: [Int32] = [ConnectionRequestFrame.mediumWifiLan],
        keepAliveIntervalMillis: Int32? = 5000,
        keepAliveTimeoutMillis: Int32? = 30000
    ) {
        self.endpointId = endpointId
        self.endpointName = endpointName
        self.endpointInfo = endpointInfo
        self.nonce = nonce
        self.mediums = mediums
        self.keepAliveIntervalMillis = keepAliveIntervalMillis
        self.keepAliveTimeoutMillis = keepAliveTimeoutMillis
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeString(endpointId, fieldNumber: 1)
        writer.writeString(endpointName, fieldNumber: 2)
        writer.writeBytes(endpointInfo, fieldNumber: 3)
        if let nonce {
            writer.writeInt32(nonce, fieldNumber: 4)
        }
        // Field 5 is MediumMetadata; field 6 is repeated Medium.
        for medium in mediums {
            writer.writeInt32(medium, fieldNumber: 6)
        }
        if let keepAliveIntervalMillis {
            writer.writeInt32(keepAliveIntervalMillis, fieldNumber: 8)
        }
        if let keepAliveTimeoutMillis {
            writer.writeInt32(keepAliveTimeoutMillis, fieldNumber: 9)
        }
        return writer.data
    }

    public static func decode(from data: Data) throws -> ConnectionRequestFrame {
        var endpointId = ""
        var endpointName = ""
        var endpointInfo = Data()
        var nonce: Int32?
        var mediums: [Int32] = []
        var keepAliveIntervalMillis: Int32?
        var keepAliveTimeoutMillis: Int32?
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: endpointId = field.stringValue ?? ""
            case 2: endpointName = field.stringValue ?? ""
            case 3: endpointInfo = field.dataValue
            case 4: nonce = field.int32Value
            case 5: break // medium_metadata
            case 6:
                if field.wireType == .varint {
                    mediums.append(field.int32Value)
                } else if field.wireType == .lengthDelimited {
                    var packedReader = ProtobufReader(data: field.dataValue)
                    while !packedReader.isAtEnd {
                        let val = try packedReader.readVarint()
                        mediums.append(Int32(truncatingIfNeeded: Int64(bitPattern: val)))
                    }
                }
            case 8: keepAliveIntervalMillis = field.int32Value
            case 9: keepAliveTimeoutMillis = field.int32Value
            default: break
            }
        }
        return ConnectionRequestFrame(
            endpointId: endpointId,
            endpointName: endpointName,
            endpointInfo: endpointInfo,
            nonce: nonce,
            mediums: mediums,
            keepAliveIntervalMillis: keepAliveIntervalMillis,
            keepAliveTimeoutMillis: keepAliveTimeoutMillis
        )
    }
}

public enum OfflineConnectionResponseStatus: Int32, Equatable, Sendable {
    case unknown = 0
    case accept = 1
    case reject = 2
}

public struct OsInfo: Equatable, Sendable {
    public static let osTypeUnknown: Int32 = 0
    public static let osTypeAndroid: Int32 = 1
    public static let osTypeChromeOS: Int32 = 2
    public static let osTypeWindows: Int32 = 3
    public static let osTypeApple: Int32 = 4

    public var type: Int32

    public init(type: Int32 = OsInfo.osTypeAndroid) {
        self.type = type
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(type, fieldNumber: 1)
        return writer.data
    }

    public static func decode(from data: Data) throws -> OsInfo {
        var osType: Int32 = 0
        for field in try ProtobufReader.readAllFields(from: data) {
            if field.number == 1 {
                osType = field.int32Value
            }
        }
        return OsInfo(type: osType)
    }
}

public struct OfflineConnectionResponseFrame: Equatable, Sendable {
    public var status: Int32
    public var handshakeData: Data?
    public var response: OfflineConnectionResponseStatus
    public var osInfo: OsInfo?
    public var multiplexSocketBitmask: Int32
    public var safeToDisconnectVersion: Int32

    public init(
        status: Int32 = 0,
        handshakeData: Data? = nil,
        response: OfflineConnectionResponseStatus = .accept,
        osInfo: OsInfo? = OsInfo(type: OsInfo.osTypeAndroid),
        multiplexSocketBitmask: Int32 = 0,
        safeToDisconnectVersion: Int32 = 1
    ) {
        self.status = status
        self.handshakeData = handshakeData
        self.response = response
        self.osInfo = osInfo
        self.multiplexSocketBitmask = multiplexSocketBitmask
        self.safeToDisconnectVersion = safeToDisconnectVersion
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(status, fieldNumber: 1)
        if let handshakeData {
            writer.writeBytes(handshakeData, fieldNumber: 2)
        }
        // CRITICAL: field 3 is response; field 2 is handshake_data (bytes).
        writer.writeInt32(response.rawValue, fieldNumber: 3)
        if let osInfo {
            writer.writeMessage(osInfo.encode(), fieldNumber: 4)
        }
        writer.writeInt32(multiplexSocketBitmask, fieldNumber: 5)
        writer.writeInt32(safeToDisconnectVersion, fieldNumber: 7)
        return writer.data
    }

    public static func decode(from data: Data) throws -> OfflineConnectionResponseFrame {
        var status: Int32 = 0
        var handshakeData: Data?
        var response: OfflineConnectionResponseStatus = .unknown
        var osInfo: OsInfo?
        var multiplexSocketBitmask: Int32 = 0
        var safeToDisconnectVersion: Int32 = 0
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: status = field.int32Value
            case 2:
                if field.wireType == .lengthDelimited {
                    handshakeData = field.dataValue
                }
            case 3: response = OfflineConnectionResponseStatus(rawValue: field.int32Value) ?? .unknown
            case 4: osInfo = try OsInfo.decode(from: field.dataValue)
            case 5: multiplexSocketBitmask = field.int32Value
            case 7: safeToDisconnectVersion = field.int32Value
            default: break
            }
        }
        return OfflineConnectionResponseFrame(
            status: status,
            handshakeData: handshakeData,
            response: response,
            osInfo: osInfo,
            multiplexSocketBitmask: multiplexSocketBitmask,
            safeToDisconnectVersion: safeToDisconnectVersion
        )
    }
}

public enum PayloadPacketType: Int32, Equatable, Sendable {
    case unknown = 0
    case data = 1
    case control = 2
    case payloadAck = 3
}

public enum PayloadType: Int32, Equatable, Sendable {
    case unknown = 0
    case bytes = 1
    case file = 2
    case stream = 3
}

public struct PayloadHeader: Equatable, Sendable {
    public var id: Int64
    public var type: PayloadType
    public var totalSize: Int64
    public var isSensitive: Bool
    public var fileName: String?
    public var parentFolder: String?

    public init(
        id: Int64,
        type: PayloadType,
        totalSize: Int64,
        isSensitive: Bool = false,
        fileName: String? = nil,
        parentFolder: String? = nil
    ) {
        self.id = id
        self.type = type
        self.totalSize = totalSize
        self.isSensitive = isSensitive
        self.fileName = fileName
        self.parentFolder = parentFolder
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt64(id, fieldNumber: 1)
        writer.writeInt32(type.rawValue, fieldNumber: 2)
        writer.writeInt64(totalSize, fieldNumber: 3)
        if isSensitive {
            writer.writeBool(true, fieldNumber: 4)
        }
        if let fileName {
            writer.writeString(fileName, fieldNumber: 5)
        }
        if let parentFolder {
            writer.writeString(parentFolder, fieldNumber: 6)
        }
        return writer.data
    }

    public static func decode(from data: Data) throws -> PayloadHeader {
        var id: Int64 = 0
        var type: PayloadType = .unknown
        var totalSize: Int64 = 0
        var isSensitive = false
        var fileName: String?
        var parentFolder: String?
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: id = field.int64Value
            case 2: type = PayloadType(rawValue: field.int32Value) ?? .unknown
            case 3: totalSize = field.int64Value
            case 4: isSensitive = field.boolValue
            case 5: fileName = field.stringValue
            case 6: parentFolder = field.stringValue
            default: break
            }
        }
        return PayloadHeader(
            id: id,
            type: type,
            totalSize: totalSize,
            isSensitive: isSensitive,
            fileName: fileName,
            parentFolder: parentFolder
        )
    }
}

public struct PayloadChunk: Equatable, Sendable {
    public static let flagLastChunk: Int32 = 1

    public var flags: Int32
    public var offset: Int64
    public var body: Data

    public var isLastChunk: Bool {
        (flags & PayloadChunk.flagLastChunk) != 0
    }

    public init(flags: Int32, offset: Int64, body: Data) {
        self.flags = flags
        self.offset = offset
        self.body = body
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(flags, fieldNumber: 1)
        writer.writeInt64(offset, fieldNumber: 2)
        writer.writeBytes(body, fieldNumber: 3)
        return writer.data
    }

    public static func decode(from data: Data) throws -> PayloadChunk {
        var flags: Int32 = 0
        var offset: Int64 = 0
        var body = Data()
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: flags = field.int32Value
            case 2: offset = field.int64Value
            case 3: body = field.dataValue
            default: break
            }
        }
        return PayloadChunk(flags: flags, offset: offset, body: body)
    }
}

public struct PayloadControlMessage: Equatable, Sendable {
    public static let eventPayloadCanceled: Int32 = 1

    public var event: Int32
    public var offset: Int64

    public init(event: Int32, offset: Int64 = 0) {
        self.event = event
        self.offset = offset
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(event, fieldNumber: 1)
        writer.writeInt64(offset, fieldNumber: 2)
        return writer.data
    }

    public static func decode(from data: Data) throws -> PayloadControlMessage {
        var event: Int32 = 0
        var offset: Int64 = 0
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: event = field.int32Value
            case 2: offset = field.int64Value
            default: break
            }
        }
        return PayloadControlMessage(event: event, offset: offset)
    }
}

public struct PayloadTransferFrame: Equatable, Sendable {
    public var packetType: PayloadPacketType
    public var payloadHeader: PayloadHeader?
    public var payloadChunk: PayloadChunk?
    public var controlMessage: PayloadControlMessage?

    public init(
        packetType: PayloadPacketType,
        payloadHeader: PayloadHeader? = nil,
        payloadChunk: PayloadChunk? = nil,
        controlMessage: PayloadControlMessage? = nil
    ) {
        self.packetType = packetType
        self.payloadHeader = payloadHeader
        self.payloadChunk = payloadChunk
        self.controlMessage = controlMessage
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(packetType.rawValue, fieldNumber: 1)
        if let payloadHeader {
            writer.writeMessage(payloadHeader.encode(), fieldNumber: 2)
        }
        if let payloadChunk {
            writer.writeMessage(payloadChunk.encode(), fieldNumber: 3)
        }
        if let controlMessage {
            writer.writeMessage(controlMessage.encode(), fieldNumber: 4)
        }
        return writer.data
    }

    public static func decode(from data: Data) throws -> PayloadTransferFrame {
        var packetType: PayloadPacketType = .unknown
        var header: PayloadHeader?
        var chunk: PayloadChunk?
        var control: PayloadControlMessage?
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: packetType = PayloadPacketType(rawValue: field.int32Value) ?? .unknown
            case 2: header = try PayloadHeader.decode(from: field.dataValue)
            case 3: chunk = try PayloadChunk.decode(from: field.dataValue)
            case 4: control = try PayloadControlMessage.decode(from: field.dataValue)
            default: break
            }
        }
        return PayloadTransferFrame(
            packetType: packetType,
            payloadHeader: header,
            payloadChunk: chunk,
            controlMessage: control
        )
    }
}

public struct KeepAliveFrame: Equatable, Sendable {
    public var ack: Bool

    public init(ack: Bool) {
        self.ack = ack
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeBool(ack, fieldNumber: 1)
        return writer.data
    }

    public static func decode(from data: Data) throws -> KeepAliveFrame {
        var ack = false
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: ack = field.boolValue
            default: break
            }
        }
        return KeepAliveFrame(ack: ack)
    }
}

public struct DisconnectionFrame: Equatable, Sendable {
    public var requestSafeToDisconnect: Bool
    public var ackSafeToDisconnect: Bool

    public init(requestSafeToDisconnect: Bool = true, ackSafeToDisconnect: Bool = false) {
        self.requestSafeToDisconnect = requestSafeToDisconnect
        self.ackSafeToDisconnect = ackSafeToDisconnect
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeBool(requestSafeToDisconnect, fieldNumber: 1)
        writer.writeBool(ackSafeToDisconnect, fieldNumber: 2)
        return writer.data
    }

    public static func decode(from data: Data) throws -> DisconnectionFrame {
        var req = false
        var ack = false
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: req = field.boolValue
            case 2: ack = field.boolValue
            default: break
            }
        }
        return DisconnectionFrame(requestSafeToDisconnect: req, ackSafeToDisconnect: ack)
    }
}

public struct OfflineV1Frame: Equatable, Sendable {
    public var type: OfflineV1FrameType
    public var connectionRequest: ConnectionRequestFrame?
    public var connectionResponse: OfflineConnectionResponseFrame?
    public var payloadTransfer: PayloadTransferFrame?
    public var keepAlive: KeepAliveFrame?
    public var disconnection: DisconnectionFrame?

    public init(
        type: OfflineV1FrameType,
        connectionRequest: ConnectionRequestFrame? = nil,
        connectionResponse: OfflineConnectionResponseFrame? = nil,
        payloadTransfer: PayloadTransferFrame? = nil,
        keepAlive: KeepAliveFrame? = nil,
        disconnection: DisconnectionFrame? = nil
    ) {
        self.type = type
        self.connectionRequest = connectionRequest
        self.connectionResponse = connectionResponse
        self.payloadTransfer = payloadTransfer
        self.keepAlive = keepAlive
        self.disconnection = disconnection
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(type.rawValue, fieldNumber: 1)
        if let connectionRequest {
            writer.writeMessage(connectionRequest.encode(), fieldNumber: 2)
        }
        if let connectionResponse {
            writer.writeMessage(connectionResponse.encode(), fieldNumber: 3)
        }
        if let payloadTransfer {
            writer.writeMessage(payloadTransfer.encode(), fieldNumber: 4)
        }
        if let keepAlive {
            writer.writeMessage(keepAlive.encode(), fieldNumber: 6)
        }
        if let disconnection {
            writer.writeMessage(disconnection.encode(), fieldNumber: 7)
        } else if type == .disconnection {
            writer.writeMessage(DisconnectionFrame(requestSafeToDisconnect: true, ackSafeToDisconnect: false).encode(), fieldNumber: 7)
        }
        return writer.data
    }

    public static func decode(from data: Data) throws -> OfflineV1Frame {
        var type: OfflineV1FrameType = .unknown
        var req: ConnectionRequestFrame?
        var resp: OfflineConnectionResponseFrame?
        var payload: PayloadTransferFrame?
        var keepAlive: KeepAliveFrame?
        var disconnection: DisconnectionFrame?
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: type = OfflineV1FrameType(rawValue: field.int32Value) ?? .unknown
            case 2: req = try ConnectionRequestFrame.decode(from: field.dataValue)
            case 3: resp = try OfflineConnectionResponseFrame.decode(from: field.dataValue)
            case 4: payload = try PayloadTransferFrame.decode(from: field.dataValue)
            case 5: break
            case 6: keepAlive = try KeepAliveFrame.decode(from: field.dataValue)
            case 7: disconnection = try DisconnectionFrame.decode(from: field.dataValue)
            default: break
            }
        }
        return OfflineV1Frame(
            type: type,
            connectionRequest: req,
            connectionResponse: resp,
            payloadTransfer: payload,
            keepAlive: keepAlive,
            disconnection: disconnection
        )
    }
}

public struct OfflineFrame: Equatable, Sendable {
    public var version: Int32
    public var v1: OfflineV1Frame?

    public init(version: Int32 = 1, v1: OfflineV1Frame) {
        self.version = version
        self.v1 = v1
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(version, fieldNumber: 1)
        if let v1 {
            writer.writeMessage(v1.encode(), fieldNumber: 2)
        }
        return writer.data
    }

    public static func decode(from data: Data) throws -> OfflineFrame {
        var version: Int32 = 1
        var v1: OfflineV1Frame?
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: version = field.int32Value
            case 2: v1 = try OfflineV1Frame.decode(from: field.dataValue)
            default: break
            }
        }
        return OfflineFrame(version: version, v1: v1 ?? OfflineV1Frame(type: .unknown))
    }
}

// MARK: - Nearby Sharing Frames (sharing.nearby.Frame)

public enum SharingV1FrameType: Int32, Equatable, Sendable {
    case unknown = 0
    case introduction = 1
    case response = 2
    case pairedKeyEncryption = 3
    case pairedKeyResult = 4
    case certificateInfo = 5
    case cancel = 6
}

public enum SharingFileType: Int32, Equatable, Sendable {
    case unknown = 0
    case image = 1
    case video = 2
    case app = 3
    case audio = 4
}

public struct FileMetadata: Equatable, Sendable {
    public var name: String
    public var type: SharingFileType
    public var payloadId: Int64
    public var size: Int64
    public var mimeType: String
    public var id: Int64

    public init(
        name: String,
        type: SharingFileType,
        payloadId: Int64,
        size: Int64,
        mimeType: String,
        id: Int64
    ) {
        self.name = name
        self.type = type
        self.payloadId = payloadId
        self.size = size
        self.mimeType = mimeType
        self.id = id
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeString(name, fieldNumber: 1)
        writer.writeInt32(type.rawValue, fieldNumber: 2)
        writer.writeInt64(payloadId, fieldNumber: 3)
        writer.writeInt64(size, fieldNumber: 4)
        writer.writeString(mimeType, fieldNumber: 5)
        writer.writeInt64(id, fieldNumber: 6)
        return writer.data
    }

    public static func decode(from data: Data) throws -> FileMetadata {
        var name = "Received_File"
        var type: SharingFileType = .unknown
        var payloadId: Int64 = 0
        var size: Int64 = 0
        var mimeType = "application/octet-stream"
        var id: Int64 = 0
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: name = field.stringValue ?? "Received_File"
            case 2: type = SharingFileType(rawValue: field.int32Value) ?? .unknown
            case 3: payloadId = field.int64Value
            case 4: size = field.int64Value
            case 5: mimeType = field.stringValue ?? "application/octet-stream"
            case 6: id = field.int64Value
            default: break
            }
        }
        return FileMetadata(name: name, type: type, payloadId: payloadId, size: size, mimeType: mimeType, id: id)
    }
}

public enum SharingTextType: Int32, Equatable, Sendable {
    case unknown = 0
    case text = 1
    case url = 2
    case address = 3
    case phoneNumber = 4
}

public struct TextMetadata: Equatable, Sendable {
    public var textTitle: String
    public var type: SharingTextType
    public var payloadId: Int64
    public var size: Int64
    public var id: Int64

    public init(
        textTitle: String,
        type: SharingTextType,
        payloadId: Int64,
        size: Int64,
        id: Int64
    ) {
        self.textTitle = textTitle
        self.type = type
        self.payloadId = payloadId
        self.size = size
        self.id = id
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeString(textTitle, fieldNumber: 2)
        writer.writeInt32(type.rawValue, fieldNumber: 3)
        writer.writeInt64(payloadId, fieldNumber: 4)
        writer.writeInt64(size, fieldNumber: 5)
        writer.writeInt64(id, fieldNumber: 6)
        return writer.data
    }

    public static func decode(from data: Data) throws -> TextMetadata {
        var title = ""
        var type: SharingTextType = .text
        var payloadId: Int64 = 0
        var size: Int64 = 0
        var id: Int64 = 0
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 2: title = field.stringValue ?? ""
            case 3: type = SharingTextType(rawValue: field.int32Value) ?? .text
            case 4: payloadId = field.int64Value
            case 5: size = field.int64Value
            case 6: id = field.int64Value
            default: break
            }
        }
        return TextMetadata(textTitle: title, type: type, payloadId: payloadId, size: size, id: id)
    }
}

public struct IntroductionFrame: Equatable, Sendable {
    public var fileMetadata: [FileMetadata]
    public var textMetadata: [TextMetadata]

    public init(fileMetadata: [FileMetadata] = [], textMetadata: [TextMetadata] = []) {
        self.fileMetadata = fileMetadata
        self.textMetadata = textMetadata
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        for file in fileMetadata {
            writer.writeMessage(file.encode(), fieldNumber: 1)
        }
        for text in textMetadata {
            writer.writeMessage(text.encode(), fieldNumber: 2)
        }
        return writer.data
    }

    public static func decode(from data: Data) throws -> IntroductionFrame {
        var files: [FileMetadata] = []
        var texts: [TextMetadata] = []
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: files.append(try FileMetadata.decode(from: field.dataValue))
            case 2: texts.append(try TextMetadata.decode(from: field.dataValue))
            default: break
            }
        }
        return IntroductionFrame(fileMetadata: files, textMetadata: texts)
    }
}

public enum SharingResponseStatus: Int32, Equatable, Sendable {
    case unknown = 0
    case accept = 1
    case reject = 2
    case notEnoughSpace = 3
    case unsupportedAttachmentType = 4
    case timedOut = 5
}

public struct SharingConnectionResponseFrame: Equatable, Sendable {
    public var status: SharingResponseStatus

    public init(status: SharingResponseStatus) {
        self.status = status
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(status.rawValue, fieldNumber: 1)
        return writer.data
    }

    public static func decode(from data: Data) throws -> SharingConnectionResponseFrame {
        var status: SharingResponseStatus = .unknown
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: status = SharingResponseStatus(rawValue: field.int32Value) ?? .unknown
            default: break
            }
        }
        return SharingConnectionResponseFrame(status: status)
    }
}

public struct PairedKeyEncryptionFrame: Equatable, Sendable {
    public var signedData: Data
    public var secretIdHash: Data

    public init(
        signedData: Data = RandomBytes.generate(count: 72),
        secretIdHash: Data = RandomBytes.generate(count: 6)
    ) {
        self.signedData = signedData
        self.secretIdHash = secretIdHash
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeBytes(signedData, fieldNumber: 1)
        writer.writeBytes(secretIdHash, fieldNumber: 2)
        return writer.data
    }

    public static func decode(from data: Data) throws -> PairedKeyEncryptionFrame {
        var signedData = Data()
        var secretIdHash = Data()
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: signedData = field.dataValue
            case 2: secretIdHash = field.dataValue
            default: break
            }
        }
        return PairedKeyEncryptionFrame(signedData: signedData, secretIdHash: secretIdHash)
    }
}

public enum PairedKeyResultStatus: Int32, Equatable, Sendable {
    case unknown = 0
    case success = 1
    case fail = 2
    case unable = 3
}

public struct PairedKeyResultFrame: Equatable, Sendable {
    public var status: PairedKeyResultStatus

    public init(status: PairedKeyResultStatus = .unable) {
        self.status = status
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(status.rawValue, fieldNumber: 1)
        return writer.data
    }

    public static func decode(from data: Data) throws -> PairedKeyResultFrame {
        var status: PairedKeyResultStatus = .unknown
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: status = PairedKeyResultStatus(rawValue: field.int32Value) ?? .unknown
            default: break
            }
        }
        return PairedKeyResultFrame(status: status)
    }
}

public struct SharingV1Frame: Equatable, Sendable {
    public var type: SharingV1FrameType
    public var introduction: IntroductionFrame?
    public var connectionResponse: SharingConnectionResponseFrame?
    public var pairedKeyEncryption: PairedKeyEncryptionFrame?
    public var pairedKeyResult: PairedKeyResultFrame?

    public init(
        type: SharingV1FrameType,
        introduction: IntroductionFrame? = nil,
        connectionResponse: SharingConnectionResponseFrame? = nil,
        pairedKeyEncryption: PairedKeyEncryptionFrame? = nil,
        pairedKeyResult: PairedKeyResultFrame? = nil
    ) {
        self.type = type
        self.introduction = introduction
        self.connectionResponse = connectionResponse
        self.pairedKeyEncryption = pairedKeyEncryption
        self.pairedKeyResult = pairedKeyResult
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(type.rawValue, fieldNumber: 1)
        if let introduction {
            writer.writeMessage(introduction.encode(), fieldNumber: 2)
        }
        if let connectionResponse {
            writer.writeMessage(connectionResponse.encode(), fieldNumber: 3)
        }
        if let pairedKeyEncryption {
            writer.writeMessage(pairedKeyEncryption.encode(), fieldNumber: 4)
        }
        if let pairedKeyResult {
            writer.writeMessage(pairedKeyResult.encode(), fieldNumber: 5)
        }
        return writer.data
    }

    public static func decode(from data: Data) throws -> SharingV1Frame {
        var type: SharingV1FrameType = .unknown
        var intro: IntroductionFrame?
        var resp: SharingConnectionResponseFrame?
        var pke: PairedKeyEncryptionFrame?
        var pkr: PairedKeyResultFrame?
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: type = SharingV1FrameType(rawValue: field.int32Value) ?? .unknown
            case 2: intro = try IntroductionFrame.decode(from: field.dataValue)
            case 3: resp = try SharingConnectionResponseFrame.decode(from: field.dataValue)
            case 4: pke = try PairedKeyEncryptionFrame.decode(from: field.dataValue)
            case 5: pkr = try PairedKeyResultFrame.decode(from: field.dataValue)
            default: break
            }
        }
        return SharingV1Frame(
            type: type,
            introduction: intro,
            connectionResponse: resp,
            pairedKeyEncryption: pke,
            pairedKeyResult: pkr
        )
    }
}

public struct SharingFrame: Equatable, Sendable {
    public var version: Int32
    public var v1: SharingV1Frame?

    public init(version: Int32 = 1, v1: SharingV1Frame) {
        self.version = version
        self.v1 = v1
    }

    public func encode() -> Data {
        var writer = ProtobufWriter()
        writer.writeInt32(version, fieldNumber: 1)
        if let v1 {
            writer.writeMessage(v1.encode(), fieldNumber: 2)
        }
        return writer.data
    }

    public static func decode(from data: Data) throws -> SharingFrame {
        var version: Int32 = 1
        var v1: SharingV1Frame?
        for field in try ProtobufReader.readAllFields(from: data) {
            switch field.number {
            case 1: version = field.int32Value
            case 2: v1 = try SharingV1Frame.decode(from: field.dataValue)
            default: break
            }
        }
        return SharingFrame(version: version, v1: v1 ?? SharingV1Frame(type: .unknown))
    }
}
