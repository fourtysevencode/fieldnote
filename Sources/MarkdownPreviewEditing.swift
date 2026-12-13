import Foundation

struct PreviewSourceBlock {
    let firstLine: Int
    let lastLine: Int

    init?(_ sourcePosition: String) {
        let positions = sourcePosition.split(separator: "-", omittingEmptySubsequences: false)
        guard positions.count == 2 else { return nil }
        let start = positions[0].split(separator: ":")
        let end = positions[1].split(separator: ":")
        guard start.count == 2, end.count == 2, let first = Int(start[0]), first > 0,
              let last = Int(end[0]), last >= first, let column = Int(end[1]), column >= 0 else { return nil }
        firstLine = first
        lastLine = last > first && column == 0 ? last - 1 : last
    }

    func range(in source: String) -> NSRange? {
        let text = source as NSString
        var line = 1
        var lineStart = 0
        var blockStart: Int?
        while lineStart <= text.length {
            if line == firstLine { blockStart = lineStart }
            var lineEnd = lineStart
            while lineEnd < text.length && text.character(at: lineEnd) != 10 &&
                    text.character(at: lineEnd) != 13 {
                lineEnd += 1
            }
            if line == lastLine, let blockStart {
                return NSRange(location: blockStart, length: lineEnd - blockStart)
            }
            guard lineEnd < text.length else { break }
            lineStart = lineEnd + 1
            if text.character(at: lineEnd) == 13, lineStart < text.length, text.character(at: lineStart) == 10 {
                lineStart += 1
            }
            line += 1
        }
        return nil
    }
}

enum MarkdownPreviewEditing {
    // This script runs in WebKit's isolated client world. The source comes from cmark's block positions.
    static let script = """
    globalThis.fieldnoteEnableBlockEditing = enabled => {
        document.body.classList.toggle("fieldnote-editable", enabled);
        for (const child of document.body.children) {
            if (!child.dataset.sourcepos) continue;
            if (enabled) {
                child.tabIndex = 0;
                child.setAttribute("aria-keyshortcuts", "Enter");
                child.title = "Double-click or press Enter to edit this Markdown block";
            } else {
                child.removeAttribute("tabindex");
                child.removeAttribute("aria-keyshortcuts");
                child.removeAttribute("title");
            }
        }
    };
    function editBlock(event) {
        if (!document.body.classList.contains("fieldnote-editable") ||
            !(event.target instanceof Element) ||
            event.target.closest("a, button, input, summary")) return;
        const container = event.target.closest("li[data-sourcepos], table[data-sourcepos]");
        let block = container ?? event.target;
        if (!container) {
            while (block.parentElement && block.parentElement !== document.body) block = block.parentElement;
        }
        const source = block.dataset.sourcepos;
        if (!/^\\d+:\\d+-\\d+:\\d+$/.test(source ?? "")) return;
        event.preventDefault();
        window.webkit.messageHandlers.fieldnoteEdit.postMessage(source);
    }
    document.addEventListener("dblclick", editBlock);
    document.addEventListener("keydown", event => {
        if (event.key === "Enter" && !event.metaKey && !event.altKey && !event.ctrlKey && !event.shiftKey) {
            editBlock(event);
        }
    });
    globalThis.fieldnoteEnableBlockEditing(document.body.dataset.liveEditing === "true");
    """
}
