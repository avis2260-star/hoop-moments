import Foundation

/// Background music for highlight videos, made by the app (original, nothing to license): a four-chord
/// loop with bass and, for "upbeat", drums. Rendered to 16-bit mono PCM / WAV.
public enum MusicSynth {
    public static let sampleRate = 22_050

    /// Mono samples, `seconds` long, fading in briefly and out over the last 1.5 s.
    public static func render(_ style: HighlightMusic, seconds: Double, sampleRate: Int = sampleRate) -> [Int16] {
        guard style != .none, seconds > 0 else { return [] }
        let n = Int(seconds * Double(sampleRate))
        let sr = Double(sampleRate)
        let bpm = style == .upbeat ? 112.0 : 80.0
        let beat = 60 / bpm
        let bar = beat * 4
        // I – V – vi – IV, one chord per bar (frequencies of the chord tones)
        let chords: [[Double]] = [[261.63, 329.63, 392.00], [196.00, 246.94, 293.66],
                                  [220.00, 261.63, 329.63], [174.61, 220.00, 261.63]]
        var noise = UInt32(12345)
        func random() -> Double {  // tiny deterministic LCG: same music every time
            noise = noise &* 1_664_525 &+ 1_013_904_223
            return Double(noise >> 8) / Double(1 << 24) * 2 - 1
        }
        var out = [Int16](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / sr
            let chord = chords[Int(t / bar) % chords.count]
            let inBeat = t.truncatingRemainder(dividingBy: beat)
            let beatIndex = Int(t / beat) % 4
            // pad: soft chord, slow swell per bar
            let swell = 0.6 + 0.4 * sin(.pi * t.truncatingRemainder(dividingBy: bar) / bar)
            var v = chord.reduce(0) { $0 + sin(2 * .pi * $1 * t) } / 3 * 0.18 * swell
            // bass: chord root an octave down; eighths (upbeat) or held (calm)
            let root = chord[0] / 2
            let bassEnv = style == .upbeat ? exp(-t.truncatingRemainder(dividingBy: beat / 2) * 6) : 0.8
            v += sin(2 * .pi * root * t) * 0.22 * bassEnv
            switch style {
            case .upbeat:
                // kick on every beat, snare (noise) on 2 and 4, hi-hat on the eighths
                v += sin(2 * .pi * (55 + 90 * exp(-inBeat * 30)) * inBeat) * exp(-inBeat * 9) * 0.45
                if beatIndex == 1 || beatIndex == 3 { v += random() * exp(-inBeat * 18) * 0.22 }
                let inEighth = t.truncatingRemainder(dividingBy: beat / 2)
                v += random() * exp(-inEighth * 60) * 0.06
            case .calm:
                // arpeggio: the chord tones an octave up, one per beat
                let note = chord[beatIndex % 3] * 2
                v += sin(2 * .pi * note * t) * exp(-inBeat * 3) * 0.12
            case .none:
                break
            }
            let fadeIn = min(1, t / 0.5), fadeOut = min(1, (seconds - t) / 1.5)
            out[i] = Int16(max(-1, min(1, v * fadeIn * fadeOut)) * 30_000)
        }
        return out
    }

    /// A playable WAV file (16-bit PCM, mono).
    public static func wav(_ samples: [Int16], sampleRate: Int = sampleRate) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        samples.withUnsafeBufferPointer { buf in
            for s in buf { u16(UInt16(bitPattern: s.littleEndian)) }
        }
        return d
    }
}
