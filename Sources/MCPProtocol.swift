import CoreFoundation
import CryptoKit
import Foundation

enum FieldnoteMCP {
    private typealias Object = [String: Any]
    static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let resourcePrefix = "fieldnote://channels/"
    private static let markdownLimit = 768 * 1024
    private static let pageLimit = 100
    private static let readLimit = 16_000

    enum Access {
        case local
        case online(MCPOnlineAccess)

        var isReadOnly: Bool {
            if case .online(.readOnly) = self { return true }
            return false
        }

        func allows(_ note: Note) -> Bool {
            guard note.journalDay == nil || note.journalMCP == true else { return false }
            return switch self {
            case .local, .online(.full): true
            case .online(.readOnly(let channels)): !note.trashed && channels.contains(note.id)
            }
        }
    }

    static func reply(to data: Data, workspace: Workspace, access: Access = .local) -> Data? {
        let message: Any
        do { message = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) }
        catch { return errorReply(id: NSNull(), code: -32700, message: "Parse error") }

        guard let request = message as? Object, request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else {
            return errorReply(id: NSNull(), code: -32600, message: "Invalid request")
        }
        // Fieldnote does not initiate requests. Client notifications have no response.
        guard let id = request["id"] else { return nil }
        guard isRequestID(id) else { return errorReply(id: NSNull(), code: -32600, message: "Invalid request ID") }
        let rawParameters = request["params"] ?? Object()
        guard let parameters = rawParameters as? Object else {
            return errorReply(id: id, code: -32602, message: "Expected named parameters")
        }
        do {
            let result = try handle(method, parameters: parameters, workspace: workspace, access: access)
            return encode(["jsonrpc": "2.0", "id": id, "result": result])
                ?? errorReply(id: id, code: -32603, message: "Could not encode the response")
        } catch let error as ProtocolError {
            return errorReply(id: id, code: error.code, message: error.message)
        } catch {
            return errorReply(id: id, code: -32603, message: "Internal error")
        }
    }

    private static func handle(_ method: String, parameters: Object, workspace: Workspace, access: Access) throws -> Object {
        switch method {
        case "initialize":
            guard let version = parameters["protocolVersion"] as? String else {
                throw ProtocolError(-32602, "Expected a protocolVersion")
            }
            return [
                "protocolVersion": versions.contains(version) ? version : versions[0],
                "capabilities": ["tools": Object(), "resources": Object()],
                "serverInfo": ["name": "fieldnote", "title": "Fieldnote",
                               "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2"],
                "instructions": access.isReadOnly
                    ? "Fieldnote Online provides read-only access to the channels shared by the library owner."
                    : "Fieldnote channels are Markdown documents. Read a channel to get its revision before editing. A server groups related channels."
            ]
        case "ping":
            return [:]
        case "tools/list":
            return ["tools": Tool.allCases.filter { !access.isReadOnly || $0.availableReadOnly }.map(\.declaration)]
        case "tools/call":
            guard let name = parameters["name"] as? String, let tool = Tool(rawValue: name) else {
                throw ProtocolError(-32602, "Unknown Fieldnote tool")
            }
            let rawArguments = parameters["arguments"] ?? Object()
            guard let values = rawArguments as? Object else {
                throw ProtocolError(-32602, "Expected an arguments object")
            }
            do {
                try ensureLibrary(workspace.library)
                guard !access.isReadOnly || tool.availableReadOnly else {
                    throw ToolProblem("This tool requires Full Access or Local MCP.")
                }
                let arguments = try Arguments(values, tool: tool)
                return toolResult(try call(tool, arguments: arguments, workspace: workspace, access: access))
            } catch let problem as ToolProblem {
                return ["isError": true, "content": [["type": "text", "text": problem.message]]]
            }
        case "resources/list":
            try ensureResourceLibrary(workspace.library)
            return try listResources(parameters, library: workspace.library, access: access)
        case "resources/templates/list":
            return ["resourceTemplates": []]
        case "resources/read":
            try ensureResourceLibrary(workspace.library)
            return try readResource(parameters, library: workspace.library, access: access)
        default:
            throw ProtocolError(-32601, "Method not found")
        }
    }

    private static func call(_ tool: Tool, arguments: Arguments, workspace: Workspace, access: Access) throws -> Object {
        let library = workspace.library
        switch tool {
        case .listChannels, .searchChannels:
            return try listChannels(arguments, library: library, access: access)
        case .readChannel:
            let note = try findChannel(arguments, library: library, access: access)
            return try readChannel(note, arguments: arguments)
        case .createChannel:
            let title = try channelTitle(arguments.requiredString("title", maxBytes: 1024))
            let body = try arguments.string("markdown", maxBytes: markdownLimit) ?? ""
            let server = try serverID(arguments, library: library)
            let tags = try channelTags(arguments, library: library) ?? []
            let pinned = try arguments.boolean("pinned")
            try checkBeforeWrite(library)
            let day = try journalDate(arguments)
            if day != nil {
                guard let server, library.folder(server)?.journalMCPCreation == true else {
                    throw ToolProblem("Choose a Journal server with MCP creation enabled.")
                }
            }
            let note = library.create(title: title, body: body, folder: server, tags: tags, pinned: pinned,
                                      journalDay: day, journalZone: day == nil ? nil : TimeZone.current.identifier,
                                      journalMCP: day == nil ? nil : true)
            try checkAfterWrite(library, changeID: identifier(note.id))
            return ["channel": channelState(note)]
        case .updateChannel:
            let note = try findChannel(arguments, library: library, access: access)
            guard !note.trashed else { throw ToolProblem("Restore this channel from Trash before editing it.") }
            try verifyRevision(arguments, actual: revision(note))
            return try editChannel(note, arguments: arguments, workspace: workspace)
        case .trashChannel, .restoreChannel:
            let note = try findChannel(arguments, library: library, access: access)
            try verifyRevision(arguments, actual: revision(note))
            return try setTrash(tool == .trashChannel, note: note, workspace: workspace)
        case .listServers:
            return ["servers": library.folders.map(serverState),
                    "available_icons": Folder.icons.map { ["symbol": $0.0, "name": $0.1] }]
        case .deleteServer:
            let id = try arguments.requiredUUID("server_id")
            guard let server = library.folder(id) else { throw ToolProblem("Server does not exist.") }
            try verifyRevision(arguments, actual: revision(server))
            guard !library.notes.contains(where: { $0.folderID == id }) else {
                throw ToolProblem("Move the server’s channels, including any in Trash, before deleting it.")
            }
            try checkBeforeWrite(library)
            library.removeFolder(id)
            guard library.folder(id) == nil else { throw ToolProblem("The server could not be deleted.") }
            try checkAfterWrite(library, changeID: identifier(id))
            return ["server_id": identifier(id), "deleted": true]
        case .createServer, .updateServer:
            var server: Folder?
            if tool == .updateServer {
                let id = try arguments.requiredUUID("server_id")
                guard let existing = library.folder(id) else { throw ToolProblem("Server does not exist.") }
                try verifyRevision(arguments, actual: revision(existing))
                server = existing
            }
            let name = try arguments.string("name", maxBytes: 1024)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let name = name ?? server?.name, !name.isEmpty, !name.contains(where: \.isNewline) else {
                throw ToolProblem("Provide a server name on one line.")
            }
            let icon = try arguments.string("icon", maxBytes: 64) ?? server?.symbol ?? "folder.fill"
            guard Folder.icons.contains(where: { $0.0 == icon }) else {
                throw ToolProblem("Choose an icon from available_icons in fieldnote_list_servers.")
            }
            try checkBeforeWrite(library)
            guard let saved = library.saveFolder(named: name, existing: server?.id, icon: icon) else {
                throw ToolProblem("A server with that name already exists.")
            }
            try checkAfterWrite(library, changeID: identifier(saved.id))
            return ["server": serverState(saved)]
        }
    }

    private static func journalDate(_ arguments: Arguments) throws -> String? {
        guard let value = try arguments.string("journal_date", maxBytes: 10) else { return nil }
        guard JournalDay.date(value) != nil else {
            throw ToolProblem("Use a valid journal_date in YYYY-MM-DD format.")
        }
        return value
    }

    private static func listChannels(_ arguments: Arguments, library: Library, access: Access) throws -> Object {
        let query = try arguments.string("query", maxBytes: 1024) ?? ""
        let terms = Note.normalized(query).split(whereSeparator: \.isWhitespace)
            .map(String.init).filter { $0 != "#" }
        let server: UUID?
        if access.isReadOnly {
            if let value = try arguments.string("server_id", maxBytes: 36), !value.isEmpty {
                server = try arguments.requiredUUID("server_id")
            } else {
                server = nil
            }
        } else {
            server = try serverID(arguments, library: library)
        }
        let includeTrash = try arguments.boolean("include_trashed")
        let offset = try arguments.integer("offset", default: 0, range: 0...Int.max)
        let limit = try arguments.integer("limit", default: 30, range: 1...pageLimit)
        let day = try journalDate(arguments)
        let matches = orderedNotes(library.notes.filter { note in
            (day == nil || note.journalDay == day) &&
            access.allows(note) && (includeTrash || !note.trashed) &&
                (!arguments.has("server_id") || note.folderID == server) &&
                note.matches(terms)
        })
        return [
            "channels": matches.dropFirst(offset).prefix(limit).map { note in
                channelSummary(note, excerpt: terms.isEmpty ? note.summary : note.searchSnippet(terms))
            },
            "next_offset": nextOffset(offset, limit: limit, total: matches.count).map { $0 as Any } ?? NSNull()
        ]
    }

    private static func readChannel(_ note: Note, arguments: Arguments) throws -> Object {
        let start = try arguments.integer("start", default: 0, range: 0...Int.max)
        let count = try arguments.integer("count", default: readLimit, range: 1...readLimit)
        let markdown = note.body
        guard let first = markdown.index(markdown.startIndex, offsetBy: start, limitedBy: markdown.endIndex) else {
            throw ToolProblem("start is beyond the end of this channel.")
        }
        let chunks = markdown[first...].prefix(count)
        // Page by grapheme cluster and bound the encoded answer for unusually large Unicode clusters.
        var body = String()
        var bytes = 0
        var consumed = 0
        for character in chunks {
            let encoded = String(character)
            let size = encoded.utf8.count
            guard size <= markdownLimit else {
                throw ToolProblem("A single text character exceeds the Markdown response size limit.")
            }
            if consumed > 0, bytes + size > markdownLimit { break }
            body.append(character)
            bytes += size
            consumed += 1
        }
        var output = channelState(note)
        output["markdown"] = body
        output["start"] = start
        let last = markdown.index(first, offsetBy: consumed)
        output["next_start"] = last == markdown.endIndex ? NSNull() as Any : start + consumed
        return ["channel": output]
    }

    private static func editChannel(_ note: Note, arguments: Arguments, workspace: Workspace) throws -> Object {
        let library = workspace.library
        let title = try arguments.string("title", maxBytes: 1024).map(channelTitle)
        let markdown = try arguments.string("markdown", maxBytes: markdownLimit)
        let find = try arguments.string("find", maxBytes: markdownLimit)
        let replace = try arguments.string("replace", maxBytes: markdownLimit)
        let tags = try channelTags(arguments, library: library)
        let pinned: Bool? = arguments.has("pinned") ? try arguments.boolean("pinned") : nil
        let server = try serverID(arguments, library: library)

        guard (find == nil) == (replace == nil), markdown == nil || find == nil else {
            throw ToolProblem("Use either markdown, or both find and replace.")
        }
        var body = markdown
        if let find, let replace {
            guard !find.isEmpty else { throw ToolProblem("Provide a nonempty excerpt to find.") }
            let source = note.body as NSString
            let match = source.range(of: find, options: .literal)
            guard match.location != NSNotFound else { throw ToolProblem("The text to replace was not found.") }
            let nextIndex = match.location + 1
            let later = NSRange(location: nextIndex, length: source.length - nextIndex)
            guard source.range(of: find, options: .literal, range: later).location == NSNotFound else {
                throw ToolProblem("The text to replace occurs more than once. Include more surrounding text.")
            }
            let replaced = source.replacingCharacters(in: match, with: replace)
            guard replaced.utf8.count <= markdownLimit else {
                throw ToolProblem("The resulting Markdown exceeds the 768 KiB edit limit.")
            }
            body = replaced
        }

        let changesServer = arguments.has("server_id")
        guard title != nil || body != nil || tags != nil || pinned != nil || changesServer else {
            throw ToolProblem("Provide at least one channel field to change.")
        }

        try checkBeforeWrite(library)
        library.change(note, immediate: true) {
            if let title { $0.title = title }
            if let body { $0.body = body }
            if let tags { $0.tags = tags }
            if let pinned { $0.pinned = pinned }
            if changesServer { $0.folderID = server }
        }
        try checkAfterWrite(library, changeID: identifier(note.id))
        return ["channel": channelState(note)]
    }

    private static func setTrash(_ trashed: Bool, note: Note, workspace: Workspace) throws -> Object {
        let library = workspace.library
        try checkBeforeWrite(library)
        if note.trashed != trashed {
            library.change(note, immediate: true) { $0.trashed = trashed }
        }
        try checkAfterWrite(library, changeID: identifier(note.id))
        reconcileSelection(of: note, workspace: workspace)
        return ["channel": channelState(note)]
    }

    private static func reconcileSelection(of note: Note, workspace: Workspace) {
        guard workspace.selectedID == note.id else { return }
        let visible = workspace.visibleNotes
        if !visible.contains(where: { $0.id == note.id }) { workspace.selectedID = visible.first?.id }
    }

    private static func listResources(_ parameters: Object, library: Library, access: Access) throws -> Object {
        let offset: Int
        if let cursor = parameters["cursor"] {
            guard let value = cursor as? String, let next = Int(value), next >= 0 else {
                throw ProtocolError(-32602, "Invalid resource cursor")
            }
            offset = next
        } else { offset = 0 }
        let notes = orderedNotes(library.notes.filter { !$0.trashed && access.allows($0) })
        let page = notes.dropFirst(offset).prefix(pageLimit)
        var result: Object = [
            "resources": page.map { note in
                ["uri": resourceURI(note), "name": note.channelTitle, "mimeType": "text/markdown"]
            }
        ]
        if let next = nextOffset(offset, limit: pageLimit, total: notes.count) { result["nextCursor"] = String(next) }
        return result
    }

    private static func readResource(_ parameters: Object, library: Library, access: Access) throws -> Object {
        guard let uri = parameters["uri"] as? String, uri.hasPrefix(resourcePrefix), uri.hasSuffix(".md"),
              let id = UUID(uuidString: String(uri.dropFirst(resourcePrefix.count).dropLast(3))) else {
            throw ProtocolError(-32602, "Expected a Fieldnote channel URI")
        }
        guard let note = library.notes.first(where: { $0.id == id && !$0.trashed && access.allows($0) }) else {
            throw ProtocolError(-32002, "Fieldnote resource does not exist")
        }
        let markdown = note.markdownFile
        guard markdown.utf8.count <= markdownLimit else {
            throw ProtocolError(-32000, "Use fieldnote_read_channel to read this resource in sections")
        }
        return ["contents": [["uri": uri, "mimeType": "text/markdown", "text": markdown]]]
    }

    private static func findChannel(_ arguments: Arguments, library: Library, access: Access) throws -> Note {
        let id = try arguments.requiredUUID("channel_id")
        guard let note = library.notes.first(where: { $0.id == id && access.allows($0) }) else {
            throw ToolProblem("Channel does not exist.")
        }
        return note
    }

    private static func serverID(_ arguments: Arguments, library: Library) throws -> UUID? {
        guard let value = try arguments.string("server_id", maxBytes: 36), !value.isEmpty else { return nil }
        guard let id = UUID(uuidString: value), library.folder(id) != nil else {
            throw ToolProblem("No server matches server_id. Use a server UUID or an empty string for an ungrouped channel.")
        }
        return id
    }

    private static func channelTags(_ arguments: Arguments, library: Library) throws -> [String]? {
        guard let raw = arguments.values["tags"] else { return nil }
        guard let values = raw as? [String], values.count <= 32 else {
            throw ToolProblem("tags must be an array of up to 32 strings.")
        }
        let trimming = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "#"))
        let existing = library.tags
        var seen = Set<String>()
        var tags: [String] = []
        for value in values {
            let tag = value.trimmingCharacters(in: trimming)
            guard !tag.isEmpty, tag.utf8.count <= 128, !tag.contains(where: \.isNewline), !tag.contains(",") else {
                throw ToolProblem("Each tag must be a short name on one line with no comma.")
            }
            let key = Note.normalized(tag)
            if seen.insert(key).inserted {
                tags.append(existing.first { Note.normalized($0) == key } ?? tag)
            }
        }
        return tags
    }

    private static func channelTitle(_ value: String) throws -> String {
        let title = Note.withoutChannelPrefix(value).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !title.contains(where: \.isNewline) else {
            throw ToolProblem("Provide a channel title on one line.")
        }
        return Note.channelName(title)
    }

    private static func orderedNotes(_ notes: [Note]) -> [Note] {
        notes.sorted { lhs, rhs in
            if lhs.updated == rhs.updated { return lhs.id.uuidString < rhs.id.uuidString }
            return lhs.updated > rhs.updated
        }
    }

    private static func nextOffset(_ offset: Int, limit: Int, total: Int) -> Int? {
        guard offset < total, limit < total - offset else { return nil }
        return offset + limit
    }

    private static func identifier(_ id: UUID) -> String { id.uuidString.lowercased() }
    private static func resourceURI(_ note: Note) -> String { resourcePrefix + identifier(note.id) + ".md" }

    private static func channelSummary(_ note: Note, excerpt: String) -> Object {
        var value: Object = ["id": identifier(note.id), "title": note.displayTitle,
         "server_id": note.folderID.map { identifier($0) as Any } ?? NSNull(), "tags": note.tags,
         "pinned": note.pinned, "trashed": note.trashed, "excerpt": excerpt, "uri": resourceURI(note)]
        if let day = note.journalDay { value["journal_date"] = day }
        return value
    }

    private static func channelState(_ note: Note) -> Object {
        var value = channelSummary(note, excerpt: note.summary)
        value["revision"] = revision(note)
        return value
    }

    private static func serverState(_ folder: Folder) -> Object {
        var value: Object = ["id": identifier(folder.id), "name": folder.name, "icon": folder.symbol, "revision": revision(folder)]
        if let enabled = folder.journalMCPCreation { value["journalMCPCreation"] = enabled }
        return value
    }

    private static func revision(_ note: Note) -> String {
        let fields: [Any] = [note.id.uuidString, note.title, note.folderID?.uuidString ?? "",
                             note.tags, note.pinned, note.trashed]
        var digest = SHA256()
        if let encoded = try? JSONSerialization.data(withJSONObject: fields) { digest.update(data: encoded) }
        digest.update(data: Data(note.body.utf8))
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func revision(_ folder: Folder) -> String {
        let fields = [folder.id.uuidString, folder.name, folder.symbol]
        let encoded = (try? JSONSerialization.data(withJSONObject: fields)) ?? Data()
        return SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
    }

    private static func verifyRevision(_ arguments: Arguments, actual: String) throws {
        let expected = try arguments.requiredString("expected_revision", maxBytes: 64)
        guard actual == expected else {
            throw ToolProblem("This item changed since it was read. Read its latest revision before trying again.")
        }
    }

    private static func ensureLibrary(_ library: Library) throws {
        guard library.isReady else { throw ToolProblem("Open the Fieldnote library before using this tool.") }
    }

    private static func ensureResourceLibrary(_ library: Library) throws {
        guard library.isReady else { throw ProtocolError(-32000, "The Fieldnote library is unavailable") }
    }

    private static func checkBeforeWrite(_ library: Library) throws {
        library.flush()
        guard !library.hasUnsavedChanges else {
            throw ToolProblem("Fieldnote has unsaved changes. Resolve the save error in Fieldnote before editing.")
        }
    }

    private static func checkAfterWrite(_ library: Library, changeID: String) throws {
        guard !library.hasUnsavedChanges else {
            throw ToolProblem("Fieldnote could not save the change to \(changeID). Check the current item in Fieldnote before retrying.")
        }
    }

    private static func toolResult(_ value: Object) -> Object {
        let text = encode(value).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return ["content": [["type": "text", "text": text]], "structuredContent": value]
    }

    private static func encode(_ object: Object) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func errorReply(id: Any, code: Int, message: String) -> Data? {
        encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private static func isRequestID(_ value: Any) -> Bool {
        if value is String { return true }
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) != CFBooleanGetTypeID()
    }

    private struct ProtocolError: Error {
        let code: Int
        let message: String

        init(_ code: Int, _ message: String) { self.code = code; self.message = message }
    }

    private struct ToolProblem: Error {
        let message: String

        init(_ message: String) { self.message = message }
    }

    private struct Arguments {
        let values: Object

        init(_ values: Object, tool: Tool) throws {
            let parameters = tool.parameters
            for unknown in values.keys.sorted() where parameters.properties[unknown] == nil && unknown != "_meta" {
                throw ToolProblem("Unknown parameter \(unknown).")
            }
            for required in parameters.required where values[required] == nil {
                throw ToolProblem("Missing parameter \(required).")
            }
            self.values = values
        }

        func has(_ key: String) -> Bool { values[key] != nil }

        func string(_ key: String, maxBytes: Int) throws -> String? {
            guard let value = values[key] else { return nil }
            guard let text = value as? String, text.utf8.count <= maxBytes else {
                throw ToolProblem("\(key) must be a string of at most \(maxBytes) UTF-8 bytes.")
            }
            return text
        }

        func requiredString(_ key: String, maxBytes: Int) throws -> String {
            guard let value = try string(key, maxBytes: maxBytes) else { throw ToolProblem("Missing parameter \(key).") }
            return value
        }

        func requiredUUID(_ key: String) throws -> UUID {
            let value = try requiredString(key, maxBytes: 36)
            guard let uuid = UUID(uuidString: value) else { throw ToolProblem("\(key) must be a UUID.") }
            return uuid
        }

        func boolean(_ key: String) throws -> Bool {
            guard let value = values[key] else { return false }
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                throw ToolProblem("\(key) must be true or false.")
            }
            return number.boolValue
        }

        func integer(_ key: String, default fallback: Int, range: ClosedRange<Int>) throws -> Int {
            guard let value = values[key] else { return fallback }
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let integer = Int(number.stringValue), range.contains(integer) else {
                throw ToolProblem("\(key) must be a whole number in \(range).")
            }
            return integer
        }
    }

    private enum Tool: String, CaseIterable {
        case listChannels = "fieldnote_list_channels"
        case searchChannels = "fieldnote_search_channels"
        case readChannel = "fieldnote_read_channel"
        case createChannel = "fieldnote_create_channel"
        case updateChannel = "fieldnote_update_channel"
        case trashChannel = "fieldnote_trash_channel"
        case restoreChannel = "fieldnote_restore_channel"
        case listServers = "fieldnote_list_servers"
        case createServer = "fieldnote_create_server"
        case updateServer = "fieldnote_update_server"
        case deleteServer = "fieldnote_delete_server"

        var availableReadOnly: Bool {
            switch self {
            case .listChannels, .searchChannels, .readChannel: true
            default: false
            }
        }

        private var description: String {
            switch self {
            case .listChannels: "List Markdown channels by server or across the Fieldnote library."
            case .searchChannels: "Search Fieldnote channel titles, tags, and Markdown content."
            case .readChannel: "Read a channel's Markdown body and latest revision. Use next_start to continue a long channel."
            case .createChannel: "Create a Markdown channel in Fieldnote."
            case .updateChannel: "Edit the Markdown body or channel metadata. Supply the expected_revision from fieldnote_read_channel."
            case .trashChannel: "Move a channel to recoverable Trash."
            case .restoreChannel: "Restore a channel from Trash."
            case .listServers: "List servers, their revisions, and available server icon names."
            case .createServer: "Create a new server to organize channels."
            case .updateServer: "Rename a server or change its icon. Supply the expected_revision from fieldnote_list_servers."
            case .deleteServer: "Delete an empty server. Move its channels, including any in Trash, first. Use the latest server revision."
            }
        }

        var parameters: (properties: Object, required: [String]) {
            let channelID = Self.field("string", "The channel UUID.")
            let expected = Self.field("string", "The revision returned on the most recent read.")
            let serverID = Self.field("string", "The server UUID. Use an empty string for channels without a server.")
            let icon = Self.field("string", "One of the symbols returned by fieldnote_list_servers.")
            let title = Self.field("string", "The channel title on one line. A leading # is optional and spaces become hyphens.")
            let markdown = Self.field("string", "The Markdown body. The channel title is stored separately.")
            let journalDate = Self.field("string", "Journal date in YYYY-MM-DD format. Creation requires a Journal server with MCP creation enabled.")
            let tags: Object = ["type": "array", "items": ["type": "string"], "maxItems": 32,
                                "description": "The complete list of channel tags."]
            let pinned = Self.field("boolean", "Whether to pin this channel.")
            let channelFields: Object = ["title": title, "markdown": markdown, "server_id": serverID,
                                         "tags": tags, "pinned": pinned]
            switch self {
            case .listChannels, .searchChannels:
                let properties: Object = [
                    "query": Self.field("string", "Words or #tags to search for."),
                    "journal_date": journalDate,
                    "server_id": serverID,
                    "include_trashed": Self.field("boolean", "Include channels in Trash."),
                    "offset": Self.field("integer", "Offset returned as next_offset by the previous page."),
                    "limit": ["type": "integer", "minimum": 1, "maximum": FieldnoteMCP.pageLimit]
                ]
                return (properties, self == .searchChannels ? ["query"] : [])
            case .readChannel:
                return (["channel_id": channelID,
                         "start": Self.field("integer", "Character offset, starting at 0."),
                         "count": ["type": "integer", "minimum": 1, "maximum": FieldnoteMCP.readLimit]],
                        ["channel_id"])
            case .createChannel:
                var properties = channelFields
                properties["journal_date"] = journalDate
                return (properties, ["title"])
            case .updateChannel:
                var properties = channelFields
                properties["channel_id"] = channelID
                properties["expected_revision"] = expected
                properties["find"] = Self.field("string", "A unique exact excerpt to replace instead of supplying the whole body.")
                properties["replace"] = Self.field("string", "Replacement for find, or an empty string to remove the excerpt.")
                return (properties, ["channel_id", "expected_revision"])
            case .trashChannel, .restoreChannel:
                return (["channel_id": channelID, "expected_revision": expected], ["channel_id", "expected_revision"])
            case .listServers:
                return ([:], [])
            case .createServer:
                return (["name": Self.field("string", "The new server name."), "icon": icon], ["name"])
            case .deleteServer:
                return (["server_id": serverID, "expected_revision": expected], ["server_id", "expected_revision"])
            case .updateServer:
                return (["server_id": serverID, "expected_revision": expected,
                         "name": Self.field("string", "The new server name."), "icon": icon],
                        ["server_id", "expected_revision"])
            }
        }

        var declaration: Object {
            let parameters = parameters
            let readOnly: Bool = [.listChannels, .searchChannels, .readChannel, .listServers].contains(self)
            return ["name": rawValue, "description": description,
                    "inputSchema": ["type": "object", "properties": parameters.properties,
                                    "required": parameters.required, "additionalProperties": false],
                    "annotations": ["readOnlyHint": readOnly, "destructiveHint": self == .trashChannel || self == .updateChannel || self == .deleteServer,
                                    "idempotentHint": readOnly, "openWorldHint": false]]
        }

        private static func field(_ type: String, _ description: String) -> Object {
            ["type": type, "description": description]
        }
    }
}
