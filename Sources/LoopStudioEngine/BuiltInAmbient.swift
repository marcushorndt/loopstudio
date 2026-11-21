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
/// breath noise. A 12 dB state-variable low-pass shapes it. A slow LFO per voice (each with its own phase)
/// moves the filter and the level, and a slow random drift moves the pitch of each oscillator by a few cents,
/// so a held chord breathes and never stands still.
///
/// Telemetry: 0 the number of sounding voices, 1 the LFO of the newest voice (-1...1).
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
        var l1: Float = 0, l2: Float = 0, r1: Float = 0, r2: Float = 0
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
        uniCents = .allocate(capacity: Self.maxUnison); uniCents.initialize(repeating: 0, count: Self.maxUnison)
        uniL = .allocate(capacity: Self.maxUnison); uniL.initialize(repeating: 0.707, count: Self.maxUnison)
        uniR = .allocate(capacity: Self.maxUnison); uniR.initialize(repeating: 0.707, count: Self.maxUnison)
        // The drift glides to a new target in about 1.5 s; a new target comes about every 2.5 s.
        driftCoef = 1 - expf(-Float(Self.block) / (1.5 * Float(sampleRate)))
        driftChance = Float(Self.block) / (2.5 * Float(sampleRate))
        super.init(spec: spec, sampleRate: sampleRate)
    }

    deinit {
        voices.deallocate(); phases.deallocate(); drifts.deallocate(); driftTargets.deallocate(); increments.deallocate()
        uniCents.deallocate(); uniL.deallocate(); uniR.deallocate()
    }

    override func configure(_ p: [String: Double]) {
        let shape = value(p, "shape")
        if shape <= 0.5 { let t = shape * 2; wSine = 1 - t; wTri = t; wSaw = 0 }
        else { let t = (shape - 0.5) * 2; wSine = 0; wTri = 1 - t; wSaw = t }
        unison = max(1, min(Self.maxUnison, Int(value(p, "unison").rounded())))
        detune = value(p, "detune"); spread = value(p, "spread")
        subLevel = value(p, "sub"); fifthLevel = value(p, "fifth"); shimmerLevel = value(p, "shimmer"); noiseLevel = value(p, "noise")
        cutoff = value(p, "cutoff"); resonance = value(p, "resonance"); keyTrack = value(p, "keyTrack")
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
        // A voice taken over keeps its level, so the steal does not click.
        if voices[pick].active { v.env = voices[pick].env; v.l1 = voices[pick].l1; v.l2 = voices[pick].l2; v.r1 = voices[pick].r1; v.r2 = voices[pick].r2 }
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
            for vi in 0..<Self.voiceCount where voices[vi].active { renderVoice(vi, l + start, r + start, n) }
            start += n
        }
    }

    @inline(__always) private func renderVoice(_ vi: Int, _ outL: UnsafeMutablePointer<Float>, _ outR: UnsafeMutablePointer<Float>, _ frames: Int) {
        var v = voices[vi]
        // Control rate: pitch, drift, LFO and filter once per block.
        let pitch = Float(v.note) + tune + bend
        let f0 = 440 * powf(2, (pitch - 69) / 12)
        let base = pick(vi)
        for u in 0..<unison {
            let k = base + u
            if driftNoise.next() * 0.5 + 0.5 < driftChance { driftTargets[k] = driftNoise.next() }
            drifts[k] += (driftTargets[k] - drifts[k]) * driftCoef
            let cents = uniCents[u] + drifts[k] * drift * 12
            increments[k] = min(0.45, f0 * powf(2, cents / 1200) / rate)
        }
        let voiceDrift = powf(2, drifts[base] * drift * 12 / 1200)
        let dSub = f0 * 0.5 * voiceDrift / rate, dFifth = f0 * 1.5 * voiceDrift / rate, dAir = min(0.45, f0 * 2 * voiceDrift / rate)
        v.lfo += lfoRate * Float(frames) / rate
        if v.lfo >= 1 { v.lfo -= 1 }
        let lfo = sine(v.lfo)
        let fc = min(rate * 0.45, max(20, cutoff * powf(2, keyTrack * (pitch - 60) / 12 + lfo * motionFilter * 1.5)))
        let g = tanf(.pi * fc / rate)
        let kq = 2 - 2 * min(0.95, resonance)
        let a1 = 1 / (1 + g * (g + kq)), a2 = g * a1, a3 = g * a2
        let level = v.gain * volume * 0.35 * (1 - motionLevel * 0.5 * (1 - lfo))
        let fifthOn = fifthLevel > 0, airOn = shimmerLevel > 0, subOn = subLevel > 0, noiseOn = noiseLevel > 0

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
                if wSine > 0 { s += wSine * sine(ph) }
                if wTri > 0 { s += wTri * (4 * abs(ph - 0.5) - 1) }
                if wSaw > 0 { s += wSaw * (2 * ph - 1 - polyBlep(ph, dt)) }
                sl += s * uniL[u]; sr += s * uniR[u]
            }
            sl *= uniNorm; sr *= uniNorm
            var mono: Float = 0
            if subOn { v.sub += dSub; if v.sub >= 1 { v.sub -= 1 }; mono += subLevel * sine(v.sub) }
            if fifthOn { v.fifth += dFifth; if v.fifth >= 1 { v.fifth -= 1 }; mono += fifthLevel * 0.6 * sine(v.fifth) }
            if airOn { v.air += dAir; if v.air >= 1 { v.air -= 1 }; mono += shimmerLevel * 0.5 * sine(v.air) }
            if noiseOn { mono += noiseLevel * 0.4 * noise.next() }
            let xl = sl + mono * 0.707, xr = sr + mono * 0.707
            // Zavalishin's state-variable filter, low-pass out, one per side.
            let v3l = xl - v.l2
            let v1l = a1 * v.l1 + a2 * v3l
            let v2l = v.l2 + a2 * v.l1 + a3 * v3l
            v.l1 = 2 * v1l - v.l1; v.l2 = 2 * v2l - v.l2
            let v3r = xr - v.r2
            let v1r = a1 * v.r1 + a2 * v3r
            let v2r = v.r2 + a2 * v.r1 + a3 * v3r
            v.r1 = 2 * v1r - v.r1; v.r2 = 2 * v2r - v.r2
            let amp = v.env * level
            outL[i] += v2l * amp
            outR[i] += v2r * amp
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
