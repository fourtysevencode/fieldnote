import AppKit
import CryptoKit
import Observation
import Security

@Observable final class AppUpdater {
    private(set) var message: String?
    private(set) var busy = false
    @ObservationIgnored private var schedule: Task<Void, Never>?
    @ObservationIgnored private var check: Task<Void, Never>?
    @ObservationIgnored private var offeredVersion: String?

    @MainActor func scheduleChecks(enabled: Bool, install: @escaping @MainActor (PreparedUpdate) async throws -> Void) {
        schedule?.cancel()
        stopCheck()
        message = nil
        guard enabled, !FieldnoteLocation.isTestBuild else { return }
        schedule = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            while !Task.isCancelled {
                self?.checkForUpdate(install: install)
                try? await Task.sleep(for: .seconds(6 * 60 * 60))
            }
        }
    }

    @MainActor func checkForUpdate(manual: Bool = false,
                                   install: @escaping @MainActor (PreparedUpdate) async throws -> Void) {
        guard !busy, !FieldnoteLocation.isTestBuild else { return }
        busy = true
        message = manual ? "Checking for updates…" : nil
        check = Task { [weak self] in
            guard let self else { return }
            defer { self.busy = false }
            do {
                guard let release = try await FieldnoteRelease.latest() else {
                    if manual { message = "Fieldnote is up to date." }
                    return
                }
                try Task.checkCancellation()
                guard manual || offeredVersion != release.version else { return }
                message = "Fieldnote \(release.version) is available."
                while !Task.isCancelled {
                    if NSApp.isActive, NSApp.modalWindow == nil,
                       let window = NSApp.keyWindow, window.attachedSheet == nil, !window.isSheet {
                        offeredVersion = release.version
                        let alert = NSAlert()
                        alert.messageText = "Install Fieldnote \(release.version)?"
                        alert.informativeText = "Fieldnote will download the verified update and restart after saving your notes."
                        alert.addButton(withTitle: "Install and Restart")
                        alert.addButton(withTitle: "Later")
                        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
                        try Task.checkCancellation()
                        message = "Downloading Fieldnote \(release.version)…"
                        let update = try await release.prepare()
                        message = "Update ready. Restarting Fieldnote…"
                        do { try await install(update) }
                        catch {
                            update.discard()
                            throw error
                        }
                        return
                    }
                    try await Task.sleep(for: .seconds(2))
                }
            } catch is CancellationError {
            } catch {
                if manual || offeredVersion != nil { message = error.localizedDescription }
            }
        }
    }

    func stopCheck() {
        check?.cancel()
        check = nil
    }

    func reportRestartFailure(_ message: String) {
        self.message = message
    }
}

private struct FieldnoteRelease: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let name: String
        let size: Int
    }

    let tagName: String
    let assets: [Asset]
    var version: String { String(tagName.dropFirst()) }
    private var archiveName: String { "Fieldnote-macOS-\(version).zip" }

    static func latest() async throws -> Self? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/fourtysevencode/fieldnote/releases/latest")!,
                                 timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        try requireSuccess(response)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let release = try decoder.decode(Self.self, from: data)
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard release.tagName.range(of: #"^v[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
              release.version.compare(current, options: .numeric) == .orderedDescending else { return nil }
        guard release.assets.contains(where: { $0.name == release.archiveName }),
              release.assets.contains(where: { $0.name == release.archiveName + ".sig" && $0.size == 64 }) else {
            throw UpdateError("The latest release has no signed update package.")
        }
        return release
    }

    func prepare() async throws -> PreparedUpdate {
        let target = Bundle.main.bundleURL.standardizedFileURL
        guard PreparedUpdate.isInstallLocation(target) else {
            throw UpdateError("Move Fieldnote to Applications before installing updates.")
        }
        let files = FileManager.default
        let stage = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                  appropriateFor: target, create: true).resolvingSymlinksInPath()
        do {
            let (signature, signatureResponse) = try await URLSession.shared.data(for: request(archiveName + ".sig"))
            try Self.requireSuccess(signatureResponse)
            let (download, downloadResponse) = try await URLSession.shared.download(for: request(archiveName))
            defer { try? files.removeItem(at: download) }
            try Self.requireSuccess(downloadResponse)
            let expectedSize = assets.first { $0.name == archiveName }?.size
            let size = try download.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size == expectedSize, size > 0, size <= 64 * 1024 * 1024, signature.count == 64,
                  let keyURL = Bundle.main.url(forResource: "UpdateSigningKey", withExtension: "txt"),
                  let publicKey = Data(base64Encoded: try String(contentsOf: keyURL, encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines)),
                  Self.verifies(archive: try Data(contentsOf: download, options: .mappedIfSafe),
                                signature: signature, publicKey: publicKey) else {
                throw UpdateError("The update’s signature could not be verified.")
            }
            let extract = Process()
            extract.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            extract.arguments = ["-x", "-k", download.path, stage.path]
            try extract.run()
            extract.waitUntilExit()
            let candidate = stage.appendingPathComponent("Fieldnote.app")
            guard extract.terminationStatus == 0, PreparedUpdate.isValidBundle(candidate, version: version) else {
                throw UpdateError("The update did not contain a valid Fieldnote app.")
            }
            try Task.checkCancellation()
            return PreparedUpdate(candidate: candidate, target: target)
        } catch {
            try? files.removeItem(at: stage)
            throw error
        }
    }

    private func request(_ asset: String) -> URLRequest {
        URLRequest(url: URL(string: "https://github.com/fourtysevencode/fieldnote/releases/download/\(tagName)/\(asset)")!,
                   timeoutInterval: 90)
    }

    private static func requireSuccess(_ response: URLResponse) throws {
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError("Fieldnote couldn’t download update information from GitHub.")
        }
    }

    private static func verifies(archive: Data, signature: Data, publicKey: Data) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: archive)
    }
}

struct PreparedUpdate: Sendable {
    let candidate: URL
    let target: URL

    static func isInstallLocation(_ url: URL) -> Bool {
        let applications = ["/Applications", FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications").path]
        return url.lastPathComponent == "Fieldnote.app" &&
            applications.contains(url.deletingLastPathComponent().path) &&
            url.resolvingSymlinksInPath().path == url.path
    }

    static func isValidBundle(_ url: URL, version: String? = nil) -> Bool {
        guard url.resolvingSymlinksInPath().path == url.path,
              let bundle = Bundle(url: url), bundle.bundleIdentifier == "local.fieldnote.markdown",
              version == nil || bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version else {
            return false
        }
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        return SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess &&
            code.map { SecStaticCodeCheckValidity($0, flags, nil) == errSecSuccess } == true
    }

    func handOff() throws {
        guard let executable = Bundle.main.executableURL else { throw UpdateError("Fieldnote couldn’t restart.") }
        let helper = Process()
        helper.executableURL = executable
        helper.arguments = ["--finish-update", String(ProcessInfo.processInfo.processIdentifier), candidate.path, target.path]
        try helper.run()
    }

    func discard() {
        try? FileManager.default.removeItem(at: candidate.deletingLastPathComponent())
    }

    static func finish(arguments: [String]) -> Never {
        guard arguments.count == 3, let parent = Int32(arguments[0]), parent > 1 else { exit(1) }
        let candidate = URL(fileURLWithPath: arguments[1])
        let target = URL(fileURLWithPath: arguments[2])
        let stage = candidate.deletingLastPathComponent()
        guard isInstallLocation(target), candidate.lastPathComponent == "Fieldnote.app",
              target.path == Bundle.main.bundleURL.standardizedFileURL.path,
              stage.pathComponents.contains("TemporaryItems"), stage.lastPathComponent.hasPrefix("NSIRD_"),
              isValidBundle(candidate) else { exit(1) }
        for _ in 0..<150 {
            if kill(parent, 0) != 0, errno == ESRCH { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard kill(parent, 0) != 0, errno == ESRCH else { exit(1) }

        func swap() -> Bool {
            renameatx_np(AT_FDCWD, candidate.path, AT_FDCWD, target.path, UInt32(RENAME_SWAP)) == 0
        }
        func openApp() -> Bool {
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = [target.path]
            do { try open.run(); open.waitUntilExit(); return open.terminationStatus == 0 }
            catch { return false }
        }

        if swap() {
            if openApp() {
                try? FileManager.default.removeItem(at: stage)
                exit(0)
            }
            if swap() { _ = openApp() }
        } else {
            _ = openApp()
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Fieldnote couldn’t install the update"
        alert.informativeText = "You can download the latest release and replace Fieldnote in Applications."
        alert.runModal()
        exit(1)
    }
}

struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
