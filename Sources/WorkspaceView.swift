import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Use the SwiftUI property wrapper on toolchains that ship without SwiftUIMacros.
typealias ViewState<Value> = State<Value>

struct KeyHint: View {
    let text: String
    let palette: Palette
    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(palette.muted)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(palette.hovering, in: RoundedRectangle(cornerRadius: 4))
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(palette.border, lineWidth: 1) }
            .fixedSize()
            .accessibilityHidden(true)
    }
}

struct ChromeStyle: ButtonStyle {
    let palette: Palette
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        ChromeBody(configuration: configuration, palette: palette, prominent: prominent)
    }

    private struct ChromeBody: View {
        let configuration: Configuration
        let palette: Palette
        let prominent: Bool
        @ViewState private var hover = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .padding(.horizontal, prominent ? 11 : 7)
                .frame(minWidth: 29, minHeight: 28)
                .foregroundStyle(prominent ? palette.onButton : palette.muted)
                .background {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(prominent ? palette.button : (hover || configuration.isPressed ? palette.hovering : .clear))
                }
                .opacity(configuration.isPressed ? 0.74 : 1)
                .contentShape(RoundedRectangle(cornerRadius: 7))
                .onHover { value in
                    if reduceMotion { hover = value }
                    else { withAnimation(.easeOut(duration: 0.12)) { hover = value } }
                }
        }
    }
}

struct WindowMaterial: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    var withinWindow = false
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = withinWindow ? .withinWindow : .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct WorkspaceView: View {
    @Bindable var workspace: Workspace
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var keyboardPane: WorkspaceFocus?
    @ViewState private var dropping = false

    private var palette: Palette {
        Palette(theme: workspace.theme, systemDark: scheme == .dark, blackAccent: workspace.blackAccent)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().overlay(palette.border)
            HStack(spacing: 0) {
                if workspace.library.isReady && !workspace.focusMode && workspace.sidebarVisible {
                    ServerRail(workspace: workspace, palette: palette, hasFocus: keyboardPane == .sidebar)
                        .frame(width: 64)
                        .focusable()
                        .focusEffectDisabled()
                        .focused($keyboardPane, equals: .sidebar)
                        .onKeyPress(.upArrow) { workspace.cycleSidebar(-1); return .handled }
                        .onKeyPress(.downArrow) { workspace.cycleSidebar(1); return .handled }
                        .onKeyPress(.return) { workspace.focus(.list); return .handled }
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    divider
                }
                if workspace.library.isReady && !workspace.focusMode {
                    if workspace.inJournal {
                        JournalSidebar(workspace: workspace, palette: palette, keyboardPane: $keyboardPane)
                            .frame(width: 265)
                    } else {
                        NoteList(workspace: workspace, palette: palette, hasFocus: keyboardPane == .list)
                            .frame(width: 265)
                            .focusable()
                            .focusEffectDisabled()
                            .focused($keyboardPane, equals: .list)
                            .onKeyPress(.upArrow) { workspace.cycleNotes(-1); return .handled }
                            .onKeyPress(.downArrow) { workspace.cycleNotes(1); return .handled }
                            .onKeyPress(.return) { workspace.openHighlighted(); return .handled }
                            .onKeyPress(.rightArrow) { workspace.focus(.editor); return .handled }
                            .transition(.opacity)
                    }
                    divider
                }
                if !workspace.library.isReady {
                    libraryStatus
                } else if let note = workspace.selected {
                    NoteDetail(workspace: workspace, note: note, palette: palette)
                        .id(note.id)
                } else if workspace.inJournal {
                    VStack(alignment: .leading, spacing: 21) {
                        Text(workspace.journalDate.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
                            .font(.system(size: 32, weight: .semibold, design: .serif))
                        Button("Start writing…") { workspace.newJournalEntry() }
                            .font(.system(size: CGFloat(workspace.fontSize), design: .monospaced))
                            .buttonStyle(.plain).foregroundStyle(palette.soft).help("New Entry (⌘N)")
                    }
                    .padding(45).frame(maxWidth: 802, maxHeight: .infinity, alignment: .topLeading)
                    .frame(maxWidth: .infinity)
                } else {
                    emptyDetail
                }
            }
            .background(palette.paper)
        }
        .background(palette.paper)
        .allowsHitTesting(!workspace.searchPresented)
        .accessibilityHidden(workspace.searchPresented)
        .overlay(alignment: .top) {
            if workspace.searchPresented {
                ZStack(alignment: .top) {
                    Color.black.opacity(palette.dark ? 0.43 : 0.26)
                        .contentShape(Rectangle())
                        .onTapGesture { workspace.dismissSearch() }
                        .accessibilityHidden(true)
                    QuickSearch(workspace: workspace, palette: palette)
                        .padding(.top, 92)
                        .transition(.offset(y: -8).combined(with: .opacity))
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: workspace.searchPresented)
        .ignoresSafeArea(.container, edges: .top)
        .foregroundStyle(palette.ink)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.20), value: workspace.focusMode)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.20), value: workspace.sidebarVisible)
        .onChange(of: workspace.focusRequest) { _, request in
            guard let request else { return }
            switch request.target {
            case .sidebar, .list:
                DispatchQueue.main.async { keyboardPane = request.target }
            default: break
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let notice = workspace.notice {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.accent)
                    Text(notice).font(.system(size: 13, weight: .medium))
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(palette.border, lineWidth: 1) }
                .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
                .padding(18)
                .transition(.offset(y: 8).combined(with: .opacity))
                .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: workspace.notice)
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(palette.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(5)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping, perform: acceptDrop)
        .task(id: workspace.cloudSync.account?.id) {
            if !FieldnoteLocation.isTestBuild {
                await workspace.reminderBook.refreshGoogle(workspace.googleCalendar, libraryRoot: workspace.library.root)
            }
        }
        .sheet(item: $workspace.sheet) { sheet in
            WorkspaceDialog(workspace: workspace, palette: palette, sheet: sheet)
        }
        .alert("Fieldnote", isPresented: Binding(
            get: { workspace.library.error != nil },
            set: { if !$0 { workspace.library.error = nil } }
        )) {
            Button("OK", role: .cancel) { workspace.library.error = nil }
        } message: { Text(workspace.library.error ?? "") }
        .alert(
            workspace.confirmation == .deleteFolder ? "Delete this server?" : "Delete this channel permanently?",
            isPresented: Binding(
                get: { workspace.confirmation != nil },
                set: { if !$0 { workspace.confirmation = nil } }
            ),
            presenting: workspace.confirmation
        ) { removal in
            Button("Delete", role: .destructive) { workspace.confirmRemoval(removal) }
            Button("Cancel", role: .cancel) {}
        } message: { removal in
            Text(removal == .deleteFolder ? "Its channels will still be available in All Channels." : "This channel will be removed from your library.")
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                ForEach([true, false], id: \.self) { back in
                    let unavailable = back ? workspace.backHistory.isEmpty : workspace.forwardHistory.isEmpty
                    Button { workspace.navigate(back: back) } label: {
                        Image(systemName: back ? "chevron.left" : "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(ChromeStyle(palette: palette))
                    .disabled(unavailable)
                    .opacity(unavailable ? 0.35 : 1)
                    .accessibilityLabel(back ? "Back" : "Forward")
                    .help(back ? "Back (⌘[)" : "Forward (⌘])")
                }
                Button {
                    if workspace.focusMode { workspace.focusMode = false; workspace.sidebarVisible = true }
                    else { workspace.sidebarVisible.toggle() }
                } label: {
                    Image(systemName: "sidebar.left").font(.system(size: 14, weight: .medium))
                }
                .buttonStyle(ChromeStyle(palette: palette))
                .help("Toggle Servers (⌃⌘S)")
                .accessibilityLabel("Toggle sidebar")
                .disabled(!workspace.library.isReady)
            }
            .padding(.leading, 88)
            .frame(width: 188)

            Spacer(minLength: 8)
            Button { workspace.showSearch() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium))
                    Text("Search channels").font(.system(size: 12, weight: .medium))
                    Spacer()
                    KeyHint(text: "⌘K", palette: palette)
                }
                .foregroundStyle(palette.muted)
                .padding(.horizontal, 9)
                .frame(width: 276, height: 30)
                .background(palette.sidebar, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(palette.border, lineWidth: 1) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Quick Search (⌘K)")
            .accessibilityLabel("Open Quick Search")
            .disabled(!workspace.library.isReady)

            Spacer(minLength: 8)
            Menu {
                Picker("Theme", selection: $workspace.theme) {
                    ForEach(Theme.allCases) { theme in
                        Label(theme.rawValue, systemImage: theme.symbol).tag(theme)
                    }
                }
                if workspace.theme == .trueBlack {
                    Menu("True Black Accent") {
                        Picker("Accent", selection: $workspace.blackAccent) {
                            ForEach(BlackAccent.allCases) { accent in Text(accent.rawValue).tag(accent) }
                        }
                    }
                }
            } label: {
                Image(systemName: "paintpalette")
                    .font(.system(size: 15))
                    .foregroundStyle(palette.muted)
                    .frame(width: 26, height: 27)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Color themes")
            .accessibilityLabel("Color themes")
            .disabled(!workspace.library.isReady)

            if workspace.onlineMCP.connection != nil {
                Button { workspace.onlineMCP.stop() } label: {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 15))
                        .foregroundStyle(palette.accent)
                }
                .buttonStyle(ChromeStyle(palette: palette))
                .help("Online MCP is active. Click to stop sharing.")
                .accessibilityLabel("Stop Online MCP")
            }

            Button { workspace.sheet = .shortcuts } label: {
                Image(systemName: "keyboard").font(.system(size: 15))
            }
            .buttonStyle(ChromeStyle(palette: palette))
            .help("Keyboard Shortcuts (⌘/)")
            .accessibilityLabel("Keyboard shortcuts")

            Button { workspace.newNote() } label: {
                Label(workspace.inJournal ? "New Entry" : "New Channel", systemImage: "plus")
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .buttonStyle(ChromeStyle(palette: palette, prominent: true))
            .help(workspace.inJournal ? "New Entry (⌘N)" : "New Channel (⌘N)")
            .disabled(!workspace.library.isReady)
        }
        .padding(.trailing, 16)
        .padding(.top, 2)
        .frame(height: 55)
        .background {
            if palette.solidChrome { palette.bar }
            else { WindowMaterial(material: .titlebar).overlay(palette.bar.opacity(0.91)).allowsHitTesting(false) }
        }
        .zIndex(1)
    }

    private var divider: some View {
        Rectangle().fill(palette.theme == .trueBlack ? Color.clear : palette.border).frame(width: 1)
    }

    private var libraryStatus: some View {
        VStack(spacing: 12) {
            if workspace.library.isLoading {
                ProgressView().controlSize(.small)
                Text("Opening Fieldnote…")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.muted)
            } else if let error = workspace.library.loadError {
                Text("Couldn’t open the library")
                    .font(.system(size: 23, weight: .semibold, design: .serif))
                Text(error)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.muted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 410)
                Button("Try Again") { Task { await workspace.loadLibrary() } }
                    .buttonStyle(ChromeStyle(palette: palette, prominent: true))
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyDetail: some View {
        VStack(spacing: 11) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(palette.accent)
                .frame(width: 58, height: 58)
                .background(palette.tint, in: RoundedRectangle(cornerRadius: 15))
                .accessibilityHidden(true)
            Text(workspace.scope == .trash ? "Trash is empty" : "No channel selected")
                .font(.system(size: 23, weight: .semibold, design: .serif))
            if workspace.scope != .trash {
                Button { workspace.newNote() } label: { Label(workspace.inJournal ? "New Entry" : "New Channel", systemImage: "plus") }
                    .buttonStyle(ChromeStyle(palette: palette, prominent: true))
                    .padding(.top, 3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        let eligible = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        for provider in eligible {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else { url = item as? URL }
                if let url { DispatchQueue.main.async { workspace.importFiles([url]) } }
            }
        }
        return !eligible.isEmpty
    }
}
