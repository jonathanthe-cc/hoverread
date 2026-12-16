import Foundation

/// Evens out the joins between synthesized chunks: the model ends each chunk with a varying
/// amount of silence, so trim it and let the reading plan decide the pause instead.
public enum AudioShaping {
    /// Removes leading/trailing near-silence, keeping a little air so consonants aren't clipped.
    public static func trimmed(_ audio: PCMAudio, threshold: Float = 0.004,
                               keepStart: Double = 0.03, keepEnd: Double = 0.06) -> PCMAudio {
        let s = audio.samples
        guard let first = s.firstIndex(where: { abs($0) > threshold }),
              let last = s.lastIndex(where: { abs($0) > threshold }) else { return audio }
        let start = max(0, first - Int(keepStart * audio.sampleRate))
        let end = min(s.count, last + 1 + Int(keepEnd * audio.sampleRate))
        return PCMAudio(samples: Array(s[start..<end]), sampleRate: audio.sampleRate)
    }

    /// Short linear fade in and out so joins never click.
    public static func faded(_ audio: PCMAudio, milliseconds: Double = 8) -> PCMAudio {
        var s = audio.samples
        let n = min(s.count / 2, Int(milliseconds / 1000 * audio.sampleRate))
        guard n > 0 else { return audio }
        for i in 0..<n {
            let g = Float(i) / Float(n)
            s[i] *= g
            s[s.count - 1 - i] *= g
        }
        return PCMAudio(samples: s, sampleRate: audio.sampleRate)
    }

    public static func silence(seconds: Double, sampleRate: Double) -> PCMAudio {
        PCMAudio(samples: [Float](repeating: 0, count: max(0, Int(seconds * sampleRate))), sampleRate: sampleRate)
    }
}
