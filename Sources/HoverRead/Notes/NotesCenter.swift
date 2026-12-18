import AppKit
import Combine
import HoverReadCore
import UniformTypeIdentifiers

/// Keeps the notes: passages you saved while reading, with what you asked Gemini about them.
/// Stored in `~/Library/Application Support/HoverRead/notes.sqlite`, never synced.
@MainActor
final class NotesCenter: ObservableObject {
    enum Grouping: String, CaseIterable { case day, source }

    /// The notes shown: all of them, or those matching `query`.
    @Published private(set) var notes: [Note] = []
    @Published var query = "" { didSet { refresh() } }
    @Published var selection: Set<UUID> = []
    @Published var grouping: Grouping {
        didSet { UserDefaults.standard.set(grouping.rawValue, forKey: "notesGrouping") }
    }
    /// Notes just deleted, for the Undo banner.
    @Published private(set) var lastDeleted: [Note] = []
    /// A storage problem, shown in the window instead of the list.
    @Published private(set) var failure: String?
    @Published private(set) var total = 0

    var onSpeak: (Note) -> Void = { _ in }
    var onAsk: (Note) -> Void = { _ in }

    private let store: NoteStore?
    var storeURL: URL? { store?.url }
    private lazy var window = NotesWindowController(center: self)

    init(storeURL: URL? = nil) {
        let url = storeURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HoverRead/notes.sqlite")
        grouping = Grouping(rawValue: UserDefaults.standard.string(forKey: "notesGrouping") ?? "") ?? .day
        do {
            store = try NoteStore(url: url)
        } catch {
            store = nil
            failure = error.localizedDescription
        }
        refresh()
    }

    func refresh() {
        guard let store else { return }
        do {
            notes = try store.search(query)
            total = store.count
            selection = selection.intersection(notes.map(\.id))
        } catch {
            failure = error.localizedDescription
        }
    }

    func note(_ id: UUID) -> Note? { notes.first { $0.id == id } ?? (try? store?.note(id: id)) ?? nil }

    // MARK: - Adding

    /// Saves a selection as a note. Saving the same text from the same place again keeps the one you have.
    @discardableResult
    func add(_ sel: CapturedSelection, exchanges: [NoteExchange] = []) -> (note: Note, isNew: Bool)? {
        let raw = sel.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, let store else { return nil }
        if var existing = ((try? store.all()) ?? []).first(where: { $0.raw == raw && $0.appName == sel.appName }) {
            if !exchanges.isEmpty {
                existing.exchanges += exchanges
                existing.updated = Date()
                save(existing)
            }
            return (existing, false)
        }
        let note = Note(raw: raw, filtered: SmartFilter.apply(raw, mode: .smart), appName: sel.appName,
                        bundleID: sel.bundleID, windowTitle: sel.windowTitle, pageTitle: sel.pageTitle,
                        url: sel.url, exchanges: exchanges)
        save(note)
        return (note, true)
    }

    /// Saves text that didn't come from a selection, such as a practice reflection.
    @discardableResult
    func add(text: String, title: String, appName: String = "HoverRead", tags: [String] = []) -> Note? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, store != nil else { return nil }
        let note = Note(raw: raw, filtered: raw, appName: appName, pageTitle: title, tags: tags)
        save(note)
        return note
    }

    func save(_ note: Note) {
        do { try store?.save(note) } catch { failure = error.localizedDescription }
        refresh()
    }

    /// Adds questions and answers to a note you already have.
    func append(_ exchanges: [NoteExchange], to id: UUID) {
        guard var n = note(id) else { return }
        n.exchanges += exchanges
        n.updated = Date()
        save(n)
    }

    // MARK: - Changing

    func togglePin(_ id: UUID) {
        guard var n = note(id) else { return }
        n.pinned.toggle()
        save(n)
    }

    func delete(_ ids: Set<UUID>, undoManager: UndoManager? = nil) {
        let gone = ids.compactMap { note($0) }
        guard !gone.isEmpty else { return }
        for n in gone { try? store?.delete(id: n.id) }
        lastDeleted = gone
        selection.subtract(ids)
        refresh()
        undoManager?.registerUndo(withTarget: self) { center in
            MainActor.assumeIsolated { center.restore(gone) }
        }
        undoManager?.setActionName(gone.count == 1 ? "Delete Note" : "Delete Notes")
    }

    func undoDelete() { restore(lastDeleted) }

    private func restore(_ notes: [Note]) {
        for n in notes { try? store?.save(n) }
        if notes == lastDeleted { lastDeleted = [] }
        selection = Set(notes.map(\.id))
        refresh()
    }

    func dismissUndo() { lastDeleted = [] }

    // MARK: - Markdown

    func copyMarkdown(_ ids: Set<UUID>) {
        let chosen = ordered(ids)
        guard !chosen.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(chosen.count == 1 ? NoteMarkdown.note(chosen[0], heading: "#") : NoteMarkdown.document(chosen),
                                       forType: .string)
    }

    /// Exports the notes with these ids, or every note when `ids` is nil, to a Markdown file.
    func export(_ ids: Set<UUID>?) {
        let chosen = ids.map(ordered) ?? ((try? store?.all()) ?? [])
        guard !chosen.isEmpty else { NSSound.beep(); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        let stamp = Date().formatted(.iso8601.year().month().day())
        panel.nameFieldStringValue = chosen.count == 1
            ? String(ObsidianNote.cleanName(chosen[0].title).prefix(60)) + ".md"
            : "HoverRead notes \(stamp).md"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = chosen.count == 1 ? NoteMarkdown.note(chosen[0], heading: "#") : NoteMarkdown.document(chosen)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Newest first, as the list shows them.
    private func ordered(_ ids: Set<UUID>) -> [Note] {
        let all: [Note] = (try? store?.all()) ?? []
        return all.filter { ids.contains($0.id) }
    }

    // MARK: - Window

    func openWindow(select id: UUID? = nil) {
        if let id {
            query = ""
            selection = [id]
        }
        window.show()
    }

    var isWindowVisible: Bool { window.isVisible }
}
