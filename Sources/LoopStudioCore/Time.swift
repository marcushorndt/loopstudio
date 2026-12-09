import Foundation

/// Musical position or length in ticks. 960 ticks per quarter note.
/// Integers, so positions never drift. Signed, so pre-roll and count-in work.
public struct Tick: Hashable, Comparable, Codable, Sendable, ExpressibleByIntegerLiteral, CustomStringConvertible {
    public static let perQuarter: Int64 = 960
    public static let zero = Tick(0)

    public var rawValue: Int64

    public init(_ rawValue: Int64) { self.rawValue = rawValue }
    public init(integerLiteral value: Int64) { rawValue = value }

    /// Rounds to the nearest tick.
    public static func quarters(_ quarters: Double) -> Tick {
        Tick(Int64((quarters * Double(perQuarter)).rounded(.toNearestOrEven)))
    }

    public var quarters: Double { Double(rawValue) / Double(Tick.perQuarter) }

    public static func < (a: Tick, b: Tick) -> Bool { a.rawValue < b.rawValue }
    public static func + (a: Tick, b: Tick) -> Tick { Tick(a.rawValue + b.rawValue) }
    public static func - (a: Tick, b: Tick) -> Tick { Tick(a.rawValue - b.rawValue) }
    public static func += (a: inout Tick, b: Tick) { a.rawValue += b.rawValue }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(Int64.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { "\(rawValue)t" }
}

/// Audio position in samples at the engine sample rate.
public struct Frame: Hashable, Comparable, Codable, Sendable, ExpressibleByIntegerLiteral, CustomStringConvertible {
    public var rawValue: Int64

    public init(_ rawValue: Int64) { self.rawValue = rawValue }
    public init(integerLiteral value: Int64) { rawValue = value }

    public static func < (a: Frame, b: Frame) -> Bool { a.rawValue < b.rawValue }
    public static func + (a: Frame, b: Frame) -> Frame { Frame(a.rawValue + b.rawValue) }
    public static func - (a: Frame, b: Frame) -> Frame { Frame(a.rawValue - b.rawValue) }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(Int64.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { "\(rawValue)f" }
}

public struct TimeSignature: Hashable, Codable, Sendable {
    public var numerator: Int
    public var denominator: Int

    public init(_ numerator: Int, _ denominator: Int) {
        self.numerator = max(1, numerator)
        // Only powers of two from 1 to 32 are valid. Anything else becomes 4.
        self.denominator = [1, 2, 4, 8, 16, 32].contains(denominator) ? denominator : 4
    }

    private enum CodingKeys: String, CodingKey { case numerator, denominator }

    /// A file is input: a zero or odd denominator goes through the same rules as a typed one.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(Int.self, forKey: .numerator), try c.decode(Int.self, forKey: .denominator))
    }

    public var ticksPerBar: Tick {
        Tick(Int64(numerator) * (4 * Tick.perQuarter) / Int64(denominator))
    }
}

/// A time signature change. It always sits on a bar line; the project enforces that.
public struct TimeSignatureChange: Hashable, Codable, Sendable {
    public var tick: Tick
    public var signature: TimeSignature

    public init(tick: Tick, signature: TimeSignature) {
        self.tick = tick
        self.signature = signature
    }
}

/// The bars of a song through its meter changes. Each change starts a new bar; a change inside a bar of the
/// meter before shortens that bar, as a cut bar.
public struct MeterMap: Sendable {
    public struct Bar: Hashable, Sendable {
        /// From 0.
        public var index: Int
        public var start: Int64
        public var length: Int64
        public var signature: TimeSignature
        /// One beat of the meter in ticks (6/8 counts eighths).
        public var beatTicks: Int64 { signature.ticksPerBar.rawValue / Int64(max(1, signature.numerator)) }
    }

    public let changes: [TimeSignatureChange]
    /// The index of the first bar of each change.
    private let firstBars: [Int]

    public init(_ changes: [TimeSignatureChange]) {
        var list = changes.sorted { $0.tick < $1.tick }.filter { $0.tick.rawValue >= 0 }
        if list.first?.tick != 0 { list.insert(TimeSignatureChange(tick: 0, signature: list.first?.signature ?? TimeSignature(4, 4)), at: 0) }
        var unique: [TimeSignatureChange] = []
        for c in list { if unique.last?.tick == c.tick { unique[unique.count - 1] = c } else { unique.append(c) } }
        self.changes = unique
        var bars: [Int] = [0]
        for i in 1..<max(1, unique.count) {
            let length = max(1, unique[i - 1].signature.ticksPerBar.rawValue)
            let span = unique[i].tick.rawValue - unique[i - 1].tick.rawValue
            bars.append(bars[i - 1] + Int((span + length - 1) / length))
        }
        self.firstBars = bars
    }

    private func segment(holding tick: Int64) -> Int { changes.lastIndex { $0.tick.rawValue <= tick } ?? 0 }

    /// The bar that holds `tick` (a tick before 0 counts in the first meter).
    public func bar(at tick: Int64) -> Bar {
        let i = segment(holding: tick)
        let c = changes[i], length = max(1, c.signature.ticksPerBar.rawValue)
        let k = tick >= c.tick.rawValue ? (tick - c.tick.rawValue) / length : -((c.tick.rawValue - tick + length - 1) / length)
        let start = c.tick.rawValue + k * length
        let end = i + 1 < changes.count ? min(start + length, changes[i + 1].tick.rawValue) : start + length
        return Bar(index: firstBars[i] + Int(k), start: start, length: end - start, signature: c.signature)
    }

    /// The bars that start in `from..<to`.
    public func bars(from: Int64, to: Int64) -> [Bar] {
        var out: [Bar] = []
        var b = bar(at: from)
        if b.start < from { b = bar(at: b.start + b.length) }
        while b.start < to {
            out.append(b)
            b = bar(at: b.start + b.length)
        }
        return out
    }

    /// The start of the bar with this index (from 0).
    public func start(ofBar index: Int) -> Int64 {
        let i = firstBars.lastIndex { $0 <= index } ?? 0
        let c = changes[i]
        return c.tick.rawValue + Int64(index - firstBars[i]) * max(1, c.signature.ticksPerBar.rawValue)
    }

    /// The bar line nearest to `tick`.
    public func nearestBarStart(_ tick: Int64) -> Int64 {
        let b = bar(at: tick)
        return tick - b.start < b.start + b.length - tick ? b.start : b.start + b.length
    }

    /// The span `from..<to` as whole bars, then beats and sixteenths of the meter where the bars end. Each bar
    /// counts with its own meter, so a span over a meter change counts right.
    public func length(from: Int64, to: Int64) -> (bars: Int, beats: Int, sixteenths: Int) {
        guard to > from else { return (0, 0, 0) }
        var t = from, bars = 0
        while true {
            let b = bar(at: t), step = b.length
            guard step > 0, t + step <= to else { break }
            bars += 1
            t += step
        }
        let beat = max(1, bar(at: t).beatTicks), rest = to - t
        return (bars, Int(rest / beat), Int((rest % beat) / (Tick.perQuarter / 4)))
    }

    /// "bar.beat.sixteenth", counted from 1.
    public func position(_ tick: Int64) -> (bar: Int, beat: Int, sixteenth: Int) {
        let b = bar(at: max(0, tick))
        let inBar = max(0, tick) - b.start
        return (b.index + 1, Int(inBar / max(1, b.beatTicks)) + 1, Int((inBar % max(1, b.beatTicks)) / (Tick.perQuarter / 4)) + 1)
    }
}

/// A length written as bars:beats:sixteenths, like "4:2:0" or "0:1:1". Beats are quarter notes.
public enum MusicalLength {
    /// Parses "bars", "bars:beats" or "bars:beats:sixteenths" (dots work too). `nil` for text that is not
    /// a length, or for zero.
    public static func parse(_ text: String, ticksPerBar: Int64) -> Tick? {
        let parts = text.split(whereSeparator: { $0 == ":" || $0 == "." }).map { $0.trimmingCharacters(in: .whitespaces) }
        guard (1...3).contains(parts.count) else { return nil }
        let numbers = parts.compactMap { Int64($0) }
        guard numbers.count == parts.count, numbers.allSatisfy({ $0 >= 0 && $0 < 100_000 }) else { return nil }
        let values = numbers + Array(repeating: 0, count: 3 - numbers.count)
        let ticks = values[0] * ticksPerBar + values[1] * Tick.perQuarter + values[2] * (Tick.perQuarter / 4)
        return ticks > 0 ? Tick(ticks) : nil
    }

    /// "bars:beats:sixteenths", rounded down to a sixteenth.
    public static func format(_ length: Tick, ticksPerBar: Int64) -> String {
        let t = max(0, length.rawValue)
        let bars = t / max(1, ticksPerBar), rest = t % max(1, ticksPerBar)
        return "\(bars):\(rest / Tick.perQuarter):\((rest % Tick.perQuarter) / (Tick.perQuarter / 4))"
    }
}
