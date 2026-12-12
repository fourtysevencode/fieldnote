import AppKit
import SwiftUI

struct CloudAccountSettings: View {
    let workspace: Workspace
    let palette: Palette
    @ViewState private var origin = ""
    @ViewState private var clientID = ""
    @ViewState private var confirmingSync = false
    @ViewState private var copied = false

    private var sync: CloudSync { workspace.cloudSync }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let account = sync.account {
                Text("Signed in as \(account.label)")
                if sync.linkedConfiguration == nil {
                    Text("Enable sync to keep this library on your Mac and in your Fieldnote account.")
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Enable Cloud Sync…") { confirmingSync = true }
                        .disabled(sync.busy)
                }
                HStack {
                    if sync.linkedConfiguration != nil {
                        Button("Sync Now") { sync.syncNow(library: workspace.library) }
                    }
                    Button("Sign Out") {
                        Task { await sync.signOut(library: workspace.library) }
                    }
                }
                .disabled(sync.busy)
                Divider()
                Text("Google Calendar").fontWeight(.semibold)
                Text("Connect directly to browse events and add reminders to a calendar you choose.")
                    .font(.caption).foregroundStyle(palette.muted)
                GoogleCalendarConnection(workspace: workspace, palette: palette, showDisconnect: true)
            } else {
                Text("Sign in to sync your library across Macs. Fieldnote keeps a local copy for offline use.")
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("Fieldnote server URL", text: $origin, prompt: Text("https://"))
                    .disabled(sync.linkedConfiguration != nil || sync.busy)
                TextField("Mac OAuth client ID", text: $clientID)
                    .disabled(sync.linkedConfiguration != nil || sync.busy)
                Button("Sign In…") {
                    Task { await sync.signIn(origin: origin, clientID: clientID, library: workspace.library) }
                }
                .disabled(sync.busy || origin.isEmpty || clientID.isEmpty)
            }
            if sync.needsKeychainAccess {
                if sync.account != nil {
                    Text("Allow Keychain access to keep this Cloud Sync session after quitting.")
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(sync.account == nil ? "Resume Cloud Sync…" : "Save Sync Session…") {
                    sync.resumeKeychainAccess(library: workspace.library)
                }
                    .disabled(sync.busy)
            }
            if let configuration = sync.linkedConfiguration {
                Divider()
                Text("Hosted MCP (OAuth)").fontWeight(.semibold)
                Text("Add this URL as an OAuth MCP server in ChatGPT or another compatible client. Approve the connection in that client.")
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Copy MCP URL") {
                        let url = configuration.origin.absoluteString == "https://fieldnote-cloud.rxx4u.workers.dev"
                            ? "https://fieldnote.ronakbuilds.tech/mcp" : configuration.endpoint("mcp").absoluteString
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url, forType: .string)
                        copied = true
                    }
                    Link("Open ChatGPT", destination: URL(string: "https://chatgpt.com")!)
                    Link("Manage connections", destination: URL(string: "https://fieldnote.ronakbuilds.tech/account")!)
                }
                if copied { Text("MCP URL copied.").foregroundStyle(palette.muted) }
            }
            if sync.busy {
                ProgressView().controlSize(.small).accessibilityLabel("Working")
            }
            if let message = sync.message {
                Text(message).foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .onAppear {
            if let linked = sync.linkedConfiguration {
                origin = linked.origin.absoluteString
                clientID = linked.clientID
            } else {
                origin = Bundle.main.object(forInfoDictionaryKey: "FieldnoteCloudURL") as? String ?? ""
                clientID = Bundle.main.object(forInfoDictionaryKey: "FieldnoteOAuthClientID") as? String ?? ""
            }
        }
        .alert("Sync this library?", isPresented: $confirmingSync) {
            Button("Enable Cloud Sync") { sync.enable(library: workspace.library) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Fieldnote will upload this Mac’s channels and servers, including Trash, and download the library already in your account. Keep using this library offline after signing out.")
        }
    }
}
