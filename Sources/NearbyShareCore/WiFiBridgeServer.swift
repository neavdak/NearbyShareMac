import Foundation
import Darwin

public enum NetworkInterfaceDetector {
    public static func primaryIPv4Address() -> String {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return "127.0.0.1"
        }
        defer { freeifaddrs(ifaddrPointer) }

        var usbTetherOrHotspot: String?
        var preferredEn0: String?
        var otherPrivate: String?
        var anyNonLoopback: String?

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && !isLoopback, let addr = current.pointee.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET) {
                var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let res = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostBuffer,
                    socklen_t(hostBuffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if res == 0 {
                    let ip = String(cString: hostBuffer)
                    let name = String(cString: current.pointee.ifa_name)
                    if !ip.hasPrefix("169.254.") {
                        if name != "en0" && name.hasPrefix("en") && (ip.hasPrefix("192.168.42.") || ip.hasPrefix("172.20.10.")) {
                            if usbTetherOrHotspot == nil { usbTetherOrHotspot = ip }
                        } else if name == "en0" {
                            preferredEn0 = ip
                        } else if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.") {
                            if otherPrivate == nil { otherPrivate = ip }
                        } else if anyNonLoopback == nil {
                            anyNonLoopback = ip
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }

        return usbTetherOrHotspot ?? preferredEn0 ?? otherPrivate ?? anyNonLoopback ?? "127.0.0.1"
    }
}

public struct BridgeStagedFile: Identifiable, Sendable {
    public let id: String
    public let url: URL
    public let displayName: String
    public let size: Int64
    public let addedAt: Date

    public init(id: String = UUID().uuidString, url: URL, displayName: String, size: Int64, addedAt: Date = Date()) {
        self.id = id
        self.url = url
        self.displayName = displayName
        self.size = size
        self.addedAt = addedAt
    }
}

public struct BridgeSharedText: Identifiable, Sendable {
    public let id: String
    public let text: String
    public let createdAt: Date

    public init(id: String = UUID().uuidString, text: String, createdAt: Date = Date()) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
    }
}

public final class WiFiBridgeServer: @unchecked Sendable {
    public struct Callbacks: Sendable {
        public var getMacName: @Sendable () -> String
        public var getDestinationDirectory: @Sendable () -> URL
        public var getStagedFiles: @Sendable () -> [BridgeStagedFile]
        public var getSharedTexts: @Sendable () -> [BridgeSharedText]
        public var onUploadProgress: @Sendable (String, Int64, Int64) -> Void
        public var onFileReceived: @Sendable (URL, Int64) -> Void
        public var onFileDownloadedByPeer: @Sendable (BridgeStagedFile) -> Void
        public var onTextReceived: @Sendable (String) -> Void

        public init(
            getMacName: @escaping @Sendable () -> String,
            getDestinationDirectory: @escaping @Sendable () -> URL,
            getStagedFiles: @escaping @Sendable () -> [BridgeStagedFile],
            getSharedTexts: @escaping @Sendable () -> [BridgeSharedText],
            onUploadProgress: @escaping @Sendable (String, Int64, Int64) -> Void,
            onFileReceived: @escaping @Sendable (URL, Int64) -> Void,
            onFileDownloadedByPeer: @escaping @Sendable (BridgeStagedFile) -> Void,
            onTextReceived: @escaping @Sendable (String) -> Void
        ) {
            self.getMacName = getMacName
            self.getDestinationDirectory = getDestinationDirectory
            self.getStagedFiles = getStagedFiles
            self.getSharedTexts = getSharedTexts
            self.onUploadProgress = onUploadProgress
            self.onFileReceived = onFileReceived
            self.onFileDownloadedByPeer = onFileDownloadedByPeer
            self.onTextReceived = onTextReceived
        }
    }

    private var listener: POSIXTCPListener?
    private let callbacks: Callbacks
    private let bindHost: String?
    private let lock = NSLock()
    private var _token: String = Base64URL.encode(RandomBytes.generate(count: 16))

    public private(set) var port: UInt16 = 0
    public private(set) var isRunning = false

    public var token: String {
        lock.lock()
        defer { lock.unlock() }
        return _token
    }

    public var currentIPAddress: String {
        if let bindHost, !bindHost.isEmpty {
            return bindHost
        }
        return NetworkInterfaceDetector.primaryIPv4Address()
    }

    public var bridgeURLString: String {
        "http://\(currentIPAddress):\(port)/?t=\(token)"
    }

    public var loopbackBridgeURLString: String {
        "http://127.0.0.1:\(port)/?t=\(token)"
    }

    public init(bindHost: String? = nil, callbacks: Callbacks) {
        self.bindHost = bindHost
        self.callbacks = callbacks
    }

    public func start(port requestedPort: UInt16 = 0) throws {
        lock.lock()
        let alreadyRunning = isRunning
        lock.unlock()
        if alreadyRunning { return }

        let tcpListener = try POSIXTCPListener(bindHost: bindHost, port: requestedPort)
        self.port = tcpListener.port
        self.listener = tcpListener

        lock.lock()
        self.isRunning = true
        lock.unlock()

        tcpListener.startAccepting { [weak self] socket in
            Task.detached {
                await self?.handleConnection(socket)
            }
        }
    }

    public func stop() {
        lock.lock()
        isRunning = false
        let existing = listener
        listener = nil
        port = 0
        lock.unlock()
        existing?.stop()
    }

    @discardableResult
    public func rotateToken() -> String {
        let newToken = Base64URL.encode(RandomBytes.generate(count: 16))
        lock.lock()
        _token = newToken
        lock.unlock()
        return newToken
    }

    private func handleConnection(_ socket: POSIXSocket) async {
        defer { socket.close() }

        do {
            var buffer = Data()
            let separator = Data("\r\n\r\n".utf8)
            var headerRange: Range<Data.Index>?

            while headerRange == nil {
                let chunk = try await socket.readSome(maxBytes: 16384)
                buffer.append(chunk)
                if buffer.count > 64 * 1024 {
                    try await sendSimpleResponse(socket: socket, status: "431 Request Header Fields Too Large", body: "Headers too large")
                    return
                }
                headerRange = buffer.range(of: separator)
            }

            guard let sepRange = headerRange else { return }
            let headerData = buffer[..<sepRange.lowerBound]
            let leftoverBody = Data(buffer[sepRange.upperBound...])
            guard let headerText = String(data: headerData, encoding: .utf8) else {
                try await sendSimpleResponse(socket: socket, status: "400 Bad Request", body: "Malformed header")
                return
            }

            let lines = headerText.components(separatedBy: "\r\n")
            guard let requestLine = lines.first else {
                try await sendSimpleResponse(socket: socket, status: "400 Bad Request", body: "Empty request")
                return
            }
            let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2 else {
                try await sendSimpleResponse(socket: socket, status: "400 Bad Request", body: "Invalid request line")
                return
            }

            let method = String(parts[0]).uppercased()
            let rawTarget = String(parts[1])

            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                if let colonIdx = line.firstIndex(of: ":") {
                    let key = line[..<colonIdx].trimmingCharacters(in: .whitespaces).lowercased()
                    let val = line[line.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
                    headers[key] = val
                }
            }

            let components = URLComponents(string: "http://localhost" + rawTarget)
            let path = components?.path ?? "/"
            var queryParams: [String: String] = [:]
            for item in components?.queryItems ?? [] {
                queryParams[item.name] = item.value ?? ""
            }

            if path == "/favicon.ico" {
                try await sendResponse(socket: socket, status: "204 No Content", contentType: "text/plain", body: Data())
                return
            }

            let providedToken = queryParams["t"] ?? headers["x-bridge-token"] ?? ""
            guard constantTimeEquals(providedToken, token) else {
                try await sendSimpleResponse(
                    socket: socket,
                    status: "403 Forbidden",
                    body: "Invalid or expired QR Bridge token. Please re-scan the QR code on your Mac."
                )
                return
            }

            switch (method, path) {
            case ("GET", "/"):
                let html = buildWebAppHTML(macName: callbacks.getMacName(), token: token)
                try await sendResponse(socket: socket, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8))

            case ("GET", "/api/state"):
                let stateJSON = buildStateJSON()
                try await sendResponse(socket: socket, status: "200 OK", contentType: "application/json; charset=utf-8", body: stateJSON)

            case ("POST", "/api/upload"):
                try await handleUpload(socket: socket, headers: headers, queryParams: queryParams, leftoverBody: leftoverBody)

            case ("POST", "/api/text"):
                try await handleTextUpload(socket: socket, headers: headers, leftoverBody: leftoverBody)

            case ("GET", _) where path.hasPrefix("/api/download/"):
                let fileId = String(path.dropFirst("/api/download/".count))
                try await handleDownload(socket: socket, fileId: fileId, headers: headers)

            default:
                try await sendSimpleResponse(socket: socket, status: "404 Not Found", body: "Not Found")
            }
        } catch {
            // Connection closed or socket error
        }
    }

    private func handleUpload(
        socket: POSIXSocket,
        headers: [String: String],
        queryParams: [String: String],
        leftoverBody: Data
    ) async throws {
        let rawName = queryParams["name"] ?? headers["x-file-name"] ?? "Samsung_Upload"
        let safeName = FileDestinationResolver.sanitizeFileName(rawName)
        let contentLength = Int64(headers["content-length"] ?? "") ?? -1
        let isChunked = (headers["transfer-encoding"] ?? "").lowercased().contains("chunked")

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("bridge-upload-\(UUID().uuidString).part")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        let fileHandle = try FileHandle(forWritingTo: tempURL)
        var movedToDest = false

        defer {
            try? fileHandle.close()
            if !movedToDest {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }

        var received: Int64 = 0
        let expectedTotal = max(contentLength, Int64(queryParams["size"] ?? "") ?? 0)

        if contentLength >= 0 {
            if !leftoverBody.isEmpty {
                let toWrite = min(Int64(leftoverBody.count), contentLength)
                try fileHandle.write(contentsOf: leftoverBody.prefix(Int(toWrite)))
                received += toWrite
                callbacks.onUploadProgress(safeName, received, expectedTotal)
            }

            while received < contentLength {
                let remaining = Int(min(Int64(256 * 1024), contentLength - received))
                let chunk = try await socket.readSome(maxBytes: remaining)
                let slice = chunk.prefix(remaining)
                try fileHandle.write(contentsOf: slice)
                received += Int64(slice.count)
                callbacks.onUploadProgress(safeName, received, expectedTotal)
            }
        } else if isChunked {
            received = try await readChunkedBody(socket: socket, initialBuffer: leftoverBody, into: fileHandle, fileName: safeName, expectedTotal: expectedTotal)
        } else {
            try await sendSimpleResponse(socket: socket, status: "411 Length Required", body: "Content-Length required")
            return
        }

        try fileHandle.synchronize()
        try fileHandle.close()

        let destDir = callbacks.getDestinationDirectory()
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        let finalURL = FileDestinationResolver.uniqueURL(in: destDir, fileName: safeName)
        try FileManager.default.moveItem(at: tempURL, to: finalURL)
        movedToDest = true

        callbacks.onFileReceived(finalURL, received)

        let payload: [String: Any] = [
            "ok": true,
            "savedName": finalURL.lastPathComponent,
            "bytes": received
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: payload)
        try await sendResponse(socket: socket, status: "200 OK", contentType: "application/json; charset=utf-8", body: jsonData)
    }

    private func readChunkedBody(
        socket: POSIXSocket,
        initialBuffer: Data,
        into fileHandle: FileHandle,
        fileName: String,
        expectedTotal: Int64
    ) async throws -> Int64 {
        var buffer = initialBuffer
        var totalWritten: Int64 = 0
        let crlf = Data("\r\n".utf8)

        while true {
            var lineEnd: Range<Data.Index>?
            while lineEnd == nil {
                lineEnd = buffer.range(of: crlf)
                if lineEnd == nil {
                    let more = try await socket.readSome(maxBytes: 65536)
                    buffer.append(more)
                }
            }
            let range = lineEnd!
            let sizeLineData = buffer[..<range.lowerBound]
            buffer.removeSubrange(..<range.upperBound)

            let sizeLine = String(data: sizeLineData, encoding: .utf8)?
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0"
            guard let chunkSize = Int(sizeLine, radix: 16), chunkSize >= 0 else {
                throw TransportError.protocolViolation("Invalid HTTP chunk size")
            }

            if chunkSize == 0 {
                return totalWritten
            }

            var remaining = chunkSize
            while remaining > 0 {
                if buffer.isEmpty {
                    let more = try await socket.readSome(maxBytes: 256 * 1024)
                    buffer.append(more)
                }
                let take = min(remaining, buffer.count)
                let piece = buffer.prefix(take)
                try fileHandle.write(contentsOf: piece)
                buffer.removeFirst(take)
                remaining -= take
                totalWritten += Int64(take)
                callbacks.onUploadProgress(fileName, totalWritten, max(expectedTotal, totalWritten))
            }

            while buffer.count < 2 {
                let more = try await socket.readSome(maxBytes: 64)
                buffer.append(more)
            }
            if buffer.prefix(2) == crlf {
                buffer.removeFirst(2)
            }
        }
    }

    private func handleDownload(socket: POSIXSocket, fileId: String, headers: [String: String]) async throws {
        guard let item = callbacks.getStagedFiles().first(where: { $0.id == fileId }) else {
            try await sendSimpleResponse(socket: socket, status: "404 Not Found", body: "Staged file not found")
            return
        }
        guard FileManager.default.fileExists(atPath: item.url.path) else {
            try await sendSimpleResponse(socket: socket, status: "404 Not Found", body: "File no longer exists on Mac")
            return
        }

        let attrs = try FileManager.default.attributesOfItem(atPath: item.url.path)
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? item.size

        var startOffset: Int64 = 0
        var endOffset: Int64 = max(0, fileSize - 1)
        var isPartial = false

        if let rangeHeader = headers["range"], rangeHeader.lowercased().hasPrefix("bytes="), fileSize > 0 {
            let spec = String(rangeHeader.dropFirst("bytes=".count))
            let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
            if bounds.count == 2 {
                let startStr = String(bounds[0]).trimmingCharacters(in: .whitespaces)
                let endStr = String(bounds[1]).trimmingCharacters(in: .whitespaces)
                if let s = Int64(startStr), s >= 0, s < fileSize {
                    startOffset = s
                    if let e = Int64(endStr), e >= s, e < fileSize {
                        endOffset = e
                    }
                    isPartial = true
                }
            }
        }

        let bytesToSend: Int64 = fileSize == 0 ? 0 : (endOffset - startOffset + 1)
        let asciiFallback = item.displayName.replacingOccurrences(of: "\"", with: "_")
        let percentName = item.displayName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? asciiFallback

        var headerLines = [
            isPartial ? "HTTP/1.1 206 Partial Content" : "HTTP/1.1 200 OK",
            "Content-Type: \(SharingWireHelper.mimeType(forExtension: item.url.pathExtension))",
            "Content-Length: \(bytesToSend)",
            "Accept-Ranges: bytes",
            "Content-Disposition: attachment; filename=\"\(asciiFallback)\"; filename*=UTF-8''\(percentName)",
            "Cache-Control: no-store",
            "Connection: close"
        ]
        if isPartial {
            headerLines.append("Content-Range: bytes \(startOffset)-\(endOffset)/\(fileSize)")
        }

        let rawHeader = headerLines.joined(separator: "\r\n") + "\r\n\r\n"
        try await socket.writeAll(Data(rawHeader.utf8))

        if bytesToSend > 0 {
            let handle = try FileHandle(forReadingFrom: item.url)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(startOffset))

            var remaining = bytesToSend
            while remaining > 0 {
                let readCount = Int(min(Int64(256 * 1024), remaining))
                guard let chunk = try handle.read(upToCount: readCount), !chunk.isEmpty else {
                    break
                }
                try await socket.writeAll(chunk)
                remaining -= Int64(chunk.count)
            }
        }

        if !isPartial || endOffset == fileSize - 1 {
            callbacks.onFileDownloadedByPeer(item)
        }
    }

    private func handleTextUpload(socket: POSIXSocket, headers: [String: String], leftoverBody: Data) async throws {
        let contentLength = Int(headers["content-length"] ?? "") ?? 0
        guard contentLength > 0, contentLength <= 1_048_576 else {
            try await sendSimpleResponse(socket: socket, status: "400 Bad Request", body: "Invalid text length")
            return
        }

        var body = leftoverBody.prefix(contentLength)
        while body.count < contentLength {
            let chunk = try await socket.readSome(maxBytes: contentLength - body.count)
            body.append(chunk.prefix(contentLength - body.count))
        }

        var textValue = String(data: body, encoding: .utf8) ?? ""
        if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
           let extracted = json["text"] as? String {
            textValue = extracted
        }

        let trimmed = textValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try await sendSimpleResponse(socket: socket, status: "400 Bad Request", body: "Empty text")
            return
        }

        callbacks.onTextReceived(trimmed)
        let ok = try JSONSerialization.data(withJSONObject: ["ok": true])
        try await sendResponse(socket: socket, status: "200 OK", contentType: "application/json; charset=utf-8", body: ok)
    }

    private func buildStateJSON() -> Data {
        let files = callbacks.getStagedFiles().map { file -> [String: Any] in
            [
                "id": file.id,
                "name": file.displayName,
                "size": file.size,
                "formattedSize": FileDestinationResolver.formatByteCount(file.size)
            ]
        }
        let texts = callbacks.getSharedTexts().map { entry -> [String: Any] in
            [
                "id": entry.id,
                "text": entry.text
            ]
        }
        let obj: [String: Any] = [
            "macName": callbacks.getMacName(),
            "stagedFiles": files,
            "sharedTexts": texts
        ]
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
    }

    private func sendSimpleResponse(socket: POSIXSocket, status: String, body: String) async throws {
        try await sendResponse(socket: socket, status: status, contentType: "text/plain; charset=utf-8", body: Data(body.utf8))
    }

    private func sendResponse(socket: POSIXSocket, status: String, contentType: String, body: Data) async throws {
        let headers = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Cache-Control: no-store",
            "Connection: close"
        ].joined(separator: "\r\n") + "\r\n\r\n"

        var packet = Data(headers.utf8)
        packet.append(body)
        try await socket.writeAll(packet)
    }

    private func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count, !aBytes.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= aBytes[i] ^ bBytes[i]
        }
        return diff == 0
    }

    private func htmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private func buildWebAppHTML(macName: String, token: String) -> String {
        let safeMac = htmlEscape(macName)
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0">
        <title>Nearby Share • \(safeMac)</title>
        <style>
          :root {
            --bg: #0f1419; --card: #19222d; --card2: #222e3d;
            --text: #f3f6fa; --muted: #93a4b8; --accent: #3b82f6; --accent2: #10b981;
            --border: rgba(255,255,255,0.08);
          }
          @media (prefers-color-scheme: light) {
            :root {
              --bg: #f4f7fb; --card: #ffffff; --card2: #eef3f9;
              --text: #111827; --muted: #64748b; --accent: #2563eb; --accent2: #059669;
              --border: rgba(15,23,42,0.08);
            }
          }
          * { box-sizing: border-box; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; }
          body { margin: 0; padding: 16px; background: var(--bg); color: var(--text); }
          .wrap { max-width: 560px; margin: 0 auto; display: flex; flex-direction: column; gap: 14px; }
          .header { display: flex; align-items: center; justify-content: space-between; padding: 14px 16px; background: var(--card); border: 1px solid var(--border); border-radius: 18px; }
          .title { font-size: 18px; font-weight: 700; margin: 0; }
          .badge { font-size: 12px; font-weight: 600; color: var(--accent2); background: rgba(16,185,129,0.14); padding: 5px 10px; border-radius: 999px; }
          .card { background: var(--card); border: 1px solid var(--border); border-radius: 18px; padding: 16px; display: flex; flex-direction: column; gap: 12px; }
          .card h2 { margin: 0; font-size: 15px; font-weight: 700; display: flex; align-items: center; gap: 8px; }
          .btn { display: inline-flex; align-items: center; justify-content: center; gap: 8px; width: 100%; padding: 14px; border: 0; border-radius: 14px; font-size: 15px; font-weight: 600; cursor: pointer; background: var(--accent); color: #fff; text-decoration: none; }
          .btn.secondary { background: var(--card2); color: var(--text); width: auto; padding: 8px 14px; font-size: 13px; border-radius: 10px; }
          .btn:active { opacity: 0.85; transform: scale(0.99); }
          textarea { width: 100%; min-height: 74px; border-radius: 12px; border: 1px solid var(--border); background: var(--card2); color: var(--text); padding: 10px 12px; font-size: 14px; resize: vertical; }
          .progress-box { background: var(--card2); border-radius: 12px; padding: 10px 12px; font-size: 13px; display: none; flex-direction: column; gap: 6px; }
          .bar-bg { height: 8px; background: rgba(127,127,127,0.2); border-radius: 999px; overflow: hidden; }
          .bar-fill { height: 100%; width: 0%; background: var(--accent2); transition: width 0.12s linear; }
          .item { display: flex; align-items: center; justify-content: space-between; gap: 10px; background: var(--card2); padding: 10px 12px; border-radius: 12px; }
          .item-meta { min-width: 0; flex: 1; }
          .item-name { font-size: 14px; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
          .item-sub { font-size: 12px; color: var(--muted); margin-top: 2px; }
          .empty { font-size: 13px; color: var(--muted); text-align: center; padding: 10px 0; }
        </style>
        </head>
        <body>
        <div class="wrap">
          <div class="header">
            <div>
              <div class="title">Nearby Share Bridge</div>
              <div class="item-sub" id="macLabel">Connected to \(safeMac)</div>
            </div>
            <span class="badge">Wi-Fi Direct</span>
          </div>

          <div class="card">
            <h2>Send to Mac</h2>
            <input type="file" id="filePicker" multiple style="display:none">
            <button class="btn" onclick="document.getElementById('filePicker').click()">Choose Photos, Videos or Files</button>
            <div class="progress-box" id="progressBox">
              <div style="display:flex;justify-content:space-between;gap:8px;">
                <span id="progName" style="font-weight:600;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;">Uploading...</span>
                <span id="progPct">0%</span>
              </div>
              <div class="bar-bg"><div class="bar-fill" id="progBar"></div></div>
              <div class="item-sub" id="progSpeed">Starting...</div>
            </div>
            <div id="uploadLog" style="display:flex;flex-direction:column;gap:6px;"></div>
          </div>

          <div class="card">
            <h2>Send Text or Link to Mac</h2>
            <textarea id="textInput" placeholder="Paste text, notes, or a URL to send to Mac..."></textarea>
            <button class="btn secondary" style="width:100%;padding:11px;font-size:14px;" onclick="sendText()">Send Text to Mac</button>
            <div class="item-sub" id="textStatus"></div>
          </div>

          <div class="card">
            <h2>From Mac</h2>
            <div id="fromMacList"><div class="empty">No files or text staged on Mac yet.</div></div>
          </div>
        </div>

        <script>
        const TOKEN = \(jsonQuoted(token));
        const picker = document.getElementById('filePicker');
        picker.addEventListener('change', async () => {
          const files = Array.from(picker.files || []);
          if (!files.length) return;
          for (let i = 0; i < files.length; i++) {
            await uploadOne(files[i], i + 1, files.length);
          }
          picker.value = '';
        });

        function uploadOne(file, index, total) {
          return new Promise((resolve) => {
            const box = document.getElementById('progressBox');
            const nameEl = document.getElementById('progName');
            const pctEl = document.getElementById('progPct');
            const barEl = document.getElementById('progBar');
            const speedEl = document.getElementById('progSpeed');
            box.style.display = 'flex';
            nameEl.textContent = `(${index}/${total}) ${file.name}`;
            pctEl.textContent = '0%';
            barEl.style.width = '0%';

            const startTime = Date.now();
            const xhr = new XMLHttpRequest();
            const url = `/api/upload?t=${encodeURIComponent(TOKEN)}&name=${encodeURIComponent(file.name)}&size=${file.size}`;
            xhr.open('POST', url, true);
            xhr.upload.onprogress = (e) => {
              if (!e.lengthComputable) return;
              const pct = Math.min(100, Math.round((e.loaded / e.total) * 100));
              const elapsed = Math.max(0.1, (Date.now() - startTime) / 1000);
              const mbps = (e.loaded / (1024 * 1024)) / elapsed;
              pctEl.textContent = pct + '%';
              barEl.style.width = pct + '%';
              speedEl.textContent = `${mbps.toFixed(1)} MB/s`;
            };
            xhr.onload = () => {
              const log = document.getElementById('uploadLog');
              const row = document.createElement('div');
              row.className = 'item-sub';
              row.textContent = xhr.status === 200 ? `Sent "${file.name}" to Mac` : `Failed "${file.name}" (${xhr.status})`;
              log.prepend(row);
              resolve();
            };
            xhr.onerror = () => {
              speedEl.textContent = 'Network error';
              resolve();
            };
            xhr.send(file);
          });
        }

        async function sendText() {
          const input = document.getElementById('textInput');
          const status = document.getElementById('textStatus');
          const text = input.value.trim();
          if (!text) return;
          const res = await fetch(`/api/text?t=${encodeURIComponent(TOKEN)}`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ text })
          });
          if (res.ok) {
            input.value = '';
            status.textContent = 'Sent to Mac clipboard / history!';
            setTimeout(() => { status.textContent = ''; }, 3000);
          } else {
            status.textContent = 'Failed to send text.';
          }
        }

        function esc(s) {
          return s.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;');
        }

        async function refreshState() {
          try {
            const res = await fetch(`/api/state?t=${encodeURIComponent(TOKEN)}`);
            if (!res.ok) return;
            const data = await res.json();
            const list = document.getElementById('fromMacList');
            const items = [];
            for (const f of (data.stagedFiles || [])) {
              const dl = `/api/download/${encodeURIComponent(f.id)}?t=${encodeURIComponent(TOKEN)}`;
              items.push(`<div class="item"><div class="item-meta"><div class="item-name">${esc(f.name)}</div><div class="item-sub">${esc(f.formattedSize)}</div></div><a class="btn secondary" href="${dl}" download="${esc(f.name)}">Download</a></div>`);
            }
            for (const t of (data.sharedTexts || [])) {
              items.push(`<div class="item"><div class="item-meta"><div class="item-name">${esc(t.text)}</div><div class="item-sub">Shared Text</div></div><button class="btn secondary" onclick="navigator.clipboard && navigator.clipboard.writeText(${esc(JSON.stringify(t.text))})">Copy</button></div>`);
            }
            list.innerHTML = items.length ? items.join('') : '<div class="empty">No files or text staged on Mac yet.</div>';
          } catch (_) {}
        }

        refreshState();
        setInterval(refreshState, 1600);
        </script>
        </body>
        </html>
        """
    }

    private func jsonQuoted(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value]),
           let str = String(data: data, encoding: .utf8),
           str.count >= 2 {
            return String(str.dropFirst().dropLast())
        }
        return "\"\""
    }
}
