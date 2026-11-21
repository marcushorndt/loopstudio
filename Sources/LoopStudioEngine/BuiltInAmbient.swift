import Foundation
import LoopStudioCore

// The ambient instruments: the Drone (pads and drones) and the Bell (singing bowl, gong, chime, soft tine).
// Both are made for slow, quiet music: long envelopes, slow motion, no clicks.

@inline(__always) private func dbToLinear(_ db: Float) -> Float { powf(10, db / 20) }

/// A sine table with one guard point, for oscillators that run many times per sample.
private let sineSize = 4096
nonisolated(unsafe) private let sineTable: UnsafeMutablePointer<Float> = {
    let t = UnsafeMutablePointer<Float>.allocate(capacity: sineSize + 1)
    for i in 0...sineSize { t[i] = sinf(2 * .pi * Float(i) / Float(sineSize)) }
    return t
}()

/// Sine of a phase 0..<1.
@inline(__always) private func sine(_ phase: Float) -> Float {
    let x = phase * Float(sineSize)
    let i = Int(x)
    let f = x - Float(i)
    let a = sineTable[i & (sineSize - 1)], b = sineTable[(i & (sineSize - 1)) + 1]
    return a + (b - a) * f
}

@inline(__always) private func polyBlep(_ t: Float, _ dt: Float) -> Float {
    if t < dt {
        let x = t / dt
        return x + x - x * x - 1
    } else if t > 1 - dt {
        let x = (t - 1) / dt
        return x * x + x + x + 1
    }
    return 0
}

/// A xorshift noise source. Deterministic, so a render sounds the same each time.
private struct Noise {
    var state: UInt32
    init(seed: UInt32 = 0x2545_F491) { state = seed == 0 ? 1 : seed }
    @inline(__always) mutating func next() -> Float {
        state ^= state << 13
        state ^= state >> 17
        state ^= state << 5
        return Float(Int32(bitPattern: state)) / 2_147_483_648
    }
}

// MARK: Drone

/// A polyphonic pad and drone synth. Each voice has up to seven detuned oscillators that morph from sine over
/// triangle to saw, spread over the stereo picture, plus a sub octave, a fifth, an octave up ("shimmer") and
/// breath noise. A state-variable filter shapes it: low-pass 12 or 24 dB, band-pass, high-pass, notch or a vowel
/// filter (three formants that glide from u over o, a, e to i as the cutoff rises). A second filter follows the
/// first (Serial) or runs beside it (Parallel), at a distance in semitones from the first cutoff, and Balance mixes
/// the two. A slow LFO per voice (each with its own phase)
/// moves the filter and the level, and a slow random drift moves the pitch of each oscillator by a few cents,
/// so a held chord breathes and never stands still.
///
/// Three mod oscillators run free beside that, the same for every voice and never restarted by a note, so the
/// motion goes on over a chord change. Each has two destinations with an amount; a destination can be another
/// mod oscillator's rate or depth, so the oscillators drive each other as in a modular patch. Voices reads the
/// periodic shapes at a phase of each voice's own, so a chord moves unevenly. The oscillators update once per
/// 32 samples and read each other's values of the block before, so a loop of them is stable.
///
/// Telemetry: 0 the number of sounding voices, 1 the LFO of the newest voice (-1...1), 2 to 4 the mod oscillators.
final class DroneDSP: DSPInstrument, @unchecked Sendable {
    static let voiceCount = 16
    static let maxUnison = 7
    private static let block = 32

    private struct Voice {
        var active = false
        var keyDown = false
        var note: UInt8 = 0
        var serial: UInt32 = 0
        var gain: Float = 1
        var env: Float = 0
        /// 0 attack, 1 decay and sustain, 2 release.
        var stage: UInt8 = 0
        var sub: Float = 0, fifth: Float = 0, air: Float = 0
        var lfo: Float = 0
        /// The voice's phase offset for the mod oscillators (0...1, scaled by Voices).
        var modOffset: Float = 0
    }

    // Knobs.
    private var wSine: Float = 1, wTri: Float = 0, wSaw: Float = 0
    private var unison = 3
    private var detune: Float = 8, spread: Float = 0.6
    private var subLevel: Float = 0.3, fifthLevel: Float = 0, shimmerLevel: Float = 0.1, noiseLevel: Float = 0.05
    private var cutoff: Float = 1800, resonance: Float = 0.15, keyTrack: Float = 0.5
    private var attackCoef: Float = 0, decayCoef: Float = 0, sustain: Float = 0.85, releaseCoef: Float = 0.999
    private var lfoRate: Float = 0.08, motionFilter: Float = 0.3, motionLevel: Float = 0.15, drift: Float = 0.3
    private var tune: Float = 0, velocitySense: Float = 0.3, volume: Float = 0.4
    private var shapeKnob: Float = 0.35
    private var filterType = 0, filter2Type = 0, filterSerial = true
    private var filter2Offset: Float = 12, filter2Resonance: Float = 0.2, filterBalance: Float = 0.5
    /// Per voice: 2 filters × 3 stages × 2 sides × 2 integrator states.
    private static let filterFloats = 24
    private let filterState: UnsafeMutablePointer<Float>

    // Mod oscillators: settings, then state.
    private static let mods = 3
    private var modRate: [Float] = [0.05, 0.013, 0.21]
    private var modShape: [Int] = [0, 2, 0]
    /// Per oscillator two routes: destination index (BuiltInInstruments.droneModTargets) and amount.
    private var modDest: [Int] = [0, 0, 0, 0, 0, 0]
    private var modAmt: [Float] = [0, 0, 0, 0, 0, 0]
    private var modVoices: Float = 0.5
    private var modActive = false
    private var modPhase: [Float] = [0, 0.33, 0.66]
    /// The output of each oscillator in the last block, -1...1, without its depth.
    private var modOut: [Float] = [0, 0, 0]
    private var modDepth: [Float] = [1, 1, 1]
    private var randPrev: [Float] = [0, 0, 0], randNext: [Float] = [0, 0, 0], stepSmooth: [Float] = [0, 0, 0]
    private var modNoise = Noise(seed: 0x51F1_5EED)
    /// One voice's sums per destination (index 1 to 11), reused so the audio thread does not allocate.
    private var voiceMod: [Float] = Array(repeating: 0, count: 20)
    private let stepCoef: Float

    // Per unison oscillator: the detune in cents and the pan gains.
    private let uniCents: UnsafeMutablePointer<Float>
    private let uniL: UnsafeMutablePointer<Float>
    private let uniR: UnsafeMutablePointer<Float>
    private var uniNorm: Float = 1

    private let voices: UnsafeMutablePointer<Voice>
    /// voiceCount × maxUnison: phase, drift now, drift target, phase increment.
    private let phases: UnsafeMutablePointer<Float>
    private let drifts: UnsafeMutablePointer<Float>
    private let driftTargets: UnsafeMutablePointer<Float>
    private let increments: UnsafeMutablePointer<Float>

    private var serial: UInt32 = 0
    private var newest = 0
    private var bend: Float = 0
    private var noise = Noise()
    private var driftNoise = Noise(seed: 0x68E3_1DA4)
    private let rate: Float
    private let driftCoef: Float
    private let driftChance: Float

    override init(spec: EffectSpec, sampleRate: Double) {
        rate = Float(sampleRate)
        let n = Self.voiceCount * Self.maxUnison
        voices = .allocate(capacity: Self.voiceCount)
        voices.initialize(repeating: Voice(), count: Self.voiceCount)
        phases = .allocate(capacity: n); phases.initialize(repeating: 0, count: n)
        drifts = .allocate(capacity: n); drifts.initialize(repeating: 0, count: n)
        driftTargets = .allocate(capacity: n); driftTargets.initialize(repeating: 0, count: n)
        increments = .allocate(capacity: n); increments.initialize(repeating: 0, count: n)
        filterState = .allocate(capacity: Self.voiceCount * Self.filterFloats)
        filterState.initialize(repeating: 0, count: Self.voiceCount * Self.filterFloats)
        uniCents = .allocate(capacity: Self.maxUnison); uniCents.initialize(repeating: 0, count: Self.maxUnison)
        uniL = .allocate(capacity: Self.maxUnison); uniL.initialize(repeating: 0.707, count: Self.maxUnison)
        uniR = .allocate(capacity: Self.maxUnison); uniR.initialize(repeating: 0.707, count: Self.maxUnison)
        // The drift glides to a new target in about 1.5 s; a new target comes about every 2.5 s.
        driftCoef = 1 - expf(-Float(Self.block) / (1.5 * Float(sampleRate)))
        driftChance = Float(Self.block) / (2.5 * Float(sampleRate))
        // A Step jump glides over about 60 ms, so it does not click.
        stepCoef = 1 - expf(-Float(Self.block) / (0.06 * Float(sampleRate)))
        super.init(spec: spec, sampleRate: sampleRate)
    }

    deinit {
        filterState.deallocate()
        voices.deallocate(); phases.deallocate(); drifts.deallocate(); driftTargets.deallocate(); increments.deallocate()
        uniCents.deallocate(); uniL.deallocate(); uniR.deallocate()
    }

    override func configure(_ p: [String: Double]) {
        let shape = value(p, "shape")
        shapeKnob = shape
        if shape <= 0.5 { let t = shape * 2; wSine = 1 - t; wTri = t; wSaw = 0 }
        else { let t = (shape - 0.5) * 2; wSine = 0; wTri = 1 - t; wSaw = t }
        unison = max(1, min(Self.maxUnison, Int(value(p, "unison").rounded())))
        detune = value(p, "detune"); spread = value(p, "spread")
        subLevel = value(p, "sub"); fifthLevel = value(p, "fifth"); shimmerLevel = value(p, "shimmer"); noiseLevel = value(p, "noise")
        cutoff = value(p, "cutoff"); resonance = value(p, "resonance"); keyTrack = value(p, "keyTrack")
        filterType = Int(value(p, "filterType").rounded())
        filter2Type = Int(value(p, "filter2Type").rounded()) - 1
        filterSerial = value(p, "filterRouting") < 0.5
        filter2Offset = value(p, "filter2Offset"); filter2Resonance = value(p, "filter2Resonance")
        filterBalance = value(p, "filterBalance")
        // The attack aims past 1, so it arrives in its time and does not crawl the last bit.
        let attack = max(0.005, value(p, "attack") / 1000)
        attackCoef = 1 - expf(-1 / (attack / 1.466 * rate))
        decayCoef = 1 - expf(-1 / (max(0.005, value(p, "decay") / 1000) / 4.6 * rate))
        sustain = value(p, "sustain")
        releaseCoef = expf(logf(0.001) / (max(0.01, value(p, "release") / 1000) * rate))
        lfoRate = value(p, "motionRate"); motionFilter = value(p, "motionFilter"); motionLevel = value(p, "motionLevel")
        drift = value(p, "drift")
        tune = value(p, "tune"); velocitySense = value(p, "velocity")
        volume = dbToLinear(value(p, "volume"))
        for i in 0..<Self.mods {
            modRate[i] = value(p, "m\(i + 1)Rate")
            modShape[i] = Int(value(p, "m\(i + 1)Shape").rounded())
            modDest[i * 2] = Int(value(p, "m\(i + 1)DestA").rounded()); modAmt[i * 2] = value(p, "m\(i + 1)AmtA")
            modDest[i * 2 + 1] = Int(value(p, "m\(i + 1)DestB").rounded()); modAmt[i * 2 + 1] = value(p, "m\(i + 1)AmtB")
        }
        modVoices = value(p, "modVoices")
        modActive = (0..<6).contains { modDest[$0] != 0 && modAmt[$0] != 0 }
        // The oscillators spread evenly over the detune and the stereo picture, outer ones wide.
        for u in 0..<Self.maxUnison {
            let x: Float = unison == 1 ? 0 : Float(u) / Float(unison - 1) * 2 - 1
            uniCents[u] = x * detune
            let pan = (u % 2 == 0 ? x : -x) * spread
            let angle = (pan + 1) * .pi / 4
            uniL[u] = cosf(angle); uniR[u] = sinf(angle)
        }
        uniNorm = 1 / sqrtf(Float(unison))
    }

    override func clearState() {
        for vi in 0..<Self.voiceCount { voices[vi].active = false }
    }

    override func noteOn(_ note: UInt8, _ velocity: UInt8) {
        var pick = -1, released = -1, oldest = -1
        for vi in 0..<Self.voiceCount {
            let v = voices[vi]
            if !v.active { pick = vi; break }
            if !v.keyDown, released < 0 || v.env < voices[released].env { released = vi }
            if oldest < 0 || v.serial < voices[oldest].serial { oldest = vi }
        }
        if pick < 0 { pick = released >= 0 ? released : oldest }
        serial &+= 1
        let vel = Float(velocity) / 127
        var v = Voice()
        v.active = true; v.keyDown = true; v.note = note; v.serial = serial
        v.gain = 1 - velocitySense * (1 - vel)
        // Each voice starts its LFO at its own place (the golden ratio spreads them), so a chord moves unevenly.
        v.lfo = (Float(serial) * 0.618_034).truncatingRemainder(dividingBy: 1)
        v.modOffset = (Float(serial) * 0.381_966).truncatingRemainder(dividingBy: 1)
        // A voice taken over keeps its level, so the steal does not click.
        if voices[pick].active { v.env = voices[pick].env }
        else { (filterState + pick * Self.filterFloats).update(repeating: 0, count: Self.filterFloats) }
        voices[pick] = v
        for u in 0..<Self.maxUnison {
            let k = pick * Self.maxUnison + u
            phases[k] = (Float(u) * 0.377 + Float(serial) * 0.131).truncatingRemainder(dividingBy: 1)
        }
        newest = pick
    }

    override func noteOff(_ note: UInt8) {
        for vi in 0..<Self.voiceCount where voices[vi].active && voices[vi].keyDown && voices[vi].note == note {
            voices[vi].keyDown = false
            voices[vi].stage = 2
        }
    }

    override func allNotesOff() {
        for vi in 0..<Self.voiceCount where voices[vi].active && voices[vi].keyDown {
            voices[vi].keyDown = false
            voices[vi].stage = 2
        }
    }

    override func pitchBend(_ amount: Float) { bend = amount * 2 }

    override func renderVoices(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, frames: Int) {
        var start = 0
        while start < frames {
            let n = min(Self.block, frames - start)
            if modActive { advanceMods(n) }
            for vi in 0..<Self.voiceCount where voices[vi].active { renderVoice(vi, l + start, r + start, n) }
            start += n
        }
    }

    /// The coefficients of one state-variable stage, after Zavalishin.
    private struct Stage {
        var a1: Float = 0, a2: Float = 0, a3: Float = 0, k: Float = 2
        init() {}
        init(_ fc: Float, _ k: Float, _ rate: Float) {
            let g = tanf(.pi * min(rate * 0.45, max(20, fc)) / rate)
            self.k = k
            a1 = 1 / (1 + g * (g + k)); a2 = g * a1; a3 = g * a2
        }
    }

    /// One filter: its type and up to three stages (two for the 24 dB low-pass, three formants for the vowel).
    private struct Setup {
        var type = -1
        var s0 = Stage(), s1 = Stage(), s2 = Stage()
        var g1: Float = 0, g2: Float = 0
    }

    /// The formants of u, o, a, e, i (Hz) and their levels.
    private static let vowels: [(Float, Float, Float)] = [(300, 870, 2240), (570, 840, 2410), (730, 1090, 2440), (530, 1840, 2480), (270, 2290, 3010)]

    private func setup(_ type: Int, _ fc: Float, _ res: Float) -> Setup {
        var f = Setup()
        f.type = type
        let k = 2 - 2 * min(0.95, max(0, res))
        switch type {
        case 1:
            // Two stages: the first without resonance, so the peak stays where one stage puts it.
            f.s0 = Stage(fc, 1.414, rate); f.s1 = Stage(fc, k, rate)
        case 5:
            // The cutoff picks the vowel: 100 Hz is u, 16 kHz is i, the steps between glide.
            let pos = min(1, max(0, log2f(max(1, fc) / 100) / log2f(160))) * 4
            let i = min(3, Int(pos)), t = pos - Float(i)
            let a = Self.vowels[i], b = Self.vowels[i + 1]
            let q = max(0.06, 0.3 - res * 0.26)
            f.s0 = Stage(a.0 + (b.0 - a.0) * t, q, rate)
            f.s1 = Stage(a.1 + (b.1 - a.1) * t, q, rate)
            f.s2 = Stage(a.2 + (b.2 - a.2) * t, q, rate)
            f.g1 = 0.6; f.g2 = 0.35
        default:
            f.s0 = Stage(fc, k, rate)
        }
        return f
    }

    /// One stage, one sample: returns (low-pass, band-pass) and moves the two states at `st`.
    @inline(__always) private static func tick(_ x: Float, _ c: Stage, _ st: UnsafeMutablePointer<Float>) -> (Float, Float) {
        let v3 = x - st[1]
        let v1 = c.a1 * st[0] + c.a2 * v3
        let v2 = st[1] + c.a2 * st[0] + c.a3 * v3
        st[0] = 2 * v1 - st[0]; st[1] = 2 * v2 - st[1]
        return (v2, v1)
    }

    /// One filter on one sample of one side. `st` holds its 3 stages × 2 states.
    @inline(__always) private static func run(_ x: Float, _ f: Setup, _ st: UnsafeMutablePointer<Float>) -> Float {
        switch f.type {
        case 0: return tick(x, f.s0, st).0
        case 1: return tick(tick(x, f.s0, st).0, f.s1, st + 2).0
        case 2: return tick(x, f.s0, st).1 * f.s0.k
        case 3: let (lp, bp) = tick(x, f.s0, st); return x - f.s0.k * bp - lp
        case 4: let (_, bp) = tick(x, f.s0, st); return x - f.s0.k * bp
        case 5:
            return tick(x, f.s0, st).1 * f.s0.k * 2 + tick(x, f.s1, st + 2).1 * f.s1.k * 2 * f.g1
                + tick(x, f.s2, st + 4).1 * f.s2.k * 2 * f.g2
        default: return x
        }
    }

    /// One control step of the three oscillators. Rate and depth routes read the outputs of the block before.
    private func advanceMods(_ frames: Int) {
        var rateExp: (Float, Float, Float) = (0, 0, 0)
        var depth: (Float, Float, Float) = (1, 1, 1)
        for r in 0..<6 where modAmt[r] != 0 {
            let src = modOut[r / 2] * modDepth[r / 2] * modAmt[r]
            switch modDest[r] {
            case 12: rateExp.0 += src * 2
            case 13: rateExp.1 += src * 2
            case 14: rateExp.2 += src * 2
            case 15: depth.0 += src
            case 16: depth.1 += src
            case 17: depth.2 += src
            default: break
            }
        }
        for i in 0..<Self.mods {
            let e = i == 0 ? rateExp.0 : i == 1 ? rateExp.1 : rateExp.2
            modDepth[i] = max(0, i == 0 ? depth.0 : i == 1 ? depth.1 : depth.2)
            var ph = modPhase[i] + modRate[i] * powf(2, e) * Float(frames) / rate
            if ph >= 1 {
                ph -= floorf(ph)
                randPrev[i] = randNext[i]; randNext[i] = modNoise.next()
            }
            modPhase[i] = ph
            switch modShape[i] {
            case 2: modOut[i] = randPrev[i] + (randNext[i] - randPrev[i]) * (1 - cosf(.pi * ph)) * 0.5
            case 3:
                stepSmooth[i] += (randNext[i] - stepSmooth[i]) * stepCoef
                modOut[i] = stepSmooth[i]
            default: modOut[i] = periodic(i, ph)
            }
        }
    }

    @inline(__always) private func periodic(_ i: Int, _ ph: Float) -> Float {
        modShape[i] == 1 ? 4 * abs(ph - 0.5) - 1 : sine(ph)
    }

    /// Fills `voiceMod` with the sum of the routes per sound destination (1 to 11, 18 and 19) for one voice.
    @inline(__always) private func fillVoiceMods(_ v: Voice) {
        for d in 0..<20 { voiceMod[d] = 0 }
        guard modActive else { return }
        for r in 0..<6 where modAmt[r] != 0 && (modDest[r] >= 1 && modDest[r] <= 11 || modDest[r] >= 18 && modDest[r] <= 19) {
            let i = r / 2
            var out = modOut[i]
            if modShape[i] <= 1 {
                var ph = modPhase[i] + v.modOffset * modVoices
                if ph >= 1 { ph -= 1 }
                out = periodic(i, ph)
            }
            voiceMod[modDest[r]] += out * modDepth[i] * modAmt[r]
        }
    }

    @inline(__always) private func renderVoice(_ vi: Int, _ outL: UnsafeMutablePointer<Float>, _ outR: UnsafeMutablePointer<Float>, _ frames: Int) {
        var v = voices[vi]
        // Control rate: pitch, drift, LFO and filter once per block.
        let pitch = Float(v.note) + tune + bend
        // The mod oscillators for this voice; all zero when no route is set.
        fillVoiceMods(v)
        let mCut = voiceMod[1], mLevel = voiceMod[2], mPitch = voiceMod[3], mDetune = voiceMod[4], mShape = voiceMod[5]
        let mPan = voiceMod[6], mRes = voiceMod[11]
        let f0 = 440 * powf(2, (pitch - 69) / 12 + mPitch / 12)
        let detuneScale = max(0, 1 + mDetune)
        var wS = wSine, wT = wTri, wW = wSaw
        if mShape != 0 {
            let sh = min(1, max(0, shapeKnob + mShape * 0.5))
            if sh <= 0.5 { wS = 1 - sh * 2; wT = sh * 2; wW = 0 } else { wS = 0; wT = 1 - (sh - 0.5) * 2; wW = (sh - 0.5) * 2 }
        }
        let pan = min(1, max(-1, mPan))
        let panL = cosf((pan + 1) * .pi / 4) * 1.414_214, panR = sinf((pan + 1) * .pi / 4) * 1.414_214
        let subL = min(1, max(0, subLevel + voiceMod[7] * 0.5)), fifthL = min(1, max(0, fifthLevel + voiceMod[8] * 0.5))
        let shimL = min(1, max(0, shimmerLevel + voiceMod[9] * 0.5)), noiseL = min(1, max(0, noiseLevel + voiceMod[10] * 0.5))
        let base = pick(vi)
        for u in 0..<unison {
            let k = base + u
            if driftNoise.next() * 0.5 + 0.5 < driftChance { driftTargets[k] = driftNoise.next() }
            drifts[k] += (driftTargets[k] - drifts[k]) * driftCoef
            let cents = uniCents[u] * detuneScale + drifts[k] * drift * 12
            increments[k] = min(0.45, f0 * powf(2, cents / 1200) / rate)
        }
        let voiceDrift = powf(2, drifts[base] * drift * 12 / 1200)
        let dSub = f0 * 0.5 * voiceDrift / rate, dFifth = f0 * 1.5 * voiceDrift / rate, dAir = min(0.45, f0 * 2 * voiceDrift / rate)
        v.lfo += lfoRate * Float(frames) / rate
        if v.lfo >= 1 { v.lfo -= 1 }
        let lfo = sine(v.lfo)
        let fc = min(rate * 0.45, max(20, cutoff * powf(2, keyTrack * (pitch - 60) / 12 + lfo * motionFilter * 1.5 + mCut * 3)))
        let f1 = setup(filterType, fc, resonance + mRes * 0.4)
        let f2 = filter2Type >= 0 ? setup(filter2Type, fc * powf(2, filter2Offset / 12 + voiceMod[18] * 3), filter2Resonance) : Setup()
        let bal = min(1, max(0, filterBalance + voiceMod[19] * 0.5))
        let two = filter2Type >= 0
        let st = filterState + vi * Self.filterFloats
        let level = v.gain * volume * 0.35 * (1 - motionLevel * 0.5 * (1 - lfo)) * max(0, 1 + mLevel * 0.5)
        let fifthOn = fifthL > 0, airOn = shimL > 0, subOn = subL > 0, noiseOn = noiseL > 0

        for i in 0..<frames {
            switch v.stage {
            case 0:
                v.env += (1.3 - v.env) * attackCoef
                if v.env >= 1 { v.env = 1; v.stage = 1 }
            case 1:
                v.env += (sustain - v.env) * decayCoef
            default:
                v.env *= releaseCoef
            }
            var sl: Float = 0, sr: Float = 0
            for u in 0..<unison {
                let k = base + u
                let dt = increments[k]
                var ph = phases[k] + dt
                if ph >= 1 { ph -= 1 }
                phases[k] = ph
                var s: Float = 0
                if wS > 0 { s += wS * sine(ph) }
                if wT > 0 { s += wT * (4 * abs(ph - 0.5) - 1) }
                if wW > 0 { s += wW * (2 * ph - 1 - polyBlep(ph, dt)) }
                sl += s * uniL[u]; sr += s * uniR[u]
            }
            sl *= uniNorm; sr *= uniNorm
            var mono: Float = 0
            if subOn { v.sub += dSub; if v.sub >= 1 { v.sub -= 1 }; mono += subL * sine(v.sub) }
            if fifthOn { v.fifth += dFifth; if v.fifth >= 1 { v.fifth -= 1 }; mono += fifthL * 0.6 * sine(v.fifth) }
            if airOn { v.air += dAir; if v.air >= 1 { v.air -= 1 }; mono += shimL * 0.5 * sine(v.air) }
            if noiseOn { mono += noiseL * 0.4 * noise.next() }
            let xl = sl + mono * 0.707, xr = sr + mono * 0.707
            // Filter 1, then filter 2 after it (Serial) or beside it (Parallel); Balance mixes the two paths.
            var yl = Self.run(xl, f1, st), yr = Self.run(xr, f1, st + 6)
            if two {
                let zl = Self.run(filterSerial ? yl : xl, f2, st + 12), zr = Self.run(filterSerial ? yr : xr, f2, st + 18)
                yl += (zl - yl) * bal; yr += (zr - yr) * bal
            }
            let amp = v.env * level
            outL[i] += yl * amp * panL
            outR[i] += yr * amp * panR
        }
        if v.stage == 2 && v.env < 0.00001 || v.stage == 1 && sustain <= 0 && v.env < 0.00001 { v.active = false }
        voices[vi] = v
    }

    @inline(__always) private func pick(_ vi: Int) -> Int { vi * Self.maxUnison }

    override func writeTelemetry() {
        var count: Float = 0
        for vi in 0..<Self.voiceCount where voices[vi].active { count += 1 }
        telemetry[0] = count
        telemetry[1] = sine(voices[newest].lfo)
        for i in 0..<Self.mods { telemetry[2 + i] = modOut[i] * modDepth[i] }
    }
}

// MARK: Bell

/// A struck instrument from modes: each note rings a set of decaying sines at the partial ratios of a singing
/// bowl, a gong, a chime or a soft tine (an electric-piano tine, the "high piano note"). Higher partials die
/// sooner (Damping), a soft mallet starts slowly and leaves out the high partials (Strike), and Beat splits each
/// mode into two close ones, which gives the slow wah-wah of a singing bowl. A note rings out by itself; a note
/// off does nothing, so the length of the MIDI note does not matter.
///
/// Telemetry: 0 the number of ringing voices.
final class BellDSP: DSPInstrument, @unchecked Sendable {
    static let voiceCount = 12
    static let maxModes = 24

    /// Partial ratios and levels per type, and how long a type rings compared to the Decay knob.
    struct Body {
        let ratios: [Float]
        let levels: [Float]
        let decayScale: Float
        /// How much faster high partials die than the Damping knob alone says.
        let dampingScale: Float
    }

    static let bodies: [Body] = [
        // Singing bowl.
        Body(ratios: [1, 2.77, 5.15, 8.08, 11.6, 15.7], levels: [1, 0.55, 0.3, 0.16, 0.08, 0.04], decayScale: 1, dampingScale: 1),
        // Gong: dense, out-of-tune partials close to the fundamental.
        Body(ratios: [1, 1.52, 2.03, 2.51, 2.98, 3.6, 4.17, 4.84, 5.5, 6.31, 7.2, 8.15],
             levels: [1, 0.7, 0.62, 0.5, 0.42, 0.35, 0.28, 0.22, 0.18, 0.14, 0.1, 0.08], decayScale: 1.2, dampingScale: 0.8),
        // Chime (a free bar).
        Body(ratios: [1, 2.756, 5.404, 8.933, 13.34, 18.64], levels: [1, 0.5, 0.35, 0.2, 0.1, 0.05], decayScale: 0.8, dampingScale: 1),
        // Soft tine: nearly harmonic, a strong fundamental, a short bright edge.
        Body(ratios: [1, 2, 3, 4.01, 5.02, 6.04, 7.1], levels: [1, 0.35, 0.12, 0.08, 0.04, 0.03, 0.05], decayScale: 0.5, dampingScale: 1.6),
    ]

    private struct Voice {
        var active = false
        var serial: UInt32 = 0
        var modes = 0
        var gain: Float = 0
        var attack: Float = 0
        var attackCoef: Float = 0.01
        var fade: Float = 1
        var fading = false
        var framesLeft = 0
    }

    private var type = 0
    private var tone: Float = 0.5, decay: Float = 8, damping: Float = 0.5, strike: Float = 0.3, beat: Float = 0.4
    private var spread: Float = 0.4, tune: Float = 0, velocitySense: Float = 0.6, volume: Float = 0.5
    private var bend: Float = 0

    private let voices: UnsafeMutablePointer<Voice>
    /// voiceCount × maxModes: the state (re, im), the rotation (c, s) with its decay, the pan gains.
    private let re: UnsafeMutablePointer<Float>
    private let im: UnsafeMutablePointer<Float>
    private let rc: UnsafeMutablePointer<Float>
    private let rs: UnsafeMutablePointer<Float>
    private let panL: UnsafeMutablePointer<Float>
    private let panR: UnsafeMutablePointer<Float>
    private var serial: UInt32 = 0
    private let rate: Float
    private let fadeCoef: Float

    override init(spec: EffectSpec, sampleRate: Double) {
        rate = Float(sampleRate)
        let n = Self.voiceCount * Self.maxModes
        voices = .allocate(capacity: Self.voiceCount)
        voices.initialize(repeating: Voice(), count: Self.voiceCount)
        re = .allocate(capacity: n); re.initialize(repeating: 0, count: n)
        im = .allocate(capacity: n); im.initialize(repeating: 0, count: n)
        rc = .allocate(capacity: n); rc.initialize(repeating: 0, count: n)
        rs = .allocate(capacity: n); rs.initialize(repeating: 0, count: n)
        panL = .allocate(capacity: n); panL.initialize(repeating: 0.707, count: n)
        panR = .allocate(capacity: n); panR.initialize(repeating: 0.707, count: n)
        fadeCoef = expf(logf(0.001) / (0.3 * Float(sampleRate)))
        super.init(spec: spec, sampleRate: sampleRate)
    }

    deinit {
        voices.deallocate(); re.deallocate(); im.deallocate(); rc.deallocate(); rs.deallocate(); panL.deallocate(); panR.deallocate()
    }

    override func configure(_ p: [String: Double]) {
        type = max(0, min(Self.bodies.count - 1, Int(value(p, "type").rounded())))
        tone = value(p, "tone"); decay = value(p, "decay"); damping = value(p, "damping")
        strike = value(p, "strike"); beat = value(p, "beat"); spread = value(p, "spread")
        tune = value(p, "tune"); velocitySense = value(p, "velocity")
        volume = dbToLinear(value(p, "volume"))
    }

    override func clearState() {
        for vi in 0..<Self.voiceCount { voices[vi].active = false }
    }

    override func noteOn(_ note: UInt8, _ velocity: UInt8) {
        // A free voice, else the one closest to its end.
        var pick = -1
        for vi in 0..<Self.voiceCount {
            if !voices[vi].active { pick = vi; break }
            if pick < 0 || voices[vi].framesLeft < voices[pick].framesLeft { pick = vi }
        }
        serial &+= 1
        let vel = Float(velocity) / 127
        let body = Self.bodies[type]
        let f0 = 440 * powf(2, (Float(note) + tune + bend - 69) / 12)
        // A harder hit (more Strike, more velocity) brings the high partials up and starts faster.
        let hardness = min(1, strike + (vel - 0.5) * 0.3 * velocitySense)
        let base = pick * Self.maxModes
        var count = 0
        var longest: Float = 0
        let split = beat * 0.004
        for (k, ratio) in body.ratios.enumerated() {
            let pair = split > 0.0001
            for side in pair ? [-1, 1] : [0] {
                guard count < Self.maxModes else { break }
                let f = f0 * ratio * (1 + Float(side) * split * 0.5 * (1 + Float(k) * 0.25))
                guard f < rate * 0.45, f > 10 else { continue }
                let t60 = max(0.05, decay * body.decayScale / powf(ratio, damping * 1.2 * body.dampingScale))
                longest = max(longest, t60)
                let radius = expf(logf(0.001) / (t60 * rate))
                let w = 2 * Float.pi * f / rate
                var level = body.levels[k] * powf(ratio, -(1 - hardness) * 1.5) * powf(ratio, (tone - 0.5))
                if pair { level *= 0.707 }
                let m = base + count
                rc[m] = radius * cosf(w); rs[m] = radius * sinf(w)
                // The state starts at the sine's zero crossing: no click.
                re[m] = level; im[m] = 0
                let x: Float = k == 0 && side == 0 ? 0 : (Float((k * 2 + (side > 0 ? 1 : 0)) % 5) / 2 - 1) * spread
                let angle = (x + 1) * .pi / 4
                panL[m] = cosf(angle); panR[m] = sinf(angle)
                count += 1
            }
        }
        var v = Voice()
        v.active = count > 0
        v.serial = serial
        v.modes = count
        v.gain = (1 - velocitySense * (1 - vel)) * volume * 0.3
        let attackTime = 0.0005 + (1 - hardness) * 0.012
        v.attackCoef = 1 - expf(-1 / (attackTime * rate))
        v.framesLeft = Int(longest * 1.05 * rate)
        voices[pick] = v
    }

    override func noteOff(_ note: UInt8) {}

    override func allNotesOff() {
        for vi in 0..<Self.voiceCount where voices[vi].active { voices[vi].fading = true }
    }

    override func pitchBend(_ amount: Float) { bend = amount * 2 }

    override func renderVoices(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, frames: Int) {
        for vi in 0..<Self.voiceCount where voices[vi].active {
            var v = voices[vi]
            let base = vi * Self.maxModes
            for i in 0..<frames {
                v.attack += (1 - v.attack) * v.attackCoef
                if v.fading { v.fade *= fadeCoef }
                var sl: Float = 0, sr: Float = 0
                for m in base..<(base + v.modes) {
                    let a = re[m], b = im[m]
                    let na = a * rc[m] - b * rs[m]
                    let nb = a * rs[m] + b * rc[m]
                    re[m] = na; im[m] = nb
                    sl += nb * panL[m]; sr += nb * panR[m]
                }
                let g = v.gain * v.attack * v.fade
                l[i] += sl * g
                r[i] += sr * g
            }
            v.framesLeft -= frames
            if v.framesLeft <= 0 || v.fade < 0.0001 { v.active = false }
            voices[vi] = v
        }
    }

    override func writeTelemetry() {
        var count: Float = 0
        for vi in 0..<Self.voiceCount where voices[vi].active { count += 1 }
        telemetry[0] = count
    }
}
