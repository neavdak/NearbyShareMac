import Foundation

public enum QuickShareDeviceType: Int, Codable, Sendable {
    case unknown = 0
    case phone = 1
    case tablet = 2
    case laptop = 3

    public var label: String {
        switch self {
        case .unknown: return "Device"
        case .phone: return "Phone"
        case .tablet: return "Tablet"
        case .laptop: return "Mac / Laptop"
        }
    }

    public var systemSymbolName: String {
        switch self {
        case .unknown: return "iphone.gen3"
        case .phone: return "smartphone"
        case .tablet: return "ipad"
        case .laptop: return "laptopcomputer"
        }
    }
}

public struct EndpointInfo: Equatable, Sendable {
    public let version: Int
    public let visibility: Int
    public let deviceType: QuickShareDeviceType
    public let randomSalt: Data
    public let deviceName: String
    public let hasExplicitName: Bool
    public let isCompactSamsung: Bool

    public var isHiddenOrContactsOnly: Bool {
        if isCompactSamsung {
            return false
        }
        return visibility != 0 || !hasExplicitName
    }

    public init(
        version: Int = 0,
        visibility: Int = 0,
        deviceType: QuickShareDeviceType = .laptop,
        randomSalt: Data = RandomBytes.generate(count: 16),
        deviceName: String,
        hasExplicitName: Bool = true,
        isCompactSamsung: Bool = false
    ) {
        self.version = version
        self.visibility = visibility
        self.deviceType = deviceType
        if randomSalt.count == 16 {
            self.randomSalt = randomSalt
        } else {
            var padded = randomSalt.prefix(16)
            while padded.count < 16 {
                padded.append(0)
            }
            self.randomSalt = Data(padded)
        }
        self.deviceName = deviceName
        self.hasExplicitName = hasExplicitName
        self.isCompactSamsung = isCompactSamsung
    }

    public func encode() -> Data {
        var data = Data()
        let firstByte = UInt8(((version & 0x07) << 5) | ((visibility & 0x01) << 4) | ((deviceType.rawValue & 0x07) << 1))
        data.append(firstByte)
        data.append(randomSalt)

        let truncatedName = Self.truncateUTF8(deviceName.isEmpty ? "Mac" : deviceName, maxBytes: 90)
        let nameData = Data(truncatedName.utf8)
        data.append(UInt8(nameData.count))
        data.append(nameData)
        return data
    }

    public static func decode(from data: Data) -> EndpointInfo {
        guard data.count >= 1 else {
            return EndpointInfo(deviceType: .phone, randomSalt: Data(repeating: 0, count: 16), deviceName: "Samsung Galaxy / Android", hasExplicitName: false)
        }
        let firstByte = data[data.startIndex]
        let version = Int((firstByte >> 5) & 0x07)
        let visibility = Int((firstByte >> 4) & 0x01)
        let rawType = Int((firstByte >> 1) & 0x07)
        let deviceType = QuickShareDeviceType(rawValue: rawType) ?? .unknown
        let compactSamsung = (data.count == 17 && firstByte == 0x32)

        guard data.count > 17 else {
            return EndpointInfo(
                version: version,
                visibility: visibility,
                deviceType: deviceType,
                randomSalt: Data(repeating: 0, count: 16),
                deviceName: "Samsung Galaxy / Android",
                hasExplicitName: false,
                isCompactSamsung: compactSamsung
            )
        }

        let saltStart = data.index(data.startIndex, offsetBy: 1)
        let saltEnd = data.index(data.startIndex, offsetBy: 17)
        let salt = Data(data[saltStart..<saltEnd])

        let lenIndex = data.index(data.startIndex, offsetBy: 17)
        let nameLen = Int(data[lenIndex])
        guard nameLen > 0, data.count >= 18 + nameLen else {
            return EndpointInfo(
                version: version,
                visibility: visibility,
                deviceType: deviceType,
                randomSalt: salt,
                deviceName: "Samsung Galaxy / Android",
                hasExplicitName: false,
                isCompactSamsung: compactSamsung
            )
        }

        let nameStart = data.index(data.startIndex, offsetBy: 18)
        let nameEnd = data.index(nameStart, offsetBy: nameLen)
        let nameData = Data(data[nameStart..<nameEnd])
        let decodedName = String(data: nameData, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters)
        let hasName = decodedName?.isEmpty == false
        let finalName = hasName ? decodedName! : "Samsung Galaxy / Android"

        return EndpointInfo(
            version: version,
            visibility: visibility,
            deviceType: deviceType,
            randomSalt: salt,
            deviceName: finalName,
            hasExplicitName: hasName,
            isCompactSamsung: false
        )
    }

    private static func truncateUTF8(_ input: String, maxBytes: Int) -> String {
        var result = ""
        var byteCount = 0
        for scalar in input.unicodeScalars {
            let scalarBytes = String(scalar).utf8.count
            if byteCount + scalarBytes > maxBytes {
                break
            }
            result.unicodeScalars.append(scalar)
            byteCount += scalarBytes
        }
        return result
    }
}

public struct QuickShareIdentity: Equatable, Sendable {
    public static let serviceType = "_FC9F5ED42C8A._tcp."
    public static let serviceTypeWithoutTrailingDot = "_FC9F5ED42C8A._tcp"
    public static let serviceIDBytes: [UInt8] = [0xFC, 0x9F, 0x5E]

    public let endpointId: String
    public let endpointInfo: EndpointInfo
    public let mdnsServiceName: String

    public var encodedEndpointInfoBase64URL: String {
        Base64URL.encode(endpointInfo.encode())
    }

    public init(deviceName: String, endpointId: String = QuickShareIdentity.generateEndpointId(), deviceType: QuickShareDeviceType = .laptop) {
        let cleanId = QuickShareIdentity.normalizeEndpointId(endpointId)
        self.endpointId = cleanId
        self.endpointInfo = EndpointInfo(deviceType: deviceType, deviceName: deviceName)
        self.mdnsServiceName = QuickShareIdentity.encodeServiceInstanceName(endpointId: cleanId)
    }

    public static func generateEndpointId() -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return String((0..<4).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
    }

    public static func normalizeEndpointId(_ raw: String) -> String {
        let filtered = raw.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        if filtered.count >= 4 {
            return String(filtered.prefix(4))
        }
        var padded = filtered
        while padded.count < 4 {
            padded.append("0")
        }
        return padded
    }

    public static func encodeServiceInstanceName(endpointId: String) -> String {
        let idBytes = Array(normalizeEndpointId(endpointId).utf8)
        var raw = Data()
        raw.append(0x23) // PCP
        raw.append(contentsOf: idBytes.prefix(4))
        raw.append(contentsOf: serviceIDBytes)
        raw.append(contentsOf: [0x00, 0x00])
        return Base64URL.encode(raw)
    }

    public static func decodeServiceInstanceName(_ serviceName: String) -> String? {
        guard let decoded = Base64URL.decode(serviceName), decoded.count >= 8 else {
            return nil
        }
        let bytes = [UInt8](decoded)
        guard bytes[0] == 0x23,
              bytes[5] == serviceIDBytes[0],
              bytes[6] == serviceIDBytes[1],
              bytes[7] == serviceIDBytes[2] else {
            return nil
        }
        let idSlice = Data(bytes[1...4])
        return String(data: idSlice, encoding: .utf8)
    }
}
