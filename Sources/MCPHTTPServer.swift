import Foundation
import Network

final class MCPHTTPServer {
    private let loopback = NWEndpoint.Host("127.0.0.1")
    private let queue = DispatchQueue(label: "Fieldnote Online MCP")
    private let listener: NWListener
    private let endpoint: Endpoint
    private let onReady: @Sendable (UInt16) -> Void
    private let onFailure: @Sendable (String) -> Void
    private let onMessage: @Sendable (Data, @escaping @Sendable (Data?) -> Void) -> Void
    private var connections = [ObjectIdentifier: Connection]()
    private var stopped = false

    init(port: UInt16?, token: String, originOverride: URL? = nil,
         onReady: @escaping @Sendable (UInt16) -> Void,
         onFailure: @escaping @Sendable (String) -> Void,
         onMessage: @escaping @Sendable (Data, @escaping @Sendable (Data?) -> Void) -> Void) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: loopback, port: port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any)
        listener = try NWListener(using: parameters)
        endpoint = Endpoint(token: token, originOverride: originOverride)
        self.onReady = onReady
        self.onFailure = onFailure
        self.onMessage = onMessage
    }

    func start() {
        listener.stateUpdateHandler = { [weak self] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .ready:
                if let port = self.listener.port { self.onReady(port.rawValue) }
            case .failed(let error):
                self.close()
                self.onFailure(error.localizedDescription)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, !self.stopped, self.connections.count < 12 else { connection.cancel(); return }
            self.accept(connection)
        }
        listener.start(queue: queue)
    }

    func stop() {
        queue.async { [self] in close() }
    }

    private func accept(_ socket: NWConnection) {
        let key = ObjectIdentifier(socket)
        let connection = Connection(socket: socket, queue: queue, endpoint: endpoint, onMessage: onMessage) { [weak self] in
            self?.connections.removeValue(forKey: key)
        }
        connections[key] = connection
        connection.start()
    }

    private func close() {
        guard !stopped else { return }
        stopped = true
        listener.cancel()
        for connection in Array(connections.values) { connection.close() }
    }
}

private extension MCPHTTPServer {
    struct Endpoint {
        let token: String
        let originOverride: URL?

        func route(_ header: Request) -> Response? {
            guard header.path == "/mcp" else { return .init(404, "Not found") }
            if let origin = header.fields["origin"], !allows(origin) { return .init(403, "Origin forbidden") }
            guard authenticated(header.fields["authorization"]) else {
                return .init(401, "Bearer token required", extra: "WWW-Authenticate: Bearer realm=\"Fieldnote\"")
            }
            guard header.method == "POST" else {
                return .init(405, "Use POST for JSON responses", extra: "Allow: POST")
            }
            let mediaType = header.fields["content-type"]?.split(separator: ";", maxSplits: 1).first
            guard mediaType?.trimmingCharacters(in: .whitespaces).lowercased() == "application/json" else {
                return .init(415, "Use application/json")
            }
            if let version = header.fields["mcp-protocol-version"], !FieldnoteMCP.versions.contains(version) {
                return .init(400, "Unsupported MCP protocol version")
            }
            guard header.length > 0 else { return .init(400, "Empty request") }
            return nil
        }

        private func authenticated(_ header: String?) -> Bool {
            guard let parts = header?.split(separator: " "), parts.count == 2,
                  parts[0].lowercased() == "bearer" else { return false }
            let offered = parts[1].utf8
            let expected = token.utf8
            guard offered.count == expected.count else { return false }
            var difference: UInt8 = 0
            for (left, right) in zip(offered, expected) { difference |= left ^ right }
            return difference == 0
        }

        private func allows(_ origin: String) -> Bool {
            guard let approved = originOverride, let supplied = URLComponents(string: origin),
                  supplied.scheme?.lowercased() == "https", supplied.user == nil, supplied.password == nil,
                  supplied.path.isEmpty, supplied.query == nil, supplied.fragment == nil else { return false }
            return supplied.host?.lowercased() == approved.host?.lowercased() &&
                (supplied.port ?? 443) == (approved.port ?? 443)
        }
    }

    struct Request {
        let method: String
        let path: String
        let fields: [String: String]
        let length: Int

        init?(_ data: Data) {
            guard let header = String(data: data, encoding: .ascii) else { return nil }
            let lines = header.components(separatedBy: "\r\n")
            guard let request = lines.first?.split(separator: " ", omittingEmptySubsequences: false),
                  request.count == 3, !request[0].isEmpty, !request[1].isEmpty,
                  request[2] == "HTTP/1.1" || request[2] == "HTTP/1.0" else { return nil }
            method = String(request[0])
            path = String(request[1])
            var fields = [String: String]()
            let headerName = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$%&'*+-.^_`|~")
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { return nil }
                let name = String(line[..<colon]).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, name.unicodeScalars.allSatisfy(headerName.contains), fields[name] == nil,
                      value.utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) }) else { return nil }
                fields[name] = value
            }
            // The public HTTPS proxy must forward a single framed request.
            guard fields["transfer-encoding"] == nil, fields["content-encoding"] == nil else { return nil }
            let rawLength = fields["content-length"] ?? "0"
            guard !rawLength.isEmpty, rawLength.utf8.allSatisfy({ (48...57).contains($0) }),
                  let length = Int(rawLength) else { return nil }
            self.fields = fields
            self.length = length
        }
    }

    struct Response {
        let code: Int
        let message: String
        var body: Data = Data()
        var extra: String? = nil

        init(_ code: Int, _ message: String, body: Data = Data(), extra: String? = nil) {
            self.code = code
            self.message = message
            self.body = body
            self.extra = extra
        }

        var wireData: Data {
            var headers = "HTTP/1.1 \(code) \(message)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n"
            if !body.isEmpty { headers += "Content-Type: application/json\r\n" }
            if let extra { headers += extra + "\r\n" }
            var data = Data((headers + "\r\n").utf8)
            data.append(body)
            return data
        }
    }

    // All connection state is confined to the listener’s serial queue.
    final class Connection: @unchecked Sendable {
        private static let separator = Data("\r\n\r\n".utf8)
        private static let maxHeaders = 16 * 1024
        private static let maxBody = 128 * 1024
        private static let maxResponse = 4 * 1024 * 1024
        private let socket: NWConnection
        private let queue: DispatchQueue
        private let endpoint: Endpoint
        private let onMessage: @Sendable (Data, @escaping @Sendable (Data?) -> Void) -> Void
        private let onClose: () -> Void
        private var timer: DispatchWorkItem?
        private var received = Data()
        private var length: Int?
        private var closed = false

        init(socket: NWConnection, queue: DispatchQueue, endpoint: Endpoint,
             onMessage: @escaping @Sendable (Data, @escaping @Sendable (Data?) -> Void) -> Void,
             onClose: @escaping () -> Void) {
            self.socket = socket
            self.queue = queue
            self.endpoint = endpoint
            self.onMessage = onMessage
            self.onClose = onClose
        }

        func start() {
            let timer = DispatchWorkItem { [weak self] in self?.close() }
            self.timer = timer
            queue.asyncAfter(deadline: .now() + 12, execute: timer)
            socket.start(queue: queue)
            receive()
        }

        private func receive() {
            socket.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
                guard let self, !self.closed else { return }
                guard error == nil else { self.close(); return }
                if let data { self.received.append(data) }
                self.process(complete: complete)
            }
        }

        private func process(complete: Bool) {
            if length == nil {
                guard let range = received.range(of: Self.separator) else {
                    if received.count > Self.maxHeaders { send(.init(431, "Headers too large")) }
                    else if complete { close() }
                    else { receive() }
                    return
                }
                guard range.lowerBound <= Self.maxHeaders else { send(.init(431, "Headers too large")); return }
                guard let request = Request(Data(received[..<range.lowerBound])) else {
                    send(.init(400, "Invalid request")); return
                }
                if let response = endpoint.route(request) { send(response); return }
                guard request.length <= Self.maxBody else { send(.init(413, "Request too large")); return }
                received = Data(received[range.upperBound...])
                length = request.length
            }

            guard let length, received.count <= length else { send(.init(400, "Invalid request length")); return }
            guard received.count == length else {
                if complete { send(.init(400, "Incomplete request")) }
                else { receive() }
                return
            }
            onMessage(received) { [weak self] data in
                guard let self else { return }
                self.queue.async {
                    if let data {
                        if data.count > Self.maxResponse { self.send(.init(413, "Response too large")) }
                        else { self.send(.init(200, "OK", body: data)) }
                    } else {
                        self.send(.init(202, "Accepted"))
                    }
                }
            }
        }

        private func send(_ response: Response) {
            guard !closed else { return }
            socket.send(content: response.wireData, completion: .contentProcessed { [weak self] _ in self?.close() })
        }

        func close() {
            guard !closed else { return }
            closed = true
            timer?.cancel()
            socket.cancel()
            onClose()
        }
    }
}
