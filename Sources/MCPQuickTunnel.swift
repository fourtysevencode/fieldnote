import Foundation

final class MCPQuickTunnel {
    private static let urlPattern = try! NSRegularExpression(
        pattern: #"https://[a-z0-9]+(?:-[a-z0-9]+)*\.trycloudflare\.com(?=[\s|]|$)"#
    )

    private let process = Process()
    private let output = Pipe()
    private let directory: URL
    private var buffer = Data()
    private var pendingURL: URL?
    private var registeredConnector = false
    private var announcedURL = false

    init(port: UInt16, onURL: @escaping (URL) -> Void, onTermination: @escaping () -> Void) throws {
        let files = FileManager.default
        let candidates = ["/opt/homebrew/bin/cloudflared", "/usr/local/bin/cloudflared"]
        guard let binary = candidates.first(where: { files.isExecutableFile(atPath: $0) }) else {
            throw MissingTunnel()
        }
        directory = files.temporaryDirectory.appendingPathComponent("Fieldnote-Tunnel-" + UUID().uuidString, isDirectory: true)
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let config = directory.appendingPathComponent("config.yml")
            try Data("{}\n".utf8).write(to: config, options: .atomic)
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = ["tunnel", "--config", config.path, "--no-autoupdate",
                                 "--no-chunked-encoding", "--url", "http://127.0.0.1:\(port)"]
            process.currentDirectoryURL = directory
            let required = Set(["PATH", "HOME", "TMPDIR", "SSL_CERT_FILE", "SSL_CERT_DIR"])
            process.environment = ProcessInfo.processInfo.environment.filter { required.contains($0.key) }
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = output
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil; return }
                DispatchQueue.main.async {
                    if let url = self?.findURL(in: data) { onURL(url) }
                }
            }
            process.terminationHandler = { _ in DispatchQueue.main.async { onTermination() } }
            try process.run()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        output.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
        if process.isRunning { process.terminate() }
        try? FileManager.default.removeItem(at: directory)
    }

    private func findURL(in data: Data) -> URL? {
        guard !announcedURL else { return nil }
        buffer.append(data)
        if buffer.count > 16 * 1024 { buffer = Data(buffer.suffix(16 * 1024)) }
        let text = String(decoding: buffer, as: UTF8.self)
        if pendingURL == nil,
           let match = Self.urlPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(match.range, in: text),
           let url = URL(string: String(text[range])) {
            pendingURL = url.appendingPathComponent("mcp")
        }
        if text.contains("Registered tunnel connection") { registeredConnector = true }
        // Connector readiness is independent of this Mac’s ability to resolve the public URL.
        guard let pendingURL, registeredConnector else { return nil }
        announcedURL = true
        buffer.removeAll()
        return pendingURL
    }

    private struct MissingTunnel: LocalizedError {
        var errorDescription: String? {
            "Install cloudflared to make a temporary link, or choose Your HTTPS Proxy."
        }
    }
}
