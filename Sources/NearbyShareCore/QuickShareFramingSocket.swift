import Foundation
import Darwin

public enum TransportError: Error, LocalizedError {
    case socketCreationFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case connectFailed(String)
    case readFailed(Int32)
    case writeFailed(Int32)
    case endOfStream
    case frameTooLarge(Int)
    case cancelled
    case protocolViolation(String)

    public var errorDescription: String? {
        switch self {
        case .socketCreationFailed(let code):
            return "Failed to create TCP socket (errno \(code))."
        case .bindFailed(let code):
            return "Failed to bind TCP socket (errno \(code))."
        case .listenFailed(let code):
            return "Failed to listen on TCP socket (errno \(code))."
        case .connectFailed(let msg):
            return "Failed to connect to peer: \(msg)"
        case .readFailed(let code):
            return "Socket read error (errno \(code))."
        case .writeFailed(let code):
            return "Socket write error (errno \(code))."
        case .endOfStream:
            return "Connection closed by peer."
        case .frameTooLarge(let size):
            return "Incoming frame exceeds maximum allowed size (\(size) bytes)."
        case .cancelled:
            return "Transfer was cancelled."
        case .protocolViolation(let reason):
            return "Quick Share protocol error: \(reason)"
        }
    }
}

public final class POSIXSocket: @unchecked Sendable {
    private let fdLock = NSLock()
    private var fileDescriptor: Int32
    private var closed = false
    private let readQueue = DispatchQueue(label: "com.nearbysharemac.socket.read")
    private let writeQueue = DispatchQueue(label: "com.nearbysharemac.socket.write")

    public init(fileDescriptor: Int32) {
        self.fileDescriptor = fileDescriptor
        var noSigPipe: Int32 = 1
        setsockopt(fileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit {
        close()
    }

    public var isClosed: Bool {
        fdLock.lock()
        defer { fdLock.unlock() }
        return closed
    }

    public func close() {
        fdLock.lock()
        let shouldClose = !closed && fileDescriptor >= 0
        let fd = fileDescriptor
        closed = true
        fileDescriptor = -1
        fdLock.unlock()

        if shouldClose {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    public func shutdownWrite() {
        fdLock.lock()
        let fd = closed ? -1 : fileDescriptor
        fdLock.unlock()
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_WR)
        }
    }

    private func currentFD() throws -> Int32 {
        fdLock.lock()
        defer { fdLock.unlock() }
        guard !closed, fileDescriptor >= 0 else {
            throw TransportError.endOfStream
        }
        return fileDescriptor
    }

    public static func connect(host: String, port: UInt16, timeoutSeconds: TimeInterval = 12) async throws -> POSIXSocket {
        try await connect(hosts: [host], port: port, timeoutPerHost: timeoutSeconds)
    }

    public static func connect(hosts: [String], port: UInt16, timeoutPerHost: TimeInterval = 4.0) async throws -> POSIXSocket {
        var uniqueHosts: [String] = []
        for candidate in hosts where !candidate.isEmpty {
            if !uniqueHosts.contains(candidate) {
                uniqueHosts.append(candidate)
            }
        }
        guard !uniqueHosts.isEmpty else {
            throw TransportError.connectFailed("No host address available for peer.")
        }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var lastError: Error?
                for host in uniqueHosts {
                    do {
                        let socket = try Self.connectBlocking(host: host, port: port, timeoutSeconds: timeoutPerHost)
                        continuation.resume(returning: socket)
                        return
                    } catch {
                        lastError = error
                    }
                }
                continuation.resume(throwing: lastError ?? TransportError.connectFailed("Failed to connect to peer."))
            }
        }
    }

    private static func connectBlocking(host: String, port: UInt16, timeoutSeconds: TimeInterval) throws -> POSIXSocket {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP

        var result: UnsafeMutablePointer<addrinfo>?
        let portString = String(port)
        let status = getaddrinfo(host, portString, &hints, &result)
        guard status == 0, let firstAddr = result else {
            let errText = String(cString: gai_strerror(status))
            throw TransportError.connectFailed(errText)
        }
        defer { freeaddrinfo(result) }

        var lastErrno: Int32 = ECONNREFUSED
        var ptr: UnsafeMutablePointer<addrinfo>? = firstAddr
        while let current = ptr {
            let fd = Darwin.socket(current.pointee.ai_family, current.pointee.ai_socktype, current.pointee.ai_protocol)
            if fd >= 0 {
                var noSigPipe: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

                let origFlags = fcntl(fd, F_GETFL, 0)
                if origFlags >= 0 {
                    _ = fcntl(fd, F_SETFL, origFlags | O_NONBLOCK)
                }

                let connectRes = Darwin.connect(fd, current.pointee.ai_addr, current.pointee.ai_addrlen)
                var connected = false
                if connectRes == 0 {
                    connected = true
                } else if errno == EINPROGRESS {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let timeoutMs = Int32(max(1, Int(timeoutSeconds * 1000)))
                    let pollRes = Darwin.poll(&pfd, 1, timeoutMs)
                    if pollRes > 0 {
                        var soErr: Int32 = 0
                        var soLen = socklen_t(MemoryLayout<Int32>.size)
                        if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) == 0, soErr == 0 {
                            connected = true
                        } else {
                            lastErrno = soErr != 0 ? soErr : ECONNREFUSED
                        }
                    } else if pollRes == 0 {
                        lastErrno = ETIMEDOUT
                    } else {
                        lastErrno = errno
                    }
                } else {
                    lastErrno = errno
                }

                if connected {
                    if origFlags >= 0 {
                        _ = fcntl(fd, F_SETFL, origFlags)
                    }
                    var noTimeout = timeval(tv_sec: 120, tv_usec: 0)
                    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &noTimeout, socklen_t(MemoryLayout<timeval>.size))
                    return POSIXSocket(fileDescriptor: fd)
                }
                Darwin.close(fd)
            } else {
                lastErrno = errno
            }
            ptr = current.pointee.ai_next
        }

        if lastErrno == EHOSTDOWN || lastErrno == EHOSTUNREACH || lastErrno == ETIMEDOUT {
            throw TransportError.connectFailed(
                "errno \(lastErrno) (\(String(cString: strerror(lastErrno)))) — your Wi-Fi router may be blocking device-to-device traffic (AP Isolation / Block Relay). Use USB Direct Bridge, USB Tethering, or Mobile Hotspot."
            )
        }
        throw TransportError.connectFailed("errno \(lastErrno) (\(String(cString: strerror(lastErrno))))")
    }

    public func readExact(count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            readQueue.async {
                do {
                    let data = try self.readExactBlocking(count: count)
                    continuation.resume(returning: data)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func readSome(maxBytes: Int = 65536) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            readQueue.async {
                do {
                    let fd = try self.currentFD()
                    var buffer = [UInt8](repeating: 0, count: maxBytes)
                    while true {
                        let received = Darwin.recv(fd, &buffer, maxBytes, 0)
                        if received > 0 {
                            continuation.resume(returning: Data(buffer[0..<received]))
                            return
                        } else if received == 0 {
                            throw TransportError.endOfStream
                        } else {
                            let err = errno
                            if err == EINTR { continue }
                            throw TransportError.readFailed(err)
                        }
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func writeAll(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { continuation in
            writeQueue.async {
                do {
                    try self.writeAllBlocking(data)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func writePacketSerial(_ buildPacket: @escaping @Sendable () throws -> Data) async throws {
        try await withCheckedThrowingContinuation { continuation in
            writeQueue.async {
                do {
                    let packet = try buildPacket()
                    try self.writeAllBlocking(packet)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func readExactBlocking(count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        let fd = try currentFD()
        var buffer = [UInt8](repeating: 0, count: count)
        var totalRead = 0
        while totalRead < count {
            let n = buffer.withUnsafeMutableBytes { ptr in
                Darwin.recv(fd, ptr.baseAddress!.advanced(by: totalRead), count - totalRead, 0)
            }
            if n > 0 {
                totalRead += n
            } else if n == 0 {
                throw TransportError.endOfStream
            } else {
                let err = errno
                if err == EINTR { continue }
                throw TransportError.readFailed(err)
            }
        }
        return Data(buffer)
    }

    public func writeAllBlocking(_ data: Data) throws {
        guard !data.isEmpty else { return }
        let fd = try currentFD()
        var totalSent = 0
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            while totalSent < data.count {
                let n = Darwin.send(fd, base.advanced(by: totalSent), data.count - totalSent, 0)
                if n > 0 {
                    totalSent += n
                } else if n < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    throw TransportError.writeFailed(err)
                } else {
                    throw TransportError.endOfStream
                }
            }
        }
    }
}

public final class POSIXTCPListener: @unchecked Sendable {
    private let listenFD: Int32
    public let port: UInt16
    private let acceptQueue = DispatchQueue(label: "com.nearbysharemac.tcp.accept")
    private var stopped = false
    private let lock = NSLock()

    public init(bindHost: String? = nil, port: UInt16 = 0) throws {
        if let bindHost, bindHost == "127.0.0.1" {
            let fd4 = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
            guard fd4 >= 0 else { throw TransportError.socketCreationFailed(errno) }
            var reuse: Int32 = 1
            setsockopt(fd4, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
            var addr4 = sockaddr_in()
            addr4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr4.sin_family = sa_family_t(AF_INET)
            addr4.sin_port = port.bigEndian
            addr4.sin_addr.s_addr = inet_addr("127.0.0.1")
            let bindRes = withUnsafePointer(to: &addr4) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd4, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindRes == 0 else {
                let err = errno
                Darwin.close(fd4)
                throw TransportError.bindFailed(err)
            }
            guard Darwin.listen(fd4, 64) == 0 else {
                let err = errno
                Darwin.close(fd4)
                throw TransportError.listenFailed(err)
            }
            var bound4 = sockaddr_in()
            var len4 = socklen_t(MemoryLayout<sockaddr_in>.size)
            withUnsafeMutablePointer(to: &bound4) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = getsockname(fd4, $0, &len4)
                }
            }
            self.listenFD = fd4
            self.port = UInt16(bigEndian: bound4.sin_port)
            return
        }

        let fd = Darwin.socket(AF_INET6, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else {
            throw TransportError.socketCreationFailed(errno)
        }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var v6Only: Int32 = 0
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &v6Only, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in6()
        addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = port.bigEndian
        addr.sin6_addr = in6addr_any

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw TransportError.bindFailed(err)
        }

        guard Darwin.listen(fd, 64) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw TransportError.listenFailed(err)
        }

        var boundAddr = sockaddr_in6()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in6>.size)
        withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = getsockname(fd, $0, &boundLen)
            }
        }

        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin6_port)
    }

    deinit {
        stop()
    }

    public func startAccepting(onConnection: @escaping @Sendable (POSIXSocket) -> Void) {
        acceptQueue.async {
            while true {
                self.lock.lock()
                let isStopped = self.stopped
                self.lock.unlock()
                if isStopped { break }

                var clientAddr = sockaddr_storage()
                var addrLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.accept(self.listenFD, $0, &addrLen)
                    }
                }
                if clientFD >= 0 {
                    let socket = POSIXSocket(fileDescriptor: clientFD)
                    onConnection(socket)
                } else {
                    let err = errno
                    if err == EINTR { continue }
                    break
                }
            }
        }
    }

    public func stop() {
        lock.lock()
        let shouldClose = !stopped
        stopped = true
        lock.unlock()
        if shouldClose {
            Darwin.shutdown(listenFD, SHUT_RDWR)
            Darwin.close(listenFD)
        }
    }
}

public final class QuickShareFramingSocket: @unchecked Sendable {
    private let socket: POSIXSocket

    public init(socket: POSIXSocket) {
        self.socket = socket
    }

    public static func connect(host: String, port: UInt16) async throws -> QuickShareFramingSocket {
        try await connect(hosts: [host], port: port)
    }

    public static func connect(hosts: [String], port: UInt16) async throws -> QuickShareFramingSocket {
        let sock = try await POSIXSocket.connect(hosts: hosts, port: port)
        return QuickShareFramingSocket(socket: sock)
    }

    public func sendFrame(_ payload: Data) async throws {
        let packet = Self.lengthPrefixedPacket(payload)
        try await socket.writeAll(packet)
    }

    public func sendEncryptedOfflineFrame(_ frame: OfflineFrame, channel: D2DSecureChannel) async throws {
        let raw = frame.encode()
        try await socket.writePacketSerial {
            let encrypted = try channel.encrypt(raw)
            return Self.lengthPrefixedPacket(encrypted)
        }
    }

    private static func lengthPrefixedPacket(_ payload: Data) -> Data {
        var packet = Data(capacity: 4 + payload.count)
        var lengthBE = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &lengthBE) { packet.append(contentsOf: $0) }
        packet.append(payload)
        return packet
    }

    public func readFrame(maxLength: Int = 64 * 1024 * 1024) async throws -> Data {
        let lenData = try await socket.readExact(count: 4)
        let length = Int(lenData.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })
        guard length >= 0, length <= maxLength else {
            throw TransportError.frameTooLarge(length)
        }
        if length == 0 {
            return Data()
        }
        return try await socket.readExact(count: length)
    }

    public func shutdownWrite() {
        socket.shutdownWrite()
    }

    public func close() {
        socket.close()
    }
}

// MARK: - Shared Quick Share Models & Helpers

public struct QuickShareAttachmentPreview: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let name: String
    public let size: Int64
    public let mimeType: String
    public let isText: Bool

    public init(id: Int64, name: String, size: Int64, mimeType: String, isText: Bool) {
        self.id = id
        self.name = name
        self.size = size
        self.mimeType = mimeType
        self.isText = isText
    }
}

public struct QuickShareApprovalRequest: Identifiable, Sendable {
    public let id = UUID()
    public let peerName: String
    public let peerDeviceType: QuickShareDeviceType
    public let pinCode: String
    public let attachments: [QuickShareAttachmentPreview]

    public var totalBytes: Int64 {
        attachments.reduce(0) { $0 + max(0, $1.size) }
    }

    public init(
        peerName: String,
        peerDeviceType: QuickShareDeviceType,
        pinCode: String,
        attachments: [QuickShareAttachmentPreview]
    ) {
        self.peerName = peerName
        self.peerDeviceType = peerDeviceType
        self.pinCode = pinCode
        self.attachments = attachments
    }
}

public struct QuickShareTransferProgress: Sendable {
    public let bytesCompleted: Int64
    public let totalBytes: Int64
    public let currentItemName: String

    public init(bytesCompleted: Int64, totalBytes: Int64, currentItemName: String) {
        self.bytesCompleted = bytesCompleted
        self.totalBytes = totalBytes
        self.currentItemName = currentItemName
    }
}

public enum SharingWireHelper {
    public static func sendSharingFrame(
        _ frame: SharingFrame,
        via transport: QuickShareFramingSocket,
        channel: D2DSecureChannel
    ) async throws {
        let frameBytes = frame.encode()
        let payloadId = RandomBytes.positiveInt64()
        try await sendBytesPayload(frameBytes, payloadId: payloadId, via: transport, channel: channel)
    }

    public static func sendBytesPayload(
        _ bytes: Data,
        payloadId: Int64,
        via transport: QuickShareFramingSocket,
        channel: D2DSecureChannel
    ) async throws {
        let header = PayloadHeader(id: payloadId, type: .bytes, totalSize: Int64(bytes.count))

        let dataTransfer = PayloadTransferFrame(
            packetType: .data,
            payloadHeader: header,
            payloadChunk: PayloadChunk(flags: 0, offset: 0, body: bytes)
        )
        let dataOffline = OfflineFrame(v1: OfflineV1Frame(type: .payloadTransfer, payloadTransfer: dataTransfer))
        try await transport.sendEncryptedOfflineFrame(dataOffline, channel: channel)

        let endTransfer = PayloadTransferFrame(
            packetType: .data,
            payloadHeader: header,
            payloadChunk: PayloadChunk(flags: PayloadChunk.flagLastChunk, offset: Int64(bytes.count), body: Data())
        )
        let endOffline = OfflineFrame(v1: OfflineV1Frame(type: .payloadTransfer, payloadTransfer: endTransfer))
        try await transport.sendEncryptedOfflineFrame(endOffline, channel: channel)
    }

    public static func sendEncryptedOfflineFrame(
        _ frame: OfflineFrame,
        via transport: QuickShareFramingSocket,
        channel: D2DSecureChannel
    ) async throws {
        try await transport.sendEncryptedOfflineFrame(frame, channel: channel)
    }

    public static func classifyFile(url: URL) -> (SharingFileType, String) {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp", "tiff", "raw", "dng":
            return (.image, mimeType(forExtension: ext))
        case "mp4", "mov", "mkv", "avi", "webm", "m4v", "3gp":
            return (.video, mimeType(forExtension: ext))
        case "mp3", "m4a", "wav", "flac", "aac", "ogg", "opus":
            return (.audio, mimeType(forExtension: ext))
        case "apk":
            return (.app, "application/vnd.android.package-archive")
        default:
            return (.unknown, mimeType(forExtension: ext))
        }
    }

    public static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "heic": return "image/heic"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "mp4": return "video/mp4"
        case "mov": return "video/quicktime"
        case "mkv": return "video/x-matroska"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "wav": return "audio/wav"
        case "pdf": return "application/pdf"
        case "zip": return "application/zip"
        case "txt", "md", "log": return "text/plain"
        case "json": return "application/json"
        default: return "application/octet-stream"
        }
    }
}
