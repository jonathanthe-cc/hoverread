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
    func speak(_ raw: String, filter: FilterMode, locator: TextLocator? = nil) {
        let language = TextChunker.language(of: SmartFilter.apply(String(raw.prefix(4000)), mode: .smart))
        let plan = SpeechPlanner.plan(raw, options: voices.readingOptions(mode: filter, language: language))
        speak(plan: plan, language: language, voice: nil, locator: locator)
    }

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

    private func speak(plan: [SpeechSegment], language: String, voice explicitVoice: Voice?, locator: TextLocator? = nil) {
        stop()
        guard !plan.isEmpty else { return }
        self.locator = locator
        let voice = explicitVoice ?? voices.voice(for: language)
        let delivery = voices.delivery
        let pace = voices.pace
        generation += 1
        let gen = generation
        isSpeaking = true
        producerDone = false

        guard let phonon else {
            let utterance = AVSpeechUtterance(string: plan.map(\.text).joined(separator: " "))
            utterance.voice = AVSpeechSynthesisVoice(language: language)
            systemVoice.speak(utterance)
            return
        }

        // Group each segment's sentences into chunks; only the segment's last chunk carries its pause.
        var chunks: [Chunk] = []
        var sentences: [String] = []
        for segment in plan {
            let pieces = TextChunker.groups(TextChunker.sentences(segment.text),
                                            firstLimit: chunks.isEmpty ? 160 : 340)
            for (i, piece) in pieces.enumerated() {
                let parts = TextChunker.sentences(piece)
                let total = Double(max(1, piece.count))
                var ends: [Double] = []
                var used = 0
                for part in parts { used += part.count + 1; ends.append(min(1, Double(used) / total)) }
                chunks.append(Chunk(text: piece, kind: segment.kind,
                                    pauseAfter: i == pieces.count - 1 ? segment.pauseAfter : sentenceGap,
                                    firstSentence: sentences.count, sentenceEnds: ends))
                sentences += parts
            }
        }
        self.chunks = chunks
        self.sentences = sentences
        lastNowPlaying = nil
        utterance += 1

        task = Task { [weak self] in
            for (index, chunk) in chunks.enumerated() {
                // Stay a little ahead of playback, not the whole text.
                while let self, self.player.pendingSeconds > self.lookaheadSeconds, !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                if Task.isCancelled { return }
                do {
                    // Headings: a touch slower and steadier, so they sound like titles.
                    let isHeading = chunk.kind == .heading
                    let options = PhononEngine.Options(
                        voiceID: voice.isBuiltIn ? nil : voice.id,
                        temperature: isHeading ? min(delivery.temperature, 0.4) : delivery.temperature,
                        seed: delivery.variesSeed ? UInt64.random(in: 1...UInt64(UInt32.max)) : nil,
                        durationDelta: isHeading ? min(pace.durationDelta + 0.1, 0.15) : pace.durationDelta)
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

    /// The sentence and word being read now; during pauses, the last one read.
    func nowPlaying() -> NowPlaying? {
        guard isSpeaking else { return nil }
        guard let pos = player.position(), chunks.indices.contains(pos.tag) else { return lastNowPlaying }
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
