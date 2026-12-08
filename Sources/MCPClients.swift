import Darwin
import Foundation

struct MCPConfiguration {
    static let name = "fieldnote"
    static let arguments = ["--mcp-stdio"]

    let executable: URL

    var command: String { executable.path }
    var arguments: [String] { Self.arguments }

    var entry: [String: Any] {
        ["command": command, "args": arguments]
    }

    func json() throws -> String {
        let document = ["mcpServers": [MCPConfiguration.name: entry]]
        let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    func toml() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        func quoted(_ value: String) throws -> String {
            // JSON string escapes also work in TOML basic strings once DEL is escaped.
            let encoded = try encoder.encode(value)
            return String(decoding: encoded, as: UTF8.self).replacingOccurrences(of: "\u{007F}", with: "\\u007f")
        }
        let values = try arguments.map(quoted).joined(separator: ", ")
        return "[mcp_servers.\(MCPConfiguration.name)]\ncommand = \(try quoted(command))\nargs = [\(values)]\n"
    }
}

enum MCPClient: String, CaseIterable, Identifiable, Sendable {
    case claudeDesktop = "Claude Desktop"
    case claudeCode = "Claude Code"
    case codex = "Codex"
    case geminiCLI = "Gemini CLI"

    var id: Self { self }

    func register(bridge: URL) throws {
        let files = FileManager.default
        guard bridge.isFileURL, bridge.path.hasPrefix("/"), files.isExecutableFile(atPath: bridge.path) else {
            throw RegistrationError.invalidBridge
        }

        let home = files.homeDirectoryForCurrentUser
        let environment = ProcessInfo.processInfo.environment
        switch self {
        case .claudeDesktop:
            let configuration = home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
            try writeJSONEntry(in: configuration, bridge: bridge)
        case .claudeCode:
            let directory = environment["CLAUDE_CONFIG_DIR"].flatMap(Self.absoluteDirectory)
            let configuration = (directory ?? home).appendingPathComponent(".claude.json")
            let document = try SettingsDocument(at: configuration, client: self)
            guard try !matchesRegistration(document.servers[MCPConfiguration.name], bridge: bridge) else { return }
            let cli = try executable(named: "claude", home: home, environment: environment)
            _ = try run(cli, arguments: ["mcp", "add", "--transport", "stdio", "--scope", "user", MCPConfiguration.name,
                                         "--", bridge.path] + MCPConfiguration.arguments, environment: environment)
        case .codex:
            let cli = try executable(named: "codex", home: home, environment: environment)
            let output = try run(cli, arguments: ["mcp", "list", "--json"], environment: environment, capture: true)
            guard let entries = try? JSONSerialization.jsonObject(with: output) as? [[String: Any]] else {
                throw RegistrationError.unreadableSettings(self)
            }
            if let existing = entries.first(where: { ($0["name"] as? String) == MCPConfiguration.name }) {
                guard try matchesRegistration(existing["transport"] ?? existing, bridge: bridge) else {
                    throw RegistrationError.conflictingEntry(self)
                }
                return
            }
            _ = try run(cli, arguments: ["mcp", "add", MCPConfiguration.name, "--", bridge.path] + MCPConfiguration.arguments,
                        environment: environment)
        case .geminiCLI:
            let directory = environment["GEMINI_CLI_HOME"].flatMap(Self.absoluteDirectory) ?? home
            let configuration = directory.appendingPathComponent(".gemini/settings.json")
            let document = try SettingsDocument(at: configuration, client: self)
            guard try !matchesRegistration(document.servers[MCPConfiguration.name], bridge: bridge) else { return }
            if let cli = try? executable(named: "gemini", home: home, environment: environment) {
                _ = try run(cli, arguments: ["mcp", "add", "--transport", "stdio", "--scope", "user", MCPConfiguration.name,
                                             bridge.path, "--"] + MCPConfiguration.arguments, environment: environment)
            } else {
                try writeJSONEntry(in: configuration, bridge: bridge)
            }
        }
    }

    private func matchesRegistration(_ entry: Any?, bridge: URL) throws -> Bool {
        guard let entry else { return false }
        guard let config = entry as? [String: Any],
              config["type"] == nil || (config["type"] as? String) == "stdio",
              let command = config["command"] as? String, command.hasPrefix("/"),
              URL(fileURLWithPath: command).standardizedFileURL == bridge.standardizedFileURL,
              (config["args"] as? [String]) == MCPConfiguration.arguments else {
            throw RegistrationError.conflictingEntry(self)
        }
        return true
    }

    private func writeJSONEntry(in configuration: URL, bridge: URL) throws {
        let destination = configuration.resolvingSymlinksInPath()
        var document = try SettingsDocument(at: destination, client: self)
        guard try !matchesRegistration(document.servers[MCPConfiguration.name], bridge: bridge) else { return }
        document.servers[MCPConfiguration.name] = MCPConfiguration(executable: bridge).entry
        try document.save(to: destination, client: self)
    }

    private static func absoluteDirectory(_ path: String) -> URL? {
        let value = (path as NSString).expandingTildeInPath
        guard value.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: value, isDirectory: true)
    }

    private static func executableDirectories(home: URL, environment: [String: String]) -> [URL] {
        let configured = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            .compactMap(absoluteDirectory)
        let standard = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        let user = [".local/bin", ".volta/bin", ".npm-global/bin", ".bun/bin"]
            .map { home.appendingPathComponent($0, isDirectory: true) }
        return configured + standard + user
    }

    private func executable(named name: String, home: URL, environment: [String: String]) throws -> URL {
        let files = FileManager.default
        for directory in Self.executableDirectories(home: home, environment: environment) {
            let candidate = directory.appendingPathComponent(name)
            if files.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        if self == .codex {
            let appCandidate = URL(fileURLWithPath: "/Applications/Codex.app/Contents/Resources/codex")
            if files.isExecutableFile(atPath: appCandidate.path) { return appCandidate }
        }
        throw RegistrationError.missingCLI(self)
    }

    private func run(_ executable: URL, arguments: [String], environment: [String: String],
                     capture: Bool = false) throws -> Data {
        let files = FileManager.default
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = files.temporaryDirectory
        var childEnvironment = environment
        let directories = Self.executableDirectories(home: files.homeDirectoryForCurrentUser, environment: environment)
        childEnvironment["PATH"] = ([executable.deletingLastPathComponent()] + directories).map(\.path).joined(separator: ":")
        process.environment = childEnvironment

        let output = capture ? Pipe() : nil
        let nullDevice = try FileHandle(forUpdating: URL(fileURLWithPath: "/dev/null"))
        defer { try? nullDevice.close() }
        if let output { process.standardOutput = output }
        else { process.standardOutput = nullDevice }
        process.standardError = nullDevice
        process.standardInput = nullDevice

        do { try process.run() }
        catch { throw RegistrationError.commandFailed(self) }
        try? output?.fileHandleForWriting.close()

        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20, execute: timeout)
        defer { timeout.cancel() }

        let data = output?.fileHandleForReading.readDataToEndOfFile() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw RegistrationError.commandFailed(self) }
        return data
    }

    private struct SettingsDocument {
        var settings: [String: Any]
        var servers: [String: Any]
        private let original: Data?

        init(at location: URL, client: MCPClient) throws {
            original = try Self.read(location)
            if let original {
                guard let root = try? JSONSerialization.jsonObject(with: original) as? [String: Any] else {
                    throw RegistrationError.unreadableSettings(client)
                }
                settings = root
            } else {
                settings = [:]
            }

            if let value = settings["mcpServers"] {
                guard let entries = value as? [String: Any] else {
                    throw RegistrationError.unreadableSettings(client)
                }
                servers = entries
            } else {
                servers = [:]
            }
        }

        private static func read(_ location: URL) throws -> Data? {
            do { return try Data(contentsOf: location) }
            catch let error as CocoaError where [CocoaError.Code.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
                return nil
            }
        }

        mutating func save(to location: URL, client: MCPClient) throws {
            settings["mcpServers"] = servers
            var data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            data.append(0x0a)

            let files = FileManager.default
            let directory = location.deletingLastPathComponent()
            try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let stage = directory.appendingPathComponent(".fieldnote-settings-\(UUID().uuidString)")
            guard files.createFile(atPath: stage.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw RegistrationError.commandFailed(client)
            }
            defer { try? files.removeItem(at: stage) }

            guard try Self.read(location) == original else {
                throw RegistrationError.settingsChanged(client)
            }
            if original != nil {
                let attributes = try files.attributesOfItem(atPath: location.path)
                if let permissions = attributes[.posixPermissions] {
                    try files.setAttributes([.posixPermissions: permissions], ofItemAtPath: stage.path)
                }
                guard Darwin.rename(stage.path, location.path) == 0 else {
                    throw RegistrationError.commandFailed(client)
                }
            } else {
                // An exclusive link also detects a settings file created since the read.
                guard Darwin.link(stage.path, location.path) == 0 else {
                    if errno == EEXIST { throw RegistrationError.settingsChanged(client) }
                    throw RegistrationError.commandFailed(client)
                }
            }
        }
    }

    private enum RegistrationError: LocalizedError {
        case invalidBridge
        case missingCLI(MCPClient)
        case conflictingEntry(MCPClient)
        case unreadableSettings(MCPClient)
        case commandFailed(MCPClient)
        case settingsChanged(MCPClient)

        var errorDescription: String? {
            switch self {
            case .invalidBridge:
                "Fieldnote’s MCP bridge could not be found."
            case .missingCLI(let client):
                "The \(client.rawValue) command-line tool could not be found. Install it and try again."
            case .conflictingEntry(let client):
                "\(client.rawValue) already has a different server named “fieldnote”. Rename or remove that entry before registering."
            case .unreadableSettings(let client):
                "Fieldnote could not read the \(client.rawValue) settings."
            case .commandFailed(let client):
                "Fieldnote could not register with \(client.rawValue). Check its settings and try again."
            case .settingsChanged(let client):
                "\(client.rawValue) settings changed while Fieldnote was registering. Try again."
            }
        }
    }
}
