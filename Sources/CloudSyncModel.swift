import Foundation

enum CloudRecordKind: String, Codable {
    case server, channel
}

enum CloudField: Codable, Equatable {
    case text(String), flag(Bool), number(Int), strings([String]), null

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let string = try? value.decode(String.self) { self = .text(string) }
        else if let flag = try? value.decode(Bool.self) { self = .flag(flag) }
        else if let number = try? value.decode(Int.self) { self = .number(number) }
        else { self = .strings(try value.decode([String].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .text(let text): try value.encode(text)
        case .flag(let flag): try value.encode(flag)
        case .number(let number): try value.encode(number)
        case .strings(let strings): try value.encode(strings)
        case .null: try value.encodeNil()
        }
    }

    var text: String? { if case .text(let value) = self { value } else { nil } }
    var flag: Bool? { if case .flag(let value) = self { value } else { nil } }
    var number: Int? { if case .number(let value) = self { value } else { nil } }
    var strings: [String]? { if case .strings(let value) = self { value } else { nil } }
}

typealias CloudFields = [String: CloudField]

struct CloudBodyPatch: Codable, Equatable {
    let start: Int
    let deleteCount: Int
    let insert: String

    static func between(_ old: String, _ new: String) -> Self {
        let oldBytes = Array(old.utf8)
        let newBytes = Array(new.utf8)
        var start = 0
        while start < min(oldBytes.count, newBytes.count), oldBytes[start] == newBytes[start] { start += 1 }
        while start > 0, !boundary(oldBytes, start) { start -= 1 }

        var suffix = 0
        while suffix < min(oldBytes.count, newBytes.count) - start,
              oldBytes[oldBytes.count - suffix - 1] == newBytes[newBytes.count - suffix - 1] {
            suffix += 1
        }
        while suffix > 0, !boundary(newBytes, newBytes.count - suffix) { suffix -= 1 }
        return Self(start: start, deleteCount: oldBytes.count - suffix - start,
                    insert: String(decoding: newBytes[start..<(newBytes.count - suffix)], as: UTF8.self))
    }

    func applying(to body: String) throws -> String {
        let bytes = Array(body.utf8)
        guard start >= 0, start <= bytes.count, deleteCount >= 0, deleteCount <= bytes.count - start,
              Self.boundary(bytes, start), Self.boundary(bytes, start + deleteCount) else {
            throw CloudSyncError.invalidResponse
        }
        var updated = bytes
        updated.replaceSubrange(start..<(start + deleteCount), with: insert.utf8)
        return String(decoding: updated, as: UTF8.self)
    }

    private static func boundary(_ bytes: [UInt8], _ offset: Int) -> Bool {
        offset == bytes.count || bytes[offset] & 0b1100_0000 != 0b1000_0000
    }
}

struct CloudRecord: Codable, Equatable {
    let kind: CloudRecordKind
    let id: UUID
    var fields: CloudFields
}

struct CloudChange: Codable {
    let sequence: Int
    let id: UUID
    let kind: CloudRecordKind
    let revision: Int
    let value: CloudFields?
    let baseRevision: Int?
    let fields: CloudFields?
    let bodyPatch: CloudBodyPatch?
    let deleted: Bool?

    func record(previous: CloudBaseline?) throws -> CloudRecord? {
        if deleted == true { return nil }
        if let value { return CloudRecord(kind: kind, id: id, fields: value) }
        if fields == nil, bodyPatch == nil, baseRevision == nil { return nil }
        guard let previous, previous.revision == baseRevision, var record = previous.record,
              record.kind == kind, record.id == id else { throw CloudSyncError.invalidResponse }
        record.fields.merge(fields ?? [:]) { _, new in new }
        if let bodyPatch {
            guard let body = record.fields["body"]?.text else { throw CloudSyncError.invalidResponse }
            record.fields["body"] = .text(try bodyPatch.applying(to: body))
        }
        return record
    }
}

struct CloudMutation: Codable {
    var mutationId = UUID()
    let kind: CloudRecordKind
    let id: UUID
    let baseRevision: Int
    let fields: CloudFields?
    let bodyPatch: CloudBodyPatch?
    let deleted: Bool?

    init?(previous: CloudBaseline?, current: CloudRecord?) {
        guard let source = current ?? previous?.record, previous?.record != current else { return nil }
        kind = source.kind
        id = source.id
        baseRevision = previous?.revision ?? 0
        deleted = current == nil ? true : nil
        var changed = current?.fields.filter { previous?.record?.fields[$0.key] != $0.value }
        if let body = changed?["body"]?.text, let old = previous?.record?.fields["body"]?.text {
            let patch = CloudBodyPatch.between(old, body)
            let encoder = JSONEncoder()
            if let encoded = try? encoder.encode(patch), let full = try? encoder.encode(body), encoded.count < full.count {
                bodyPatch = patch
                changed?.removeValue(forKey: "body")
            } else {
                bodyPatch = nil
            }
        } else {
            bodyPatch = nil
        }
        fields = changed
    }
}

struct CloudBaseline: Codable {
    let revision: Int
    let record: CloudRecord?
}

struct CloudIncoming: Codable {
    let id: UUID
    let kind: CloudRecordKind
    let before: CloudRecord?
    let after: CloudRecord?
}

struct CloudJournal: Codable {
    static let filename = ".cloud-sync.json"

    let account: CloudAccount
    let configuration: CloudConfiguration
    var cursor = 0
    var initialSyncComplete: Bool?
    var baselines: [UUID: CloudBaseline] = [:]
    var pending: CloudPending?
    var rejected: [UUID: CloudRejected]?
    var incoming: [CloudIncoming] = []
}

struct CloudRejected: Codable {
    let message: String
    let revision: Int
    let record: CloudRecord?
}

struct CloudPending: Codable {
    let mutation: CloudMutation
    let submitted: CloudRecord?
}

enum CloudMerge {
    struct Result {
        let current: CloudRecord?
        let copy: CloudRecord?
        let conflicted: Bool
    }

    static func records(base: CloudRecord?, local: CloudRecord?, remote: CloudRecord?) -> Result {
        if local == base || local == remote { return Result(current: remote, copy: nil, conflicted: false) }
        if remote == base { return Result(current: local, copy: nil, conflicted: false) }
        guard let base, let local, let remote, base.kind == local.kind, base.kind == remote.kind else {
            return conflict(local: local, remote: remote)
        }
        // Remote Trash is preserved. Save local editing made before that change in a separate copy.
        if base.fields["trashed"] != remote.fields["trashed"], remote.fields["trashed"] == .flag(true),
           local.fields["body"] != base.fields["body"] {
            return conflict(local: local, remote: remote)
        }

        var mergedRecord = remote
        for (field, localValue) in local.fields where localValue != base.fields[field] {
            let remoteValue = remote.fields[field]
            if remoteValue == localValue { continue }
            if remoteValue == base.fields[field] {
                mergedRecord.fields[field] = localValue
            } else if field == "updated" {
                // Timestamps are presentation metadata, not the concurrency check.
                if let localDate = localValue.text, localDate > (remoteValue?.text ?? "") {
                    mergedRecord.fields[field] = localValue
                }
            } else if field == "body", let original = base.fields[field]?.text,
                      let mine = localValue.text, let theirs = remoteValue?.text,
                      let merged = body(base: original, local: mine, remote: theirs) {
                mergedRecord.fields[field] = .text(merged)
            } else {
                return conflict(local: local, remote: remote)
            }
        }
        return Result(current: mergedRecord, copy: nil, conflicted: false)
    }

    static func conflict(local: CloudRecord?, remote: CloudRecord?) -> Result {
        guard let local else { return Result(current: remote, copy: nil, conflicted: true) }
        let id = UUID()
        var copy = CloudRecord(kind: local.kind, id: id, fields: local.fields)
        let suffix = String(id.uuidString.prefix(8))
        if copy.kind == .channel {
            let title = copy.fields["title"]?.text ?? ""
            copy.fields["title"] = .text((title.isEmpty ? "Untitled" : String(title.prefix(200))) + "-conflict-" + suffix)
            copy.fields["trashed"] = .flag(false)
            if local.fields["journalDay"] != nil { copy.fields["journalMCP"] = .flag(false) }
        } else {
            copy.fields.removeValue(forKey: "journalMCPCreation")
            let name = copy.fields["name"]?.text ?? "Server"
            copy.fields["name"] = .text(String(name.prefix(200)) + " (conflict " + suffix + ")")
        }
        // A concurrent edit must not discard the local user's revocation on the original.
        var current = remote
        if local.fields["journalMCP"] == .flag(false), current?.fields["journalDay"] != nil {
            current?.fields["journalMCP"] = .flag(false)
        }
        if local.fields["journalMCPCreation"] == .flag(false), current?.kind == .server {
            current?.fields["journalMCPCreation"] = .flag(false)
        }
        return Result(current: current, copy: copy, conflicted: true)
    }

    private static func body(base: String, local: String, remote: String) -> String? {
        let mine = CloudBodyPatch.between(base, local)
        let theirs = CloudBodyPatch.between(base, remote)
        let earlier = mine.start < theirs.start ? mine : theirs
        let later = mine.start < theirs.start ? theirs : mine
        guard earlier.start < later.start, earlier.start + earlier.deleteCount <= later.start,
              let intermediate = try? later.applying(to: base) else { return nil }
        return try? earlier.applying(to: intermediate)
    }
}

enum CloudSyncError: LocalizedError {
    case configuration, invalidResponse, authorization, accountMismatch, localSave, localRead, remote(Int, String?)

    var errorDescription: String? {
        switch self {
        case .configuration: "Enter an HTTPS Fieldnote server URL and its Mac OAuth client ID."
        case .invalidResponse: "Fieldnote received an invalid sync response. Your local changes are saved."
        case .authorization: "Sign in again to resume syncing."
        case .accountMismatch: "This library belongs to a different Fieldnote account or server."
        case .localSave: "Save the library successfully before syncing."
        case .localRead: "Some channels or servers could not be loaded. Reopen the repaired library to resume sync."
        case .remote(let status, let message): message ?? "The sync server returned HTTP \(status)."
        }
    }
}
