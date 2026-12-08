import AppKit

@main struct OnlineHarness {
    static func main() {
        let input = CommandLine.arguments
        let directory = URL(fileURLWithPath: input[1], isDirectory: true)
        let mode = input[2]
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let root = directory.appendingPathComponent("Library", isDirectory: true)
            try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try! Data("[]".utf8).write(to: root.appendingPathComponent("Folders.json"))
            let library = Library(root: root)
            await library.load(migrating: nil)
            precondition(library.isReady)
            let workspace = Workspace(library: library)
            let shared = library.create(title: "Test shared channel", body: "Read-only online fixture.")
            let unshared = library.create(title: "Test unshared channel", body: "Private fixture.")
            let trashed = library.create(title: "Test trashed channel", body: "Trashed fixture.")
            library.change(trashed, immediate: true) { $0.trashed = true }
            let route = mode == "quick" ? MCPOnlineRoute.temporaryLink : .ownHTTPS(
                url: URL(string: "https://fieldnote.example.test/mcp")!, port: UInt16(input[3])!
            )
            let access: MCPOnlineAccess = input[4] == "full" ? .full : .readOnly([shared.id, trashed.id])
            workspace.startOnlineMCP(access: access, route: route)
            while workspace.onlineMCP.starting { try? await Task.sleep(for: .milliseconds(100)) }

            var state: [String: String]
            if let connection = workspace.onlineMCP.connection {
                state = [
                    "url": mode == "quick" ? connection.url.absoluteString : connection.localEndpoint,
                    "localURL": connection.localEndpoint,
                    "token": connection.token,
                    "shared": shared.id.uuidString.lowercased(),
                    "unshared": unshared.id.uuidString.lowercased(),
                    "trashed": trashed.id.uuidString.lowercased()
                ]
            } else {
                state = ["error": workspace.onlineMCP.error ?? "Online MCP did not start."]
            }
            try! JSONEncoder().encode(state).write(to: directory.appendingPathComponent("connection.json"), options: .atomic)
            while !FileManager.default.fileExists(atPath: directory.appendingPathComponent("stop").path) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            workspace.onlineMCP.stop()
            try? await Task.sleep(for: .milliseconds(200))
            try! Data().write(to: directory.appendingPathComponent("stopped"))
            while !FileManager.default.fileExists(atPath: directory.appendingPathComponent("exit").path) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            exit(EXIT_SUCCESS)
        }
        app.run()
    }
}
