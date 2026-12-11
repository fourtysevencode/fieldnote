import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit

enum MediaAttachment {
    static let scheme = "fieldnote-attachment"
    static let pickerTypes: [UTType] = [.image, .audio, .movie, .video]

    private static let images = [
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg",
        "gif": "image/gif", "webp": "image/webp", "tiff": "image/tiff", "bmp": "image/bmp",
    ]
    private static let playable: Set<String> = [
        "mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "ogg", "opus",
        "mov", "mp4", "m4v", "webm", "avi", "mkv", "mpeg", "mpg",
    ]
    private static let imageLimit = 24 * 1024 * 1024

    struct Imported: Sendable {
        let file: URL
        let markdown: String
    }

    static func importFile(_ source: URL, root: URL) throws -> Imported {
        let accessed = source.startAccessingSecurityScopedResource()
        defer { if accessed { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        let suffix = source.pathExtension.lowercased()
        let inlineImage = images[suffix] != nil
        guard values.isRegularFile == true, values.isSymbolicLink == false, inlineImage || playable.contains(suffix) else {
            throw Failure.unsupported
        }
        if inlineImage {
            guard let size = values.fileSize, size > 0, size <= imageLimit,
                  let sourceImage = CGImageSourceCreateWithURL(source as CFURL, nil),
                  let type = CGImageSourceGetType(sourceImage),
                  UTType(type as String)?.preferredMIMEType == images[suffix] else {
                throw Failure.invalidImage
            }
        }

        let directory = try attachmentDirectory(root: root, create: true)
        let filename = "\(UUID().uuidString.lowercased()).\(suffix)"
        let destination = directory.appendingPathComponent(filename)
        try FileManager.default.copyItem(at: source, to: destination)

        let name = source.deletingPathExtension().lastPathComponent
            .split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(120)
        let label = (name.isEmpty ? "Attachment" : String(name))
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        let url = "\(scheme)://asset/\(filename)"
        return Imported(file: destination, markdown: "\(inlineImage ? "!" : "")[\(label)](\(url))")
    }

    static func resolve(_ url: URL, root: URL) throws -> URL {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let filename = url.lastPathComponent
        let leaf = filename.split(separator: ".", omittingEmptySubsequences: false)
        guard components?.scheme == scheme, components?.host == "asset", components?.user == nil,
              components?.password == nil, components?.port == nil, components?.query == nil, components?.fragment == nil,
              url.pathComponents.count == 2, leaf.count == 2, UUID(uuidString: String(leaf[0])) != nil,
              images[String(leaf[1])] != nil || playable.contains(String(leaf[1])) else {
            throw Failure.unavailable
        }

        let directory = try attachmentDirectory(root: root, create: false)
        let file = directory.appendingPathComponent(filename)
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false else { throw Failure.unavailable }
        return file
    }

    static func imageData(_ url: URL, root: URL) throws -> (Data, String) {
        let file = try resolve(url, root: root)
        guard let mime = images[file.pathExtension],
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= imageLimit else { throw Failure.invalidImage }
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        guard bytes.count <= imageLimit, let image = CGImageSourceCreateWithData(bytes as CFData, nil),
              let type = CGImageSourceGetType(image), UTType(type as String)?.preferredMIMEType == mime else {
            throw Failure.invalidImage
        }
        return (bytes, mime)
    }

    private static func attachmentDirectory(root: URL, create: Bool) throws -> URL {
        let directory = root.appendingPathComponent("Attachments", isDirectory: true)
        if create { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink == false else { throw Failure.unavailable }
        return directory
    }

    private enum Failure: LocalizedError {
        case invalidImage, unsupported, unavailable

        var errorDescription: String? {
            switch self {
            case .invalidImage: "Choose a valid raster image no larger than 24 MB."
            case .unsupported: "Choose a supported raster image, audio file, or video file."
            case .unavailable: "This attachment isn’t available in the current Fieldnote library."
            }
        }
    }
}

@MainActor final class AttachmentImageHandler: NSObject, WKURLSchemeHandler {
    private let root: URL
    private var loads: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(root: URL) {
        self.root = root
    }

    func webView(_ webView: WKWebView, start schemeTask: any WKURLSchemeTask) {
        guard let url = schemeTask.request.url else {
            schemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let id = ObjectIdentifier(schemeTask)
        let root = root
        loads[id] = Task { [weak self] in
            let result = await Task.detached {
                Result { try MediaAttachment.imageData(url, root: root) }
            }.value
            guard !Task.isCancelled, let self else { return }
            loads.removeValue(forKey: id)
            switch result {
            case .success(let (bytes, mime)):
                schemeTask.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: bytes.count,
                                                  textEncodingName: nil))
                schemeTask.didReceive(bytes)
                schemeTask.didFinish()
            case .failure(let error):
                schemeTask.didFailWithError(error)
            }
        }
    }

    func webView(_ webView: WKWebView, stop schemeTask: any WKURLSchemeTask) {
        loads.removeValue(forKey: ObjectIdentifier(schemeTask))?.cancel()
    }

    func cancelLoads() {
        for load in loads.values { load.cancel() }
        loads.removeAll()
    }
}

@MainActor extension Workspace {
    func attachMediaPanel() {
        guard let note = selected, canEdit, let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.title = "Attach Media"
        panel.allowedContentTypes = MediaAttachment.pickerTypes
        panel.canChooseDirectories = false
        panel.resolvesAliases = false
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let source = panel.url, let self else { return }
            let root = library.root
            Task {
                do {
                    let attachment = try await Task.detached(priority: .utility) {
                        try MediaAttachment.importFile(source, root: root)
                    }.value
                    guard !note.trashed, self.library.notes.contains(where: { $0.id == note.id }) else {
                        try? FileManager.default.removeItem(at: attachment.file)
                        return
                    }
                    self.library.change(note, immediate: true) { record in
                        if !record.body.isEmpty && !record.body.hasSuffix("\n\n") {
                            record.body += record.body.hasSuffix("\n") ? "\n" : "\n\n"
                        }
                        record.body += attachment.markdown + "\n"
                    }
                    self.flash("Media attached to \(note.channelTitle)")
                } catch {
                    self.library.error = "Attachment failed. \(error.localizedDescription)"
                }
            }
        }
    }

    func openAttachment(_ url: URL) {
        do {
            let file = try MediaAttachment.resolve(url, root: library.root)
            if !NSWorkspace.shared.open(file) { flash("No app could open this attachment") }
        } catch {
            flash("Attachment unavailable on this Mac")
        }
    }
}
