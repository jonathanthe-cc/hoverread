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

    func speak(_ raw: String, filter: FilterMode) {
        let text = SmartFilter.apply(raw, mode: filter)
        speakFiltered(text, language: TextChunker.language(of: text), voice: nil)
    }

    /// Plays a short sample in `voice` (used when choosing a voice).
    func preview(_ voice: Voice) {
        speakFiltered(voices.sampleText(for: voice), language: voice.language, voice: voice)
    }

    private func speakFiltered(_ text: String, language: String, voice explicitVoice: Voice?) {
        stop()
        guard !text.isEmpty else { return }
        let voice = explicitVoice ?? voices.voice(for: language)
        let delivery = voices.delivery
        let pace = voices.pace
        generation += 1
        let gen = generation
        isSpeaking = true
        producerDone = false

        guard let phonon else {
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = AVSpeechSynthesisVoice(language: language)
            systemVoice.speak(utterance)
            return
        }

        let chunks = TextChunker.sentences(text)
        task = Task { [weak self] in
            for chunk in chunks {
                // Stay a little ahead of playback, not the whole text.
                while let self, self.player.pendingSeconds > self.lookaheadSeconds, !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                if Task.isCancelled { return }
                do {
                    let options = PhononEngine.Options(
                        voiceID: voice.isBuiltIn ? nil : voice.id,
                        temperature: delivery.temperature,
                        seed: delivery.variesSeed ? UInt64.random(in: 1...UInt64(UInt32.max)) : nil,
                        durationDelta: pace.durationDelta)
                    let audio = try await phonon.synthesize(chunk, language: language, options: options)
                    guard let self, gen == self.generation, !Task.isCancelled else { return }
                    self.player.enqueue(audio)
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
