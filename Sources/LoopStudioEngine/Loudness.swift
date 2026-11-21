import Accelerate
import Foundation

/// Loudness after ITU-R BS.1770-4 and EBU R128: the integrated loudness (LUFS), the loudness range (LU,
/// EBU Tech 3342) and the true peak (dBTP, BS.1770 Annex 2). Offline, on whole buffers.
///
/// The K-weighting filters come from their analog prototypes for the actual sample rate, so 44.1 kHz
/// measures the same as 48 kHz. At 48 kHz the coefficients are the ones in the BS.1770 table.
public enum Loudness {
    /// The value for silence and for a level below every gate. JSON has no infinity.
    public static let silence = -200.0

    public struct Measurement: Sendable, Hashable, Codable {
        /// Integrated loudness in LUFS (`silence` when no block passes the gates).
        public var integrated: Double
        /// Loudness range in LU (0 for a signal shorter than one 3 s window).
        public var range: Double
        /// True peak in dBTP, from the signal oversampled 4 times.
        public var truePeakDb: Double
        /// The highest sample in dBFS.
        public var samplePeakDb: Double

        public init(integrated: Double, range: Double, truePeakDb: Double, samplePeakDb: Double) {
            self.integrated = integrated
            self.range = range
            self.truePeakDb = truePeakDb
            self.samplePeakDb = samplePeakDb
        }
    }

    /// All four values of a stereo buffer.
    public static func measure(_ audio: RenderedAudio) -> Measurement {
        measure(left: audio.left, right: audio.right, sampleRate: audio.sampleRate)
    }

    /// All four values. `right` nil measures a mono signal (one channel).
    public static func measure(left: [Float], right: [Float]?, sampleRate: Double) -> Measurement {
        let channels = right.map { [left, $0] } ?? [left]
        let powers = segmentPowers(channels, sampleRate: sampleRate)
        let peak = channels.map { c in c.reduce(Float(0)) { max($0, abs($1)) } }.max() ?? 0
        return Measurement(integrated: integrated(powers), range: range(powers),
                           truePeakDb: decibels(truePeak(channels)), samplePeakDb: decibels(peak))
    }

    /// Integrated loudness in LUFS.
    public static func integratedLoudness(left: [Float], right: [Float]?, sampleRate: Double) -> Double {
        integrated(segmentPowers(right.map { [left, $0] } ?? [left], sampleRate: sampleRate))
    }

    /// True peak of the channels as a linear value (1 = 0 dBTP).
    public static func truePeak(_ channels: [[Float]]) -> Float {
        var peak: Float = 0
        for channel in channels {
            interpolate(channel) { _, count, phases in
                for p in phases {
                    var m: Float = 0
                    vDSP_maxmgv(p, 1, &m, vDSP_Length(count))
                    peak = max(peak, m)
                }
            }
        }
        return peak
    }

    /// Per sample, the highest magnitude of all channels between this sample and the next, from the
    /// oversampled signal. A limiter that keeps this envelope under a ceiling keeps the true peak there.
    public static func truePeakEnvelope(_ channels: [[Float]]) -> [Float] {
        let frames = channels.first?.count ?? 0
        var envelope = [Float](repeating: 0, count: frames)
        envelope.withUnsafeMutableBufferPointer { env in
            for channel in channels {
                interpolate(channel) { start, count, phases in
                    for p in phases {
                        // env = max(env, |p|)
                        let out = env.baseAddress! + start
                        vDSP_vmaxmg(out, 1, p, 1, out, 1, vDSP_Length(count))
                    }
                }
            }
        }
        return envelope
    }

    public static func decibels(_ linear: Float) -> Double {
        linear <= 0 ? silence : Double(20 * log10(linear))
    }

    // MARK: K-weighting

    /// One second-order section, direct form II transposed.
    struct Biquad {
        var b0, b1, b2, a1, a2: Double
    }

    /// The two K-weighting stages for `fs`: the high shelf (head model) and the RLB high-pass.
    /// The analog parameters fit the 48 kHz table of BS.1770; the bilinear transform with prewarp
    /// gives the coefficients for any rate.
    static func kWeighting(sampleRate fs: Double) -> (shelf: Biquad, highPass: Biquad) {
        // Stage 1: high shelf, +4 dB above about 1.7 kHz.
        let f0 = 1681.974450955533, gain = 3.999843853973347, q = 0.7071752369554196
        var k = tan(.pi * f0 / fs)
        let vh = pow(10, gain / 20), vb = pow(vh, 0.4996667741545416)
        var a0 = 1 + k / q + k * k
        let shelf = Biquad(b0: (vh + vb * k / q + k * k) / a0, b1: 2 * (k * k - vh) / a0, b2: (vh - vb * k / q + k * k) / a0,
                           a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        // Stage 2: the revised low-frequency B curve, a high-pass at about 38 Hz.
        let f1 = 38.13547087602444, q1 = 0.5003270373238773
        k = tan(.pi * f1 / fs)
        a0 = 1 + k / q1 + k * k
        let highPass = Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q1 + k * k) / a0)
        return (shelf, highPass)
    }

    /// The mean square of the K-weighted signal per 100 ms segment, summed over the channels (all with
    /// weight 1: left, right or mono). A 400 ms block is 4 segments, a 3 s window 30. The last element
    /// holds the whole signal when it is shorter than one block.
    struct Powers {
        var segments: [Double]
        /// Mean square of the whole signal, for a signal shorter than one block.
        var whole: Double
    }

    static func segmentPowers(_ channels: [[Float]], sampleRate: Double) -> Powers {
        let frames = channels.first?.count ?? 0
        let segment = max(1, Int((sampleRate * 0.1).rounded()))
        let count = frames / segment
        var sums = [Double](repeating: 0, count: count)
        var total = 0.0
        let (s, h) = kWeighting(sampleRate: sampleRate)
        for channel in channels {
            var z1 = 0.0, z2 = 0.0, w1 = 0.0, w2 = 0.0
            channel.withUnsafeBufferPointer { x in
                var i = 0
                for seg in 0...count {
                    let end = seg < count ? i + segment : frames
                    var acc = 0.0
                    while i < end {
                        let input = Double(x[i])
                        let y = s.b0 * input + z1
                        z1 = s.b1 * input - s.a1 * y + z2
                        z2 = s.b2 * input - s.a2 * y
                        let out = h.b0 * y + w1
                        w1 = h.b1 * y - h.a1 * out + w2
                        w2 = h.b2 * y - h.a2 * out
                        acc += out * out
                        i += 1
                    }
                    if seg < count { sums[seg] += acc }
                    total += acc
                }
            }
        }
        let n = Double(segment)
        return Powers(segments: sums.map { $0 / n }, whole: frames > 0 ? total / Double(frames) : 0)
    }

    static func lufs(_ power: Double) -> Double {
        power > 0 ? -0.691 + 10 * log10(power) : silence
    }

    /// Mean powers of windows of `length` segments, one per segment step (75 % overlap for 400 ms).
    static func windows(_ segments: [Double], length: Int) -> [Double] {
        guard segments.count >= length else { return [] }
        var out: [Double] = []
        out.reserveCapacity(segments.count - length + 1)
        var sum = segments[0..<length].reduce(0, +)
        out.append(sum / Double(length))
        for i in length..<segments.count {
            sum += segments[i] - segments[i - length]
            out.append(max(0, sum) / Double(length))
        }
        return out
    }

    /// BS.1770-4: 400 ms blocks, absolute gate -70 LUFS, relative gate 10 LU under the gated mean.
    static func integrated(_ powers: Powers) -> Double {
        var blocks = windows(powers.segments, length: 4)
        if blocks.isEmpty { blocks = [powers.whole] }
        let absolute = blocks.filter { lufs($0) > -70 }
        guard !absolute.isEmpty else { return silence }
        let relative = lufs(absolute.reduce(0, +) / Double(absolute.count)) - 10
        let gated = absolute.filter { lufs($0) > relative }
        guard !gated.isEmpty else { return silence }
        return lufs(gated.reduce(0, +) / Double(gated.count))
    }

    /// EBU Tech 3342: 3 s windows every 100 ms, absolute gate -70 LUFS, relative gate 20 LU under the
    /// gated mean, then the distance from the 10th to the 95th percentile.
    static func range(_ powers: Powers) -> Double {
        let windows = windows(powers.segments, length: 30)
        let absolute = windows.filter { lufs($0) > -70 }
        guard !absolute.isEmpty else { return 0 }
        let relative = lufs(absolute.reduce(0, +) / Double(absolute.count)) - 20
        let values = absolute.map(lufs).filter { $0 > relative }.sorted()
        guard values.count > 1 else { return 0 }
        let low = values[Int(0.10 * Double(values.count - 1) + 0.5)]
        let high = values[Int(0.95 * Double(values.count - 1) + 0.5)]
        return max(0, high - low)
    }

    // MARK: True peak

    static let oversampling = 4
    static let tapsPerPhase = 24
    /// Delay of the interpolator in input samples. Phase 0 at this delay is the input sample itself.
    static let delay = tapsPerPhase / 2

    /// The polyphase interpolator: a Kaiser-windowed sinc with its cutoff at the input Nyquist frequency,
    /// 96 taps, split into 4 phases of 24. Each phase is stored reversed, for `vDSP_conv`.
    static let phases: [[Float]] = {
        let l = oversampling, n = l * tapsPerPhase
        let center = Double(n / 2), beta = 7.0
        func bessel(_ x: Double) -> Double {
            var sum = 1.0, term = 1.0, k = 1.0
            while term > 1e-12 * sum { term *= (x / (2 * k)) * (x / (2 * k)); sum += term; k += 1 }
            return sum
        }
        var h = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let t = (Double(i) - center) / Double(l)
            let sinc = t == 0 ? 1 : sin(.pi * t) / (.pi * t)
            let r = (Double(i) - center) / center
            h[i] = sinc * bessel(beta * (max(0, 1 - r * r)).squareRoot()) / bessel(beta)
        }
        return (0..<l).map { p in
            let taps = (0..<tapsPerPhase).map { j in h[p + j * l] }
            let sum = taps.reduce(0, +)
            return taps.reversed().map { Float($0 / sum) }
        }
    }()

    /// Runs the interpolator over one channel in chunks. `visit(start, count, phases)` gets, for each
    /// phase p, the values at the times `start + i + p/4` for i in 0..<count (the delay is taken out).
    static func interpolate(_ x: [Float], visit: (_ start: Int, _ count: Int, _ phases: [UnsafeMutablePointer<Float>]) -> Void) {
        let frames = x.count
        guard frames > 0 else { return }
        let t = tapsPerPhase, chunk = 16_384
        // out_p[i] = sum_q r_p[q] * x[i - before + q], with r_p the reversed phase.
        let before = t - 1 - delay
        let buffer = UnsafeMutablePointer<Float>.allocate(capacity: chunk + t - 1)
        let outs = (0..<oversampling).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: chunk) }
        defer { buffer.deallocate(); outs.forEach { $0.deallocate() } }
        x.withUnsafeBufferPointer { src in
            var start = 0
            while start < frames {
                let count = min(chunk, frames - start)
                let first = start - before, length = count + t - 1
                // Copy x[first ..< first + length], zeros outside the signal.
                let lo = max(0, first), hi = min(frames, first + length)
                buffer.update(repeating: 0, count: length)
                if hi > lo { (buffer + (lo - first)).update(from: src.baseAddress! + lo, count: hi - lo) }
                for p in 0..<oversampling {
                    phases[p].withUnsafeBufferPointer { f in
                        vDSP_conv(buffer, 1, f.baseAddress!, 1, outs[p], 1, vDSP_Length(count), vDSP_Length(t))
                    }
                }
                visit(start, count, outs)
                start += count
            }
        }
    }
}
