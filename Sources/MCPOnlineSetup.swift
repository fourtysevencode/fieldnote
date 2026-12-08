import AppKit
import SwiftUI

struct MCPOnlineSetup: View {
    private enum ConnectionMethod: String, CaseIterable, Identifiable {
        case temporary = "Temporary Cloudflare Link"
        case proxy = "Your HTTPS Proxy"

        var id: Self { self }
    }

    @Bindable var workspace: Workspace
    let palette: Palette
    @ViewState private var method = ConnectionMethod.temporary
    @ViewState private var selection = Set<UUID>()
    @ViewState private var proxyURL = ""
    @ViewState private var proxyPort = "41789"
    @ViewState private var feedback = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let connection = workspace.onlineMCP.connection {
                active(connection)
            } else if workspace.onlineMCP.starting {
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small)
                    Text("Starting Online MCP…")
                    Spacer()
                    Button("Cancel") { workspace.onlineMCP.stop() }
                }
            } else {
                setup
            }
            if let error = workspace.onlineMCP.error {
                Text(error).foregroundStyle(palette.muted).textSelection(.enabled)
            }
        }
        .font(.system(size: 13))
    }

    private var setup: some View {
        let notes = workspace.library.notes(in: .all).sorted {
            $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending
        }
        return VStack(alignment: .leading, spacing: 11) {
            Text("Give a remote chatbot read-only access to the channels you select.")
                .foregroundStyle(palette.muted)
            Picker("HTTPS connection", selection: $method) {
                ForEach(ConnectionMethod.allCases) { Text($0.rawValue).tag($0) }
            }
            if method == .temporary {
                Text("Cloudflare forwards requests to this Mac for the current session. The chatbot uses a private bearer token to connect.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                TextField("Public HTTPS endpoint", text: $proxyURL, prompt: Text("https://your-domain.example/mcp"))
                    .textFieldStyle(.roundedBorder)
                TextField("Local port", text: $proxyPort)
                    .textFieldStyle(.roundedBorder)
                Text("Forward requests to 127.0.0.1 on this port and keep the Authorization header.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.muted)
            }

            Text("Channels to share").font(.system(size: 12, weight: .semibold))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if notes.isEmpty {
                        Text("Create a channel to share it here.").foregroundStyle(palette.muted)
                    }
                    ForEach(notes) { note in
                        let shared = Binding(get: { selection.contains(note.id) }, set: { value in
                            if value { selection.insert(note.id) }
                            else { selection.remove(note.id) }
                        })
                        Toggle(note.channelTitle, isOn: shared)
                            .toggleStyle(.checkbox)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
            .frame(height: 150)
            .background(palette.list, in: RoundedRectangle(cornerRadius: 6))

            Button("Start Online MCP") {
                guard let route else { return }
                feedback = ""
                workspace.startOnlineMCP(channels: selection, route: route)
            }
            .disabled(selection.isDisjoint(with: notes.map(\.id)) || route == nil)
        }
    }

    private var route: MCPOnlineRoute? {
        switch method {
        case .temporary: .temporaryLink
        case .proxy:
            if let url = MCPOnlineSession.proxyEndpoint(proxyURL), let port = UInt16(proxyPort), port >= 1024 {
                .ownHTTPS(url: url, port: port)
            } else { nil }
        }
    }

    private func active(_ connection: MCPOnlineConnection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Sharing \(connection.channelCount) \(connection.channelCount == 1 ? "channel" : "channels") as read-only", systemImage: "dot.radiowaves.left.and.right")
                .fontWeight(.semibold)
                .foregroundStyle(palette.accent)
            Text("In your chatbot, choose Streamable HTTP and use this URL with the bearer token.")
                .foregroundStyle(palette.muted)

            Text(connection.url.absoluteString)
                .font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.list, in: RoundedRectangle(cornerRadius: 6))

            if connection.usesOwnProxy {
                Text("Proxy target \(connection.localEndpoint)").foregroundStyle(palette.muted).textSelection(.enabled)
            }

            HStack {
                Button("Copy URL") { copy(connection.url.absoluteString, label: "URL") }
                Button("Copy Token") { copy(connection.token, label: "Token") }
                Button("Copy JSON") {
                    if let json = try? connection.json() { copy(json, label: "JSON") }
                }
                Spacer(minLength: 0)
                Button("Stop Sharing") { workspace.onlineMCP.stop() }
            }
            Text(feedback.isEmpty ? "Keep the token private. Stopping the session revokes it." : feedback)
                .font(.system(size: 11.5))
                .foregroundStyle(feedback.isEmpty ? palette.muted : palette.accent)
        }
    }

    private func copy(_ value: String, label: String) {
        NSPasteboard.general.clearContents()
        feedback = NSPasteboard.general.setString(value, forType: .string) ? "\(label) copied" : "Copy failed"
    }
}
