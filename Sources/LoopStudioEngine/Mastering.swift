import Accelerate
import Foundation

/// Loudness normalization at export: one static gain to a target loudness, then an offline look-ahead
/// limiter that keeps the true peak at or under a ceiling. Quiet, steady music mostly passes the limiter
/// without a change. The limiter never pumps: it reacts only to peaks over the knee, ramps down over the
/// look-ahead, holds, and recovers slowly.
public enum Mastering {
    public struct Settings: Sendable, Hashable, Codable {
        /// Integrated loudness to reach, in LUFS.
        public var targetLUFS: Double
        /// True-peak ceiling in dBTP.
        public var ceilingDb: Double

        public init(targetLUFS: Double = -16, ceilingDb: Double = -1) {
            self.targetLUFS = targetLUFS
            self.ceilingDb = ceilingDb
        }
    }

    public struct Report: Sendable, Hashable, Codable {
        public var lufsBefore: Double
        public var truePeakBeforeDb: Double
        /// The static gain, in dB.
        public var gainDb: Double
        /// The largest gain reduction of the limiter, in dB (0 when it did nothing).
        public var limiterMaxReductionDb: Double
        public var lufsAfter: Double
        public var lraAfter: Double
        public var truePeakAfterDb: Double

        public init(lufsBefore: Double, truePeakBeforeDb: Double, gainDb: Double, limiterMaxReductionDb: Double,
                    lufsAfter: Double, lraAfter: Double, truePeakAfterDb: Double) {
            self.lufsBefore = lufsBefore
            self.truePeakBeforeDb = truePeakBeforeDb
            self.gainDb = gainDb
            self.limiterMaxReductionDb = limiterMaxReductionDb
            self.lufsAfter = lufsAfter
            self.lraAfter = lraAfter
            self.truePeakAfterDb = truePeakAfterDb
        }
    }

    /// Look-ahead of the limiter in seconds.
    public static let lookAhead = 0.005
    /// The gain holds this long after a peak before it recovers.
    static let hold = 0.02
    /// Time constant of the recovery in seconds.
    static let release = 0.3
    /// Half the width of the soft knee in dB. Reduction starts this far under the ceiling.
    static let knee = 1.0
    /// The limiter aims this far under the ceiling, because a changing gain moves the inter-sample peaks a little.
    static let margin = 0.2
    /// A static gain never goes above this, so near-silence does not turn into loud noise.
    static let maxGainDb = 40.0

    /// Normalizes `audio` in place and reports the values before and after.
    @discardableResult
    public static func normalize(_ audio: inout RenderedAudio, settings: Settings = Settings()) -> Report {
        let before = Loudness.measure(audio)
        guard before.integrated > -70 else {
            // Silence: nothing to normalize.
            return Report(lufsBefore: before.integrated, truePeakBeforeDb: before.truePeakDb, gainDb: 0, limiterMaxReductionDb: 0,
                          lufsAfter: before.integrated, lraAfter: before.range, truePeakAfterDb: before.truePeakDb)
        }
        let original = audio
        var gainDb = min(maxGainDb, settings.targetLUFS - before.integrated)
        var result = original
        var after = before
        var reduction = 0.0
        // The limiter takes a little loudness away when it works. Up to two more passes add that back.
        for _ in 0..<3 {
            result = original
            apply(gain: Float(pow(10, gainDb / 20)), to: &result)
            reduction = limit(&result, ceilingDb: settings.ceilingDb)
            after = Loudness.measure(result)
            let missing = settings.targetLUFS - after.integrated
            if reduction == 0 || abs(missing) <= 0.1 || gainDb >= maxGainDb { break }
            gainDb = min(maxGainDb, gainDb + missing)
        }
        audio = result
        return Report(lufsBefore: before.integrated, truePeakBeforeDb: before.truePeakDb, gainDb: gainDb,
                      limiterMaxReductionDb: reduction, lufsAfter: after.integrated, lraAfter: after.range,
                      truePeakAfterDb: after.truePeakDb)
    }

    static func apply(gain: Float, to audio: inout RenderedAudio) {
        var g = gain
        let n = vDSP_Length(audio.frames)
        audio.left.withUnsafeMutableBufferPointer { vDSP_vsmul($0.baseAddress!, 1, &g, $0.baseAddress!, 1, n) }
        audio.right.withUnsafeMutableBufferPointer { vDSP_vsmul($0.baseAddress!, 1, &g, $0.baseAddress!, 1, n) }
    }

    /// The limiter. Returns the largest reduction in dB. A second and third pass with a larger margin
    /// run only when the true peak is still over the ceiling; a last static trim makes sure of it.
    @discardableResult
    public static func limit(_ audio: inout RenderedAudio, ceilingDb: Double) -> Double {
        guard audio.frames > 0 else { return 0 }
        // Quiet material never reaches the knee: one true-peak scan, and the signal stays as it is.
        if Loudness.decibels(Loudness.truePeak([audio.left, audio.right])) <= ceilingDb - margin - knee { return 0 }
        var largest = 0.0
        var aim = ceilingDb - margin
        for _ in 0..<3 {
            let reduction = limitPass(&audio, ceilingDb: aim)
            largest = max(largest, reduction)
            let peak = Loudness.decibels(Loudness.truePeak([audio.left, audio.right]))
            if peak <= ceilingDb { return largest }
            // Still over: the gain changes moved an inter-sample peak. Aim lower by the excess.
            aim -= peak - ceilingDb + 0.1
        }
        let peak = Loudness.decibels(Loudness.truePeak([audio.left, audio.right]))
        if peak > ceilingDb {
            let trim = ceilingDb - peak - 0.01
            apply(gain: Float(pow(10, trim / 20)), to: &audio)
            largest = max(largest, -trim)
        }
        return largest
    }

    /// One pass: the gain each sample needs (soft knee on the true-peak envelope), the minimum over the
    /// hold before and the look-ahead after it, a linear ramp over the look-ahead, and a slow recovery.
    static func limitPass(_ audio: inout RenderedAudio, ceilingDb: Double) -> Double {
        let n = audio.frames
        let fs = audio.sampleRate
        var gain = Loudness.truePeakEnvelope([audio.left, audio.right])
        let kneeStart = Float(pow(10, (ceilingDb - knee) / 20))
        // Required gain per sample, with the soft knee: no change under the knee, the ceiling over it.
        var any = false
        for i in 0..<n {
            let a = gain[i]
            if a <= kneeStart { gain[i] = 1; continue }
            any = true
            let x = 20 * log10(Double(a)) - ceilingDb
            let reduction = x < knee ? -(x + knee) * (x + knee) / (4 * knee) : -x
            gain[i] = Float(pow(10, reduction / 20))
        }
        guard any else { return 0 }

        let ahead = max(1, Int((lookAhead * fs).rounded()))
        let holdFrames = max(0, Int((hold * fs).rounded()))
        let width = ahead + 1
        // One streaming pass. At sample i:
        // 1. the minimum of the required gain over [i - hold, i + ahead] (a monotonic queue of index and value),
        // 2. a moving average of that minimum over the last `width` samples. It turns each step down into a ramp.
        //    At a peak every value in its window already holds the peak's gain or less, so the average is at most that gain,
        // 3. the recovery: the gain follows a fall at once and a rise with the release time constant.
        // The result overwrites gain[i]; later steps read only gain[j] for j > i, and the queue keeps its own values.
        let capacity = ahead + holdFrames + 2
        var queueIndex = [Int](repeating: 0, count: capacity), queueValue = [Float](repeating: 1, count: capacity)
        var head = 0, size = 0
        var recent = [Float](repeating: 1, count: width)
        var sum = Double(width)
        let coefficient = Float(1 - exp(-1 / (release * fs)))
        var current: Float = 1, lowest: Float = 1
        var next = 0
        for i in 0..<n {
            while next < n && next <= i + ahead {
                let v = gain[next]
                while size > 0 && queueValue[(head + size - 1) % capacity] >= v { size -= 1 }
                queueIndex[(head + size) % capacity] = next; queueValue[(head + size) % capacity] = v; size += 1
                next += 1
            }
            while queueIndex[head] < i - holdFrames { head = (head + 1) % capacity; size -= 1 }
            let minimum = queueValue[head]
            sum += Double(minimum) - Double(recent[i % width])
            recent[i % width] = minimum
            let ramp = Float(sum / Double(width))
            current = ramp < current ? ramp : current + (ramp - current) * coefficient
            gain[i] = current
            lowest = min(lowest, current)
        }
        let count = vDSP_Length(n)
        gain.withUnsafeBufferPointer { g in
            audio.left.withUnsafeMutableBufferPointer { vDSP_vmul($0.baseAddress!, 1, g.baseAddress!, 1, $0.baseAddress!, 1, count) }
            audio.right.withUnsafeMutableBufferPointer { vDSP_vmul($0.baseAddress!, 1, g.baseAddress!, 1, $0.baseAddress!, 1, count) }
        }
        return -20 * log10(Double(lowest))
    }
}
