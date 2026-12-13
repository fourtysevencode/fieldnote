import AppKit

@main struct JournalHarness {
    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let library = Library(root: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
        await library.load(migrating: nil)
        precondition(library.isReady)
        let ws = Workspace(library: library)
        switch CommandLine.arguments[2] {
        case "seed":
            // Mirror the pre-Journal layout, including a similarly titled regular channel.
            let server = library.saveFolder(named: "Journal", existing: nil, icon: "book.closed.fill")!
            let legacy = library.create(title: "2024-02-29", body: "Original", folder: server.id)
            library.create(title: "2024-02-29", body: "Other")
            library.storeSettings(LibrarySettings(lastNote: legacy.id, mcpEnabled: false, journalServerID: server.id))
        case "edit":
            ws.restoreFixture()
            exercise(ws)
        case "restore":
            ws.restoreFixture()
            precondition(ws.inJournal && ws.journalProjects.count == 1)
            let project = ws.journalProjects[0]
            precondition(project.name == "Renamed" && project.archived)
            precondition(ws.selected?.body == "Draft text" && ws.selected?.journalDay == "2024-03-10")
            precondition(JournalDay.key(ws.journalDate) == "2024-03-10")
            precondition(ws.selected?.journalProject == project.id)
            precondition(library.cloudRecords()[ws.selectedID!] == nil)
            precondition(!FieldnoteMCP.Access.local.allows(ws.selected!))
            precondition(ws.journalEntries.filter { $0.journalDay == "2024-03-10" }.count == 2)
            precondition(ws.journalEntries.first { $0.body == "Original" }?.journalShared == true)
        default: fatalError("Unknown fixture phase")
        }
        library.flush()
        precondition(library.error == nil)
    }

    @MainActor static func exercise(_ ws: Workspace) {
        let library = ws.library
        precondition(JournalDay.date("2023-02-29") == nil && JournalDay.date("2024-02-30") == nil)
        precondition(JournalDay.date("2024-2-9") == nil && JournalDay.date("bad") == nil)
        let leap = JournalDay.date("2024-02-29")!
        let day = JournalDay.date("2024-03-10")!
        ws.openJournalEntry(for: leap)
        let old = ws.selected!
        precondition(old.body == "Original" && old.journalMCP == true && old.journalShared == true)
        precondition(library.notes.first { $0.body == "Other" }?.journalDay == nil)
        ws.selectJournalDay(day)
        precondition(ws.selected == nil && ws.journalEntries.count == 1)
        ws.navigate(back: true)
        precondition(ws.selectedID == old.id && JournalDay.key(ws.journalDate) == "2024-02-29")
        ws.navigate(back: false)
        precondition(ws.selected == nil && JournalDay.key(ws.journalDate) == "2024-03-10")
        ws.newJournalEntry()
        let personal = ws.selected!
        precondition(!personal.hasJournalContent)
        library.change(personal) { $0.body = "Personal text" }
        precondition(personal.hasJournalContent)
        let project = JournalProject(name: "Project", icon: "book.closed.fill", color: 2)
        ws.journalProjects = [project]
        ws.filterJournal(project.id)
        precondition(ws.journalEntries.isEmpty && ws.selected == nil)
        ws.newJournalEntry()
        let draft = ws.selected!
        library.change(draft) { $0.body = "Draft text"; $0.title = "Renamed-entry" }
        precondition(draft.journalDay == "2024-03-10" && draft.journalProject == project.id)
        ws.filterJournal(JournalProject.personalID)
        precondition(ws.selectedID == personal.id)
        ws.navigate(back: true)
        precondition(ws.selectedID == draft.id && ws.journalFilter == project.id)
        ws.filterJournal(nil)
        precondition(ws.forwardHistory.isEmpty)
        ws.assignJournal(draft, to: nil)
        precondition(draft.journalProject == nil)
        ws.assignJournal(draft, to: project.id)
        ws.journalProjects[0].name = "Renamed"
        ws.journalProjects[0].archived = true
        library.change(personal, immediate: true) { $0.trashed = true }
        precondition(!ws.journalEntries.contains { $0.id == personal.id })
        library.change(personal, immediate: true) { $0.trashed = false }
        precondition(library.cloudRecords()[draft.id] == nil)
        for access in [FieldnoteMCP.Access.local, .online(.full), .online(.readOnly([draft.id]))] {
            precondition(!access.allows(draft))
        }
        library.change(personal, immediate: true) { $0.journalShared = true }
        precondition(library.cloudRecords()[personal.id]?.fields["journalDay"]?.text == "2024-03-10")
        precondition(!FieldnoteMCP.Access.online(.full).allows(personal))
        library.change(personal, immediate: true) { $0.journalMCP = true }
        precondition(FieldnoteMCP.Access.online(.full).allows(personal))
        precondition(!FieldnoteMCP.Access.online(.readOnly([old.id])).allows(personal))
        ws.open(draft)
    }
}
