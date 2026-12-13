import Foundation

public enum ProtobufError: Error, LocalizedError, Equatable {
    case truncated
    case invalidVarint
    case invalidWireType(UInt8)
    case invalidUTF8
    case malformedField(Int)

    public var errorDescription: String? {
        switch self {
        case .truncated:
            return "Unexpected end of protobuf payload."
        case .invalidVarint:
            return "Malformed protobuf varint."
        case .invalidWireType(let type):
            return "Unsupported protobuf wire type \(type)."
        case .invalidUTF8:
            return "Invalid UTF-8 string in protobuf payload."
        case .malformedField(let field):
            return "Malformed protobuf field \(field)."
        }
    }
}

public enum ProtobufWireType: UInt8 {
    case varint = 0
    case fixed64 = 1
    case lengthDelimited = 2
    case fixed32 = 5
}

public struct ProtobufField {
    public let number: Int
    public let wireType: ProtobufWireType
    public let varintValue: UInt64
    public let dataValue: Data

    public var int32Value: Int32 {
        Int32(truncatingIfNeeded: Int64(bitPattern: varintValue))
    }

    public var int64Value: Int64 {
        Int64(bitPattern: varintValue)
    }

    public var boolValue: Bool {
        varintValue != 0
    }

    public var stringValue: String? {
        String(data: dataValue, encoding: .utf8)
    }
}

public struct ProtobufWriter {
    public private(set) var data = Data()

    public init() {}

    public mutating func writeVarint(_ value: UInt64) {
        var v = value
        while true {
            if v < 0x80 {
                data.append(UInt8(v))
                break
            } else {
                data.append(UInt8((v & 0x7F) | 0x80))
                v >>= 7
            }
        }
    }

    public mutating func writeTag(fieldNumber: Int, wireType: ProtobufWireType) {
        let tag = (UInt64(fieldNumber) << 3) | UInt64(wireType.rawValue)
        writeVarint(tag)
    }

    public mutating func writeInt32(_ value: Int32, fieldNumber: Int) {
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        // Standard protobuf signed int32 uses 64-bit two's complement varint when negative (not ZigZag).
        writeVarint(UInt64(bitPattern: Int64(value)))
    }

    public mutating func writeInt64(_ value: Int64, fieldNumber: Int) {
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        // Standard protobuf signed int64 uses 10-byte two's complement varint when negative (not ZigZag).
        writeVarint(UInt64(bitPattern: value))
    }

    public mutating func writeUInt64(_ value: UInt64, fieldNumber: Int) {
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        writeVarint(value)
    }

    public mutating func writeBool(_ value: Bool, fieldNumber: Int) {
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        writeVarint(value ? 1 : 0)
    }

    public mutating func writeBytes(_ bytes: Data, fieldNumber: Int) {
        writeTag(fieldNumber: fieldNumber, wireType: .lengthDelimited)
        writeVarint(UInt64(bytes.count))
        data.append(bytes)
    }

    public mutating func writeString(_ string: String, fieldNumber: Int) {
        writeBytes(Data(string.utf8), fieldNumber: fieldNumber)
    }

    public mutating func writeMessage(_ encodedMessage: Data, fieldNumber: Int) {
        writeBytes(encodedMessage, fieldNumber: fieldNumber)
    }

    public mutating func writeFixed64(_ value: UInt64, fieldNumber: Int) {
        writeTag(fieldNumber: fieldNumber, wireType: .fixed64)
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    public mutating func writeFixed32(_ value: UInt32, fieldNumber: Int) {
        writeTag(fieldNumber: fieldNumber, wireType: .fixed32)
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}

public struct ProtobufReader {
    private let bytes: [UInt8]
    private var offset: Int = 0

    public init(data: Data) {
        self.bytes = [UInt8](data)
    }

    public var isAtEnd: Bool {
        offset >= bytes.count
    }

    public mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard offset < bytes.count else {
                throw ProtobufError.truncated
            }
            let byte = bytes[offset]
            offset += 1
            if shift == 63 && byte > 1 {
                throw ProtobufError.invalidVarint
            }
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
            if shift >= 70 {
                throw ProtobufError.invalidVarint
            }
        }
    }

    public mutating func readBytes(count: Int) throws -> Data {
        guard count >= 0, offset + count <= bytes.count else {
            throw ProtobufError.truncated
        }
        let slice = Data(bytes[offset..<(offset + count)])
        offset += count
        return slice
    }

    public mutating func readNextField() throws -> ProtobufField? {
        guard !isAtEnd else { return nil }
        let tag = try readVarint()
        let fieldNumber = Int(tag >> 3)
        let rawWireType = UInt8(tag & 0x07)
        guard fieldNumber > 0 else {
            throw ProtobufError.malformedField(fieldNumber)
        }
        guard let wireType = ProtobufWireType(rawValue: rawWireType) else {
            throw ProtobufError.invalidWireType(rawWireType)
        }

        switch wireType {
        case .varint:
            let val = try readVarint()
            return ProtobufField(number: fieldNumber, wireType: .varint, varintValue: val, dataValue: Data())
        case .fixed64:
            let raw = try readBytes(count: 8)
            var val: UInt64 = 0
            for (idx, byte) in raw.enumerated() {
                val |= UInt64(byte) << (idx * 8)
            }
            return ProtobufField(number: fieldNumber, wireType: .fixed64, varintValue: val, dataValue: raw)
        case .lengthDelimited:
            let length = try readVarint()
            guard length <= UInt64(Int.max) else {
                throw ProtobufError.truncated
            }
            let payload = try readBytes(count: Int(length))
            return ProtobufField(number: fieldNumber, wireType: .lengthDelimited, varintValue: 0, dataValue: payload)
        case .fixed32:
            let raw = try readBytes(count: 4)
            var val: UInt64 = 0
            for (idx, byte) in raw.enumerated() {
                val |= UInt64(byte) << (idx * 8)
            }
            return ProtobufField(number: fieldNumber, wireType: .fixed32, varintValue: val, dataValue: raw)
        }
    }

    public static func readAllFields(from data: Data) throws -> [ProtobufField] {
        var reader = ProtobufReader(data: data)
        var fields: [ProtobufField] = []
        while let field = try reader.readNextField() {
            fields.append(field)
        }
        return fields
    }
}
