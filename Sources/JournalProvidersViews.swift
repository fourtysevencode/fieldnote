import SwiftUI

struct JournalProviderSettings: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Journal integrations").font(.headline)
            Text("Connect personal accounts on this Mac. Only items you insert become part of your journal.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(JournalService.allCases) { JournalConnection(service: $0) }
        }
    }
}

private struct JournalConnection: View {
    let service: JournalService
    @ViewState private var connected = false
    @ViewState private var client = ""
    @ViewState private var secret = ""
    @ViewState private var message = ""
    @ViewState private var expanded = false
    @ViewState private var work: Task<Void, Never>?

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                if connected {
                    Text("Disconnect removes credentials from this Mac. You can revoke access at the provider.")
                    Button("Disconnect") { perform() }
                } else {
                    Text(service.guide).fixedSize(horizontal: false, vertical: true)
                    Link("Open \(service.rawValue) settings", destination: service.dashboard)
                    if service != .hevy { TextField("Client ID", text: $client) }
                    if service != .spotify { SecureField(service == .hevy ? "API key" : "Client secret", text: $secret) }
                    HStack {
                        Button("Connect \(service.rawValue)") { perform() }
                            .disabled((service != .hevy && client.isEmpty) || (service != .spotify && secret.isEmpty))
                        if work != nil { ProgressView().controlSize(.small) }
                    }
                }
                if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            }
            .font(.callout).disabled(work != nil).padding(.vertical, 6)
            if work != nil { Button("Cancel") { work?.cancel() } }
        } label: {
            HStack {
                Label(service.rawValue, systemImage: service.icon)
                Spacer()
                if connected { Text("Connected").foregroundStyle(.secondary).font(.caption) }
            }
        }
        .task { connected = (try? await service.connected()) == true }
        .onDisappear { work?.cancel(); secret = "" }
    }

    private func perform() {
        message = ""
        work = Task { @MainActor in
            defer { work = nil; secret = "" }
            do {
                if connected { try await service.disconnect() }
                else { try await service.connect(client: client, key: secret) }
                connected.toggle()
                expanded = false
            } catch {
                if !Task.isCancelled { message = "Couldn’t update the connection. Check your credentials, network and Keychain access." }
            }
        }
    }
}

struct JournalProviderPicker: View {
    let date: Date
    let writingSince: Date
    let insert: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var service = JournalService.spotify
    @ViewState private var scope = JournalMusicScope.day
    @ViewState private var rows: [JournalItem] = []
    @ViewState private var selected = Set<URL>()
    @ViewState private var message = ""
    @ViewState private var loading = false
    @ViewState private var pasted = ""
    @ViewState private var retry = 0
    @ViewState private var includeExercises = false

    private var manual: JournalItem? {
        guard let url = URL(string: pasted.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil, !url.path.isEmpty else { return nil }
        let domains: [JournalService: [String]] = [.spotify: ["open.spotify.com", "spotify.link"],
                                                .hevy: ["hevy.com", "www.hevy.com", "hevyapp.com"],
                                                .strava: ["strava.com", "www.strava.com", "strava.app.link"]]
        guard domains[service]?.contains(host) == true else { return nil }
        return JournalItem(title: service.rawValue, detail: "", url: url)
    }

    private var chosen: [JournalItem] {
        if !pasted.isEmpty { return manual.map { [$0] } ?? [] }
        return rows.filter { selected.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Insert into journal").font(.title2.bold())
                Spacer()
                Text(date, style: .date).foregroundStyle(.secondary)
            }
            Picker("Service", selection: $service) {
                ForEach(JournalService.allCases) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            if service == .spotify {
                Picker("Music", selection: $scope) {
                    ForEach(JournalMusicScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.menu)
                Text("Spotify’s recent history may cover only part of the day.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if loading || rows.isEmpty {
                VStack(spacing: 10) {
                    if loading { ProgressView().controlSize(.small) }
                    else {
                        Text(message).foregroundStyle(.secondary)
                        Button("Refresh") { retry += 1 }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(rows, selection: $selected) { row in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.title).fontWeight(.medium)
                        Text(row.detail).font(.callout).foregroundStyle(.secondary)
                        if !row.exercises.isEmpty {
                            DisclosureGroup("Exercises") {
                                ForEach(row.exercises.indices, id: \.self) { Text(row.exercises[$0]).font(.caption) }
                            }
                        }
                    }.padding(.vertical, 3)
                }.listStyle(.plain).disabled(!pasted.isEmpty)
            }
            if service == .hevy && chosen.contains(where: { !$0.exercises.isEmpty }) {
                Toggle("Include exercises, weights and reps", isOn: $includeExercises)
            }
            TextField("Or paste a \(service.rawValue) link", text: $pasted)
            HStack {
                if !pasted.isEmpty && manual == nil { Text("Use a valid HTTPS link.").font(.caption) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(chosen.count > 1 ? "Insert \(chosen.count) items" : "Insert") {
                    let text = chosen.map { $0.markdown(service: service, includeExercises: includeExercises) }
                        .joined(separator: service == .spotify ? "  \n" : "\n\n")
                    dismiss()
                    insert(text)
                }.keyboardShortcut(.defaultAction).disabled(chosen.isEmpty || loading && pasted.isEmpty)
            }
        }
        .padding(20).frame(width: 480, height: 430)
        .onChange(of: service) { _, _ in pasted = "" }
        .task(id: "\(service.rawValue)-\(scope.rawValue)-\(retry)") {
            rows = []; selected = []; loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                guard try await service.connected() else {
                    message = "Connect \(service.rawValue) in Settings or paste a link below."
                    return
                }
                let items = try await service.items(date: date, writingSince: writingSince, scope: scope)
                try Task.checkCancellation()
                rows = items
                if items.count == 1 { selected = [items[0].id] }
                message = "No matching items available."
            } catch {
                if !Task.isCancelled { message = "Couldn’t load items. Check your connection or reconnect in Settings." }
            }
        }
    }
}
