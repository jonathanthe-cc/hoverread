import Foundation

public struct PCMAudio: Sendable {
    public let samples: [Float]   // mono, -1...1
    public let sampleRate: Double

    public init(samples: [Float], sampleRate: Double) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    public var duration: Double { sampleRate > 0 ? Double(samples.count) / sampleRate : 0 }
}

/// Minimal WAV reader for the TTS engine's output: 16-bit or 32-bit float PCM; takes the first channel.
public enum WAV {
    public static func decode(_ data: Data) -> PCMAudio? {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, String(decoding: bytes[0..<4], as: UTF8.self) == "RIFF",
              String(decoding: bytes[8..<12], as: UTF8.self) == "WAVE" else { return nil }

        func u16(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }

        var format = 0, channels = 0, rate = 0, bits = 0
        var offset = 12
        while offset + 8 <= bytes.count {
            let id = String(decoding: bytes[offset..<offset + 4], as: UTF8.self)
            let declared = u32(offset + 4)
            let body = offset + 8
            switch id {
            case "fmt " where body + 16 <= bytes.count:
                format = u16(body); channels = u16(body + 2); rate = u32(body + 4); bits = u16(body + 14)
            case "data":
                guard channels > 0, rate > 0 else { return nil }
                // Streamed WAVs may declare a wrong size; trust the bytes we have.
                let end = min(body + declared, bytes.count)
                let frameBytes = channels * bits / 8
                guard frameBytes > 0 else { return nil }
                let frames = (end - body) / frameBytes
                var samples = [Float](repeating: 0, count: frames)
                for i in 0..<frames {
                    let o = body + i * frameBytes
                    if format == 1 && bits == 16 {
                        samples[i] = Float(Int16(bitPattern: UInt16(u16(o)))) / 32768
                    } else if format == 3 && bits == 32 {
                        samples[i] = Float(bitPattern: UInt32(u32(o)))
                    } else {
                        return nil
                    }
                }
                return PCMAudio(samples: samples, sampleRate: Double(rate))
            default:
                break
            }
            offset = body + declared + (declared & 1)
        }
        return nil
    }
}
