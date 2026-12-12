import SwiftUI

struct GoogleCalendarConnection: View {
    let workspace: Workspace
    let palette: Palette
    var showDisconnect = false
    private var client: GoogleCalendarClient { workspace.googleCalendar }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if client.signedIn {
                if client.connected {
                    if showDisconnect {
                        Label("Google Calendar connected", systemImage: "checkmark.circle")
                        Button("Disconnect Google Calendar") { Task { await client.disconnect() } }
                            .disabled(client.changing)
                    }
                } else {
                    Button("Connect Google Calendar…") { Task { await client.connect() } }
                        .disabled(client.changing)
                }
                if let message = client.message {
                    Text(message).font(.caption).foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Sign in to Fieldnote to connect Google Calendar directly. Cloud Sync is optional.")
                    .font(.caption).foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if !showDisconnect {
                    Button("Open Fieldnote Account…") { workspace.showSettings(.cloudAccount) }
                }
            }
        }
        .task(id: workspace.cloudSync.account?.id) { await client.refresh() }
    }
}
