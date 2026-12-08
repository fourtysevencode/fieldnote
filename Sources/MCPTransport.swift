import Darwin
import Foundation

final class MCPTransport {
    // The application owns these values on the main thread. Socket ownership belongs to the I/O queue.
    private var generation: UUID?
    private var handler: ((Data) -> Data?)?
    private let io = DispatchQueue(label: "Fieldnote MCP sockets")
    private let workers = DispatchQueue(label: "Fieldnote MCP requests", qos: .userInitiated, attributes: .concurrent)
    private var listener: Listener?
    private var connections = Set<Int32>()

    static func isListenerBusy(_ error: Error) -> Bool {
        guard let reason = error as? TransportError, case .alreadyRunning = reason else { return false }
        return true
    }

    func start(handler: @escaping (Data) -> Data?) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        if generation != nil { return }

        let endpoint = try Endpoint()
        let current = UUID()
        try io.sync { try listen(at: endpoint, generation: current) }
        self.handler = handler
        generation = current
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        generation = nil
        handler = nil
        io.sync {
            guard let listener else { return }
            self.listener = nil
            // The dispatch source closes its listener descriptor after all queued read events end.
            listener.source.cancel()
            _ = unlink(listener.path)
            _ = close(listener.lock)
            for socket in connections { _ = shutdown(socket, SHUT_RDWR) }
        }
    }

    private func listen(at endpoint: Endpoint, generation: UUID) throws {
        try endpoint.prepareDirectory(create: true)
        let lock = open(endpoint.lock, O_NOFOLLOW | O_CLOEXEC | O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw TransportError.system("Open MCP listener lock", errno) }
        var lockAdopted = false
        defer { if !lockAdopted { _ = close(lock) } }
        try Self.validateLock(lock)
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw TransportError.alreadyRunning }
            throw TransportError.system("Lock MCP listener", errno)
        }

        try endpoint.removeStaleSocket()
        let socket = try Self.makeSocket(timeout: 5)
        var socketAdopted = false
        var didBind = false
        defer {
            if !socketAdopted {
                _ = close(socket)
                if didBind { _ = unlink(endpoint.socket) }
            }
        }
        guard fcntl(socket, F_SETFL, O_NONBLOCK) == 0 else {
            throw TransportError.system("Set MCP listener mode", errno)
        }
        guard try endpoint.withAddress({ Darwin.bind(socket, $0, $1) }) == 0 else {
            throw TransportError.system("Bind MCP listener", errno)
        }
        didBind = true
        guard chmod(endpoint.socket, 0o600) == 0, Darwin.listen(socket, 12) == 0 else {
            throw TransportError.system("Start MCP listener", errno)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: io)
        source.setEventHandler { [weak self] in
            self?.acceptConnections(on: socket, generation: generation)
        }
        source.setCancelHandler { _ = close(socket) }
        listener = Listener(source: source, lock: lock, descriptor: socket, path: endpoint.socket)
        lockAdopted = true
        socketAdopted = true
        source.resume()
    }

    private func acceptConnections(on listeningSocket: Int32, generation: UUID) {
        guard listener?.descriptor == listeningSocket else { return }
        for _ in 0..<24 {
            let connection = accept(listeningSocket, nil, nil)
            guard connection >= 0 else { return }
            guard connections.count < 8, Self.isSameUser(connection) else {
                _ = close(connection)
                continue
            }
            guard fcntl(connection, F_SETFL, 0) == 0 else {
                _ = close(connection)
                continue
            }
            do { try Self.configureSocket(connection, timeout: 5) }
            catch {
                _ = close(connection)
                continue
            }

            connections.insert(connection)
            workers.async { [self] in
                defer {
                    io.sync {
                        connections.remove(connection)
                        _ = close(connection)
                    }
                }
                var reader = Frames()
                guard let request = try? reader.next(on: connection) else { return }
                let response = DispatchQueue.main.sync { () -> Data? in
                    guard self.generation == generation else { return nil }
                    return self.handler?(request)
                }
                if let response { try? Frames.write(response, to: connection) }
            }
        }
    }

    static func runBridge() -> Never {
        // A client may close stdout at any point. Keep all diagnostics off the MCP stream.
        _ = signal(SIGPIPE, SIG_IGN)
        do {
            let endpoint = try Endpoint()
            try endpoint.prepareDirectory(create: false)
            var input = Frames()
            while let request = try input.next(on: STDIN_FILENO) {
                let response = try relay(request, via: endpoint)
                if let response {
                    try Frames.write(response, to: STDOUT_FILENO)
                } else if let object = try? JSONSerialization.jsonObject(with: request) as? [String: Any],
                          object["id"] != nil {
                    throw TransportError.noResponse
                }
            }
            exit(EXIT_SUCCESS)
        } catch {
            let message = "Fieldnote MCP: \(error.localizedDescription)\n"
            if let bytes = message.data(using: .utf8) { try? FileHandle.standardError.write(contentsOf: bytes) }
            exit(EXIT_FAILURE)
        }
    }

    private static func relay(_ request: Data, via endpoint: Endpoint) throws -> Data? {
        let socket = try makeSocket(timeout: 20)
        defer { _ = close(socket) }
        guard try endpoint.withAddress({ Darwin.connect(socket, $0, $1) }) == 0 else {
            throw TransportError.offline
        }
        guard isSameUser(socket) else { throw TransportError.unsafeEndpoint }
        try Frames.write(request, to: socket)
        _ = shutdown(socket, SHUT_WR)
        var reader = Frames()
        return try reader.next(on: socket)
    }

    private static func makeSocket(timeout: Int) throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw TransportError.system("Create MCP socket", errno) }
        do { try configureSocket(descriptor, timeout: timeout) }
        catch {
            _ = close(descriptor)
            throw error
        }
        return descriptor
    }

    private static func configureSocket(_ descriptor: Int32, timeout: Int) throws {
        var suppressSIGPIPE: Int32 = 1
        var deadline = timeval(tv_sec: timeout, tv_usec: 0)
        guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &suppressSIGPIPE, socklen_t(MemoryLayout<Int32>.size)) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &deadline, socklen_t(MemoryLayout<timeval>.size)) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &deadline, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
            throw TransportError.system("Configure MCP socket", errno)
        }
    }

    private static func isSameUser(_ descriptor: Int32) -> Bool {
        var user: uid_t = 0
        var group: gid_t = 0
        return getpeereid(descriptor, &user, &group) == 0 && user == geteuid()
    }

    private static func validateLock(_ descriptor: Int32) throws {
        var entry = stat()
        guard fstat(descriptor, &entry) == 0 else {
            throw TransportError.system("Inspect MCP listener lock", errno)
        }
        guard entry.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              entry.st_mode & 0o077 == 0, entry.st_uid == geteuid(), entry.st_nlink == 1 else {
            throw TransportError.unsafeEndpoint
        }
    }

    private struct Listener {
        let source: any DispatchSourceRead
        let lock: Int32
        let descriptor: Int32
        let path: String
    }
}

private extension MCPTransport {
    struct Endpoint {
        let directory: String
        var socket: String { directory + "/socket" }
        var lock: String { directory + "/lock" }

        init() throws {
            let instance = FieldnoteLocation.mcpTestInstance
            if let instance {
                let bytes = instance.utf8
                let letters: ClosedRange<UInt8> = 65...90
                let lower: ClosedRange<UInt8> = 97...122
                let digits: ClosedRange<UInt8> = 48...57
                guard (1...24).contains(bytes.count), bytes.allSatisfy({
                    letters.contains($0) || lower.contains($0) || digits.contains($0) || $0 == 45 || $0 == 95
                }) else { throw TransportError.invalidInstance }
            }
            directory = "/private/tmp/fieldnote-mcp-\(geteuid())" + (instance.map { "-\($0)" } ?? "")
        }

        func prepareDirectory(create: Bool) throws {
            if create, mkdir(directory, 0o700) != 0, errno != EEXIST {
                throw TransportError.system("Create MCP runtime directory", errno)
            }
            var entry = stat()
            guard lstat(directory, &entry) == 0 else {
                if errno == ENOENT { throw TransportError.offline }
                throw TransportError.system("Inspect MCP runtime directory", errno)
            }
            guard entry.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
                  entry.st_mode & 0o777 == 0o700, entry.st_uid == geteuid() else {
                throw TransportError.unsafeEndpoint
            }
        }

        func removeStaleSocket() throws {
            var entry = stat()
            if lstat(socket, &entry) != 0 {
                if errno == ENOENT { return }
                throw TransportError.system("Inspect MCP socket", errno)
            }
            guard entry.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK), entry.st_uid == geteuid() else {
                throw TransportError.unsafeEndpoint
            }
            guard unlink(socket) == 0 else { throw TransportError.system("Remove stale MCP socket", errno) }
        }

        func withAddress<Result>(_ operation: (UnsafePointer<sockaddr>, socklen_t) -> Result) throws -> Result {
            let bytes = Array(socket.utf8)
            var address = sockaddr_un()
            guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
                throw TransportError.unsafeEndpoint
            }
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
            return withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    operation($0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
        }
    }

    struct Frames {
        private static let limit = 4 * 1024 * 1024
        private var pending = Data()

        mutating func next(on descriptor: Int32) throws -> Data? {
            var chunk = [UInt8](repeating: 0, count: 8192)
            while true {
                if let end = pending.firstIndex(of: 10) {
                    guard end - pending.startIndex <= Self.limit else { throw TransportError.frameTooLarge }
                    let line = Data(pending[..<end])
                    pending.removeSubrange(pending.startIndex...end)
                    return line.last == 13 ? Data(line.dropLast()) : line
                }
                guard pending.count <= Self.limit else { throw TransportError.frameTooLarge }
                let count = chunk.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
                if count == 0 {
                    if pending.isEmpty { return nil }
                    throw TransportError.incompleteFrame
                }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw TransportError.system("Read MCP message", errno)
                }
                pending.append(contentsOf: chunk.prefix(count))
            }
        }

        static func write(_ frame: Data, to descriptor: Int32) throws {
            guard frame.count <= limit else { throw TransportError.frameTooLarge }
            var line = frame
            line.append(10)
            try line.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                guard let start = bytes.baseAddress else { return }
                var index = 0
                while index < bytes.count {
                    let count = Darwin.write(descriptor, start.advanced(by: index), bytes.count - index)
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw TransportError.system("Write MCP message", errno)
                    }
                    if count == 0 { throw TransportError.noResponse }
                    index += count
                }
            }
        }
    }

    enum TransportError: LocalizedError {
        case offline, unsafeEndpoint, invalidInstance, alreadyRunning, frameTooLarge, incompleteFrame, noResponse
        case system(String, Int32)

        var errorDescription: String? {
            switch self {
            case .offline: "Open Fieldnote and turn on Local MCP in Settings."
            case .unsafeEndpoint: "Fieldnote could not verify its local MCP socket and permissions."
            case .invalidInstance: "The MCP instance name must be 1–24 ASCII letters, digits, hyphens, or underscores."
            case .alreadyRunning: "Another Fieldnote window is already hosting the local MCP server."
            case .frameTooLarge: "The local MCP message exceeds the 4 MB limit."
            case .incompleteFrame: "The local MCP connection closed in the middle of a message."
            case .noResponse: "Fieldnote closed the local MCP connection without a response."
            case .system(let action, let code): "\(action): \(String(cString: strerror(code)))."
            }
        }
    }
}
