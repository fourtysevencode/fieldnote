import Foundation

@main struct CloudSessionHarness {
    @MainActor static func main() async throws {
        let arguments = CommandLine.arguments
        let root = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let account = CloudAccount(id: "synthetic-account", label: "Calendar fixture")
        let configuration = try CloudConfiguration(origin: "https://127.0.0.1:1", clientID: "fixture")
        let token = "synthetic-refresh-token"

        switch arguments[2] {
        case "save":
            let session = CloudSession(id: UUID(), account: account, configuration: configuration)
            try await CloudKeychain.store(token, for: session, library: root)
            try CloudSessionState(session: session).save(library: root)
            let metadata = try String(contentsOf: root.appendingPathComponent(".cloud-session.json"), encoding: .utf8)
            precondition(!metadata.contains(token))
        case "restore":
            let saved = try CloudSessionState.read(library: root)
            guard let session = saved?.session else { throw CloudSyncError.authorization }
            let loaded = try await CloudKeychain.read(session, library: root)
            precondition(loaded == token)
            try await CloudKeychain.store(token + "-rotated", for: session, library: root)
            let sync = await restore(root: root)
            precondition(sync.account == account)
            precondition(sync.linkedConfiguration == nil)
            precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent(CloudJournal.filename).path))
        case "signout":
            let saved = try CloudSessionState.read(library: root)
            guard let session = saved?.session else { throw CloudSyncError.authorization }
            let loaded = try await CloudKeychain.read(session, library: root)
            precondition(loaded == token + "-rotated")
            let library = Library(root: root)
            let sync = await restore(root: root, library: library)
            precondition(sync.account == account)
            await sync.signOut(library: library)
            precondition(sync.account == nil)
            let deleted = try await CloudKeychain.read(session, library: root)
            precondition(deleted == nil)
            let marker = try CloudSessionState.read(library: root)
            precondition(marker != nil && marker?.session == nil)
        case "signed-out":
            let sync = await restore(root: root)
            precondition(sync.account == nil)
            print("Passed process restart, Calendar-only sign-in, token rotation, and persistent sign-out.")
        default:
            throw CocoaError(.featureUnsupported)
        }
    }

    @MainActor private static func restore(root: URL, library: Library? = nil) async -> CloudSync {
        let library = library ?? Library(root: root)
        let sync = CloudSync()
        sync.load(library: library)
        while sync.restoringSession { try? await Task.sleep(for: .milliseconds(15)) }
        return sync
    }
}
