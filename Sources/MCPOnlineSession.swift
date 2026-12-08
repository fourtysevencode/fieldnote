import Foundation
import Observation
import Security

enum MCPOnlineAccess: Sendable {
    case readOnly(Set<UUID>)
    case full
}

enum MCPOnlineRoute {
    case temporaryLink
    case ownHTTPS(url: URL, port: UInt16)

    var port: UInt16? {
        if case .ownHTTPS(_, let port) = self { return port }
        return nil
    }

    var origin: URL? {
        if case .ownHTTPS(let url, _) = self { return url }
        return nil
    }
}

struct MCPOnlineConnection {
    let url: URL
    let token: String
    let localPort: UInt16
    let access: MCPOnlineAccess
    let usesOwnProxy: Bool

    var localEndpoint: String { "http://127.0.0.1:\(localPort)/mcp" }

    func json() throws -> String {
        let server: [String: Any] = [
            "type": "http", "url": url.absoluteString,
            "headers": ["Authorization": "Bearer \(token)"]
        ]
        let data = try JSONSerialization.data(withJSONObject: ["mcpServers": ["fieldnote-online": server]],
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}

@Observable final class MCPOnlineSession {
    private(set) var connection: MCPOnlineConnection?
    private(set) var starting = false
    private(set) var error: String?
    @ObservationIgnored private var generation: UUID?
    @ObservationIgnored private var server: MCPHTTPServer?
    @ObservationIgnored private var tunnel: MCPQuickTunnel?
    @ObservationIgnored private var timeout: Task<Void, Never>?

    static func proxyEndpoint(_ address: String) -> URL? {
        guard var parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        if parts.path.isEmpty || parts.path == "/" { parts.path = "/mcp" }
        return parts.url
    }

    func start(access: MCPOnlineAccess, route: MCPOnlineRoute, reply: @escaping (Data, MCPOnlineAccess) -> Data?) {
        guard generation == nil else { return }
        if case .readOnly(let channels) = access, channels.isEmpty { return }
        error = nil
        let token: String
        do { token = try Self.makeToken() }
        catch { self.error = error.localizedDescription; return }
        let generation = UUID()
        self.generation = generation
        starting = true
        do {
            let server = try MCPHTTPServer(port: route.port, token: token, originOverride: route.origin,
                onReady: { [weak self] port in
                    Task { @MainActor in
                        guard let self, self.generation == generation else { return }
                        self.didListen(port: port, token: token, route: route, access: access, generation: generation)
                    }
                },
                onFailure: { [weak self] message in
                    Task { @MainActor in self?.fail(message, generation: generation) }
                },
                onMessage: { [weak self] data, respond in
                    Task { @MainActor in
                        guard let self, self.generation == generation, self.connection != nil else { respond(nil); return }
                        respond(reply(data, access))
                    }
                }
            )
            self.server = server
            server.start()
            timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(35))
                guard !Task.isCancelled else { return }
                self?.fail("Online MCP took too long to start.", generation: generation)
            }
        } catch {
            fail("Couldn’t open the local endpoint. \(error.localizedDescription)", generation: generation)
        }
    }

    func stop() {
        generation = nil
        connection = nil
        starting = false
        error = nil
        timeout?.cancel()
        timeout = nil
        server?.stop()
        server = nil
        tunnel?.stop()
        tunnel = nil
    }

    private func didListen(port: UInt16, token: String, route: MCPOnlineRoute, access: MCPOnlineAccess, generation: UUID) {
        switch route {
        case .ownHTTPS(let url, _):
            ready(url: url, port: port, token: token, access: access, usesOwnProxy: true)
        case .temporaryLink:
            do {
                let tunnel = try MCPQuickTunnel(port: port, onURL: { [weak self] url in
                    guard let self, self.generation == generation else { return }
                    self.ready(url: url, port: port, token: token, access: access, usesOwnProxy: false)
                }, onTermination: { [weak self] in
                    self?.fail("The Cloudflare tunnel ended. Start a new link or use your own HTTPS proxy.", generation: generation)
                })
                self.tunnel = tunnel
            } catch {
                fail(error.localizedDescription, generation: generation)
            }
        }
    }

    private func ready(url: URL, port: UInt16, token: String, access: MCPOnlineAccess, usesOwnProxy: Bool) {
        connection = MCPOnlineConnection(url: url, token: token, localPort: port,
                                         access: access, usesOwnProxy: usesOwnProxy)
        starting = false
        timeout?.cancel()
        timeout = nil
    }

    private func fail(_ message: String, generation: UUID) {
        guard self.generation == generation else { return }
        stop()
        error = message
    }

    private static func makeToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let count = bytes.count
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            throw TokenError()
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private struct TokenError: LocalizedError {
        var errorDescription: String? { "Fieldnote couldn’t create a private access token." }
    }
}
