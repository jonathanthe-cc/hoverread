import AVFoundation
import Combine
import HoverReadCore

/// Filter → split into sentences → synthesize ahead → play. One utterance at a time.
@MainActor
final class SpeechController: ObservableObject {
    @Published private(set) var isSpeaking = false
    @Published private(set) var engineDescription = ""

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

    /// Reads `raw` following its structure: headings, paragraphs, lists and tables, with pauses between them.
    func speak(_ raw: String, filter: FilterMode) {
        let language = TextChunker.language(of: SmartFilter.apply(String(raw.prefix(4000)), mode: .smart))
        let plan = SpeechPlanner.plan(raw, options: voices.readingOptions(mode: filter, language: language))
        speak(plan: plan, language: language, voice: nil)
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
    }

    /// Pause between chunks of one long paragraph.
    private let sentenceGap = 0.12

    private func speak(plan: [SpeechSegment], language: String, voice explicitVoice: Voice?) {
        stop()
        guard !plan.isEmpty else { return }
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
        for segment in plan {
            let pieces = TextChunker.groups(TextChunker.sentences(segment.text),
                                            firstLimit: chunks.isEmpty ? 160 : 340)
            for (i, piece) in pieces.enumerated() {
                chunks.append(Chunk(text: piece, kind: segment.kind,
                                    pauseAfter: i == pieces.count - 1 ? segment.pauseAfter : sentenceGap))
            }
        }

        task = Task { [weak self] in
            for chunk in chunks {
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
                    self.player.enqueue(audio)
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
