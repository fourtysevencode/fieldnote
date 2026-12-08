import AppKit
import SwiftUI

struct QuickSearch: View {
    @Bindable var workspace: Workspace
    let palette: Palette

    var body: some View {
        let results = workspace.searchResults
        let activeID = workspace.searchSelection ?? results.first?.id
        let terms = workspace.tokens
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                QuickSearchInput(workspace: workspace, palette: palette)
                    .frame(height: 31)
                if !workspace.query.isEmpty {
                    Button { workspace.query = ""; workspace.focus(.search) } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 13))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.muted)
                    .accessibilityLabel("Clear search")
                }
                Button { workspace.dismissSearch() } label: {
                    KeyHint(text: "esc", palette: palette)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Quick Search")
            }
            .padding(.horizontal, 18)
            .frame(height: 62)
            rule

            if results.isEmpty {
                Text(terms.isEmpty ? "No channels yet" : "No matching channels")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(workspace.scope == .trash ? "Trash" : (terms.isEmpty ? "Recent channels" : "Channels"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(palette.soft)
                        .padding(.horizontal, 10)
                        .frame(height: 22, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(results) { note in
                                    resultRow(note, terms: terms, active: note.id == activeID)
                                        .id(note.id)
                                }
                            }
                        }
                        .frame(height: CGFloat(min(results.count, 7)) * 47 - 2)
                        .onChange(of: activeID) { _, id in
                            if let id { reader.scrollTo(id) }
                        }
                    }
                }
                .padding(8)
            }
            rule
            HStack(spacing: 7) {
                KeyHint(text: "↑ ↓", palette: palette)
                Text("Navigate")
                KeyHint(text: "↵", palette: palette).padding(.leading, 7)
                Text("Open")
                Spacer()
                Text("\(results.count) \(results.count == 1 ? "channel" : "channels")")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(palette.soft)
            .padding(.horizontal, 16)
            .frame(height: 35)
        }
        .background {
            if palette.solidChrome { palette.bar }
            else { WindowMaterial(material: .popover, withinWindow: true).overlay(palette.bar.opacity(0.89)) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(palette.selectionBorder, lineWidth: 1).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.44), radius: 28, y: 16)
        .frame(width: 574)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quick Search")
    }

    private func resultRow(_ note: Note, terms: [String], active: Bool) -> some View {
        let server = note.folderID.flatMap(workspace.library.folder)
        return Button { workspace.openSearchResult(note) } label: {
            HStack(spacing: 9) {
                Image(systemName: "number")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(active ? palette.accent : palette.soft)
                    .frame(width: 25)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(note.displayTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(terms.isEmpty ? note.summary : note.searchSnippet(terms))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength: 8)
                if let server {
                    Label(server.name, systemImage: server.symbol)
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .foregroundStyle(palette.muted)
                }
                if active {
                    Image(systemName: "return").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 45)
            .contentShape(Rectangle())
            .background(active ? palette.tint : .clear, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(note.channelTitle + (server.map { ", \($0.name)" } ?? ""))
        .accessibilityValue(active ? "Selected" : "")
    }

    private var rule: some View { Rectangle().fill(palette.border).frame(height: 1) }
}

struct QuickSearchInput: NSViewRepresentable {
    @Bindable var workspace: Workspace
    let palette: Palette

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 21, weight: .medium)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityLabel("Search channels")
        field.delegate = context.coordinator
        return field
    }

    func makeCoordinator() -> Coordinator { Coordinator(workspace) }

    func updateNSView(_ field: NSTextField, context: Context) {
        field.textColor = NSColor(palette.ink)
        field.placeholderAttributedString = NSAttributedString(
            string: workspace.scope == .trash ? "Search Trash" : "Search channels",
            attributes: [.foregroundColor: NSColor(palette.muted)]
        )
        if field.stringValue != workspace.query { field.stringValue = workspace.query }
        let request = workspace.focusRequest
        if request?.target == .search, request?.id != context.coordinator.focusID {
            context.coordinator.focusID = request?.id
            DispatchQueue.main.async { [weak field] in
                guard let field, let window = field.window else { return }
                window.makeFirstResponder(field)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let workspace: Workspace
        var focusID: UUID?

        init(_ workspace: Workspace) { self.workspace = workspace }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            workspace.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if textView.hasMarkedText() { return false }
            switch selector {
            case #selector(NSResponder.moveDown(_:)): workspace.cycleSearchResults(1)
            case #selector(NSResponder.moveUp(_:)): workspace.cycleSearchResults(-1)
            case #selector(NSResponder.insertNewline(_:)): workspace.openSearchResult()
            case #selector(NSResponder.cancelOperation(_:)): workspace.dismissSearch()
            default: return false
            }
            return true
        }
    }
}
