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

    /// Where each tagged buffer sits on the player's sample clock, which starts at 0 on `play()`.
    private var timeline: [(tag: Int, start: AVAudioFramePosition, frames: AVAudioFramePosition)] = []
    private var scheduledEnd: AVAudioFramePosition = 0

    init() {
        engine.attach(node)
    }

    /// Silences output while keeping the playback clock running (dev checks).
    var muted = false { didSet { engine.mainMixerNode.outputVolume = muted ? 0 : 1 } }

    /// `tag` names the buffer for `position()` (the speech chunk it holds); silence has none.
    func enqueue(_ audio: PCMAudio, tag: Int? = nil) {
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

        // A buffer scheduled while nothing is queued plays at once; otherwise after the last one.
        let frames = AVAudioFramePosition(buffer.frameLength)
        let start = node.isPlaying ? max(scheduledEnd, currentFrame() ?? scheduledEnd) : scheduledEnd
        scheduledEnd = start + frames
        if let tag {
            timeline.append((tag, start, frames))
            if timeline.count > 64 { timeline.removeFirst(timeline.count - 64) }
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

    /// The tagged buffer playing now, how far into it, and its length, in seconds.
    func position() -> (tag: Int, offset: Double, duration: Double)? {
        guard node.isPlaying, let now = currentFrame(), let rate = format?.sampleRate else { return nil }
        guard let entry = timeline.last(where: { $0.start <= now }), now < entry.start + entry.frames else { return nil }
        return (entry.tag, Double(now - entry.start) / rate, Double(entry.frames) / rate)
    }

    private func currentFrame() -> AVAudioFramePosition? {
        guard let renderTime = node.lastRenderTime, let time = node.playerTime(forNodeTime: renderTime) else { return nil }
        return time.sampleTime
    }

    private func resetClock() {
        timeline = []
        scheduledEnd = 0
    }

    func stop() {
        generation += 1 // ignore callbacks from what was scheduled before
        node.stop()
        resetClock()
        pendingChunks = 0
        pendingSeconds = 0
        if engine.isRunning { engine.pause() }
    }

    func pauseEngineIfIdle() {
        if pendingChunks == 0, engine.isRunning { node.stop(); engine.pause(); resetClock() }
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
