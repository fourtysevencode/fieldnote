import AppKit
import SwiftUI

enum MarkdownEdit: String, CaseIterable, Identifiable {
    case bold = "Bold", italic = "Italic", heading = "Heading", link = "Link", code = "Inline Code"
    case bullet = "Bulleted List", task = "Checklist", quote = "Quote"
    case table = "Insert Table", timestamp = "Insert Date & Time"

    var id: Self { self }
    var symbol: String {
        switch self {
        case .bold: "bold"
        case .italic: "italic"
        case .heading: "textformat.size"
        case .link: "link"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .bullet: "list.bullet"
        case .task: "checklist"
        case .quote: "quote.opening"
        case .table: "tablecells"
        case .timestamp: "calendar.badge.clock"
        }
    }

    var key: KeyEquivalent {
        switch self {
        case .bold: "b"
        case .italic: "i"
        case .heading: "h"
        case .link: "l"
        case .code: "`"
        case .bullet: "8"
        case .task: "9"
        case .quote: "."
        case .table: "7"
        case .timestamp: ";"
        }
    }

    var modifiers: EventModifiers {
        switch self {
        case .bold, .italic, .link, .code: .command
        default: [.command, .shift]
        }
    }
}

struct EditorRequest: Equatable {
    let id = UUID()
    let command: MarkdownEdit
}

final class SourceTextView: NSTextView {
    var onCancel: (() -> Bool)?

    override func cancelOperation(_ sender: Any?) {
        if onCancel?() != true { super.cancelOperation(sender) }
    }

    private static let continuation = try! NSRegularExpression(
        pattern: #"^([ \t]*)(?:(\d{1,9})([.)])|([-+*>]))([ \t]+)(\[[ xX]\][ \t]+)?"#
    )

    override func insertNewline(_ sender: Any?) {
        let source = string as NSString
        let selection = selectedRange()
        guard selection.length == 0 else { super.insertNewline(sender); return }
        let line = source.lineRange(for: selection)
        let prefixRange = NSRange(location: line.location, length: selection.location - line.location)
        let prefix = source.substring(with: prefixRange) as NSString
        guard let match = Self.continuation.firstMatch(in: prefix as String, range: NSRange(location: 0, length: prefix.length)) else {
            super.insertNewline(sender)
            return
        }
        let tail = source.substring(with: NSRange(location: selection.location, length: NSMaxRange(line) - selection.location))
        if prefix.length == match.range.length, tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            insertText("", replacementRange: prefixRange)
            return
        }
        let indent = prefix.substring(with: match.range(at: 1))
        var marker: String
        if match.range(at: 2).location != NSNotFound,
           let number = Int(prefix.substring(with: match.range(at: 2))) {
            marker = String(number + 1) + prefix.substring(with: match.range(at: 3)) + " "
        } else {
            marker = prefix.substring(with: match.range(at: 4)) + " "
        }
        if match.range(at: 6).location != NSNotFound { marker += "[ ] " }
        insertText("\n" + indent + marker, replacementRange: selection)
    }

    func apply(_ command: MarkdownEdit) {
        let source = string as NSString
        let range = selectedRange()
        switch command {
        case .bold: wrap(range, source: source, before: "**", after: "**", sample: "bold text")
        case .italic: wrap(range, source: source, before: "*", after: "*", sample: "italic text")
        case .code: wrap(range, source: source, before: "`", after: "`", sample: "code")
        case .link:
            let selected = source.substring(with: range)
            if range.length > 0, selected.hasPrefix("https://") || selected.hasPrefix("http://") {
                wrap(range, source: source, before: "[", after: "](\(selected))", sample: "link")
                setSelectedRange(NSRange(location: range.location + 1, length: range.length))
            } else {
                let label = range.length == 0 ? "link text" : selected
                let url = "https://"
                insertText("[\(label)](\(url))", replacementRange: range)
                let start = range.location + (label as NSString).length + 3
                setSelectedRange(NSRange(location: start, length: (url as NSString).length))
            }
        case .heading: prepend("## ", to: range, source: source)
        case .bullet: prepend("- ", to: range, source: source)
        case .task: prepend("- [ ] ", to: range, source: source)
        case .quote: prepend("> ", to: range, source: source)
        case .table: insertTable(after: range, source: source)
        case .timestamp:
            insertText(Date.now.formatted(date: .abbreviated, time: .shortened), replacementRange: range)
        }
    }

    private func insertTable(after selection: NSRange, source: NSString) {
        let lineRange = source.lineRange(for: NSRange(location: selection.location, length: selection.length))
        let insertion = NSMaxRange(lineRange)
        let gap: String
        if insertion == 0 { gap = "" }
        else if let last = UnicodeScalar(source.character(at: insertion - 1)), CharacterSet.newlines.contains(last) { gap = "\n" }
        else { gap = "\n\n" }
        let header = "Column 1"
        let table = "| \(header) | Column 2 |\n| --- | --- |\n| Value | Value |\n\n"
        insertText(gap + table, replacementRange: NSRange(location: insertion, length: 0))
        setSelectedRange(NSRange(location: insertion + gap.utf16.count + 2, length: header.utf16.count))
    }

    private func wrap(_ range: NSRange, source: NSString, before: String, after: String, sample: String) {
        let leading = (before as NSString).length
        let trailing = (after as NSString).length
        if range.length > 0, range.location >= leading, NSMaxRange(range) + trailing <= source.length {
            let left = source.substring(with: NSRange(location: range.location - leading, length: leading))
            let right = source.substring(with: NSRange(location: NSMaxRange(range), length: trailing))
            if left == before && right == after {
                let selected = source.substring(with: range)
                insertText(selected, replacementRange: NSRange(location: range.location - leading, length: range.length + leading + trailing))
                setSelectedRange(NSRange(location: range.location - leading, length: range.length))
                return
            }
        }
        let content = range.length == 0 ? sample : source.substring(with: range)
        insertText(before + content + after, replacementRange: range)
        setSelectedRange(NSRange(location: range.location + leading, length: (content as NSString).length))
    }

    private func prepend(_ marker: String, to range: NSRange, source: NSString) {
        let lastSelected = range.length > 0 ? range.length - 1 : 0
        let linesRange = source.lineRange(for: NSRange(location: range.location, length: lastSelected))
        let original = source.substring(with: linesRange)
        let suffix = original.hasSuffix("\n") ? "\n" : ""
        let text = suffix.isEmpty ? original : String(original.dropLast())
        let lines = text.components(separatedBy: "\n")
        let removeMarker = lines.allSatisfy { $0.hasPrefix(marker) }
        let result = lines.map { removeMarker ? String($0.dropFirst(marker.count)) : marker + $0 }.joined(separator: "\n")
        insertText(result + suffix, replacementRange: linesRange)
        if range.length > 0 {
            setSelectedRange(NSRange(location: linesRange.location, length: (result as NSString).length))
        } else {
            let offset = removeMarker ? -min(marker.count, range.location - linesRange.location) : marker.count
            setSelectedRange(NSRange(location: range.location + offset, length: 0))
        }
    }
}

struct MarkdownEditor: NSViewRepresentable {
    let text: String
    let size: Int
    let palette: Palette
    let focusRequest: UUID?
    let command: EditorRequest?
    var accessibilityName = "Markdown source"
    var onCancel: (() -> Bool)? = nil
    var onEdit: (String) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(containerSize: NSSize(width: 320, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        coordinator.storage = storage
        let editor = SourceTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 100), textContainer: container)
        editor.isRichText = false
        editor.importsGraphics = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.usesFindBar = true
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.heightTracksTextView = false
        editor.textContainer?.containerSize = NSSize(width: 320, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainerInset = NSSize(width: 1, height: 3)
        editor.delegate = coordinator
        editor.setAccessibilityLabel(accessibilityName)
        scroll.documentView = editor
        return scroll
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? SourceTextView else { return }
        let coordinator = context.coordinator
        coordinator.onEdit = onEdit
        editor.onCancel = onCancel
        let changedStyle = coordinator.size != size || coordinator.colors != palette.preview
        if changedStyle {
            coordinator.size = size
            coordinator.colors = palette.preview
            coordinator.accent = NSColor(palette.accent)
            let font = NSFont.monospacedSystemFont(ofSize: CGFloat(size), weight: .regular)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 5
            editor.font = font
            editor.textColor = NSColor(palette.ink)
            editor.defaultParagraphStyle = paragraph
            editor.typingAttributes = [.font: font, .foregroundColor: NSColor(palette.ink), .paragraphStyle: paragraph]
            editor.insertionPointColor = NSColor(palette.ink)
        }
        let changedText = editor.string != text
        if changedText {
            let selected = editor.selectedRange()
            editor.string = text
            let length = (text as NSString).length
            if selected.location <= length { editor.setSelectedRange(NSRange(location: selected.location, length: min(selected.length, length - selected.location))) }
        }
        if changedStyle || changedText { coordinator.highlight(editor, dirty: nil) }

        let shouldFocus = focusRequest != nil && coordinator.focusRequest != focusRequest
        let shouldFormat = command != nil && coordinator.command != command
        coordinator.focusRequest = focusRequest
        coordinator.command = command
        if shouldFocus || shouldFormat {
            DispatchQueue.main.async { [weak editor] in
                guard let editor, let window = editor.window else { return }
                window.makeFirstResponder(editor)
                if shouldFormat, let command { editor.apply(command.command) }
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private static let punctuation = try! NSRegularExpression(
            pattern: #"(?m)^\s{0,3}(?:#{1,6}(?= )|[-+] (?=\S)|> |\x60{3,})|\*\*[^*\n]+\*\*|\x60[^\x60\n]+\x60|\[[ xX]\]|\[[^\]\n]+\]\([^()\n]+\)"#
        )
        var storage: NSTextStorage?
        var size = 0
        var colors: PreviewColors?
        var accent = NSColor.controlAccentColor
        var focusRequest: UUID?
        var command: EditorRequest?
        var onEdit: ((String) -> Void)?

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            let range = editor.textStorage?.editedRange
            highlight(editor, dirty: range)
            onEdit?(editor.string)
        }

        func highlight(_ editor: NSTextView, dirty: NSRange?) {
            let source = editor.string as NSString
            guard let manager = editor.layoutManager, source.length > 0 else { return }
            let entire = NSRange(location: 0, length: source.length)
            let range: NSRange
            if let dirty, dirty.location != NSNotFound, NSMaxRange(dirty) <= source.length {
                range = source.paragraphRange(for: dirty)
            } else {
                range = entire
            }
            manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            for match in Self.punctuation.matches(in: editor.string, range: range) {
                manager.addTemporaryAttribute(.foregroundColor, value: accent, forCharacterRange: match.range)
            }
        }
    }
}
