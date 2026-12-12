import AppKit
import AuthenticationServices
import CryptoKit
import Foundation
import Security

struct CloudConfiguration: Codable, Equatable {
    let origin: URL
    let clientID: String

    static let callback = URL(string: "fieldnote:/oauth/callback")!

    init(origin: String, clientID: String) throws {
        var parts = URLComponents(string: origin.trimmingCharacters(in: .whitespacesAndNewlines))
        let clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard parts?.scheme?.lowercased() == "https", let host = parts?.host, !host.isEmpty,
              parts?.path == "" || parts?.path == "/", parts?.query == nil, parts?.fragment == nil,
              parts?.user == nil, parts?.password == nil, !clientID.isEmpty, clientID.count <= 512 else {
            throw CloudSyncError.configuration
        }
        parts?.host = host.lowercased()
        parts?.scheme = "https"
        parts?.path = ""
        guard let url = parts?.url else { throw CloudSyncError.configuration }
        self.origin = url
        self.clientID = clientID
    }

    var resource: URL { endpoint("api/v1") }

    func endpoint(_ path: String) -> URL {
        path.split(separator: "/").reduce(origin) { $0.appendingPathComponent(String($1)) }
    }
}

struct CloudAccount: Codable, Equatable {
    let id: String
    let label: String
}

struct CloudTokens: Decodable {
    let access_token: String
    let refresh_token: String?
    let expires_in: TimeInterval?
}

private final class CloudHTTPSDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum CloudHTTP {
    struct Failure: Decodable {
        let error: String?
        let message: String?
        let error_description: String?
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 45
        return URLSession(configuration: configuration, delegate: CloudHTTPSDelegate(), delegateQueue: nil)
    }()

    static func send(_ request: URLRequest, oauth: Bool = false) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw CloudSyncError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else {
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            if response.statusCode == 401 || (oauth && failure?.error == "invalid_grant") {
                throw CloudSyncError.authorization
            }
            throw CloudSyncError.remote(response.statusCode, failure?.message ?? failure?.error_description)
        }
        return data
    }

    static func api<Response: Decodable>(_ url: URL, token: String, body: Data? = nil) async throws -> Response {
        var request = URLRequest(url: url)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data = try await send(request)
        do { return try JSONDecoder().decode(Response.self, from: data) }
        catch { throw CloudSyncError.invalidResponse }
    }
}

@MainActor
final class CloudWebAuthentication: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func signIn(_ configuration: CloudConfiguration) async throws -> CloudTokens {
        let verifier = try Self.random()
        let state = try Self.random()
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let callback = CloudConfiguration.callback
        var parts = URLComponents(url: configuration.endpoint("authorize"), resolvingAgainstBaseURL: false)
        parts?.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: configuration.clientID),
            URLQueryItem(name: "redirect_uri", value: callback.absoluteString),
            URLQueryItem(name: "scope", value: "sync"),
            URLQueryItem(name: "resource", value: configuration.resource.absoluteString),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        guard let url = parts?.url else { throw CloudSyncError.configuration }

        let returnedURL = try await open(url, callbackScheme: callback.scheme)
        try Task.checkCancellation()
        guard let redirect = URLComponents(url: returnedURL, resolvingAgainstBaseURL: false),
              redirect.scheme == callback.scheme, redirect.host == callback.host,
              redirect.path == callback.path, redirect.fragment == nil,
              let items = redirect.queryItems,
              items.filter({ $0.name == "state" }).map(\.value) == [state],
              items.filter({ $0.name == "code" }).count == 1,
              let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw CloudSyncError.authorization
        }
        return try await Self.token(configuration, values: [
            "grant_type": "authorization_code", "code": code, "code_verifier": verifier,
            "redirect_uri": callback.absoluteString
        ])
    }

    func open(_ url: URL, callbackScheme: String?) async throws -> URL {
        defer { session = nil }
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { returnedURL, error in
                if let returnedURL { continuation.resume(returning: returnedURL) }
                else { continuation.resume(throwing: error ?? CloudSyncError.authorization) }
            }
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { continuation.resume(throwing: CloudSyncError.authorization) }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.mainWindow ?? ASPresentationAnchor()
    }

    static func refresh(_ refreshToken: String, configuration: CloudConfiguration) async throws -> CloudTokens {
        try await token(configuration, values: ["grant_type": "refresh_token", "refresh_token": refreshToken])
    }

    static func revoke(_ refreshToken: String, configuration: CloudConfiguration) async throws {
        let request = tokenRequest(configuration, values: ["token": refreshToken, "token_type_hint": "refresh_token"])
        _ = try await CloudHTTP.send(request, oauth: true)
    }

    private static func token(_ configuration: CloudConfiguration, values: [String: String]) async throws -> CloudTokens {
        let data = try await CloudHTTP.send(tokenRequest(configuration, values: values), oauth: true)
        do { return try JSONDecoder().decode(CloudTokens.self, from: data) }
        catch { throw CloudSyncError.invalidResponse }
    }

    private static func tokenRequest(_ configuration: CloudConfiguration, values: [String: String]) -> URLRequest {
        var request = URLRequest(url: configuration.endpoint("oauth/token"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var params = values
        params["client_id"] = configuration.clientID
        params["resource"] = configuration.resource.absoluteString
        var form = URLComponents()
        form.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = form.percentEncodedQuery.map { Data($0.replacingOccurrences(of: "+", with: "%2B").utf8) }
        return request
    }

    static func random() throws -> String {
        var data = Data(count: 32)
        let status = data.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
        }
        guard status == errSecSuccess else { throw CloudSyncError.authorization }
        return base64URL(data)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

enum CloudKeychain {
    static func read(account: CloudAccount, configuration: CloudConfiguration, library: URL) throws -> String? {
        var query = lookup(account: account, configuration: configuration, library: library)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let token = String(data: data, encoding: .utf8), !token.isEmpty else {
            throw CloudSyncError.authorization
        }
        return token
    }

    static func store(_ token: String, account: CloudAccount, configuration: CloudConfiguration, library: URL) throws {
        var query = lookup(account: account, configuration: configuration, library: library)
        let data = Data(token.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            query[kSecValueData as String] = data
            guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw CloudSyncError.authorization }
        } else if status != errSecSuccess {
            throw CloudSyncError.authorization
        }
    }

    static func remove(account: CloudAccount, configuration: CloudConfiguration, library: URL) throws {
        let query = lookup(account: account, configuration: configuration, library: library)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CloudSyncError.authorization }
    }

    private static func lookup(account: CloudAccount, configuration: CloudConfiguration, library: URL) -> [String: Any] {
        let service = (Bundle.main.bundleIdentifier ?? "local.fieldnote.markdown") + ".cloud"
        let key = "\(configuration.origin.absoluteString)|\(configuration.clientID)|\(account.id)|\(library.path)"
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                kSecAttrAccount as String: key]
    }
}
