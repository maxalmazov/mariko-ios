import AVFoundation
import MediaToolbox

/// Real-time sound processing attached to a composition audio track through an audio tap:
/// gain above 100%, clean voice, loudness leveling, more bass, brighter.
/// Runs both in the preview and in the export.
final class FxProcessor {
    /// Biquad filter (Robert Bristow-Johnson's formulas).
    struct Biquad {
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

        mutating func run(_ x: Double) -> Double {
            let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }

        static func highpass(_ f: Double, q: Double, sr: Double) -> Biquad {
            let w = 2 * Double.pi * f / sr, c = cos(w), al = sin(w) / (2 * q), a0 = 1 + al
            var o = Biquad()
            o.b0 = (1 + c) / 2 / a0; o.b1 = -(1 + c) / a0; o.b2 = (1 + c) / 2 / a0
            o.a1 = -2 * c / a0; o.a2 = (1 - al) / a0
            return o
        }

        /// Peaking band around `f`.
        static func peak(_ f: Double, gainDb: Double, q: Double, sr: Double) -> Biquad {
            let A = pow(10, gainDb / 40), w = 2 * Double.pi * f / sr, c = cos(w), al = sin(w) / (2 * q)
            let a0 = 1 + al / A
            var o = Biquad()
            o.b0 = (1 + al * A) / a0; o.b1 = -2 * c / a0; o.b2 = (1 - al * A) / a0
            o.a1 = -2 * c / a0; o.a2 = (1 - al / A) / a0
            return o
        }

        static func shelf(_ f: Double, gainDb: Double, high: Bool, sr: Double) -> Biquad {
            let A = pow(10, gainDb / 40), w = 2 * Double.pi * f / sr, c = cos(w), s = sin(w)
            let al = s / 2 * 2.0.squareRoot(), sq = 2 * A.squareRoot() * al
            var b0, b1, b2, a0, a1, a2: Double
            if !high {
                b0 = A * ((A + 1) - (A - 1) * c + sq); b1 = 2 * A * ((A - 1) - (A + 1) * c); b2 = A * ((A + 1) - (A - 1) * c - sq)
                a0 = (A + 1) + (A - 1) * c + sq; a1 = -2 * ((A - 1) + (A + 1) * c); a2 = (A + 1) + (A - 1) * c - sq
            } else {
                b0 = A * ((A + 1) + (A - 1) * c + sq); b1 = -2 * A * ((A - 1) + (A + 1) * c); b2 = A * ((A + 1) + (A - 1) * c - sq)
                a0 = (A + 1) - (A - 1) * c + sq; a1 = 2 * ((A - 1) - (A + 1) * c); a2 = (A + 1) - (A - 1) * c - sq
            }
            var o = Biquad()
            o.b0 = b0 / a0; o.b1 = b1 / a0; o.b2 = b2 / a0; o.a1 = a1 / a0; o.a2 = a2 / a0
            return o
        }
    }

    let kind: Int
    let gain: Double
    let eq: EQ
    /// 0...1: depth of the adaptive noise gate.
    let noiseReduction: Double
    /// Measured noise levels by time on the track (see `NoiseFloor`); empty: start from the fixed level.
    private let noiseStarts: [NoiseStart]
    private var noisePart = -1
    private var filters: [[Biquad]] = []
    private var noiseFloor = NoiseFloor.fallback
    /// The floor never climbs above this, so long loud sound cannot turn into "noise".
    private var noiseCeiling = NoiseFloor.fallbackCeiling
    private var floorUp = 0.0, floorDown = 0.0
    private var nrGain = 1.0
    private var env = 0.0
    private var gateGain = 1.0
    private var attack = 0.0, release = 0.0, gateCoef = 0.0
    private var scratch = [Double](repeating: 0, count: 8)

    init(kind: Int, gain: Double, eq: EQ = EQ(), noiseReduction: Double = 0, noiseStarts: [NoiseStart] = []) {
        self.noiseStarts = noiseStarts
        self.kind = kind
        self.gain = gain
        self.eq = eq
        self.noiseReduction = max(0, min(1, noiseReduction))
    }

    /// Nothing to do: no preset, unity gain, flat EQ, no noise reduction.
    var isNeutral: Bool { kind == 0 && abs(gain - 1) < 0.001 && eq.isFlat && noiseReduction < 0.01 }

    func prepare(sampleRate: Double, channels: Int) {
        let sr = max(8000, sampleRate)
        let preset: [Biquad]
        switch kind {
        case 1: preset = [.highpass(90, q: 0.707, sr: sr), .shelf(3000, gainDb: 2, high: true, sr: sr)]
        case 3: preset = [.shelf(120, gainDb: 6, high: false, sr: sr)]
        case 4: preset = [.shelf(3500, gainDb: 5, high: true, sr: sr)]
        default: preset = []
        }
        var eqChain: [Biquad] = []
        if abs(eq.low) >= 0.05 { eqChain.append(.shelf(150, gainDb: eq.low, high: false, sr: sr)) }
        if abs(eq.mid) >= 0.05 { eqChain.append(.peak(1200, gainDb: eq.mid, q: 0.8, sr: sr)) }
        if abs(eq.high) >= 0.05 { eqChain.append(.shelf(6000, gainDb: eq.high, high: true, sr: sr)) }
        let chain = preset + eqChain
        // Everything the real-time callback needs is allocated here, never in `process`.
        filters = Array(repeating: chain, count: max(1, channels))
        scratch = [Double](repeating: 0, count: max(8, channels))
        attack = exp(-1 / (0.005 * sr))
        release = exp(-1 / (0.25 * sr))
        gateCoef = exp(-1 / (0.03 * sr))
        // The noise floor follows quiet levels slowly up and quickly down.
        floorUp = exp(-1 / (5.0 * sr))
        floorDown = exp(-1 / (0.05 * sr))
        noisePart = -1
        move(to: 0)
        nrGain = 1
        env = 0
        gateGain = 1
    }

    /// Tells the noise gate which second of the track comes next: a part from another recording starts from
    /// its own noise level. Called on the audio thread, so it only reads the prepared list.
    func move(to time: Double) {
        var part = 0
        for i in noiseStarts.indices where noiseStarts[i].time <= time + 0.001 { part = i }
        guard part != noisePart else { return }
        noisePart = part
        let measured = noiseStarts.isEmpty ? nil : noiseStarts[part].level
        noiseFloor = measured ?? NoiseFloor.fallback
        noiseCeiling = measured ?? NoiseFloor.fallbackCeiling
    }

    /// Gain for the current envelope level (linear amplitude).
    private func dynamicsGain(_ level: Double) -> Double {
        let db = 20 * log10(max(level, 1e-6))
        switch kind {
        case 1:
            // Gentle compression of loud parts plus makeup gain.
            let thr = -22.0, ratio = 3.0, makeup = 5.0
            let over = max(0, db - thr)
            return pow(10, (makeup - over * (1 - 1 / ratio)) / 20)
        case 2:
            let thr = -26.0, ratio = 4.0, makeup = 9.0
            let over = max(0, db - thr)
            return pow(10, (makeup - over * (1 - 1 / ratio)) / 20)
        default:
            return 1
        }
    }

    /// Processes `frames` frames of Float32 audio in place.
    func process(_ abl: UnsafeMutableAudioBufferListPointer, frames: Int, interleaved: Bool, channels: Int) {
        if isNeutral { return }
        // No allocation on the audio thread: channels beyond what `prepare` set up are left untouched.
        let nch = max(1, min(channels, filters.count, scratch.count))
        // Interleaved samples are laid out with the real channel count, even if fewer are processed.
        let stride = max(1, channels)

        func sample(_ ch: Int, _ i: Int) -> UnsafeMutablePointer<Float>? {
            if interleaved {
                guard let p = abl[0].mData?.assumingMemoryBound(to: Float.self) else { return nil }
                return p + i * stride + ch
            }
            guard ch < abl.count, let p = abl[ch].mData?.assumingMemoryBound(to: Float.self) else { return nil }
            return p + i
        }

        for i in 0..<frames {
            // Filters per channel, then a linked envelope over all channels.
            var peak = 0.0
            for ch in 0..<nch {
                guard let p = sample(ch, i) else { continue }
                var v = Double(p.pointee)
                for k in filters[ch].indices { v = filters[ch][k].run(v) }
                scratch[ch] = v
                peak = max(peak, abs(v))
            }
            let coef = peak > env ? attack : release
            env = coef * env + (1 - coef) * peak
            var g = dynamicsGain(env)
            if kind == 1 {
                // Noise gate: quiet pauses between words go down by up to 18 dB.
                let target = env < 0.004 ? 0.125 : 1.0
                gateGain = gateCoef * gateGain + (1 - gateCoef) * target
                g *= gateGain
            }
            if noiseReduction > 0.01 {
                // Adaptive gate: sounds near the estimated noise floor go down by up to 24 dB.
                // The floor drops quickly to quiet levels and creeps up only while the sound stays
                // near it, so loud sound never becomes the "noise".
                if env < noiseFloor {
                    noiseFloor = max(1e-5, floorDown * noiseFloor + (1 - floorDown) * env)
                } else if env < noiseFloor * 4 {
                    noiseFloor = min(max(noiseFloor, noiseCeiling), floorUp * noiseFloor + (1 - floorUp) * env)
                }
                let open = env > noiseFloor * 3.0
                let depth = pow(10, -24 * noiseReduction / 20)
                nrGain = gateCoef * nrGain + (1 - gateCoef) * (open ? 1.0 : depth)
                g *= nrGain
            }
            g *= gain
            for ch in 0..<nch {
                guard let p = sample(ch, i) else { continue }
                var y = scratch[ch] * g
                // Soft limiter keeps peaks below full scale.
                if abs(y) > 0.9 { y = (y > 0 ? 1 : -1) * (0.9 + 0.1 * tanh((abs(y) - 0.9) / 0.1)) }
                p.pointee = Float(y)
            }
        }
    }
}

private final class TapContext {
    let fx: FxProcessor
    var interleaved = false
    var channels = 2
    /// The processing works on 32-bit float samples only; anything else passes through unchanged.
    var supported = false

    init(fx: FxProcessor) { self.fx = fx }
}

enum AudioTap {
    /// A tap that applies `kind` processing and `gain` (linear) to the track, or nil when nothing is needed.
    static func make(kind: Int, gain: Double, eq: EQ = EQ(), noiseReduction: Double = 0,
                     noiseStarts: [NoiseStart] = []) -> MTAudioProcessingTap? {
        let fx = FxProcessor(kind: kind, gain: gain, eq: eq, noiseReduction: noiseReduction, noiseStarts: noiseStarts)
        if fx.isNeutral { return nil }
        let ctx = TapContext(fx: fx)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(ctx).toOpaque()),
            init: { _, clientInfo, storageOut in
                storageOut.pointee = clientInfo
            },
            finalize: { tap in
                Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let ctx = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let f = format.pointee
                ctx.channels = Int(f.mChannelsPerFrame)
                ctx.interleaved = (f.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
                ctx.supported = (f.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && f.mBitsPerChannel == 32
                ctx.fx.prepare(sampleRate: f.mSampleRate, channels: ctx.channels)
            },
            unprepare: nil,
            process: { tap, numberFrames, _, bufferList, numberFramesOut, flagsOut in
                var range = CMTimeRange.invalid
                let status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferList, flagsOut, &range, numberFramesOut)
                guard status == noErr else { return }
                let ctx = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                guard ctx.supported else { return }
                if range.start.isNumeric { ctx.fx.move(to: range.start.seconds) }
                ctx.fx.process(UnsafeMutableAudioBufferListPointer(bufferList), frames: Int(numberFramesOut.pointee),
                               interleaved: ctx.interleaved, channels: ctx.channels)
            })
        var tap: MTAudioProcessingTap?
        let err = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        if err != noErr {
            Unmanaged<TapContext>.fromOpaque(callbacks.clientInfo!).release()
            return nil
        }
        return tap
    }
}
