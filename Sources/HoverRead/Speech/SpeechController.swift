import AVFoundation
import Combine
import HoverReadCore

/// Filter → split into sentences → synthesize ahead → play. One utterance at a time.
@MainActor
final class SpeechController: ObservableObject {
    @Published private(set) var isSpeaking = false
    @Published private(set) var engineDescription = ""
    /// Increments with each new utterance, so the reading marker knows to start over.
    @Published private(set) var utterance = 0

    /// The current utterance's sentences, in reading order (what the marker aligns to the source).
    private(set) var sentences: [String] = []
    /// Where the current utterance came from on screen, if known.
    private(set) var locator: TextLocator?
    /// The current utterance as a transcript: one entry per heading, paragraph, list item or table row.
    private(set) var segments: [TranscriptSegment] = []
    /// What was read last, so it can be read again.
    private(set) var lastRequest: Request?

    /// One part of the reading plan, as shown in the transcript.
    struct TranscriptSegment: Identifiable {
        let id: Int
        let kind: SpeechSegment.Kind
        /// Its sentences, as indexes into `sentences`.
        let sentences: Range<Int>
        let firstChunk: Int
    }

    /// A reading, as asked for.
    struct Request {
        var raw: String
        var filter: FilterMode
        var locator: TextLocator?
        /// Shown above the transcript ("Article · 1,355 words", a page title).
        var title: String?
        /// A smart skim: passages from all over the page, so the marker searches the whole text for each.
        var isSkim = false
    }

    let voices: VoiceSettings
    private let phonon: PhononEngine?
    private let player = AudioPlayer()
    private let systemVoice = AVSpeechSynthesizer()
    private var systemDelegate: SystemVoiceDelegate?
    private var task: Task<Void, Never>?
    private var generation = 0
    private var producerDone = false

    /// Don't synthesize further ahead than this many seconds of audio.
    private let lookaheadSeconds = 20.0

    init(voices: VoiceSettings) {
        self.voices = voices
        if let runtime = ModelLocator.runtime(), let model = ModelLocator.modelDirectory() {
            phonon = PhononEngine(runtime: runtime, model: model, voiceCatalog: voices.catalogDirectory)
            engineDescription = phonon!.displayName
        } else {
            phonon = nil
            let missing = ModelLocator.runtime() == nil ? "runtime" : "model"
            engineDescription = "System voice (Phonon \(missing) not found)"
        }
        player.onDrained = { [weak self] in self?.chunkQueueDrained() }
        let delegate = SystemVoiceDelegate { [weak self] in self?.finish() }
        systemDelegate = delegate
        systemVoice.delegate = delegate
    }

    var usesPhonon: Bool { phonon != nil }

    /// Dev checks: play silently.
    func mute() { player.muted = true }

    /// Reads `raw` following its structure: headings, paragraphs, lists and tables, with pauses between them.
    func speak(_ raw: String, filter: FilterMode, locator: TextLocator? = nil, title: String? = nil, isSkim: Bool = false) {
        speak(Request(raw: raw, filter: filter, locator: locator, title: title, isSkim: isSkim))
    }

    func speak(_ request: Request) {
        let raw = request.raw
        let language = TextChunker.language(of: SmartFilter.apply(String(raw.prefix(4000)), mode: .smart))
        let plan = SpeechPlanner.plan(raw, options: voices.readingOptions(mode: request.filter, language: language))
        speak(plan: plan, language: language, voice: nil, locator: request.locator)
        if !plan.isEmpty { lastRequest = request }
    }

    /// Reads the last reading again from the start.
    func replay() {
        if let lastRequest { speak(lastRequest) }
    }

    /// Whether the current utterance is a smart skim.
    var isSkim: Bool { isSpeaking && lastRequest?.isSkim == true }

    /// Plays a short sample in `voice` (used when choosing a voice).
    func preview(_ voice: Voice) {
        let sample = SpeechSegment(kind: .paragraph, text: voices.sampleText(for: voice), pauseAfter: 0)
        speak(plan: [sample], language: voice.language, voice: voice)
    }

    /// A synthesis job: some text, how to say it, and the silence after it.
    private struct Chunk {
        let text: String
        let kind: SpeechSegment.Kind
        let pauseAfter: Double
        /// Index of its first sentence in `sentences`.
        let firstSentence: Int
        /// Where each of its sentences ends, as a fraction of the chunk's characters.
        let sentenceEnds: [Double]
        /// Index of its segment in the reading plan.
        let segment: Int
    }
    private var chunks: [Chunk] = []
    private var lastNowPlaying: NowPlaying?

    /// What is being read right now.
    struct NowPlaying: Equatable {
        /// Index into `sentences`.
        let sentence: Int
        let sentenceText: String
        let chunkText: String
        /// The word being said, estimated from how far into the chunk's audio playback is.
        let word: Range<String.Index>?
        /// 0...1 over the whole utterance.
        let progress: Double
    }

    /// Pause between chunks of one long paragraph.
    private let sentenceGap = 0.12

    private var language = "en"
    private var voice: Voice?
    /// The chunk being played (or last played), for skipping and changing speed mid-way.
    private var lastTag = 0
    private var lastSkip: (at: Date, chunk: Int)?

    private func speak(plan: [SpeechSegment], language: String, voice explicitVoice: Voice?, locator: TextLocator? = nil) {
        stop()
        guard !plan.isEmpty else { return }
        self.locator = locator
        let voice = explicitVoice ?? voices.voice(for: language)
        self.language = language
        self.voice = voice
        (chunks, sentences) = Self.makeChunks(plan, gap: sentenceGap)
        segments = Self.transcript(chunks, plan: plan, sentenceCount: sentences.count)
        lastNowPlaying = nil
        lastRequest = nil // set again by the caller for real readings (not voice samples)

        guard phonon != nil else {
            utterance += 1
            isSpeaking = true
            let utterance = AVSpeechUtterance(string: plan.map(\.text).joined(separator: " "))
            utterance.voice = AVSpeechSynthesisVoice(language: language)
            systemVoice.speak(utterance)
            return
        }

        utterance += 1
        startProducing(from: 0)
    }

    private static func transcript(_ chunks: [Chunk], plan: [SpeechSegment], sentenceCount: Int) -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        for (i, chunk) in chunks.enumerated() where i == 0 || chunks[i - 1].segment != chunk.segment {
            let next = chunks[(i + 1)...].first { $0.segment != chunk.segment }?.firstSentence ?? sentenceCount
            out.append(TranscriptSegment(id: out.count, kind: plan[chunk.segment].kind,
                                         sentences: chunk.firstSentence..<next, firstChunk: i))
        }
        return out
    }

    /// Groups each segment's sentences into chunks; only a segment's last chunk carries its pause.
    private static func makeChunks(_ plan: [SpeechSegment], gap: Double) -> ([Chunk], [String]) {
        var chunks: [Chunk] = []
        var sentences: [String] = []
        for (segmentIndex, segment) in plan.enumerated() {
            let pieces = TextChunker.groups(TextChunker.sentences(segment.text),
                                            firstLimit: chunks.isEmpty ? 160 : 340)
            for (i, piece) in pieces.enumerated() {
                let parts = TextChunker.sentences(piece)
                let total = Double(max(1, piece.count))
                var ends: [Double] = []
                var used = 0
                for part in parts { used += part.count + 1; ends.append(min(1, Double(used) / total)) }
                chunks.append(Chunk(text: piece, kind: segment.kind,
                                    pauseAfter: i == pieces.count - 1 ? segment.pauseAfter : gap,
                                    firstSentence: sentences.count, sentenceEnds: ends, segment: segmentIndex))
                sentences += parts
            }
        }
        return (chunks, sentences)
    }

    /// How to say a chunk with the current voice, delivery and pace.
    private func options(for chunk: Chunk, voice: Voice) -> PhononEngine.Options {
        let delivery = voices.delivery, pace = voices.pace
        // Headings: a touch slower and steadier, so they sound like titles.
        let isHeading = chunk.kind == .heading
        return PhononEngine.Options(
            voiceID: voice.isBuiltIn ? nil : voice.id,
            temperature: isHeading ? min(delivery.temperature, 0.4) : delivery.temperature,
            seed: delivery.variesSeed ? UInt64.random(in: 1...UInt64(UInt32.max)) : nil,
            durationDelta: isHeading ? min(pace.durationDelta + 0.1, 0.15) : pace.durationDelta)
    }

    /// (Re)starts synthesis and playback at chunk `first` of the current utterance.
    private func startProducing(from first: Int) {
        guard let phonon, let voice, chunks.indices.contains(first) else { return }
        generation += 1
        task?.cancel()
        player.stop()
        let gen = generation
        let chunks = self.chunks, language = self.language
        isSpeaking = true
        producerDone = false
        lastTag = first
        lastNowPlaying = nil // don't show the old position while the new one is being made

        task = Task { [weak self] in
            for index in first..<chunks.count {
                let chunk = chunks[index]
                // Stay a little ahead of playback, not the whole text.
                while let self, self.player.pendingSeconds > self.lookaheadSeconds, !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                if Task.isCancelled { return }
                guard let options = self?.options(for: chunk, voice: voice) else { return }
                do {
                    let raw = try await phonon.synthesize(chunk.text, language: language, options: options)
                    guard let self, gen == self.generation, !Task.isCancelled else { return }
                    let audio = AudioShaping.faded(AudioShaping.trimmed(raw))
                    self.player.enqueue(audio, tag: index)
                    if chunk.pauseAfter > 0 {
                        self.player.enqueue(AudioShaping.silence(seconds: chunk.pauseAfter, sampleRate: audio.sampleRate))
                    }
                } catch {
                    if Task.isCancelled { return }
                    NSLog("HoverRead: synthesis failed for a chunk: \(error)")
                }
            }
            guard let self, gen == self.generation else { return }
            self.producerDone = true
            if self.player.pendingChunks == 0 { self.finish() }
        }
    }

    // MARK: - Skipping and speed

    var canSkip: Bool { isSpeaking && phonon != nil && chunks.count > 1 }

    private var currentChunk: Int {
        if let tag = player.position()?.tag { lastTag = tag }
        return lastTag
    }

    /// Where sections start: headings, or paragraphs when the text has no headings.
    private var sectionStarts: [Int] {
        let headings = chunks.indices.filter { chunks[$0].kind == .heading }
        let starts = headings.isEmpty
            ? chunks.indices.filter { $0 == 0 || chunks[$0 - 1].pauseAfter > sentenceGap }
            : headings
        return Array(Set([0] + starts)).sorted()
    }

    /// Jumps `count` sections forward (positive) or back. Back once goes to the start of the section
    /// being read, unless it has only just started.
    func skip(sections count: Int) {
        guard canSkip, count != 0 else { return }
        let starts = sectionStarts
        let current = currentChunk
        let here = starts.lastIndex { $0 <= current } ?? 0
        var target: Int
        if count > 0 {
            target = here + count
            guard target < starts.count else { stop(); return } // past the last section: done
        } else {
            // Like a music player: back restarts this section, unless it has only just started
            // (or you pressed back a moment ago), in which case it goes to the one before.
            let recentSkip = lastSkip.map { Date().timeIntervalSince($0.at) < 5 && $0.chunk == starts[here] } ?? false
            let justStarted = recentSkip || (starts[here] == current && (player.position()?.offset ?? 0) < 2)
            target = max(0, here + count + (justStarted ? 0 : 1))
        }
        lastSkip = (Date(), starts[target])
        startProducing(from: starts[target])
    }

    /// Carries on from the start of transcript segment `index` (a click in the transcript).
    func jump(toSegment index: Int) {
        guard isSpeaking, phonon != nil, segments.indices.contains(index) else { return }
        startProducing(from: segments[index].firstChunk)
    }

    /// Changes speed and carries on from the current chunk.
    func setPace(_ pace: Pace) {
        voices.pace = pace
        if isSpeaking, phonon != nil { startProducing(from: currentChunk) }
    }

    func stepPace(_ direction: Int) {
        let all: [Pace] = [.slower, .normal, .quick, .faster]
        let i = all.firstIndex(of: voices.pace) ?? 1
        setPace(all[min(all.count - 1, max(0, i + direction))])
    }

    // MARK: - Saving as audio

    enum ExportError: LocalizedError {
        case noEngine, nothingToRead
        var errorDescription: String? {
            switch self {
            case .noEngine: return "Saving audio needs the Phonon voice (not found)."
            case .nothingToRead: return "Nothing to read after filtering."
            }
        }
    }

    /// Reads `raw` into one mono audio file (the same chunks, voice and pauses as listening).
    /// Runs alongside playback; `progress` gets 0...1.
    func export(_ raw: String, filter: FilterMode, progress: @escaping @MainActor (Double) -> Void) async throws -> PCMAudio {
        guard let phonon else { throw ExportError.noEngine }
        let language = TextChunker.language(of: SmartFilter.apply(String(raw.prefix(4000)), mode: .smart))
        let plan = SpeechPlanner.plan(raw, options: voices.readingOptions(mode: filter, language: language))
        let (chunks, _) = Self.makeChunks(plan, gap: sentenceGap)
        guard !chunks.isEmpty else { throw ExportError.nothingToRead }
        let voice = voices.voice(for: language)
        var samples: [Float] = []
        var rate = 24_000.0
        for (i, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            let audio = AudioShaping.faded(AudioShaping.trimmed(
                try await phonon.synthesize(chunk.text, language: language, options: options(for: chunk, voice: voice))))
            rate = audio.sampleRate
            samples += audio.samples
            samples += AudioShaping.silence(seconds: max(chunk.pauseAfter, 0.05), sampleRate: rate).samples
            progress(Double(i + 1) / Double(chunks.count))
        }
        return PCMAudio(samples: samples, sampleRate: rate)
    }

    /// The sentence and word being read now; during pauses, the last one read.
    func nowPlaying() -> NowPlaying? {
        guard isSpeaking else { return nil }
        guard let pos = player.position(), chunks.indices.contains(pos.tag) else { return lastNowPlaying }
        lastTag = pos.tag
        let chunk = chunks[pos.tag]
        let fraction = pos.duration > 0 ? min(1, max(0, pos.offset / pos.duration)) : 0
        let local = chunk.sentenceEnds.firstIndex(where: { fraction < $0 }) ?? max(0, chunk.sentenceEnds.count - 1)
        let sentence = min(chunk.firstSentence + local, sentences.count - 1)
        let now = NowPlaying(sentence: sentence, sentenceText: sentences[max(0, sentence)], chunkText: chunk.text,
                             word: Self.word(in: chunk.text, at: fraction),
                             progress: (Double(pos.tag) + fraction) / Double(max(1, chunks.count)))
        lastNowPlaying = now
        return now
    }

    /// The word at `fraction` of the text, counting characters (speech is roughly even per character).
    private static func word(in text: String, at fraction: Double) -> Range<String.Index>? {
        guard !text.isEmpty else { return nil }
        let i = text.index(text.startIndex, offsetBy: min(text.count - 1, Int(Double(text.count) * fraction)))
        var lo = i, hi = i
        while lo > text.startIndex, !text[text.index(before: lo)].isWhitespace { lo = text.index(before: lo) }
        while hi < text.endIndex, !text[hi].isWhitespace { hi = text.index(after: hi) }
        return lo < hi ? lo..<hi : nil
    }

    func stop() {
        generation += 1
        task?.cancel()
        task = nil
        player.stop()
        if systemVoice.isSpeaking { systemVoice.stopSpeaking(at: .immediate) }
        isSpeaking = false
    }

    private func chunkQueueDrained() {
        if producerDone { finish() }
    }

    private func finish() {
        isSpeaking = false
        player.pauseEngineIfIdle()
    }
}

private final class SystemVoiceDelegate: NSObject, AVSpeechSynthesizerDelegate {
    let onFinish: () -> Void
    init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async(execute: onFinish)
    }
}
