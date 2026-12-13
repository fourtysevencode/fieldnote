import Foundation
import Security

struct CloudSession: Codable, Sendable {
    let id: UUID
    let account: CloudAccount
    let configuration: CloudConfiguration
}

struct CloudSessionState: Codable {
    // An existing file with no session records an explicit sign-out.
    let session: CloudSession?

    static func read(library: URL) throws -> Self? {
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url(library)))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    func save(library: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.url(library), options: .atomic)
    }

    private static func url(_ library: URL) -> URL {
        library.appendingPathComponent(".cloud-session.json")
    }
}

enum CloudKeychain {
    private static let queue = DispatchQueue(label: "fieldnote.cloud.keychain")

    static func read(_ session: CloudSession, library: URL) async throws -> String? {
        try await quiet { try readItem(query(session, library: library)) }
    }

    static func store(_ token: String, for session: CloudSession, library: URL) async throws {
        try await quiet {
            var attributes = query(session, library: library)
            let data = Data(token.utf8)
            let status = SecItemUpdate(attributes as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if status == errSecItemNotFound {
                attributes[kSecValueData as String] = data
                try check(SecItemAdd(attributes as CFDictionary, nil))
            } else {
                try check(status)
            }
        }
    }

    static func remove(_ session: CloudSession, library: URL) async throws {
        try await quiet {
            let status = SecItemDelete(query(session, library: library) as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
        }
    }

    static func readLegacy(account: CloudAccount, configuration: CloudConfiguration, library: URL) async throws -> String? {
        try await quiet {
            let key = "\(configuration.origin.absoluteString)|\(configuration.clientID)|\(account.id)|\(library.path)"
            return try readItem(query(service: ".cloud", account: key))
        }
    }

    private static func readItem(_ attributes: [String: Any]) throws -> String? {
        var request = attributes
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data, let token = String(data: data, encoding: .utf8), !token.isEmpty else {
            throw CloudSyncError.authorization
        }
        return token
    }

    private static func query(_ session: CloudSession, library: URL) -> [String: Any] {
        let key = "\(session.id.uuidString)|\(session.configuration.origin.absoluteString)|\(session.configuration.clientID)|\(session.account.id)|\(library.path)"
        return query(service: ".cloud.session", account: key)
    }

    private static func query(service: String, account: String) -> [String: Any] {
        let bundle = Bundle.main.bundleIdentifier ?? "local.fieldnote.markdown"
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: bundle + service,
                kSecAttrAccount as String: account]
    }

    private static func quiet<Value: Sendable>(_ operation: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                // Login-keychain access uses legacy ACLs. Suppress interaction for the
                // whole operation, including when a different build created the item.
                var previous = DarwinBoolean(false)
                do {
                    try check(SecKeychainGetUserInteractionAllowed(&previous))
                    try check(SecKeychainSetUserInteractionAllowed(false))
                    let result = Result(catching: operation)
                    SecKeychainSetUserInteractionAllowed(previous.boolValue)
                    continuation.resume(with: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func check(_ status: OSStatus) throws {
        if status != errSecSuccess {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}
