import Foundation
import Testing
import LoopStudioCore
@testable import LoopStudioEngine

private let rate = 48_000.0

/// Renders an instrument with (frame, status, data1, data2) messages. Returns both channels.
private func play(_ id: String, _ params: [String: Double] = [:], _ script: [(Int, UInt8, UInt8, UInt8)], seconds: Double) -> ([Float], [Float]) {
    let synth = DSPEffect.make(id, sampleRate: rate) as! DSPInstrument
    synth.configure(params)
    let n = Int(seconds * rate)
    var l = [Float](repeating: 0, count: n), r = l
    var done = 0
    while done < n {
        let count = min(512, n - done)
        for e in script where e.0 >= done && e.0 < done + count { synth.sendMIDI(e.1, e.2, e.3, sampleOffset: e.0 - done) }
        l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
            synth.render(lp.baseAddress! + done, rp.baseAddress! + done, frames: count)
        } }
        done += count
    }
    return (l, r)
}

private func rms(_ x: ArraySlice<Float>) -> Float {
    guard !x.isEmpty else { return 0 }
    return (x.reduce(0) { $0 + $1 * $1 } / Float(x.count)).squareRoot()
}

private func s(_ seconds: Double) -> Int { Int(seconds * rate) }

@Test func aDroneChordSwellsHoldsAndFades() {
    // A three-note chord held 8 s; attack 2 s, release 3 s.
    let p = ["attack": 2000.0, "release": 3000.0]
    let chord: [(Int, UInt8, UInt8, UInt8)] = [48, 55, 64].flatMap { n in [(0, 0x90, n, 90), (s(8), 0x80, n, 0)] }
    let (l, r) = play("drone", p, chord, seconds: 14)
    let finite = l.allSatisfy { $0.isFinite } && r.allSatisfy { $0.isFinite }
    #expect(finite)
    let early = rms(l[s(0.1)..<s(0.4)]), held = rms(l[s(4)..<s(7)]), tail = rms(l[s(13)..<s(14)])
    #expect(early < held * 0.5, "the attack swells in: \(early) vs \(held)")
    #expect(held > 0.01, "the chord sounds: \(held)")
    #expect(tail < held * 0.01, "the release fades out: \(tail)")
    let peak = (l + r).reduce(0) { max($0, abs($1)) }
    #expect(peak < 1, "a chord at the defaults leaves headroom: \(peak)")
    // The voices spread over the stereo picture.
    let wide = zip(l[s(4)..<s(5)], r[s(4)..<s(5)]).contains { abs($0 - $1) > 0.001 }
    #expect(wide)
}

@Test func theDroneSoundsTheSameEachRender() {
    let note: [(Int, UInt8, UInt8, UInt8)] = [(0, 0x90, 50, 100), (s(2), 0x80, 50, 0)]
    let a = play("drone", [:], note, seconds: 3).0, b = play("drone", [:], note, seconds: 3).0
    #expect(a == b)
}

@Test func everyBellTypeRingsOutByItself() {
    for type in 0..<4 {
        // A note off right after the strike does not stop the ring.
        let (l, _) = play("bell", ["type": Double(type), "decay": 4], [(0, 0x90, 72, 100), (s(0.05), 0x80, 72, 0)], seconds: 8)
        let finite = l.allSatisfy { $0.isFinite }
        #expect(finite)
        let ring = rms(l[s(0.2)..<s(0.6)]), end = rms(l[s(7.5)..<s(8)])
        #expect(ring > 0.003, "type \(type) rings: \(ring)")
        #expect(end < ring * 0.2, "type \(type) dies away: \(end) vs \(ring)")
        #expect(abs(l[0]) < 0.01, "type \(type) starts without a click")
    }
}

@Test func aSofterStrikeIsDarker() {
    func brightness(_ strike: Double) -> Float {
        let (l, _) = play("bell", ["strike": strike, "beat": 0], [(0, 0x90, 67, 100)], seconds: 1)
        let x = l[s(0.1)..<s(0.6)]
        let diff = zip(x.dropFirst(), x).map { $0 - $1 }
        return rms(diff[...]) / rms(x)
    }
    #expect(brightness(0) < brightness(1))
}
