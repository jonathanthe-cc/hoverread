import AppKit
import HoverReadCore

/// Mirrors your lessons into an Obsidian vault as Markdown: one note per lesson in `HoverRead/`
/// (summary, key points, cards with links back to the sentence, and a "My notes" section that
/// sync never touches), plus, once you build it, a concept graph in `HoverRead/Concepts/`.
///
/// Notes HoverRead didn't write (no `hoverread: managed` in their front matter) are never overwritten.
/// The knowledge graph is built by Gemini from lesson titles, summaries and key terms only, never page text.
@MainActor
final class ObsidianSync {
    private let review: ReviewCenter
    private let defaults = UserDefaults.standard
    private let graphFile: URL
    private var pending: DispatchWorkItem?
    private(set) var graph: KnowledgeGraph?
    private(set) var buildingGraph = false

    init(review: ReviewCenter) {
        self.review = review
        graphFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HoverRead/review/graph.json")
        if let data = try? Data(contentsOf: graphFile) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            graph = try? decoder.decode(KnowledgeGraph.self, from: data)
        }
    }

    var vault: URL? {
        get { defaults.string(forKey: "obsidianVault").map { URL(fileURLWithPath: $0, isDirectory: true) } }
        set { defaults.set(newValue?.path, forKey: "obsidianVault") }
    }

    var folder: URL? { vault?.appendingPathComponent(ObsidianNote.folder, isDirectory: true) }

    /// Asks for the vault folder (the one with `.obsidian` in it).
    func chooseVault() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use This Vault"
        panel.message = "Choose your Obsidian vault. HoverRead writes its notes into a HoverRead folder inside it."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        vault = url
        syncNow()
        return true
    }

    func disconnect() { vault = nil }

    /// Lessons changed: write the notes a couple of seconds later (several changes, one write).
    func scheduleSync() {
        guard vault != nil else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.syncNow() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    @discardableResult
    func syncNow() -> Int {
        guard let folder else { return 0 }
        let lessons = review.lessons.filter { !$0.questions.isEmpty }
        let graph = cleaned(self.graph)
        let concepts = graph?.concepts ?? []
        let conceptsFolder = folder.appendingPathComponent(ObsidianNote.conceptFolder, isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var written = 0
        for lesson in lessons {
            let names = graph?.concepts(for: lesson.id) ?? []
            let file = folder.appendingPathComponent(ObsidianNote.lessonName(lesson) + ".md")
            if write(file) { ObsidianNote.render(lesson, concepts: names, existing: $0) } { written += 1 }
        }
        if !concepts.isEmpty {
            try? fm.createDirectory(at: conceptsFolder, withIntermediateDirectories: true)
            let ids = graph?.lessonIDs ?? []
            for c in concepts {
                let linked = c.lessons.compactMap { i in ids.indices.contains(i) ? lessons.first { $0.id == ids[i] } : nil }
                let file = conceptsFolder.appendingPathComponent(c.name + ".md")
                if write(file) { ObsidianNote.renderConcept(c, lessons: linked, existing: $0) } { written += 1 }
            }
        }
        return written
    }

    /// Writes `file` if HoverRead owns it (or it's new) and the content changed.
    private func write(_ file: URL, _ render: (String?) -> String) -> Bool {
        let existing = try? String(contentsOf: file, encoding: .utf8)
        guard ObsidianNote.isManaged(existing) else { return false }
        let text = render(existing)
        guard text != existing else { return false }
        return (try? text.write(to: file, atomically: true, encoding: .utf8)) != nil
    }

    /// Concept names made safe as file names and links.
    private func cleaned(_ graph: KnowledgeGraph?) -> KnowledgeGraph? {
        guard var g = graph else { return nil }
        g.concepts = g.concepts.compactMap { c in
            var c = c
            c.name = ObsidianNote.cleanName(c.name)
            c.related = c.related.map { .init(name: ObsidianNote.cleanName($0.name), relation: $0.relation) }
                .filter { !$0.name.isEmpty }
            return c.name.isEmpty ? nil : c
        }
        return g
    }

    // MARK: - Knowledge graph

    /// Sends Gemini each lesson's title, summary and key terms (no page text) and gets back concepts
    /// that link lessons to each other. Existing concept names are passed so they stay stable.
    func buildGraph() async throws -> Int {
        let lessons = review.lessons.filter { !$0.questions.isEmpty }
        guard !lessons.isEmpty else { return 0 }
        buildingGraph = true
        defer { buildingGraph = false }
        let digests = lessons.map { l -> GeminiReview.LessonDigest in
            let d = QuestionGenerator.digest(title: l.title, text: l.text)
            return .init(title: l.displayTitle, summary: l.summary ?? d.summary, keyTerms: d.keyTerms)
        }
        let body = GeminiReview.graphRequest(digests, existingConcepts: graph?.concepts.map(\.name) ?? [])
        let data = try await GeminiClient.generate(body)
        guard var built = GeminiReview.parseGraph(data, lessonCount: lessons.count) else { throw GeminiError.unreadable }
        built.lessonIDs = lessons.map(\.id)
        built.built = Date()
        graph = built
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(built).write(to: graphFile, options: .atomic)
        syncNow()
        return built.concepts.count
    }
}
