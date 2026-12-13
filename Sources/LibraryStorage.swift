import Darwin
import Foundation

enum FieldnoteLocation {
    static let isTestBuild = Bundle.main.bundleIdentifier == "local.fieldnote.markdown.test"

    static let library: URL = {
        if isTestBuild {
            return testDirectory("FIELDNOTE_LIBRARY_PATH") ??
                FileManager.default.temporaryDirectory.appendingPathComponent("Fieldnote-Test-\(getpid())", isDirectory: true)
        }
        return applicationDirectory(.documentDirectory)
    }()

    static let legacyLibrary: URL? = isTestBuild
        ? testDirectory("FIELDNOTE_LEGACY_LIBRARY_PATH")
        : applicationDirectory(.applicationSupportDirectory)

    static let mcpTestInstance: String? = isTestBuild
        ? (ProcessInfo.processInfo.environment["FIELDNOTE_MCP_INSTANCE"] ?? "test")
        : nil

    private static func applicationDirectory(_ location: FileManager.SearchPathDirectory) -> URL {
        FileManager.default.urls(for: location, in: .userDomainMask)[0]
            .appendingPathComponent("Fieldnote", isDirectory: true)
    }

    private static func testDirectory(_ key: String) -> URL? {
        guard let path = ProcessInfo.processInfo.environment[key], path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}

final class LibraryLock: Sendable {
    private let descriptor: Int32

    init(root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = root.appendingPathComponent(".fieldnote.lock").path
        let opened = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard opened >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(opened, LOCK_EX | LOCK_NB) == 0 else {
            let reason = POSIXErrorCode(rawValue: errno) ?? .EIO
            close(opened)
            if reason == .EWOULDBLOCK { throw BusyLibrary() }
            throw POSIXError(reason)
        }
        descriptor = opened
    }

    deinit { close(descriptor) }

    private struct BusyLibrary: LocalizedError {
        var errorDescription: String? {
            "This library is open in another copy of Fieldnote. Quit that copy and try again."
        }
    }
}

struct LibrarySettings: Codable, Equatable, Sendable {
    var theme: String?
    var blackAccent: String?
    var fontSize: Int?
    var sort: String?
    var mode: String?
    var lastNote: UUID?
    var windowFrame: String?
    var mcpEnabled: Bool?
    var automaticallyChecksForUpdates: Bool?
    var lastLaunchedVersion: String?
    var channelColors: [UUID: ChannelColor]?
    var journalServerID: UUID?
    var journalProjects: [JournalProject]?
}

struct LibraryStarterRecords: Codable, Sendable {
    let folders: [Folder]
    let notes: [NoteRecord]
}

struct LibrarySnapshot: Sendable {
    var folders: [Folder]
    var notes: [(record: NoteRecord, excerpt: String)]
    var settings: LibrarySettings?
    var warning: String?
    var contentReadFailed = false
    var starter: LibraryStarterRecords?
}

enum LibraryStorage {
    static let foldersFilename = "Folders.json"
    static let settingsFilename = "Settings.json"
    private static let starterFilename = ".starter-library.json"
    private static let migrationMarker = ".migrated-from-application-support"

    static func startupSettings(root: URL, legacy: URL?) throws -> LibrarySettings? {
        if let current = try readSettings(in: root) { return current }
        guard let legacy, !FileManager.default.fileExists(atPath: root.appendingPathComponent(migrationMarker).path) else {
            return nil
        }
        return try readSettings(in: legacy)
    }

    private static func readSettings(in library: URL) throws -> LibrarySettings? {
        let file = library.appendingPathComponent(settingsFilename)
        do { return try JSONDecoder().decode(LibrarySettings.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    static func load(root: URL, legacy: URL?) throws -> LibrarySnapshot {
        if let legacy { try migrate(from: legacy, to: root) }
        let files = FileManager.default
        let notesDirectory = root.appendingPathComponent("Notes", isDirectory: true)
        try files.createDirectory(at: notesDirectory, withIntermediateDirectories: true)
        let entries = try noteFiles(in: notesDirectory)
        let serversFile = root.appendingPathComponent(foldersFilename)
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var snapshot = LibrarySnapshot(folders: [], notes: [])

        if files.fileExists(atPath: serversFile.path) {
            do { snapshot.folders = try decoder.decode([Folder].self, from: Data(contentsOf: serversFile)) }
            catch {
                snapshot.warning = "Servers could not be loaded. \(error.localizedDescription)"
                snapshot.contentReadFailed = true
            }
        } else if entries.isEmpty {
            let starter = StarterLibrary.make()
            for record in starter.records {
                let url = notesDirectory.appendingPathComponent(record.id.uuidString + ".json")
                try encoder.encode(record).write(to: url, options: [.atomic])
            }
            try encoder.encode(starter.folders).write(to: serversFile, options: [.atomic])
            let original = LibraryStarterRecords(folders: starter.folders, notes: starter.records)
            if let data = try? encoder.encode(original) {
                try? data.write(to: root.appendingPathComponent(starterFilename), options: [.atomic])
            }
            snapshot.folders = starter.folders
            snapshot.notes = starter.records.map { ($0, Note.snippet($0.body)) }
        }

        for entry in entries {
            do {
                let record = try decoder.decode(NoteRecord.self, from: Data(contentsOf: entry))
                snapshot.notes.append((record, Note.snippet(record.body)))
            } catch {
                snapshot.warning = "A note could not be read. Its original file is still in the library."
                snapshot.contentReadFailed = true
            }
        }
        let starterURL = root.appendingPathComponent(starterFilename)
        if let original = try? Data(contentsOf: starterURL) {
            snapshot.starter = try? decoder.decode(LibraryStarterRecords.self, from: original)
        }
        do { snapshot.settings = try readSettings(in: root) }
        catch { snapshot.warning = snapshot.warning ?? "Settings could not be read. Default settings will be used." }
        return snapshot
    }

    static func migrate(from legacy: URL, to root: URL) throws {
        let files = FileManager.default
        let marker = root.appendingPathComponent(migrationMarker)
        guard legacy.standardizedFileURL != root.standardizedFileURL,
              files.fileExists(atPath: legacy.path), !files.fileExists(atPath: marker.path) else { return }

        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let oldNotes = legacy.appendingPathComponent("Notes", isDirectory: true)
        let newNotes = root.appendingPathComponent("Notes", isDirectory: true)
        let oldServers = legacy.appendingPathComponent(foldersFilename)
        let newServers = root.appendingPathComponent(foldersFilename)

        if files.fileExists(atPath: oldServers.path) {
            if files.fileExists(atPath: newServers.path) {
                let decoder = JSONDecoder()
                let previous = try decoder.decode([Folder].self, from: Data(contentsOf: oldServers))
                var current = try decoder.decode([Folder].self, from: Data(contentsOf: newServers))
                let currentIDs = Set(current.map(\.id))
                var names = Set(current.map { Note.normalized($0.name) })
                for var imported in previous where !currentIDs.contains(imported.id) {
                    let name = imported.name
                    var suffix = 2
                    while !names.insert(Note.normalized(imported.name)).inserted {
                        imported.name = "\(name) (\(suffix))"
                        suffix += 1
                    }
                    current.append(imported)
                }
                try JSONEncoder().encode(current).write(to: newServers, options: [.atomic])
            } else {
                try copyIfMissing(from: oldServers, to: newServers)
            }
        }

        if files.fileExists(atPath: oldNotes.path) {
            try files.createDirectory(at: newNotes, withIntermediateDirectories: true)
            for source in try noteFiles(in: oldNotes) {
                let destination = newNotes.appendingPathComponent(source.lastPathComponent)
                try copyIfMissing(from: source, to: destination)
            }
        }
        try copyIfMissing(from: legacy.appendingPathComponent(settingsFilename), to: root.appendingPathComponent(settingsFilename))
        try Data().write(to: marker, options: [.atomic])
    }

    private static func noteFiles(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                    options: [.skipsHiddenFiles])
            .filter { $0.pathExtension == "json" }
    }

    private static func copyIfMissing(from source: URL, to destination: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: source.path), !files.fileExists(atPath: destination.path) else { return }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".migration-" + UUID().uuidString)
        defer { try? files.removeItem(at: temporary) }
        try files.copyItem(at: source, to: temporary)
        do { try files.moveItem(at: temporary, to: destination) }
        catch let error as CocoaError where error.code == .fileWriteFileExists { return }
    }
}
