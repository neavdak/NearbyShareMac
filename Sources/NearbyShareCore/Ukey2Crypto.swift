import Foundation
import CryptoKit
import CommonCrypto

public enum Ukey2Error: Error, LocalizedError, Equatable {
    case unexpectedMessageType(Ukey2MessageType)
    case unsupportedCipher
    case invalidCommitment
    case invalidPublicKey
    case invalidSignature
    case encryptionFailed(Int32)
    case decryptionFailed(Int32)
    case invalidSequenceNumber(expected: Int32, actual: Int32)
    case invalidPublicMetadata

    public var errorDescription: String? {
        switch self {
        case .unexpectedMessageType(let type):
            return "Unexpected UKEY2 message type: \(type.rawValue)."
        case .unsupportedCipher:
            return "Peer offered no supported UKEY2 handshake cipher."
        case .invalidCommitment:
            return "UKEY2 client commitment verification failed."
        case .invalidPublicKey:
            return "Invalid P-256 public key in UKEY2 handshake."
        case .invalidSignature:
            return "SecureMessage HMAC-SHA256 verification failed."
        case .encryptionFailed(let status):
            return "AES-256-CBC encryption failed with CommonCrypto status \(status)."
        case .decryptionFailed(let status):
            return "AES-256-CBC decryption failed with CommonCrypto status \(status)."
        case .invalidSequenceNumber(let expected, let actual):
            return "Unexpected sequence number \(actual), expected \(expected)."
        case .invalidPublicMetadata:
            return "Unexpected SecureMessage public metadata."
        }
    }
}

public struct Ukey2SessionKeys: Sendable {
    public let encryptKey: SymmetricKey
    public let sendHmacKey: SymmetricKey
    public let decryptKey: SymmetricKey
    public let recvHmacKey: SymmetricKey
    public let authString: Data
    public let pinCode: String
}

public enum Ukey2Role: Sendable {
    case server
    case client
}

public final class Ukey2Handshake {
    public let role: Ukey2Role
    private let privateKey: P256.KeyAgreement.PrivateKey

    private var clientInitOuterBytes: Data?
    private var serverInitOuterBytes: Data?
    private var expectedCommitment: Data?
    private var prebuiltClientFinishOuterBytes: Data?

    public init(role: Ukey2Role, privateKey: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey()) {
        self.role = role
        self.privateKey = privateKey
    }

    // MARK: - Client Role

    public func makeClientInit() -> Data {
        let genericPubKey = Self.encodeP256GenericPublicKey(privateKey.publicKey)
        let clientFinished = Ukey2ClientFinished(publicKey: genericPubKey)
        let finishOuter = Ukey2Message(messageType: .clientFinish, messageData: clientFinished.encode()).encode()
        self.prebuiltClientFinishOuterBytes = finishOuter

        let commitmentDigest = Data(SHA512.hash(data: finishOuter))
        let commitment = Ukey2CipherCommitment(handshakeCipher: .p256Sha512, commitment: commitmentDigest)
        let clientInit = Ukey2ClientInit(
            version: 1,
            random: RandomBytes.generate(count: 32),
            cipherCommitments: [commitment],
            nextProtocol: "AES_256_CBC-HMAC_SHA256"
        )
        let outer = Ukey2Message(messageType: .clientInit, messageData: clientInit.encode()).encode()
        self.clientInitOuterBytes = outer
        return outer
    }

    public func handleServerInit(_ serverInitOuter: Data) throws -> (clientFinishBytes: Data, sessionKeys: Ukey2SessionKeys) {
        guard role == .client else {
            throw Ukey2Error.unexpectedMessageType(.serverInit)
        }
        let outerMsg = try Ukey2Message.decode(from: serverInitOuter)
        guard outerMsg.messageType == .serverInit else {
            throw Ukey2Error.unexpectedMessageType(outerMsg.messageType)
        }
        let serverInit = try Ukey2ServerInit.decode(from: outerMsg.messageData)
        guard serverInit.handshakeCipher == .p256Sha512 else {
            throw Ukey2Error.unsupportedCipher
        }
        guard let clientInitOuterBytes, let prebuiltClientFinishOuterBytes else {
            throw Ukey2Error.unexpectedMessageType(.clientInit)
        }

        let peerGeneric = try GenericPublicKey.decode(from: serverInit.publicKey)
        let peerPublicKey = try Self.decodeP256GenericPublicKey(peerGeneric)
        let keys = try deriveSessionKeys(
            peerPublicKey: peerPublicKey,
            m1OuterBytes: clientInitOuterBytes,
            m2OuterBytes: serverInitOuter,
            role: .client
        )
        return (prebuiltClientFinishOuterBytes, keys)
    }

    // MARK: - Server Role

    public func handleClientInit(_ clientInitOuter: Data) throws -> Data {
        guard role == .server else {
            throw Ukey2Error.unexpectedMessageType(.clientInit)
        }
        let outerMsg = try Ukey2Message.decode(from: clientInitOuter)
        guard outerMsg.messageType == .clientInit else {
            throw Ukey2Error.unexpectedMessageType(outerMsg.messageType)
        }
        let clientInit = try Ukey2ClientInit.decode(from: outerMsg.messageData)
        guard let p256Commitment = clientInit.cipherCommitments.first(where: { $0.handshakeCipher == .p256Sha512 }) else {
            throw Ukey2Error.unsupportedCipher
        }

        self.clientInitOuterBytes = clientInitOuter
        self.expectedCommitment = p256Commitment.commitment

        let genericPubKey = Self.encodeP256GenericPublicKey(privateKey.publicKey)
        let serverInit = Ukey2ServerInit(
            version: 1,
            random: RandomBytes.generate(count: 32),
            handshakeCipher: .p256Sha512,
            publicKey: genericPubKey
        )
        let serverInitOuter = Ukey2Message(messageType: .serverInit, messageData: serverInit.encode()).encode()
        self.serverInitOuterBytes = serverInitOuter
        return serverInitOuter
    }

    public func handleClientFinish(_ clientFinishOuter: Data) throws -> Ukey2SessionKeys {
        guard role == .server else {
            throw Ukey2Error.unexpectedMessageType(.clientFinish)
        }
        guard let expectedCommitment, let clientInitOuterBytes, let serverInitOuterBytes else {
            throw Ukey2Error.unexpectedMessageType(.clientInit)
        }
        let actualCommitment = Data(SHA512.hash(data: clientFinishOuter))
        guard actualCommitment == expectedCommitment else {
            throw Ukey2Error.invalidCommitment
        }

        let outerMsg = try Ukey2Message.decode(from: clientFinishOuter)
        guard outerMsg.messageType == .clientFinish else {
            throw Ukey2Error.unexpectedMessageType(outerMsg.messageType)
        }
        let clientFinished = try Ukey2ClientFinished.decode(from: outerMsg.messageData)
        let peerGeneric = try GenericPublicKey.decode(from: clientFinished.publicKey)
        let peerPublicKey = try Self.decodeP256GenericPublicKey(peerGeneric)

        return try deriveSessionKeys(
            peerPublicKey: peerPublicKey,
            m1OuterBytes: clientInitOuterBytes,
            m2OuterBytes: serverInitOuterBytes,
            role: .server
        )
    }

    // MARK: - Key Schedule & PIN

    private func deriveSessionKeys(
        peerPublicKey: P256.KeyAgreement.PublicKey,
        m1OuterBytes: Data,
        m2OuterBytes: Data,
        role: Ukey2Role
    ) throws -> Ukey2SessionKeys {
        let sharedSecret = try privateKey.sharedSecretFromKeyAgreement(with: peerPublicKey)
        let rawSecret = sharedSecret.withUnsafeBytes { Data($0) }
        let dhs = Data(SHA256.hash(data: rawSecret))
        let transcript = m1OuterBytes + m2OuterBytes

        let authKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: dhs),
            salt: Data("UKEY2 v1 auth".utf8),
            info: transcript,
            outputByteCount: 32
        )
        let authString = authKey.withUnsafeBytes { Data($0) }

        let nextSecret = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: dhs),
            salt: Data("UKEY2 v1 next".utf8),
            info: transcript,
            outputByteCount: 32
        )

        let d2dSalt = Data(SHA256.hash(data: Data("D2D".utf8)))
        let clientD2D = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: nextSecret,
            salt: d2dSalt,
            info: Data("client".utf8),
            outputByteCount: 32
        )
        let serverD2D = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: nextSecret,
            salt: d2dSalt,
            info: Data("server".utf8),
            outputByteCount: 32
        )

        let smSalt = Data(SHA256.hash(data: Data("SecureMessage".utf8)))
        let clientEnc = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: clientD2D,
            salt: smSalt,
            info: Data("ENC:2".utf8),
            outputByteCount: 32
        )
        let clientSig = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: clientD2D,
            salt: smSalt,
            info: Data("SIG:1".utf8),
            outputByteCount: 32
        )
        let serverEnc = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: serverD2D,
            salt: smSalt,
            info: Data("ENC:2".utf8),
            outputByteCount: 32
        )
        let serverSig = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: serverD2D,
            salt: smSalt,
            info: Data("SIG:1".utf8),
            outputByteCount: 32
        )

        let pin = Self.pinCode(fromAuthString: authString)

        switch role {
        case .server:
            return Ukey2SessionKeys(
                encryptKey: serverEnc,
                sendHmacKey: serverSig,
                decryptKey: clientEnc,
                recvHmacKey: clientSig,
                authString: authString,
                pinCode: pin
            )
        case .client:
            return Ukey2SessionKeys(
                encryptKey: clientEnc,
                sendHmacKey: clientSig,
                decryptKey: serverEnc,
                recvHmacKey: serverSig,
                authString: authString,
                pinCode: pin
            )
        }
    }

    public static func pinCode(fromAuthString authString: Data) -> String {
        var hash = 0
        var multiplier = 1
        for byte in authString {
            let signed = Int(Int8(bitPattern: byte))
            hash = (hash + signed * multiplier) % 9973
            multiplier = (multiplier * 31) % 9973
        }
        return String(format: "%04d", abs(hash))
    }

    // MARK: - P-256 BigInteger Signed Coordinate Conversion

    public static func encodeSignedBigEndianCoordinate(_ raw32: Data) -> Data {
        var bytes = [UInt8](raw32)
        while bytes.count > 1 && bytes[0] == 0x00 {
            bytes.removeFirst()
        }
        if let first = bytes.first, (first & 0x80) != 0 {
            bytes.insert(0x00, at: 0)
        }
        return Data(bytes)
    }

    public static func decodeSignedBigEndianCoordinate(_ raw: Data) throws -> Data {
        var bytes = [UInt8](raw)
        while bytes.count > 32 && bytes[0] == 0x00 {
            bytes.removeFirst()
        }
        guard bytes.count <= 32 else {
            throw Ukey2Error.invalidPublicKey
        }
        if bytes.count < 32 {
            bytes.insert(contentsOf: repeatElement(UInt8(0x00), count: 32 - bytes.count), at: 0)
        }
        return Data(bytes)
    }

    public static func encodeP256GenericPublicKey(_ key: P256.KeyAgreement.PublicKey) -> Data {
        let raw = key.rawRepresentation
        let x = encodeSignedBigEndianCoordinate(raw.prefix(32))
        let y = encodeSignedBigEndianCoordinate(raw.suffix(32))
        let ec = EcP256PublicKey(x: x, y: y)
        return GenericPublicKey(type: .ecP256, ecP256PublicKey: ec).encode()
    }

    public static func decodeP256GenericPublicKey(_ generic: GenericPublicKey) throws -> P256.KeyAgreement.PublicKey {
        guard generic.type == .ecP256, let ec = generic.ecP256PublicKey else {
            throw Ukey2Error.invalidPublicKey
        }
        let x32 = try decodeSignedBigEndianCoordinate(ec.x)
        let y32 = try decodeSignedBigEndianCoordinate(ec.y)
        return try P256.KeyAgreement.PublicKey(rawRepresentation: x32 + y32)
    }
}

// MARK: - D2D Secure Channel (AES-256-CBC + HMAC-SHA256 + Sequence Numbers)

public final class D2DSecureChannel: @unchecked Sendable {
    private let keys: Ukey2SessionKeys
    private var sendSeq: Int32 = 0
    private var recvSeq: Int32 = 0
    private let lock = NSLock()

    public init(keys: Ukey2SessionKeys) {
        self.keys = keys
    }

    public func encrypt(_ offlineFrameBytes: Data) throws -> Data {
        lock.lock()
        sendSeq += 1
        let seq = sendSeq
        lock.unlock()

        let d2d = DeviceToDeviceMessage(message: offlineFrameBytes, sequenceNumber: seq).encode()
        let iv = RandomBytes.generate(count: 16)
        let ciphertext = try Self.aes256CbcEncrypt(plaintext: d2d, key: keys.encryptKey, iv: iv)

        let header = SecureMessageHeader(iv: iv)
        let headerAndBodyBytes = HeaderAndBody(header: header, body: ciphertext).encode()
        let signature = Data(HMAC<SHA256>.authenticationCode(for: headerAndBodyBytes, using: keys.sendHmacKey))

        return SecureMessage(headerAndBody: headerAndBodyBytes, signature: signature).encode()
    }

    public func decrypt(_ secureMessageBytes: Data) throws -> Data {
        let secureMsg = try SecureMessage.decode(from: secureMessageBytes)
        guard HMAC<SHA256>.isValidAuthenticationCode(
            secureMsg.signature,
            authenticating: secureMsg.headerAndBody,
            using: keys.recvHmacKey
        ) else {
            throw Ukey2Error.invalidSignature
        }

        let headerAndBody = try HeaderAndBody.decode(from: secureMsg.headerAndBody)
        guard headerAndBody.header.encryptionScheme == SecureMessageHeader.encSchemeAes256Cbc,
              headerAndBody.header.signatureScheme == SecureMessageHeader.sigSchemeHmacSha256,
              headerAndBody.header.iv.count == kCCBlockSizeAES128 else {
            throw Ukey2Error.decryptionFailed(Int32(kCCParamError))
        }

        if !headerAndBody.header.publicMetadata.isEmpty {
            let meta = try GcmMetadata.decode(from: headerAndBody.header.publicMetadata)
            guard meta.type == GcmMetadata.deviceToDeviceMessageType else {
                throw Ukey2Error.invalidPublicMetadata
            }
        }

        let plaintext = try Self.aes256CbcDecrypt(
            ciphertext: headerAndBody.body,
            key: keys.decryptKey,
            iv: headerAndBody.header.iv
        )
        let d2d = try DeviceToDeviceMessage.decode(from: plaintext)

        lock.lock()
        recvSeq += 1
        let expected = recvSeq
        lock.unlock()

        guard d2d.sequenceNumber == expected else {
            throw Ukey2Error.invalidSequenceNumber(expected: expected, actual: d2d.sequenceNumber)
        }

        return d2d.message
    }

    private static func aes256CbcEncrypt(plaintext: Data, key: SymmetricKey, iv: Data) throws -> Data {
        try crypt(operation: CCOperation(kCCEncrypt), input: plaintext, key: key, iv: iv)
    }

    private static func aes256CbcDecrypt(ciphertext: Data, key: SymmetricKey, iv: Data) throws -> Data {
        try crypt(operation: CCOperation(kCCDecrypt), input: ciphertext, key: key, iv: iv)
    }

    private static func crypt(operation: CCOperation, input: Data, key: SymmetricKey, iv: Data) throws -> Data {
        let keyBytes = key.withUnsafeBytes { Data($0) }
        let outCapacity = input.count + kCCBlockSizeAES128
        var outBytes = [UInt8](repeating: 0, count: outCapacity)
        var outLength: size_t = 0

        let status = keyBytes.withUnsafeBytes { keyPtr in
            iv.withUnsafeBytes { ivPtr in
                input.withUnsafeBytes { inPtr in
                    CCCrypt(
                        operation,
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionPKCS7Padding),
                        keyPtr.baseAddress,
                        kCCKeySizeAES256,
                        ivPtr.baseAddress,
                        inPtr.baseAddress,
                        input.count,
                        &outBytes,
                        outCapacity,
                        &outLength
                    )
                }
            }
        }

        guard status == kCCSuccess else {
            if operation == CCOperation(kCCEncrypt) {
                throw Ukey2Error.encryptionFailed(status)
            } else {
                throw Ukey2Error.decryptionFailed(status)
            }
        }

        return Data(outBytes[0..<outLength])
    }
}
