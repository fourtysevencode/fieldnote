import AppKit
import SwiftUI
import WebKit

enum Markdown {
    private static let extensionsRegistered: Void = cmark_gfm_core_extensions_ensure_registered()

    static func fragment(_ text: String, heading: String? = nil) -> String {
        _ = extensionsRegistered
        let tasks = TaskRendering(text)
        let options = CMARK_OPT_VALIDATE_UTF8 | CMARK_OPT_SOURCEPOS | CMARK_OPT_FOOTNOTES
        guard let parser = cmark_parser_new(options) else { return "" }
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "autolink"] {
            if let ext = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, ext) }
        }
        tasks.text.utf8CString.withUnsafeBufferPointer {
            cmark_parser_feed(parser, $0.baseAddress, $0.count - 1)
        }
        guard let document = cmark_parser_finish(parser) else { return "" }
        defer { cmark_node_free(document) }
        guard let rendered = cmark_render_html(document, options, cmark_parser_get_syntax_extensions(parser)) else {
            return ""
        }
        defer { free(rendered) }
        let body = tasks.html(String(cString: rendered))
        guard let heading else { return body }
        let title = heading.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return "<h1 class=\"channel-title\">\(title)</h1>\n" + body
    }

    static func page(fragment: String, colors: PreviewColors, size: Int, liveEditing: Bool = false) -> String {
        let hex = PreviewColors.hex
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data: \(MediaAttachment.scheme):;">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Markdown preview</title>
        <style>
        :root {
          color-scheme: \(colors.dark ? "dark" : "light");
          --ink: \(hex(colors.ink));
          --muted: \(hex(colors.muted));
          --accent: \(hex(colors.accent));
          --rule: \(hex(colors.border));
          --tint: \(hex(colors.tint));
          --code: \(hex(colors.code));
        }
        *, *::before, *::after { box-sizing: border-box; }
        body { background: \(hex(colors.paper)); margin: 0; padding: 2px 2px 44px; color: var(--ink);
               font: \(size)px/1.65 -apple-system, BlinkMacSystemFont, sans-serif;
               -webkit-text-size-adjust: none; overflow-wrap: break-word; }
        p { margin: 0 0 1em; }
        h1, h2, h3, h4, h5, h6 { letter-spacing: -.02em; line-height: 1.22; margin: 1.35em 0 .55em; }
        h1, h2 { font-family: ui-serif, Georgia, serif; font-weight: 650; }
        h1 { font-size: 1.8em; } h2 { font-size: 1.46em; } h3 { font-size: 1.19em; }
        .channel-title { font-size: 2em; margin-bottom: .65em; overflow-wrap: anywhere; }
        body > :first-child { margin-top: 0; }
        ul, ol { padding-left: 1.55em; margin: .55em 0 1.2em; }
        li { padding-left: .08em; margin-bottom: .36em; }
        li > ul, li > ol { margin: .35em 0; }
        li::marker { color: var(--accent); }
        li:has(> .task:not(.task-inline)), li:has(> p > .task:not(.task-inline)) {
          list-style: none; position: relative; min-height: 1.65em;
        }
        .task { position: absolute; left: -1.45em; top: .32em; display: inline-flex;
                width: 1em; height: 1em; justify-content: center; align-items: center;
                border: 1px solid var(--accent); border-radius: .26em; text-decoration: none;
                font-weight: 700; line-height: 1; color: var(--accent); }
        .task.done { background: var(--tint); }
        .task-inline { position: static; vertical-align: -.11em; margin: 0 .13em; }
        a:focus-visible { outline: 2px solid var(--accent); outline-offset: 3px; }
        a { color: var(--accent); text-underline-offset: .15em; }
        a[href^="fieldnote://reminder/"] { padding: .12em .45em; border: 1px solid var(--accent);
          border-radius: .45em; background: var(--tint); text-decoration: none; box-decoration-break: clone;
          -webkit-box-decoration-break: clone; }
        a[href^="fieldnote://reminder/"]:hover { text-decoration: underline; }
        blockquote { margin: 1.4em 0 1em; padding: .68em .94em; color: var(--muted);
                     background: var(--tint); border-left: 3px solid var(--accent); border-radius: 0 7px 7px 0; }
        blockquote > :last-child { margin-bottom: 0; }
        hr { border: 0; border-bottom: 1px solid var(--rule); margin: 1.5em 0; }
        code { font: .87em ui-monospace, SFMono-Regular, Menlo, monospace; padding: .13em .33em;
               border-radius: 4px; background: var(--code); }
        pre { white-space: pre; overflow: auto; margin: 0 0 1em; padding: .8em 1em; border-radius: 8px; background: var(--code); }
        pre code { padding: 0; background: transparent; }
        table { width: 100%; border-spacing: 0; border: 1px solid var(--rule); border-radius: 8px;
                margin: .7em 0 1.15em; font-size: .93em; overflow: hidden; }
        th { text-align: left; background: var(--tint); color: var(--muted); font-weight: 620; }
        th, td { padding: .48em .78em; }
        td { border-top: 1px solid var(--rule); }
        img { max-width: 100%; height: auto; }
        \(JournalProviderPreview.style)
        .fieldnote-editable > [data-sourcepos]:focus-visible { outline: 2px solid var(--accent); }
        </style></head><body data-live-editing="\(liveEditing)">\(fragment)</body></html>
        """
    }
}

struct MarkdownPreview: NSViewRepresentable {
    let text: String
    let size: Int
    let colors: PreviewColors
    let allowTaskEditing: Bool
    let focusRequest: UUID?
    var heading: String? = nil
    var onEditBlock: ((PreviewSourceBlock, String) -> Void)? = nil
    let attachmentRoot: URL
    var onOpenAttachment: (URL) -> Void
    var onOpenLibraryLink: (URL) -> Void
    var onToggle: (Markdown.TaskPosition) -> Void

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(context.coordinator.attachmentImages, forURLScheme: MediaAttachment.scheme)
        configuration.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "fieldnoteEdit")
        configuration.userContentController.addUserScript(WKUserScript(
            source: MarkdownPreviewEditing.script + "\n" + JournalProviderPreview.script, injectionTime: .atDocumentEnd,
            forMainFrameOnly: true, in: .defaultClient
        ))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.underPageBackgroundColor = .clear
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        view.setAccessibilityLabel("Markdown preview")
        return view
    }

    func makeCoordinator() -> Coordinator { Coordinator(attachmentRoot: attachmentRoot) }

    func updateNSView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onToggle = allowTaskEditing ? onToggle : nil
        coordinator.onEditBlock = onEditBlock
        coordinator.onOpenAttachment = onOpenAttachment
        coordinator.onOpenLibraryLink = onOpenLibraryLink
        if let focusRequest, focusRequest != coordinator.focusRequest {
            coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { [weak view] in
                if let view { view.window?.makeFirstResponder(view) }
            }
        }
        coordinator.request(.init(text: text, size: size, colors: colors, liveEditing: onEditBlock != nil,
                                  heading: heading), in: view)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.render?.cancel()
        coordinator.attachmentImages.cancelLoads()
        view.configuration.userContentController.removeScriptMessageHandler(forName: "fieldnoteEdit",
                                                                                contentWorld: .defaultClient)
        view.navigationDelegate = nil
        view.stopLoading()
    }

    struct RenderInput: Equatable {
        let text: String
        let size: Int
        let colors: PreviewColors
        let liveEditing: Bool
        let heading: String?
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let attachmentImages: AttachmentImageHandler
        var focusRequest: UUID?
        var render: Task<Void, Never>?
        var onEditBlock: ((PreviewSourceBlock, String) -> Void)?
        var onToggle: ((Markdown.TaskPosition) -> Void)?
        var onOpenLibraryLink: ((URL) -> Void)?
        var onOpenAttachment: ((URL) -> Void)?
        private var desired: RenderInput?
        private var displayed: RenderInput?
        private var lastFragment: String?
        private var navigation: WKNavigation?
        private var pageReady = false

        init(attachmentRoot: URL) {
            attachmentImages = AttachmentImageHandler(root: attachmentRoot)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let source = displayed?.text, desired?.text == source,
                  let position = message.body as? String, let block = PreviewSourceBlock(position) else { return }
            onEditBlock?(block, source)
        }

        func request(_ input: RenderInput, in view: WKWebView) {
            guard desired != input else { return }
            desired = input
            renderIfNeeded(in: view)
        }

        private func renderIfNeeded(in view: WKWebView) {
            guard render == nil, navigation == nil, desired != displayed else { return }
            render = Task { @MainActor [weak self, weak view] in
                guard let self, let view else { return }
                defer {
                    render = nil
                    if !Task.isCancelled { renderIfNeeded(in: view) }
                }
                if displayed != nil { try? await Task.sleep(for: .milliseconds(50)) }
                guard !Task.isCancelled, let input = desired else { return }

                let fragment: String
                if let lastFragment, input.text == displayed?.text, input.heading == displayed?.heading {
                    fragment = lastFragment
                } else {
                    let source = input.text
                    let heading = input.heading
                    fragment = await Task.detached(priority: .userInitiated) {
                        Markdown.fragment(source, heading: heading)
                    }.value
                }
                guard !Task.isCancelled else { return }
                let styleChanged = input.colors != displayed?.colors || input.size != displayed?.size
                let textChanged = lastFragment != fragment
                if pageReady {
                    if styleChanged || textChanged || input.liveEditing != displayed?.liveEditing {
                        do {
                            try await updatePage(view, input: input, fragment: fragment,
                                                 styleChanged: styleChanged, textChanged: textChanged)
                        } catch {
                            guard !Task.isCancelled else { return }
                            loadPage(view, input: input, fragment: fragment)
                        }
                    }
                } else {
                    loadPage(view, input: input, fragment: fragment)
                }
                displayed = input
                lastFragment = fragment
            }
        }

        private func loadPage(_ view: WKWebView, input: RenderInput, fragment: String) {
            pageReady = false
            let html = Markdown.page(fragment: fragment, colors: input.colors, size: input.size,
                                     liveEditing: input.liveEditing)
            navigation = view.loadHTMLString(html, baseURL: nil)
        }

        private func updatePage(_ view: WKWebView, input: RenderInput, fragment: String,
                                styleChanged: Bool, textChanged: Bool) async throws {
            let colors = input.colors
            let hex = PreviewColors.hex
            let style: [String: String] = styleChanged ? [
                "--ink": hex(colors.ink), "--muted": hex(colors.muted), "--accent": hex(colors.accent),
                "--rule": hex(colors.border), "--tint": hex(colors.tint), "--code": hex(colors.code),
                "color-scheme": colors.dark ? "dark" : "light"
            ] : [:]
            _ = try await view.callAsyncJavaScript("""
                const position = window.scrollY;
                if (textChanged) {
                    document.body.innerHTML = fragment;
                    globalThis.fieldnoteProviderLinks();
                }
                for (const [key, value] of Object.entries(style)) {
                    document.documentElement.style.setProperty(key, value);
                }
                if (styleChanged) {
                    document.body.style.backgroundColor = background;
                    document.body.style.fontSize = size + "px";
                }
                if (textChanged || document.body.classList.contains("fieldnote-editable") !== liveEditing) {
                    globalThis.fieldnoteEnableBlockEditing(liveEditing);
                }
                window.scrollTo(0, position);
                """, arguments: [
                    "fragment": textChanged ? fragment : "", "textChanged": textChanged,
                    "style": style, "styleChanged": styleChanged, "background": hex(colors.paper),
                    "size": input.size, "liveEditing": input.liveEditing
                ], in: nil, contentWorld: .defaultClient)
        }

        func webView(_ webView: WKWebView, didFinish completed: WKNavigation!) {
            guard completed === navigation else { return }
            navigation = nil
            pageReady = true
            renderIfNeeded(in: webView)
        }

        func webView(_ webView: WKWebView, didFail failed: WKNavigation!, withError error: Error) {
            finishFailedNavigation(failed, in: webView)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation failed: WKNavigation!, withError error: Error) {
            finishFailedNavigation(failed, in: webView)
        }

        private func finishFailedNavigation(_ failed: WKNavigation?, in view: WKWebView) {
            guard failed === navigation else { return }
            navigation = nil
            renderIfNeeded(in: view)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { decisionHandler(.cancel); return }
            if url.scheme == "about" {
                decisionHandler(.allow)
                return
            }
            if action.navigationType == .linkActivated {
                if url.scheme == "fieldnote-task", url.host == "offset", let offset = Int(url.lastPathComponent) {
                    if desired?.text == displayed?.text { onToggle?(Markdown.TaskPosition(offset: offset)) }
                } else if url.scheme == "fieldnote" {
                    onOpenLibraryLink?(url)
                } else if url.scheme == MediaAttachment.scheme {
                    onOpenAttachment?(url)
                } else if ["https", "http", "mailto"].contains(url.scheme ?? "") {
                    NSWorkspace.shared.open(url)
                }
            }
            decisionHandler(.cancel)
        }
    }
}
