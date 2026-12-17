import AppKit
import SwiftUI
import HoverReadCore

/// The notes window: a sidebar of saved passages and the one you picked. It can also dock as a
/// narrow panel on the right edge of the screen, floating over what you read.
@MainActor
final class NotesWindowController: NSObject, NSWindowDelegate {
    private let center: NotesCenter
    private let layout = NotesLayout()
    private var window: NSWindow?
    private var undockedFrame: CGRect?

    init(center: NotesCenter) {
        self.center = center
        super.init()
        layout.toggleDock = { [weak self] in self?.toggleDock() }
    }

    var isVisible: Bool { window?.isVisible == true }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 860, height: 600),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "HoverRead Notes"
            w.isReleasedWhenClosed = false
            w.minSize = CGSize(width: 300, height: 360)
            w.setFrameAutosaveName("HoverReadNotes")
            w.delegate = self
            w.contentView = NSHostingView(rootView: NotesRoot(center: center, layout: layout))
            if !w.setFrameUsingName("HoverReadNotes") { w.center() }
            window = w
        }
        center.refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Docked: 360 pt wide, full height on the right edge of the screen, floating and on every Space.
    private func toggleDock() {
        guard let w = window, let screen = w.screen ?? NSScreen.main else { return }
        layout.docked.toggle()
        if layout.docked {
            undockedFrame = w.frame
            let v = screen.visibleFrame
            w.setFrame(CGRect(x: v.maxX - 360, y: v.minY, width: 360, height: v.height), display: true, animate: true)
            w.level = .floating
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            w.level = .normal
            w.collectionBehavior = []
            if let f = undockedFrame { w.setFrame(f, display: true, animate: true) }
        }
    }

    func windowWillClose(_ notification: Notification) {
        if layout.docked { toggleDock() }
    }
}

@MainActor
final class NotesLayout: ObservableObject {
    @Published var docked = false
    var toggleDock: () -> Void = {}
}

// MARK: - Root

private struct NotesRoot: View {
    @ObservedObject var center: NotesCenter
    @ObservedObject var layout: NotesLayout
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        Group {
            if let failure = center.failure {
                ContentUnavailableView("Notes can't be opened", systemImage: "exclamationmark.triangle", description: Text(failure))
            } else if layout.docked {
                DockedNotes(center: center, layout: layout)
            } else {
                NavigationSplitView {
                    NotesList(center: center)
                        .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 420)
                } detail: {
                    NotesDetail(center: center)
                }
                .searchable(text: $center.query, placement: .sidebar, prompt: "Search notes")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !center.lastDeleted.isEmpty { UndoBanner(center: center) }
        }
        .toolbar {
            ToolbarItemGroup {
                Picker("Group by", selection: $center.grouping) {
                    Text("By day").tag(NotesCenter.Grouping.day)
                    Text("By source").tag(NotesCenter.Grouping.source)
                }
                .pickerStyle(.segmented)
                .help("Group notes by day or by the app they came from")
                Menu {
                    Button("Export selected…") { center.export(center.selection) }.disabled(center.selection.isEmpty)
                    Button("Export all notes…") { center.export(nil) }
                    Divider()
                    Button("Copy selected as Markdown") { center.copyMarkdown(center.selection) }.disabled(center.selection.isEmpty)
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .help("Export notes to Markdown")
                Button { layout.toggleDock() } label: {
                    Label(layout.docked ? "Undock" : "Dock to screen edge",
                          systemImage: layout.docked ? "macwindow" : "sidebar.right")
                }
                .help(layout.docked ? "Back to a normal window" : "Dock as a narrow panel on the right edge of the screen")
            }
        }
        .toolbar(layout.docked ? .hidden : .visible, for: .windowToolbar)
        .onDeleteCommand { center.delete(center.selection, undoManager: undoManager) }
        .frame(minWidth: 300, minHeight: 360)
    }
}

private struct UndoBanner: View {
    @ObservedObject var center: NotesCenter

    var body: some View {
        HStack {
            Image(systemName: "trash")
            Text(center.lastDeleted.count == 1 ? "Note deleted" : "\(center.lastDeleted.count) notes deleted")
            Spacer()
            Button("Undo") { center.undoDelete() }.keyboardShortcut("z", modifiers: .command)
            Button { center.dismissUndo() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .task(id: center.lastDeleted.map(\.id)) {
            try? await Task.sleep(for: .seconds(8))
            center.dismissUndo()
        }
    }
}

// MARK: - Sidebar

private struct NoteGroup: Identifiable {
    let id: String
    let title: String
    let notes: [Note]
}

private struct NotesList: View {
    @ObservedObject var center: NotesCenter
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        List(selection: $center.selection) {
            if center.notes.isEmpty {
                emptyState.listRowSeparator(.hidden)
            }
            ForEach(Self.groups(center.notes, by: center.grouping)) { group in
                Section(group.title) {
                    ForEach(group.notes) { note in
                        NoteRow(note: note).tag(note.id)
                            .contextMenu { NoteMenu(center: center, note: note, undoManager: undoManager) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder private var emptyState: some View {
        if center.query.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("No notes yet").font(.headline)
                Text("Highlight text in any app and click the note button on the HoverRead bar to save it here.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
        } else {
            Text("No notes match “\(center.query)”.").foregroundStyle(.secondary).padding(.vertical, 8)
        }
    }

    /// Pinned notes first; then by day (Today, Yesterday, dates) or by app, newest first inside each.
    static func groups(_ notes: [Note], by grouping: NotesCenter.Grouping) -> [NoteGroup] {
        var out: [NoteGroup] = []
        let pinned = notes.filter(\.pinned)
        if !pinned.isEmpty { out.append(NoteGroup(id: "pinned", title: "Pinned", notes: pinned)) }
        let rest = notes.filter { !$0.pinned }
        switch grouping {
        case .day:
            let cal = Calendar.current
            var order: [Date] = []
            var byDay: [Date: [Note]] = [:]
            for n in rest {
                let day = cal.startOfDay(for: n.created)
                if byDay[day] == nil { order.append(day) }
                byDay[day, default: []].append(n)
            }
            for day in order {
                let title = cal.isDateInToday(day) ? "Today" : cal.isDateInYesterday(day) ? "Yesterday"
                    : day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
                out.append(NoteGroup(id: "d\(day.timeIntervalSince1970)", title: title, notes: byDay[day]!))
            }
        case .source:
            var order: [String] = []
            var byApp: [String: [Note]] = [:]
            for n in rest {
                let app = n.appName.isEmpty ? "Unknown" : n.appName
                if byApp[app] == nil { order.append(app) }
                byApp[app, default: []].append(n)
            }
            for app in order { out.append(NoteGroup(id: "s\(app)", title: app, notes: byApp[app]!)) }
        }
        return out
    }
}

private struct NoteRow: View {
    let note: Note

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(note.raw.replacingOccurrences(of: "\n", with: " "))
                .font(.system(size: 12.5)).lineLimit(3)
            HStack(spacing: 4) {
                if note.pinned { Image(systemName: "pin.fill").foregroundStyle(.orange) }
                Text(note.sourceLine.isEmpty ? "—" : note.sourceLine).lineLimit(1)
                Spacer(minLength: 4)
                if !note.exchanges.isEmpty { Image(systemName: "sparkles").help("Has Gemini answers") }
                Text(note.created, format: .dateTime.hour().minute())
            }
            .font(.system(size: 10.5)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

private struct NoteMenu: View {
    let center: NotesCenter
    let note: Note
    let undoManager: UndoManager?

    var body: some View {
        Button("Speak") { center.onSpeak(note) }
        Button("Ask Gemini…") { center.onAsk(note) }
        Divider()
        Button(note.pinned ? "Unpin" : "Pin") { center.togglePin(note.id) }
        Button("Copy as Markdown") { center.copyMarkdown([note.id]) }
        Button("Export…") { center.export([note.id]) }
        if let url = note.url.flatMap(URL.init(string:)) {
            Button("Open source page") { NSWorkspace.shared.open(url) }
        }
        Divider()
        Button("Delete", role: .destructive) {
            let ids = center.selection.contains(note.id) ? center.selection : [note.id]
            center.delete(ids, undoManager: undoManager)
        }
    }
}

// MARK: - Detail

private struct NotesDetail: View {
    @ObservedObject var center: NotesCenter

    var body: some View {
        if center.selection.count == 1, let id = center.selection.first, let note = center.note(id) {
            NoteDetail(center: center, note: note).id(note.id)
        } else if center.selection.count > 1 {
            VStack(spacing: 12) {
                Text("\(center.selection.count) notes selected").font(.title3)
                HStack {
                    Button("Copy as Markdown") { center.copyMarkdown(center.selection) }
                    Button("Export…") { center.export(center.selection) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(center.total == 0 ? "Your notes appear here" : "Pick a note",
                                   systemImage: "note.text",
                                   description: Text(center.total == 0
                                                     ? "Save passages from any app with the note button on the HoverRead bar."
                                                     : "\(center.total) notes. Search covers the text, its source, tags and Gemini answers."))
        }
    }
}

private struct NoteDetail: View {
    @ObservedObject var center: NotesCenter
    let note: Note
    @State private var editing = false
    @State private var draft = ""
    @State private var tags = ""
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if editing {
                    TextEditor(text: $draft)
                        .font(.system(size: 14))
                        .frame(minHeight: 220)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                    HStack {
                        Spacer()
                        Button("Cancel") { editing = false }.keyboardShortcut(.cancelAction)
                        Button("Save") { saveEdit() }.keyboardShortcut("s", modifiers: .command)
                            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else {
                    Text(note.raw)
                        .font(.system(size: 14))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                tagField
                ForEach(Array(note.exchanges.enumerated()), id: \.offset) { _, e in
                    ExchangeView(exchange: e)
                }
            }
            .padding(20)
            .frame(maxWidth: 720, alignment: .leading)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { center.onSpeak(note) } label: { Label("Speak", systemImage: "play.fill") }
                    .help("Speak this note")
                Button { center.onAsk(note) } label: { Label("Ask Gemini", systemImage: "sparkles") }
                    .help("Ask Gemini about this note")
                Button { startEdit() } label: { Label("Edit", systemImage: "pencil") }
                    .help("Edit the text").disabled(editing)
                Button { center.togglePin(note.id) } label: {
                    Label(note.pinned ? "Unpin" : "Pin", systemImage: note.pinned ? "pin.slash" : "pin")
                }
                .help(note.pinned ? "Unpin" : "Pin to the top")
                Button { center.delete([note.id], undoManager: undoManager) } label: { Label("Delete", systemImage: "trash") }
                    .help("Delete (⌘Z to undo)")
            }
        }
        .onAppear { tags = note.tags.joined(separator: ", ") }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(note.heading).font(.title3.weight(.semibold)).lineLimit(2).textSelection(.enabled)
            HStack(spacing: 6) {
                if !note.appName.isEmpty { Text(note.appName); Text("·") }
                Text(note.created, format: .dateTime.weekday().month().day().hour().minute())
                if note.pinned { Image(systemName: "pin.fill").foregroundStyle(.orange).help("Pinned") }
            }
            .font(.callout).foregroundStyle(.secondary)
            if let link = note.url, let url = URL(string: link) {
                Link(destination: url) {
                    Text(link).lineLimit(1).truncationMode(.middle)
                }
                .font(.callout)
                .help(link)
            }
            Divider().padding(.top, 6)
        }
    }

    private var tagField: some View {
        HStack(spacing: 6) {
            Image(systemName: "tag").foregroundStyle(.secondary)
            TextField("Add tags, separated by commas", text: $tags)
                .textFieldStyle(.plain)
                .onSubmit(saveTags)
        }
        .font(.callout)
        .padding(.top, 4)
        .onDisappear(perform: saveTags)
    }

    private func startEdit() {
        draft = note.raw
        editing = true
    }

    private func saveEdit() {
        var n = note
        n.raw = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        n.filtered = SmartFilter.apply(n.raw, mode: .smart)
        n.updated = Date()
        center.save(n)
        editing = false
    }

    private func saveTags() {
        let parsed = Note.parseTags(tags)
        guard let current = center.note(note.id), parsed != current.tags else { return }
        var n = current
        n.tags = parsed
        n.updated = Date()
        center.save(n)
    }
}

/// A question to Gemini and its answer, as saved with a note.
struct ExchangeView: View {
    let exchange: NoteExchange

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(exchange.question, systemImage: "sparkles")
                .font(.system(size: 12.5, weight: .semibold))
            Text(GeminiMarkdown.render(exchange.answer))
                .font(.system(size: 13))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Docked panel

/// The narrow docked view: a search field and the notes as cards; click a card to read all of it.
private struct DockedNotes: View {
    @ObservedObject var center: NotesCenter
    @ObservedObject var layout: NotesLayout
    @State private var expanded: Set<UUID> = []
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                TextField("Search notes", text: $center.query)
                    .textFieldStyle(.roundedBorder)
                Button { layout.toggleDock() } label: { Image(systemName: "macwindow") }
                    .buttonStyle(.borderless)
                    .help("Undock: back to a normal window")
                    .accessibilityLabel("Undock")
            }
            .padding(10)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10, pinnedViews: .sectionHeaders) {
                    ForEach(NotesList.groups(center.notes, by: center.grouping)) { group in
                        Section {
                            ForEach(group.notes) { note in card(note) }
                        } header: {
                            Text(group.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                                .background(.background)
                        }
                    }
                    if center.notes.isEmpty {
                        Text(center.query.isEmpty ? "No notes yet." : "No matches.").foregroundStyle(.secondary)
                    }
                }
                .padding(10)
            }
        }
    }

    private func card(_ note: Note) -> some View {
        let open = expanded.contains(note.id)
        return VStack(alignment: .leading, spacing: 6) {
            Text(note.raw).font(.system(size: 12.5)).lineLimit(open ? nil : 5).textSelection(.enabled)
            if open {
                ForEach(Array(note.exchanges.enumerated()), id: \.offset) { _, e in ExchangeView(exchange: e) }
            }
            HStack(spacing: 4) {
                if note.pinned { Image(systemName: "pin.fill").foregroundStyle(.orange) }
                Text(note.sourceLine).lineLimit(1)
                Spacer()
                Text(note.created, format: .dateTime.hour().minute())
            }
            .font(.system(size: 10.5)).foregroundStyle(.tertiary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture { if open { expanded.remove(note.id) } else { expanded.insert(note.id) } }
        .contextMenu { NoteMenu(center: center, note: note, undoManager: undoManager) }
    }
}

// MARK: - Developer snapshots

/// `HoverRead --render-notes <dir>`: draws the notes window (normal and docked) to PNGs, with sample notes.
@MainActor
enum NotesSnapshots {
    static func render(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = dir.appendingPathComponent("notes.sqlite")
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(at: URL(fileURLWithPath: db.path + suffix)) }
        let center = NotesCenter(storeURL: db)
        let now = Date()
        let samples: [Note] = [
            Note(raw: "When working with flexbox you need to think in terms of two axes — the main axis and the cross axis. The main axis is defined by the flex-direction property, and the cross axis runs perpendicular to it.",
                 filtered: "", appName: "Safari", windowTitle: "Basic concepts of flexbox", pageTitle: "Basic concepts of flexbox - CSS | MDN",
                 url: "https://developer.mozilla.org/en-US/docs/Web/CSS/CSS_flexible_box_layout/Basic_concepts_of_flexbox",
                 created: now.addingTimeInterval(-1_200), tags: ["css", "layout"],
                 exchanges: [NoteExchange(question: "Explain", answer: "Flexbox lays items out along **one axis at a time**.\n\n- The *main axis* follows `flex-direction` (a row by default).\n- The *cross axis* is at right angles to it, so `align-items` works across it.")]),
            Note(raw: "Phonon 40m runs about 18× faster than real time on an M2 with q8 weights.", filtered: "", appName: "Preview",
                 windowTitle: "phonon-benchmarks.pdf", created: now.addingTimeInterval(-3_600)),
            Note(raw: "A cache hit means the response is served from the browser cache without contacting the server, as long as it is still fresh according to Cache-Control max-age.",
                 filtered: "", appName: "Helium", windowTitle: "How HTTP caching works", pageTitle: "HTTP caching | web.dev",
                 url: "https://web.dev/articles/http-cache", created: now.addingTimeInterval(-90_000), pinned: true),
            Note(raw: "Spaced repetition works because each successful recall at the edge of forgetting strengthens the memory more than an easy one.",
                 filtered: "", appName: "Notes", windowTitle: "Reading list", created: now.addingTimeInterval(-200_000), tags: ["learning"]),
        ]
        for n in samples { center.save(n) }
        center.selection = [samples[0].id]
        for dark in [false, true] {
            let s = dark ? "-dark" : ""
            let layout = NotesLayout()
            Snapshot.png(NotesRoot(center: center, layout: layout), size: CGSize(width: 900, height: 620), dark: dark,
                         to: dir.appendingPathComponent("notes\(s).png"))
            center.grouping = .source
            Snapshot.png(NotesRoot(center: center, layout: layout), size: CGSize(width: 900, height: 620), dark: dark,
                         to: dir.appendingPathComponent("notes-by-source\(s).png"))
            center.grouping = .day
            layout.docked = true
            Snapshot.png(NotesRoot(center: center, layout: layout), size: CGSize(width: 360, height: 700), dark: dark,
                         to: dir.appendingPathComponent("notes-docked\(s).png"))
        }
        center.query = "cache"
        Snapshot.png(NotesRoot(center: center, layout: NotesLayout()), size: CGSize(width: 900, height: 620), dark: false,
                     to: dir.appendingPathComponent("notes-search.png"))
        center.delete([samples[1].id])
        center.query = ""
        Snapshot.png(NotesRoot(center: center, layout: NotesLayout()), size: CGSize(width: 900, height: 620), dark: false,
                     to: dir.appendingPathComponent("notes-undo.png"))
        let empty = NotesCenter(storeURL: dir.appendingPathComponent("empty-\(UUID().uuidString).sqlite"))
        Snapshot.png(NotesRoot(center: empty, layout: NotesLayout()), size: CGSize(width: 900, height: 620), dark: false,
                     to: dir.appendingPathComponent("notes-empty.png"))
        if let url = empty.storeURL { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
    }
}

/// Draws a view in a real titled window (so toolbars and split views lay out) and saves a PNG.
@MainActor
enum Snapshot {
    static func png<V: View>(_ view: V, size: CGSize, dark: Bool, to url: URL) {
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -5000, y: -5000), size: size),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        let frameView = window.contentView?.superview ?? window.contentView!
        frameView.layoutSubtreeIfNeeded()
        if let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) {
            frameView.cacheDisplay(in: frameView.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        window.orderOut(nil)
    }
}
