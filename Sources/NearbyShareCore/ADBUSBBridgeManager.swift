import Foundation

public struct ADBConnectedDevice: Identifiable, Equatable, Sendable {
    public let serial: String
    public let model: String

    public var id: String { serial }

    public var displayName: String {
        model.isEmpty ? serial : model.replacingOccurrences(of: "_", with: " ")
    }

    public init(serial: String, model: String) {
        self.serial = serial
        self.model = model
    }
}

public enum ADBError: Error, LocalizedError, Equatable {
    case adbNotFound
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .adbNotFound:
            return "Android Debug Bridge (adb) was not found on this Mac."
        case .commandFailed(let message):
            return message.isEmpty ? "ADB command failed." : message
        }
    }
}

public final class ADBUSBBridgeManager: Sendable {
    private static let candidatePaths: [String] = [
        "/opt/homebrew/bin/adb",
        "/usr/local/bin/adb",
        (NSHomeDirectory() as NSString).appendingPathComponent("Library/Android/sdk/platform-tools/adb")
    ]

    public static func findADBPath() -> String? {
        candidatePaths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func runADB(_ arguments: [String], adbPath: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: adbPath)
                proc.arguments = arguments

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()

                    let outStr = String(data: outData, encoding: .utf8) ?? ""
                    let errStr = String(data: errData, encoding: .utf8) ?? ""

                    if proc.terminationStatus == 0 {
                        continuation.resume(returning: outStr)
                    } else {
                        let msg = (errStr.isEmpty ? outStr : errStr).trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.resume(throwing: ADBError.commandFailed(msg))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public static func detectConnectedDevice() async -> ADBConnectedDevice? {
        guard let adbPath = findADBPath() else {
            return nil
        }
        guard let output = try? await runADB(["devices", "-l"], adbPath: adbPath) else {
            return nil
        }

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("List of devices attached") {
                continue
            }
            let tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard tokens.count >= 2, tokens[1] == "device" else {
                continue
            }
            let serial = tokens[0]
            let modelToken = tokens.first { $0.hasPrefix("model:") }
            let model = modelToken.map { String($0.dropFirst("model:".count)) } ?? ""
            return ADBConnectedDevice(serial: serial, model: model)
        }
        return nil
    }

    public static func setupReverseTunnel(serial: String, port: UInt16) async throws {
        guard let adbPath = findADBPath() else {
            throw ADBError.adbNotFound
        }
        _ = try await runADB(["-s", serial, "reverse", "tcp:\(port)", "tcp:\(port)"], adbPath: adbPath)
    }

    public static func removeReverseTunnel(serial: String, port: UInt16) async {
        guard let adbPath = findADBPath() else {
            return
        }
        _ = try? await runADB(["-s", serial, "reverse", "--remove", "tcp:\(port)"], adbPath: adbPath)
    }

    public static func openURLOnDevice(serial: String, urlString: String) async throws {
        guard let adbPath = findADBPath() else {
            throw ADBError.adbNotFound
        }
        let escapedURL = urlString.replacingOccurrences(of: "'", with: "'\\''")
        let shellCommand = "am start -a android.intent.action.VIEW -d '\(escapedURL)'"
        _ = try await runADB(["-s", serial, "shell", shellCommand], adbPath: adbPath)
    }
}
