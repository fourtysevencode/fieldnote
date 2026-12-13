import AppKit
import CryptoKit
import Network

enum JournalService: String, CaseIterable, Identifiable {
    case spotify = "Spotify", hevy = "Hevy", strava = "Strava"
    var id: String { rawValue }
    var icon: String { switch self {
    case .spotify: "music.note"
    case .hevy: "dumbbell"
    case .strava: "figure.run"
    } }
    var guide: String { switch self {
    case .spotify: "Register http://127.0.0.1:49821/callback in your Spotify app. Allows reading the current song and recent plays."
    case .hevy: "Use a Hevy Pro API key. Keys also allow writes. Fieldnote only reads workouts."
    case .strava: "Use a personal Strava app. Only activities visible to followers or everyone are requested."
    } }
    var dashboard: URL { switch self {
    case .spotify: URL(string: "https://developer.spotify.com/dashboard")!
    case .hevy: URL(string: "https://hevy.com/settings?developer")!
    case .strava: URL(string: "https://www.strava.com/settings/api")!
    } }

    // Separate credential identities from the signed-in Fieldnote account. This
    // reuses its serial, noninteractive Keychain access, including on upgrades.
    private func identity() throws -> CloudSession {
        let configuration = try CloudConfiguration(origin: "https://" + dashboard.host!, clientID: "journal-" + rawValue)
        return CloudSession(id: UUID(uuidString: "13D84E31-C42A-469A-B75C-B0BDD91E0238")!,
                            account: CloudAccount(id: rawValue, label: rawValue), configuration: configuration)
    }

    private struct Credentials: Codable {
        let client: String
        let key: String
        var refresh: String?
        var access: String?
        var expires: Date?
    }

    private func saved() async throws -> Credentials? {
        guard let value = try await CloudKeychain.read(identity(), library: FieldnoteLocation.library) else { return nil }
        return try JSONDecoder().decode(Credentials.self, from: Data(value.utf8))
    }

    private func store(_ value: Credentials) async throws {
        let encoded = try JSONEncoder().encode(value)
        try await CloudKeychain.store(String(decoding: encoded, as: UTF8.self), for: identity(), library: FieldnoteLocation.library)
    }

    func connected() async throws -> Bool { try await saved() != nil }
    func disconnect() async throws { try await CloudKeychain.remove(identity(), library: FieldnoteLocation.library) }

    @MainActor func connect(client: String, key: String) async throws {
        let client = client.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        var value = Credentials(client: client, key: key)
        if self == .hevy {
            _ = try await fetch("https://api.hevyapp.com/v1/workouts?page=1&pageSize=1", token: key)
        } else {
            let state = try CloudWebAuthentication.random()
            let verifier = try CloudWebAuthentication.random()
            let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            let listener = try JournalCallback()
            let callback = try await listener.authorize(state: state) { redirect in
                var url = URLComponents(string: self == .spotify ? "https://accounts.spotify.com/authorize" : "https://www.strava.com/oauth/authorize")!
                var query = ["client_id": client, "redirect_uri": redirect, "response_type": "code", "state": state,
                             "scope": self == .spotify ? "user-read-currently-playing user-read-recently-played" : "activity:read"]
                if self == .spotify {
                    query["code_challenge"] = challenge
                    query["code_challenge_method"] = "S256"
                }
                url.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
                return url.url
            }
            var body = ["grant_type": "authorization_code", "code": callback.code]
            if self == .spotify {
                body["code_verifier"] = verifier
                body["redirect_uri"] = callback.redirect
            }
            value = try await exchange(value, body)
        }
        try Task.checkCancellation()
        try await store(value)
    }

    private func exchange(_ credentials: Credentials, _ body: [String: String]) async throws -> Credentials {
        var fields = body
        fields["client_id"] = credentials.client
        if self == .strava { fields["client_secret"] = credentials.key }
        var request = URLRequest(url: URL(string: self == .spotify ? "https://accounts.spotify.com/api/token" : "https://www.strava.com/oauth/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = form.percentEncodedQuery.map { Data($0.replacingOccurrences(of: "+", with: "%2B").utf8) }
        let data = try await CloudHTTP.send(request, oauth: true)
        let result = try JSONDecoder().decode(CloudTokens.self, from: data)
        guard let refresh = result.refresh_token ?? credentials.refresh else { throw CloudSyncError.authorization }
        return Credentials(client: credentials.client, key: credentials.key, refresh: refresh, access: result.access_token,
                           expires: Date().addingTimeInterval(result.expires_in ?? 3600))
    }

    func token() async throws -> String {
        guard let value = try await saved() else { throw CloudSyncError.authorization }
        if self == .hevy { return value.key }
        if let access = value.access, let expiry = value.expires, expiry.timeIntervalSinceNow > 90 { return access }
        guard let refresh = value.refresh else { throw CloudSyncError.authorization }
        let updated = try await exchange(value, ["grant_type": "refresh_token", "refresh_token": refresh])
        guard try await saved()?.refresh == refresh, let token = updated.access else { throw CloudSyncError.authorization }
        try await store(updated)
        return token
    }

    func fetch(_ endpoint: String, token: String) async throws -> Data {
        guard let url = URL(string: endpoint), url.scheme == "https",
              url.host == [.spotify: "api.spotify.com", .hevy: "api.hevyapp.com", .strava: "www.strava.com"][self]
        else { throw CloudSyncError.configuration }
        var request = URLRequest(url: url)
        if self == .hevy { request.setValue(token, forHTTPHeaderField: "api-key") }
        else { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        return try await CloudHTTP.send(request)
    }
}

// Bind an ephemeral IPv4 loopback port before opening the browser. Only accept
// an exact callback path with a fresh state. Never echo the code to the page.
private final class JournalCallback: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "Fieldnote Journal OAuth")
    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    @MainActor func authorize(state: String, build: @escaping @MainActor (String) -> URL?) async throws -> (code: String, redirect: String) {
        let (stream, sink) = AsyncThrowingStream<String, Error>.makeStream()
        let timeout = Task {
            try await Task.sleep(for: .seconds(180))
            sink.finish(throwing: URLError(.timedOut))
        }
        defer { timeout.cancel(); listener.cancel(); sink.finish() }
        listener.stateUpdateHandler = { [weak self] status in
            if case .failed(let error) = status { sink.finish(throwing: error) }
            guard case .ready = status, let port = self?.listener.port else { return }
            sink.yield("http://127.0.0.1:\(port)/callback")
        }
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 5) { connection.cancel() }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                guard let data, let first = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n").first,
                      first.hasPrefix("GET /callback?"), first.contains(" HTTP/"),
                      let items = URLComponents(string: String(first.split(separator: " ")[1]))?.queryItems,
                      items.filter({ $0.name == "state" }).map(\.value) == [state]
                else { connection.cancel(); return }
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nConnection: close\r\n\r\nReturn to Fieldnote to continue."
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                if let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty { sink.yield(code) }
                else { sink.finish(throwing: CloudSyncError.authorization) }
            }
        }
        listener.start(queue: queue)
        var iterator = stream.makeAsyncIterator()
        guard let redirect = try await iterator.next(), let url = build(redirect), NSWorkspace.shared.open(url),
              let code = try await iterator.next() else { throw CancellationError() }
        NSApp.activate()
        return (code, redirect)
    }
}
