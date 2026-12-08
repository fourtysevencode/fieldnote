import Foundation

extension Markdown {
    struct TaskPosition {
        let offset: Int
    }

    static func toggleTask(at position: TaskPosition, in body: String) -> String? {
        let source = body as NSString
        let offset = position.offset
        guard offset > 0, offset < source.length - 1,
              source.character(at: offset - 1) == 91, source.character(at: offset + 1) == 93 else { return nil }
        let marker = source.character(at: offset)
        guard marker == 32 || marker == 88 || marker == 120 else { return nil }
        return source.replacingCharacters(in: NSRange(location: offset, length: 1), with: marker == 32 ? "x" : " ")
    }

    struct TaskRendering {
        private static let listMarker = try! NSRegularExpression(
            pattern: #"^(?:[ \t]*(?:>[ \t]?|(?:[-+*]|\d{1,9}[.)])[ \t]+))*[ \t]*(?:[-+*]|\d{1,9}[.)])[ \t]+\[([ xX])\](?=\s|$)"#
        )
        private static let inlineMarker = try! NSRegularExpression(pattern: #"-[ \t]+\[([ xX])\](?![(\[])"#)
        private static let reservedLink = try! NSRegularExpression(
            pattern: #" href="fieldnote-task:[^"]*""#, options: .caseInsensitive
        )

        private struct Marker {
            let offset: Int
            let checked: Bool
            let source: String
            let listItem: Bool
        }

        let text: String
        private let prefix: String
        private let markers: [Marker]

        init(_ source: String) {
            guard source.contains("[ ") || source.contains("[x") || source.contains("[X") else {
                prefix = ""
                text = source
                markers = []
                return
            }
            let prefix = "FieldnoteTask" + UUID().uuidString.replacingOccurrences(of: "-", with: "") + "Index"
            let original = source as NSString
            var markers = [Marker]()
            var insertions = [(range: NSRange, token: String)]()

            func record(_ range: NSRange, offset: Int, listItem: Bool) {
                let index = markers.count
                markers.append(Marker(offset: offset, checked: original.character(at: offset) != 32,
                                      source: original.substring(with: range), listItem: listItem))
                insertions.append((range, prefix + String(index) + "Z"))
            }

            source.enumerateSubstrings(in: source.startIndex..<source.endIndex, options: [.byLines, .substringNotRequired]) {
                _, line, _, _ in
                let range = NSRange(line, in: source)
                let lineText = original.substring(with: range)
                let local = NSRange(location: 0, length: range.length)
                let native = Self.listMarker.firstMatch(in: lineText, range: local)?.range(at: 1).location
                if let native {
                    let offset = range.location + native
                    // Keep the Markdown list delimiter so cmark creates the normal list structure.
                    record(NSRange(location: offset - 1, length: 3), offset: offset, listItem: true)
                }
                for match in Self.inlineMarker.matches(in: lineText, range: local) {
                    let position = match.range(at: 1).location
                    let start = range.location + match.range.location
                    guard position != native, !Self.isEscaped(start, in: original) else { continue }
                    record(NSRange(location: start, length: match.range.length),
                           offset: range.location + position, listItem: false)
                }
            }
            let projected = NSMutableString()
            var cursor = 0
            for insertion in insertions {
                projected.append(original.substring(with: NSRange(location: cursor, length: insertion.range.location - cursor)))
                projected.append(insertion.token)
                cursor = NSMaxRange(insertion.range)
            }
            projected.append(original.substring(from: cursor))
            self.text = projected as String
            self.prefix = prefix
            self.markers = markers
        }

        func html(_ rendered: String) -> String {
            let sanitized = Self.reservedLink.stringByReplacingMatches(in: rendered,
                range: NSRange(location: 0, length: rendered.utf16.count), withTemplate: "")
            return markers.isEmpty ? sanitized : renderInline(sanitized)
        }

        // cmark determines where the placeholders land. Code and link text keep their literal markers.
        private func renderInline(_ rendered: String) -> String {
            let token = try! NSRegularExpression(pattern: prefix + #"([0-9]+)Z"#)
            let tagsAndTokens = try! NSRegularExpression(pattern: #"<[^>]*>|"# + token.pattern)
            let source = rendered as NSString
            let result = NSMutableString(string: rendered)
            var protectedDepth = 0
            var listOpening: Int?
            var edits = [(NSRange, String)]()

            func atListStart(_ position: Int) -> Bool {
                guard let opening = listOpening, opening <= position else { return false }
                return source.substring(with: NSRange(location: opening, length: position - opening))
                    .allSatisfy(\.isWhitespace)
            }

            for match in tagsAndTokens.matches(in: rendered, range: NSRange(location: 0, length: source.length)) {
                if match.range(at: 1).location == NSNotFound {
                    let tag = source.substring(with: match.range)
                    let name = tag.dropFirst().prefix { !$0.isWhitespace && $0 != ">" }
                    if ["a", "pre", "code"].contains(name) { protectedDepth += 1 }
                    if ["/a", "/pre", "/code"].contains(name) { protectedDepth = max(0, protectedDepth - 1) }
                    if name == "li" || (name == "p" && atListStart(match.range.location)) {
                        listOpening = NSMaxRange(match.range)
                    } else {
                        listOpening = nil
                    }
                    // Tokens in attributes (e.g. an image description) are always literal.
                    for attribute in token.matches(in: tag, range: NSRange(location: 0, length: tag.utf16.count)) {
                        let tagSource = tag as NSString
                        if let marker = marker(in: tagSource, at: attribute.range(at: 1)) {
                            edits.append((NSRange(location: match.range.location + attribute.range.location,
                                                  length: attribute.range.length), marker.source))
                        }
                    }
                } else if let marker = marker(in: source, at: match.range(at: 1)) {
                    let inline = !marker.listItem || !atListStart(match.range.location)
                    edits.append((match.range, protectedDepth > 0 ? marker.source : Self.link(marker, inline: inline)))
                    listOpening = nil
                }
            }
            for (range, replacement) in edits.reversed() { result.replaceCharacters(in: range, with: replacement) }
            return result as String
        }

        private func marker(in source: NSString, at range: NSRange) -> Marker? {
            guard let index = Int(source.substring(with: range)), markers.indices.contains(index) else { return nil }
            return markers[index]
        }

        private static func link(_ marker: Marker, inline: Bool) -> String {
            let style = inline ? "task task-inline" : "task"
            let action = marker.checked ? "Uncheck task" : "Check task"
            return "<a class=\"\(style)\(marker.checked ? " done" : "")\" href=\"fieldnote-task://offset/\(marker.offset)\" role=\"checkbox\" aria-checked=\"\(marker.checked)\" aria-label=\"\(action)\">\(marker.checked ? "✓" : "")</a>"
        }

        private static func isEscaped(_ offset: Int, in source: NSString) -> Bool {
            var firstSlash = offset
            while firstSlash > 0, source.character(at: firstSlash - 1) == 92 { firstSlash -= 1 }
            return (offset - firstSlash) % 2 != 0
        }
    }
}
