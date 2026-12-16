import Foundation

/// The review reminder sound, synthesized so it is HoverRead's own: two soft, wooden, rising
/// notes (a fourth apart, like a marimba played with felt mallets) with a short room tail.
/// No hard attack and no high partials, so it reads as "when you have a moment", not an alarm.
public enum Chime {
    public static let sampleRate = 44_100.0

    public static func samples(sampleRate: Double = sampleRate) -> [Float] {
        let length = Int(sampleRate * 1.9)
        var out = [Float](repeating: 0, count: length)
        // (start in seconds, frequency in Hz, loudness)
        let notes: [(Double, Double, Double)] = [(0.0, 392.00, 0.85), (0.17, 523.25, 1.0)] // G4 → C5
        for (start, freq, gain) in notes {
            let first = Int(start * sampleRate)
            for i in first..<length {
                let t = Double(i - first) / sampleRate
                // Felt mallet: a 12 ms rounded attack instead of a click.
                let attack = t < 0.012 ? 0.5 - 0.5 * cos(.pi * t / 0.012) : 1
                // Fundamental rings; the woody 4th partial and a slight detuned twin fade fast.
                let body = sin(2 * .pi * freq * t) * exp(-t / 0.55)
                let shimmer = 0.35 * sin(2 * .pi * (freq + 1.3) * t) * exp(-t / 0.4)
                let wood = 0.12 * sin(2 * .pi * freq * 4 * t) * exp(-t / 0.05)
                let octave = 0.08 * sin(2 * .pi * freq * 2 * t) * exp(-t / 0.25)
                out[i] += Float(gain * attack * (body + shimmer + wood + octave))
            }
        }
        // A small room: a few quiet early reflections.
        let dry = out
        for (delay, gain) in [(0.031, 0.22), (0.047, 0.16), (0.071, 0.11), (0.113, 0.07)] {
            let d = Int(delay * sampleRate)
            for i in d..<length { out[i] += Float(gain) * dry[i - d] }
        }
        // Quiet (peak 0.32) with a gentle fade at the end.
        let peak = out.map(abs).max() ?? 1
        let fade = Int(0.3 * sampleRate)
        for i in out.indices {
            var v = out[i] / peak * 0.32
            let fromEnd = length - i
            if fromEnd < fade { v *= Float(fromEnd) / Float(fade) }
            out[i] = v
        }
        return out
    }

    public static func wav() -> Data { WAV.encode(samples(), sampleRate: Int(sampleRate)) }
}

extension WAV {
    /// 16-bit mono PCM WAV.
    public static func encode(_ samples: [Float], sampleRate: Int) -> Data {
        var data = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + bytes))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(sampleRate)); put(UInt32(sampleRate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); put(UInt32(bytes))
        for s in samples { put(Int16(max(-1, min(1, s)) * 32_767)) }
        return data
    }
}
