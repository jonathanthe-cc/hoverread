import AVFoundation
import HoverReadCore

/// Plays PCM chunks back to back. Main-thread only.
final class AudioPlayer {
    /// Called on the main thread when every scheduled chunk has played.
    var onDrained: (() -> Void)?

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    private var generation = 0
    private(set) var pendingChunks = 0
    private(set) var pendingSeconds: Double = 0

    init() {
        engine.attach(node)
    }

    func enqueue(_ audio: PCMAudio) {
        guard !audio.samples.isEmpty else { return }
        do { try prepare(rate: audio.sampleRate) } catch {
            NSLog("HoverRead: audio engine failed to start: \(error)")
            return
        }
        guard let format,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(audio.samples.count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        audio.samples.withUnsafeBufferPointer { src in
            buffer.floatChannelData![0].update(from: src.baseAddress!, count: audio.samples.count)
        }

        let gen = generation
        let seconds = audio.duration
        pendingChunks += 1
        pendingSeconds += seconds
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.pendingChunks -= 1
                self.pendingSeconds = max(0, self.pendingSeconds - seconds)
                if self.pendingChunks == 0 { self.onDrained?() }
            }
        }
        if !node.isPlaying { node.play() }
    }

    func stop() {
        generation += 1 // ignore callbacks from what was scheduled before
        node.stop()
        pendingChunks = 0
        pendingSeconds = 0
        if engine.isRunning { engine.pause() }
    }

    func pauseEngineIfIdle() {
        if pendingChunks == 0, engine.isRunning { node.stop(); engine.pause() }
    }

    private func prepare(rate: Double) throws {
        if format?.sampleRate != rate {
            let f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            if engine.isRunning { engine.stop() }
            engine.disconnectNodeOutput(node)
            engine.connect(node, to: engine.mainMixerNode, format: f)
            format = f
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }
}
