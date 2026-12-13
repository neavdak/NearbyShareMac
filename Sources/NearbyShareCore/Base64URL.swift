import Foundation
import Security

public enum Base64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ string: String) -> Data? {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }
}

public enum RandomBytes {
    public static func generate(count: Int) -> Data {
        guard count > 0 else { return Data() }
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status == errSecSuccess {
            return Data(bytes)
        }
        return Data((0..<count).map { _ in UInt8.random(in: 0...255) })
    }

    public static func positiveInt64() -> Int64 {
        var value: Int64 = 0
        repeat {
            let data = generate(count: 8)
            let raw = data.withUnsafeBytes { $0.load(as: UInt64.self) }
            value = Int64(bitPattern: raw & 0x7FFF_FFFF_FFFF_FFFF)
        } while value == 0
        return value
    }
}

public enum FileDestinationResolver {
    public static func sanitizeFileName(_ rawName: String) -> String {
        let normalizedSlashes = rawName
            .replacingOccurrences(of: "\\", with: "/")
            .replacingOccurrences(of: "\0", with: "")
        let lastComponent = URL(fileURLWithPath: normalizedSlashes).lastPathComponent
        let cleaned = lastComponent
            .replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "Received_File"
        }
        return cleaned
    }

    public static func uniqueURL(in directory: URL, fileName: String, fileManager: FileManager = .default) -> URL {
        let safeName = sanitizeFileName(fileName)
        let initialURL = directory.appendingPathComponent(safeName, isDirectory: false)
        if !fileManager.fileExists(atPath: initialURL.path) {
            return initialURL
        }

        let nsName = safeName as NSString
        let stem = nsName.deletingPathExtension
        let ext = nsName.pathExtension

        var counter = 1
        while true {
            let candidateName: String
            if ext.isEmpty {
                candidateName = "\(stem) (\(counter))"
            } else {
                candidateName = "\(stem) (\(counter)).\(ext)"
            }
            let candidateURL = directory.appendingPathComponent(candidateName, isDirectory: false)
            if !fileManager.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }
            counter += 1
        }
    }

    public static func formatByteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
