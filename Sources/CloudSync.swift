import Foundation
import Observation

@Observable final class CloudSync {
    private(set) var account: CloudAccount?
    private(set) var linkedConfiguration: CloudConfiguration?
    private(set) var busy = false
    private(set) var restoringSession = false
    private(set) var sessionNeedsSaving = false
    private(set) var message: String?

    @ObservationIgnored private var configuration: CloudConfiguration?
    @ObservationIgnored private var credentials: CloudTokens?
    @ObservationIgnored private var expiresAt = Date.distantPast
    @ObservationIgnored private var localSession: CloudSession?
    @ObservationIgnored private var journal: CloudJournal?
    @ObservationIgnored private var stateURL: URL?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var tokenRefresh: Task<CloudTokens, Error>?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var active = true
    @ObservationIgnored private var syncRequested = false
    @ObservationIgnored private var runWhenInactive = false
    @ObservationIgnored private var cannotLink = false

    private struct Feed: Decodable {
        let cursor: Int
        let hasMore: Bool
        let changes: [CloudChange]
    }

    private struct Snapshot: Decodable {
        let cursor: Int
        let nextAfter: String?
        let records: [CloudChange]
    }

    private struct Push: Encodable {
        let mutations: [CloudMutation]
    }

    private struct PushReply: Decodable {
        struct Result: Decodable {
            let mutationId: UUID
            let status: String
            let change: CloudChange?
            let message: String?
        }
        let results: [Result]
    }

    @MainActor func load(library: Library) {
        let url = library.root.appendingPathComponent(CloudJournal.filename)
        stateURL = url
        do {
            let stored = try JSONDecoder().decode(CloudJournal.self, from: Data(contentsOf: url))
            let validated = try validatedConfiguration(stored.configuration)
            journal = stored
            linkedConfiguration = validated
            configuration = validated
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A user can sign in for Calendar without syncing their notes.
        } catch {
            cannotLink = true
            message = "Fieldnote could not read its sync journal. Your local library is still available."
            return
        }
        restoringSession = true
        Task { @MainActor [weak self, weak library] in
            guard let self, let library else { return }
            await restoreSession(library: library)
        }
    }

    @MainActor private func restoreSession(library: Library) async {
        defer { restoringSession = false }
        do {
            if let saved = try CloudSessionState.read(library: library.root) {
                guard let session = saved.session else { return }
                let configuration = try validatedConfiguration(session.configuration)
                if let journal, journal.account.id != session.account.id || journal.configuration != configuration {
                    throw CloudSyncError.accountMismatch
                }
                guard let refresh = try await CloudKeychain.read(session, library: library.root) else {
                    throw CloudSyncError.authorization
                }
                localSession = session
                restoreCredentials(refresh, account: session.account, configuration: configuration)
            } else if let journal, let configuration,
                      let refresh = try await CloudKeychain.readLegacy(account: journal.account, configuration: configuration,
                                                                       library: library.root) {
                restoreCredentials(refresh, account: journal.account, configuration: configuration)
                await persistSession(library: library)
            } else {
                return
            }
            if journal != nil {
                schedule(library, after: .zero)
            } else {
                // Check a restored Calendar-only session without requiring note sync.
                do { _ = try await accessToken(library) }
                catch CloudSyncError.authorization {
                    account = nil
                    credentials = nil
                    message = "Your Fieldnote session expired. Sign in again."
                } catch { /* Retain the existing account while offline. */ }
            }
        } catch {
            message = "Fieldnote couldn’t restore the saved session. Sign in again to continue."
        }
    }

    private func validatedConfiguration(_ configuration: CloudConfiguration) throws -> CloudConfiguration {
        try CloudConfiguration(origin: configuration.origin.absoluteString, clientID: configuration.clientID)
    }

    private func restoreCredentials(_ refresh: String, account: CloudAccount, configuration: CloudConfiguration) {
        self.configuration = configuration
        self.account = account
        updateCredentials(CloudTokens(access_token: "", refresh_token: refresh, expires_in: nil))
        message = nil
    }

    @MainActor func saveCurrentSession(library: Library) async {
        guard !busy, !restoringSession, tokenRefresh == nil else { return }
        busy = true
        defer { busy = false }
        await persistSession(library: library)
    }

    @MainActor private func persistSession(library: Library) async {
        guard let refresh = credentials?.refresh_token, let account, let configuration else { return }
        let session = localSession ?? CloudSession(id: UUID(), account: account, configuration: configuration)
        do {
            try await CloudKeychain.store(refresh, for: session, library: library.root)
            guard self.account == account, credentials?.refresh_token == refresh else { return }
            if localSession == nil {
                do {
                    try CloudSessionState(session: session).save(library: library.root)
                } catch {
                    try? await CloudKeychain.remove(session, library: library.root)
                    throw error
                }
            }
            localSession = session
            sessionNeedsSaving = false
            if message == Self.unsavedSessionMessage { message = nil }
        } catch {
            sessionNeedsSaving = true
            message = Self.unsavedSessionMessage
        }
    }

    private static let unsavedSessionMessage = "Fieldnote couldn’t save this sign-in to Keychain. You’re signed in for this session."

    @MainActor func signIn(origin: String, clientID: String, library: Library) async {
        guard !busy, !restoringSession, !cannotLink else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            let configuration = try CloudConfiguration(origin: origin, clientID: clientID)
            if let linkedConfiguration, linkedConfiguration != configuration { throw CloudSyncError.accountMismatch }
            let auth = CloudWebAuthentication()
            let credentials = try await auth.signIn(configuration)
            guard let refresh = credentials.refresh_token, !refresh.isEmpty else { throw CloudSyncError.authorization }
            let account: CloudAccount = try await CloudHTTP.api(configuration.endpoint("api/v1/account"),
                                                                token: credentials.access_token)
            guard !account.id.isEmpty else { throw CloudSyncError.invalidResponse }
            if let journal {
                guard journal.account.id == account.id else {
                    try? await CloudWebAuthentication.revoke(refresh, configuration: configuration)
                    throw CloudSyncError.accountMismatch
                }
            }
            self.configuration = configuration
            self.account = account
            localSession = nil
            updateCredentials(credentials)
            await persistSession(library: library)
            if journal != nil { schedule(library, after: .zero) }
        } catch {
            message = error.localizedDescription
        }
    }

    @MainActor func enable(library: Library) {
        guard journal == nil, !cannotLink, let account, let configuration, credentials != nil else { return }
        do {
            try save(CloudJournal(account: account, configuration: configuration))
            linkedConfiguration = configuration
            schedule(library, after: .zero)
        } catch {
            message = error.localizedDescription
        }
    }

    @MainActor func signOut(library: Library) async {
        guard !busy, !restoringSession, tokenRefresh == nil, let configuration, account != nil else { return }
        busy = true
        defer { busy = false }
        do {
            try CloudSessionState(session: nil).save(library: library.root)
        } catch {
            message = "Fieldnote couldn’t save the signed-out state."
            return
        }
        work?.cancel()
        work = nil
        let refresh = credentials?.refresh_token
        let session = localSession
        credentials = nil
        localSession = nil
        sessionNeedsSaving = false
        account = nil
        message = "Signed out. This Mac keeps its local library."
        if let session { try? await CloudKeychain.remove(session, library: library.root) }
        if let refresh {
            do { try await CloudWebAuthentication.revoke(refresh, configuration: configuration) }
            catch { message = "Signed out on this Mac. Fieldnote could not revoke the server session." }
        }
    }

    @MainActor func foreground(_ isActive: Bool, library: Library) {
        active = isActive
        if isActive { schedule(library, after: .zero) }
        else if !busy, !runWhenInactive {
            work?.cancel()
            work = nil
        }
    }

    @MainActor func localChangesSaved(library: Library) {
        guard journal != nil, account != nil else { return }
        if busy { syncRequested = true }
        else { schedule(library, after: .seconds(2), runWhenInactive: true) }
    }

    @MainActor func syncNow(library: Library) { schedule(library, after: .zero, runWhenInactive: true) }

    @MainActor private func schedule(_ library: Library, after delay: Duration, runWhenInactive: Bool = false) {
        guard journal != nil, account != nil else { return }
        if !busy { work?.cancel() }
        self.runWhenInactive = runWhenInactive || self.runWhenInactive
        work = Task { @MainActor [weak self, weak library] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, let library, !Task.isCancelled else { return }
            await self.sync(library)
        }
    }

    @MainActor private func sync(_ library: Library) async {
        guard !busy, let configuration, journal != nil, account != nil else { return }
        busy = true
        runWhenInactive = false
        var retry: Duration = .seconds(45)
        defer {
            busy = false
            work = nil
            let localWork = syncRequested || retry == .seconds(2)
            syncRequested = false
            if localWork { schedule(library, after: .seconds(2), runWhenInactive: true) }
            else if active { schedule(library, after: retry) }
        }
        do {
            var conflicted = false
            try recover(library)
            if journal?.pending != nil {
                let token = try await accessToken(library)
                conflicted = try await sendPending(configuration, token: token, library: library)
            }
            let token = try await accessToken(library)
            if journal?.initialSyncComplete != true {
                let snapshotConflict = try await snapshot(configuration, token: token, library: library)
                conflicted = conflicted || snapshotConflict
            }
            var more = true
            for _ in 0..<8 {
                do {
                    let feed = try await pull(configuration, cursor: journal?.cursor ?? 0, token: token)
                    let feedConflict = try apply(feed, to: library)
                    conflicted = conflicted || feedConflict
                    more = feed.hasMore
                } catch CloudSyncError.remote(410, _) {
                    let snapshotConflict = try await snapshot(configuration, token: token, library: library)
                    conflicted = conflicted || snapshotConflict
                }
                if !more { break }
            }

            if !more {
                for _ in 0..<6 {
                    try flush(library)
                    let deletions = try library.cloudDeletions()
                    guard let pending = nextMutation(library.cloudRecords(), deletions: deletions),
                          var state = journal else { break }
                    state.pending = pending
                    try save(state)
                    let pushConflict = try await sendPending(configuration, token: token, library: library)
                    conflicted = conflicted || pushConflict
                    more = true
                }
            }

            try flush(library)
            let records = library.cloudRecords()
            let deletions = try library.cloudDeletions()
            let cleared = deletions.filter { records[$0] != nil || journal?.baselines[$0]?.record == nil }
            try library.clearCloudDeletions(cleared)
            let absent = journal?.baselines.contains { id, baseline in
                baseline.record != nil && records[id] == nil && !deletions.contains(id)
            } == true
            failures = 0
            if more { retry = .seconds(2) }
            if conflicted {
                message = "Sync found conflicting changes. Review the latest versions and any conflict copies."
            } else if absent {
                message = "Some synced items are missing from this Mac. Their cloud copies were kept."
            } else if let rejected = journal?.rejected?.values.first {
                message = rejected.message
            } else if message == nil || message?.hasPrefix("Sync found conflicting changes.") != true {
                message = more ? "Syncing saved changes…" : "All changes synced."
            }
        } catch CloudSyncError.authorization {
            let hadAccessToken = !(credentials?.access_token.isEmpty ?? true)
            expiresAt = .distantPast
            if hadAccessToken {
                if let refresh = credentials?.refresh_token {
                    credentials = CloudTokens(access_token: "", refresh_token: refresh, expires_in: nil)
                }
                retry = .seconds(1)
                message = "Refreshing the Fieldnote session…"
            } else {
                account = nil
                credentials = nil
                message = CloudSyncError.authorization.localizedDescription
            }
        } catch {
            failures = min(failures + 1, 4)
            retry = .seconds(15 * (1 << failures))
            message = error.localizedDescription
        }
    }

    @MainActor private func pull(_ configuration: CloudConfiguration, cursor: Int, token: String) async throws -> Feed {
        var url = URLComponents(url: configuration.endpoint("api/v1/sync"), resolvingAgainstBaseURL: false)
        url?.queryItems = [URLQueryItem(name: "cursor", value: String(cursor))]
        guard let url = url?.url else { throw CloudSyncError.configuration }
        return try await CloudHTTP.api(url, token: token)
    }

    @MainActor private func snapshot(_ configuration: CloudConfiguration, token: String,
                                      library: Library) async throws -> Bool {
        let endpoint = configuration.endpoint("api/v1/sync/snapshot")
        var url = endpoint
        var highWater: Int?
        var previousAfter: String?
        var conflicted = false
        while true {
            let page: Snapshot = try await CloudHTTP.api(url, token: token)
            guard var state = journal, page.cursor >= state.cursor,
                  highWater == nil || highWater == page.cursor else { throw CloudSyncError.invalidResponse }
            highWater = page.cursor
            try flush(library)
            var local = library.cloudRecords()
            let deletions = try library.cloudDeletions()
            for change in page.records where (state.baselines[change.id]?.revision ?? 0) < change.revision {
                let previous = state.baselines[change.id]
                let remote = try change.record(previous: previous)
                if reconcile(change, remote: remote, base: previous?.record, deletions: deletions, local: &local, state: &state) {
                    conflicted = true
                }
            }

            guard let next = page.nextAfter else {
                if state.initialSyncComplete != true, page.cursor > 0 || !state.baselines.isEmpty {
                    removePristineStarters(library.cloudStarterRecords(), local: &local, state: &state)
                }
                state.initialSyncComplete = true
                state.cursor = page.cursor
                try save(state)
                try recover(library)
                return conflicted
            }
            // A partial snapshot never advances the feed cursor or implies deletion of absent records.
            try save(state)
            try recover(library)
            if let previousAfter, next <= previousAfter { throw CloudSyncError.invalidResponse }
            previousAfter = next
            var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
            parts?.queryItems = [URLQueryItem(name: "after", value: next),
                                 URLQueryItem(name: "cursor", value: String(page.cursor))]
            guard let nextURL = parts?.url else { throw CloudSyncError.configuration }
            url = nextURL
        }
    }

    private func removePristineStarters(_ starter: [CloudRecord], local: inout [UUID: CloudRecord],
                                        state: inout CloudJournal) {
        let pristine = starter.filter { local[$0.id] == $0 && state.baselines[$0.id] == nil }
        for record in pristine where record.kind == .channel {
            state.incoming.append(CloudIncoming(id: record.id, kind: record.kind, before: record, after: nil))
            local[record.id] = nil
        }
        let usedFolders = Set(local.values.filter { $0.kind == .channel }
            .compactMap { $0.fields["folderID"]?.text.flatMap(UUID.init(uuidString:)) })
        for record in pristine where record.kind == .server && !usedFolders.contains(record.id) {
            state.incoming.append(CloudIncoming(id: record.id, kind: record.kind, before: record, after: nil))
            local[record.id] = nil
        }
    }

    @MainActor private func apply(_ feed: Feed, to library: Library) throws -> Bool {
        guard var state = journal, feed.cursor >= state.cursor,
              !feed.hasMore || feed.cursor > state.cursor else { throw CloudSyncError.invalidResponse }
        try flush(library)
        var local = library.cloudRecords()
        let deletions = try library.cloudDeletions()
        var conflicted = false
        var sequence = state.cursor
        for change in feed.changes {
            guard change.sequence > sequence, change.sequence <= feed.cursor else { throw CloudSyncError.invalidResponse }
            sequence = change.sequence
            if (state.baselines[change.id]?.revision ?? 0) >= change.revision { continue }
            let previous = state.baselines[change.id]
            let remote = try change.record(previous: previous)
            if reconcile(change, remote: remote, base: previous?.record, deletions: deletions, local: &local, state: &state) {
                conflicted = true
            }
        }
        if state.cursor != feed.cursor || !state.incoming.isEmpty {
            state.cursor = feed.cursor
            try save(state)
            try recover(library)
        }
        return conflicted
    }

    @MainActor private func sendPending(_ configuration: CloudConfiguration, token: String, library: Library) async throws -> Bool {
        guard let pending = journal?.pending else { return false }
        let data = try JSONEncoder().encode(Push(mutations: [pending.mutation]))
        let response: PushReply = try await CloudHTTP.api(configuration.endpoint("api/v1/sync"), token: token, body: data)
        guard response.results.count == 1, let result = response.results.first,
              result.mutationId == pending.mutation.mutationId, var state = journal else {
            throw CloudSyncError.invalidResponse
        }
        try flush(library)
        var local = library.cloudRecords()
        let deletions = try library.cloudDeletions()
        var conflicted = false
        let id = pending.mutation.id
        let previous = state.baselines[id]
        switch result.status {
        case "applied", "conflict":
            if let change = result.change {
                guard change.id == id, change.kind == pending.mutation.kind else { throw CloudSyncError.invalidResponse }
                let remote = try change.record(previous: previous)
                let base = result.status == "applied" ? pending.submitted : previous?.record
                conflicted = reconcile(change, remote: remote, base: base, deletions: deletions, local: &local, state: &state)
            } else if result.status == "conflict" {
                // No record exists at the supplied base. Recreate it on the next pass using revision 0.
                state.baselines[id] = nil
            } else {
                throw CloudSyncError.invalidResponse
            }
        case "invalid":
            var rejected = state.rejected ?? [:]
            rejected[id] = CloudRejected(message: result.message ?? "A cloud change was rejected.",
                                         revision: pending.mutation.baseRevision, record: pending.submitted)
            state.rejected = rejected
        default: throw CloudSyncError.invalidResponse
        }
        state.pending = nil
        try save(state)
        try recover(library)
        return conflicted
    }

    @MainActor private func nextMutation(_ local: [UUID: CloudRecord], deletions: Set<UUID>) -> CloudPending? {
        guard let state = journal else { return nil }
        let ids = Set(local.keys).union(state.baselines.keys)
        // Create/update folders, apply channel changes, then remove empty folders.
        let records = ids.compactMap { id -> CloudPending? in
            let baseline = state.baselines[id]
            let current = local[id]
            guard current != nil || deletions.contains(id) else { return nil }
            if let rejected = state.rejected?[id],
               rejected.record == current, rejected.revision == (baseline?.revision ?? 0) { return nil }
            guard let mutation = CloudMutation(previous: baseline, current: current) else { return nil }
            return CloudPending(mutation: mutation, submitted: current)
        }
        func order(_ entry: CloudPending) -> Int {
            if entry.mutation.kind == .channel { return 1 }
            return entry.mutation.deleted == true ? 2 : 0
        }
        return records.min { order($0) == order($1)
            ? $0.mutation.id.uuidString < $1.mutation.id.uuidString : order($0) < order($1) }
    }

    private func reconcile(_ change: CloudChange, remote: CloudRecord?, base: CloudRecord?,
                           deletions: Set<UUID>, local: inout [UUID: CloudRecord], state: inout CloudJournal) -> Bool {
        let id = change.id
        let existing = local[id]
        let merged: CloudMerge.Result
        if existing == nil, !deletions.contains(id) {
            merged = CloudMerge.Result(current: remote, copy: nil, conflicted: false)
        } else if remote == nil, base == nil, existing != nil {
            // A UUID with a deletion on the server cannot be recreated.
            merged = CloudMerge.conflict(local: existing, remote: nil)
        } else {
            merged = CloudMerge.records(base: base, local: existing, remote: remote)
        }
        if merged.current != existing {
            state.incoming.append(CloudIncoming(id: id, kind: change.kind, before: existing, after: merged.current))
            local[id] = merged.current
        }
        if let copy = merged.copy {
            state.incoming.append(CloudIncoming(id: copy.id, kind: copy.kind, before: nil, after: copy))
            local[copy.id] = copy
        }
        state.baselines[id] = CloudBaseline(revision: change.revision, record: remote)
        state.rejected?[id] = nil
        return merged.conflicted
    }

    @MainActor private func accessToken(_ library: Library) async throws -> String {
        guard let configuration, account != nil, let credentials else { throw CloudSyncError.authorization }
        if !credentials.access_token.isEmpty, expiresAt > Date() { return credentials.access_token }
        guard let refresh = credentials.refresh_token else { throw CloudSyncError.authorization }
        if let tokenRefresh { return try await tokenRefresh.value.access_token }
        let operation = Task { try await CloudWebAuthentication.refresh(refresh, configuration: configuration) }
        tokenRefresh = operation
        defer { tokenRefresh = nil }
        let fetched = try await operation.value
        guard self.credentials?.refresh_token == refresh, account != nil else { throw CloudSyncError.authorization }
        let updated = CloudTokens(access_token: fetched.access_token, refresh_token: fetched.refresh_token ?? refresh,
                                  expires_in: fetched.expires_in)
        updateCredentials(updated)
        if let replacement = fetched.refresh_token, replacement != refresh {
            await persistSession(library: library)
        }
        return updated.access_token
    }

    @MainActor func googleCalendar<Response: Decodable & Sendable>(_ action: String, library: Library,
                                                                  parameters: [URLQueryItem] = [], body: Data? = nil) async throws -> Response {
        guard let configuration, let account else { throw CloudSyncError.authorization }
        let token = try await accessToken(library)
        guard self.account == account, self.configuration == configuration else { throw CloudSyncError.authorization }
        var url = URLComponents(url: configuration.endpoint("api/v1/google-calendar/" + action), resolvingAgainstBaseURL: false)
        if !parameters.isEmpty { url?.queryItems = parameters }
        guard let endpoint = url?.url else { throw CloudSyncError.configuration }
        let result: Response = try await CloudHTTP.api(endpoint, token: token, body: body)
        guard self.account == account, self.configuration == configuration else { throw CloudSyncError.authorization }
        return result
    }

    private func updateCredentials(_ tokens: CloudTokens) {
        credentials = tokens
        expiresAt = Date().addingTimeInterval(max(0, (tokens.expires_in ?? 300) - 30))
    }

    @MainActor private func recover(_ library: Library) throws {
        guard var state = journal, !state.incoming.isEmpty else { return }
        try flush(library)
        try library.applyCloudChanges(state.incoming)
        state.incoming.removeAll()
        try save(state)
    }

    @MainActor private func flush(_ library: Library) throws {
        library.flush()
        guard library.isReady, !library.hasUnsavedChanges else { throw CloudSyncError.localSave }
        guard library.cloudReadComplete else { throw CloudSyncError.localRead }
    }

    @MainActor private func save(_ state: CloudJournal) throws {
        guard let stateURL else { throw CloudSyncError.localSave }
        try JSONEncoder().encode(state).write(to: stateURL, options: [.atomic])
        journal = state
    }
}
