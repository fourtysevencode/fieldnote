import SwiftUI

struct JournalSidebar: View {
    @Bindable var workspace: Workspace
    let palette: Palette
    let keyboardPane: FocusState<WorkspaceFocus?>.Binding
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var editing: JournalProject?
    @ViewState private var yearView = false
    @ViewState private var page: Date?
    @ViewState private var slideEdge: Edge = .trailing
    @ViewState private var today = Date.now

    private var date: Date { page ?? workspace.journalDate }
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.locale = .autoupdatingCurrent
        result.timeZone = .autoupdatingCurrent
        return result
    }
    private var project: JournalProject? { workspace.journalProjects.first { $0.id == workspace.journalFilter } }
    private var filterName: String { project?.name ?? (workspace.journalFilter == nil ? "All entries" : "Personal") }

    var body: some View {
        let entries = workspace.journalEntries
        let counts = entries.reduce(into: [String: Int]()) { result, note in
            if let key = note.journalDay, note.hasJournalContent {
                result[key, default: 0] += 1
            }
        }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Journal").font(.system(size: 23, weight: .semibold, design: .serif))
                    .tracking(-0.45).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Today") { select(.now) }
                    .font(.system(size: 12, weight: .medium))
                    .buttonStyle(.plain).foregroundStyle(palette.accent)
                    .help("Show today’s entries")
                Button { workspace.newJournalEntry() } label: {
                    Image(systemName: "square.and.pencil").font(.system(size: 14, weight: .medium))
                }
                .buttonStyle(ChromeStyle(palette: palette)).help("New Entry (⌘N)")
                .accessibilityLabel("New entry")
            }
            .padding(.leading, 16).padding(.trailing, 9).padding(.top, 18).padding(.bottom, 16)
            monthBar
            Group {
                if yearView { yearGrid(counts) }
                else { monthGrid(counts) }
            }
            .id(calendar.component(.year, from: date) * 13 + (yearView ? 0 : calendar.component(.month, from: date)))
            .transition(.push(from: slideEdge))
            .frame(height: 200, alignment: .top)
            .padding(.horizontal, 10)
            .clipped()
            .background(JournalSwipe { direction in step(direction) })
            projectMenu.padding(.horizontal, 14).padding(.vertical, 12)
            entryList(entries)
            if keyboardPane.wrappedValue == .list {
                HStack(spacing: 5) {
                    KeyHint(text: "← ↑ ↓ →", palette: palette)
                    Text(yearView ? "Month" : "Day")
                    KeyHint(text: "⌥↑ ↓", palette: palette)
                    Text("Entry")
                }
                .font(.system(size: 10.5, weight: .medium)).foregroundStyle(palette.soft)
                .padding(.horizontal, 13).frame(height: 34)
            }
        }
        .background(palette.list)
        .focusable()
        .focusEffectDisabled()
        .focused(keyboardPane, equals: .list)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], action: navigate)
        .onKeyPress(.return) {
            if yearView { yearView = false }
            else if page != nil { select(date) }
            else if workspace.selected == nil { workspace.newJournalEntry() }
            else { workspace.focus(.editor) }
            return .handled
        }
        .onKeyPress(.escape) {
            guard yearView || page != nil else { return .ignored }
            page = nil
            yearView = false
            return .handled
        }
        .onChange(of: workspace.journalDate) { page = nil; yearView = false }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .now }
        .sheet(isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            if let editing { JournalProjectEditor(workspace: workspace, palette: palette, project: editing) }
        }
    }

    private func select(_ day: Date) {
        yearView = false
        page = nil
        workspace.selectJournalDay(day)
        keyboardPane.wrappedValue = .list
    }

    private func navigate(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.intersection([.command, .control, .shift]).isEmpty else { return .ignored }
        let forward = press.key == .rightArrow || press.key == .downArrow
        let sign = forward ? 1 : -1
        let vertical = press.key == .upArrow || press.key == .downArrow
        if press.modifiers.contains(.option) {
            if vertical {
                let notes = workspace.journalEntries
                guard !notes.isEmpty else { return .handled }
                let index = notes.firstIndex { $0.id == workspace.selectedID } ?? -sign
                open(notes[min(notes.count - 1, max(0, index + sign))])
            } else { step(sign, animated: false) }
        } else if yearView {
            page = calendar.date(byAdding: .month, value: sign * (vertical ? 3 : 1), to: date)
        } else if let day = calendar.date(byAdding: .day, value: sign * (vertical ? 7 : 1), to: date) {
            select(day)
        }
        return .handled
    }

    private func open(_ note: Note) {
        page = nil
        yearView = false
        workspace.open(note)
    }

    private func step(_ direction: Int, animated: Bool = true) {
        slideEdge = direction > 0 ? .trailing : .leading
        let next = calendar.date(byAdding: yearView ? .year : .month, value: direction, to: date)
        withAnimation(reduceMotion || !animated ? nil : .easeOut(duration: 0.18)) { page = next }
    }

    private var monthLabel: String {
        var style = Date.FormatStyle().month(.wide).year()
        style.calendar = calendar
        return date.formatted(style)
    }

    private var monthBar: some View {
        HStack(spacing: 0) {
            Button { yearView.toggle() } label: {
                HStack(spacing: 5) {
                    Text(yearView ? String(calendar.component(.year, from: date)) : monthLabel)
                    Image(systemName: yearView ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(palette.soft)
                }
            }
            .buttonStyle(.plain).font(.system(size: 13, weight: .semibold))
            .help(yearView ? "Show month" : "Show year")
            Spacer(minLength: 0)
            ForEach([-1, 1], id: \.self) { direction in
                let label = (direction < 0 ? "Previous " : "Next ") + (yearView ? "year" : "month")
                Button { step(direction) } label: {
                    Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(ChromeStyle(palette: palette)).help(label).accessibilityLabel(label)
            }
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.bottom, 4)
    }

    private func monthGrid(_ counts: [String: Int]) -> some View {
        let cal = calendar
        let start = cal.dateInterval(of: .month, for: date)?.start ?? date
        let leading = (cal.component(.weekday, from: start) - cal.firstWeekday + 7) % 7
        let days = cal.range(of: .day, in: .month, for: date)?.count ?? 0
        let names = cal.veryShortStandaloneWeekdaySymbols
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
            ForEach(0..<7, id: \.self) { column in
                Text(names[(cal.firstWeekday - 1 + column) % 7])
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(palette.soft)
                    .frame(height: 20).accessibilityHidden(true)
            }
            ForEach(0..<(leading + days), id: \.self) { slot in
                if slot < leading { Color.clear.frame(height: 30) }
                else if let day = cal.date(byAdding: .day, value: slot - leading, to: start) {
                    JournalDayButton(day: day, number: slot - leading + 1, count: counts[JournalDay.key(day), default: 0],
                                     selected: cal.isDate(day, inSameDayAs: workspace.journalDate),
                                     today: cal.isDate(day, inSameDayAs: today), palette: palette) { select(day) }
                }
            }
        }
    }

    private func yearGrid(_ counts: [String: Int]) -> some View {
        let cal = calendar
        let start = cal.dateInterval(of: .year, for: date)?.start ?? date
        let monthCounts = counts.reduce(into: [String: Int]()) { $0[String($1.key.prefix(7)), default: 0] += $1.value }
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
            ForEach(0..<12, id: \.self) { index in
                if let month = cal.date(byAdding: .month, value: index, to: start) {
                    let count = monthCounts[String(JournalDay.key(month).prefix(7)), default: 0]
                    let active = cal.isDate(month, equalTo: date, toGranularity: .month)
                    Button { page = month; yearView = false } label: {
                        VStack(spacing: 2) {
                            Text(cal.shortStandaloneMonthSymbols[index]).font(.system(size: 12, weight: .semibold))
                            Text(count == 0 ? "—" : String(count)).font(.system(size: 11))
                                .foregroundStyle(count == 0 ? palette.soft : palette.accent)
                        }
                        .frame(maxWidth: .infinity, minHeight: 45)
                        .background(active ? palette.tint : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(cal.standaloneMonthSymbols[index])
                    .accessibilityValue("\(count) \(count == 1 ? "entry" : "entries")")
                }
            }
        }
    }

    private var projectMenu: some View {
        Menu {
            Button("All entries") { workspace.filterJournal(nil) }
            Button("Personal") { workspace.filterJournal(JournalProject.personalID) }
            ForEach(workspace.journalProjects.filter { !$0.archived }, id: \.id) { item in
                Button { workspace.filterJournal(item.id) } label: { Label(item.name, systemImage: item.icon) }
            }
            Divider()
            Button("New Project…") { editing = JournalProject(name: "", icon: "folder.fill", color: 0) }
            if let project { Button("Edit Project…") { editing = project } }
            if workspace.journalProjects.contains(where: \.archived) {
                Menu("Archived Projects") {
                    ForEach(workspace.journalProjects.filter(\.archived), id: \.id) { item in
                        Button(item.name) { workspace.filterJournal(item.id) }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: project?.icon ?? (workspace.journalFilter == nil ? "books.vertical" : "person"))
                    .foregroundStyle(project.map { palette.folderColor($0.color) } ?? palette.accent)
                Text(filterName).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(palette.soft)
                Spacer()
            }
            .font(.system(size: 12, weight: .semibold))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .help("Filter or edit projects")
    }

    private func entryList(_ entries: [Note]) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if entries.isEmpty {
                        Text("No entries yet").font(.system(size: 12)).foregroundStyle(palette.soft)
                            .padding(.horizontal, 7)
                    }
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, note in
                        if index == 0 || entries[index - 1].journalDay != note.journalDay {
                            Text(dayLabel(note.journalDay))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(palette.soft)
                                .padding(.leading, 7).padding(.top, index == 0 ? 2 : 10)
                                .accessibilityAddTraits(.isHeader)
                        }
                        JournalEntryButton(note: note, palette: palette, selected: note.id == workspace.selectedID,
                                           project: workspace.journalProjects.first { $0.id == note.journalProject }) {
                            open(note)
                        }
                        .contextMenu {
                            Menu("Assign to Project") {
                                Button("Personal") { workspace.assignJournal(note, to: nil) }
                                ForEach(workspace.journalProjects.filter { !$0.archived }, id: \.id) { item in
                                    Button(item.name) { workspace.assignJournal(note, to: item.id) }
                                }
                            }
                            Button("Copy Entry Link") { workspace.copyChannelLink(note) }
                            Button("Export Markdown…") { open(note); workspace.exportPanel() }
                            Divider()
                            Button("Move to Trash", role: .destructive) { open(note); workspace.trashOrRestore() }
                        }
                        .id(note.id)
                    }
                }
                .padding(.horizontal, 9).padding(.bottom, 12)
            }
            .onChange(of: workspace.selectedID, initial: true) { _, id in if let id { reader.scrollTo(id) } }
        }
    }

    private func dayLabel(_ key: String?) -> String {
        guard let key, let day = JournalDay.date(key) else { return "Undated" }
        if calendar.isDate(day, inSameDayAs: today) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(date: .abbreviated, time: .omitted)
    }
}

private struct JournalDayButton: View {
    let day: Date
    let number: Int
    let count: Int
    let selected: Bool
    let today: Bool
    let palette: Palette
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewState private var hovering = false

    var body: some View {
        let strong = palette.theme == .highContrast || contrast == .increased
        let size: CGFloat = strong ? CGFloat(2 + min(count, 4)) : 4
        let density = [0.0, 0.35, 0.55, 0.75, 1.0][min(count, 4)]
        let value = "\(count) \(count == 1 ? "entry" : "entries")"
        Button(action: action) {
            ZStack(alignment: .bottom) {
                Text(String(number))
                    .font(.system(size: 12, weight: today || selected ? .bold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(today || selected ? palette.accent : palette.ink)
                    .frame(width: 28, height: 22)
                    .background(selected ? palette.tint : (hovering ? palette.hovering : .clear),
                                in: RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        if today { RoundedRectangle(cornerRadius: 6).strokeBorder(palette.accent, lineWidth: 1) }
                    }
                    .padding(.bottom, 7)
                Circle().fill(palette.accent).frame(width: size, height: size)
                    .opacity(strong && count > 0 ? 1 : density)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: count)
            }
            .frame(maxWidth: .infinity, minHeight: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }.help(value)
        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
        .accessibilityValue((today ? "Today, " : "") + value)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct JournalEntryButton: View {
    let note: Note
    let palette: Palette
    let selected: Bool
    let project: JournalProject?
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let project {
                    Image(systemName: project.icon).font(.system(size: 11))
                        .foregroundStyle(palette.folderColor(project.color))
                        .accessibilityLabel(project.name)
                }
                Text(note.title.isEmpty || note.title == note.journalDay ?
                     (note.body.isEmpty ? "New entry" : note.summary) : note.title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text(note.created, style: .time).font(.system(size: 10.5)).foregroundStyle(palette.soft).fixedSize()
            }
            .padding(.horizontal, 8).frame(minHeight: 32)
            .background(selected ? palette.tint : (hovering ? palette.hovering : .clear), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct JournalProjectEditor: View {
    let workspace: Workspace
    let palette: Palette
    @ViewState var project: JournalProject
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = workspace.journalProjects.firstIndex { $0.id == project.id }
        let duplicate = ["Personal", "All entries"].contains { Note.normalized($0) == Note.normalized(name) }
            || workspace.journalProjects.contains { $0.id != project.id && Note.normalized($0.name) == Note.normalized(name) }
        VStack(alignment: .leading, spacing: 16) {
            Text(existing == nil ? "New Project" : "Edit Project")
                .font(.system(size: 21, weight: .semibold, design: .serif))
            TextField("Project name", text: $project.name)
            if duplicate { Text("This name is already in use.").foregroundStyle(.secondary) }
            Picker("Symbol", selection: $project.icon) {
                ForEach(Folder.icons, id: \.0) { icon in
                    Label(icon.1, systemImage: icon.0).tag(icon.0)
                }
            }
            HStack(spacing: 10) {
                Text("Color")
                ForEach(0..<5, id: \.self) { number in
                    Button { project.color = number } label: {
                        Circle().fill(palette.folderColor(number)).frame(width: 18, height: 18)
                            .overlay {
                                if project.color == number {
                                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(palette.onButton)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(["Purple", "Orange", "Green", "Blue", "Pink"][number])
                    .accessibilityAddTraits(project.color == number ? .isSelected : [])
                }
            }
            if existing != nil { Toggle("Archive project", isOn: $project.archived) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    project.name = name
                    if let existing { workspace.journalProjects[existing] = project }
                    else { workspace.journalProjects.append(project) }
                    workspace.filterJournal(project.archived ? nil : project.id)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(name.isEmpty || duplicate)
            }
        }
        .padding(22).frame(width: 340)
    }
}

// Handle one horizontal trackpad gesture per page and leave vertical scrolling alone.
private struct JournalSwipe: NSViewRepresentable {
    let move: (Int) -> Void
    final class Receiver: NSView {
        var monitor: Any?
        var offset: CGFloat = 0
        var fired = false
        var move: ((Int) -> Void)?
    }

    func makeNSView(context: Context) -> Receiver {
        let view = Receiver()
        view.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak view] event in
            guard let view, let window = view.window, window === event.window, window.isKeyWindow,
                  event.momentumPhase.isEmpty, event.hasPreciseScrollingDeltas,
                  view.bounds.contains(view.convert(event.locationInWindow, from: nil)) else { return event }
            if event.phase.contains(.began) { view.offset = 0; view.fired = false }
            guard !view.fired, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return event }
            view.offset += event.scrollingDeltaX
            if abs(view.offset) > 45 {
                view.fired = true
                view.move?(view.offset < 0 ? 1 : -1)
            }
            return event
        }
        return view
    }

    func updateNSView(_ view: Receiver, context: Context) { view.move = move }
    static func dismantleNSView(_ view: Receiver, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
    }
}
