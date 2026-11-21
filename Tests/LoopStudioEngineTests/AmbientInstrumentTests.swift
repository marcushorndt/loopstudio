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

@Test func theDroneModOscillatorsMoveTheSoundAndStayStable() {
    // One held note. Without routes the level is steady; M1 on Pan sways it between the sides, and a loop of
    // oscillators driving each other's rate and depth stays finite and bounded.
    let held: [(Int, UInt8, UInt8, UInt8)] = [(0, 0x90, 48, 100)]
    let base = ["attack": 10.0, "motionLevel": 0.0, "motionFilter": 0.0, "drift": 0.0]
    func sideBalance(_ p: [String: Double]) -> [Float] {
        let (l, r) = play("drone", base.merging(p) { $1 }, held, seconds: 4)
        return stride(from: s(0.5), to: s(4) - s(0.25), by: s(0.25)).map { i in
            rms(l[i..<i + s(0.25)]) - rms(r[i..<i + s(0.25)])
        }
    }
    let still = sideBalance([:])
    let swayed = sideBalance(["m1Rate": 1.0, "m1DestA": 6, "m1AmtA": 1])
    let stillRange = (still.max() ?? 0) - (still.min() ?? 0)
    let swayRange = (swayed.max() ?? 0) - (swayed.min() ?? 0)
    #expect(swayRange > stillRange * 5 + 0.001)

    let loop: [String: Double] = ["m1Rate": 2, "m2Rate": 3, "m3Rate": 4, "m2Shape": 3,
                                  "m1DestA": 13, "m1AmtA": 1, "m2DestA": 14, "m2AmtA": 1, "m3DestA": 12, "m3AmtA": 1,
                                  "m1DestB": 16, "m1AmtB": 1, "m2DestB": 1, "m2AmtB": 1, "m3DestB": 3, "m3AmtB": 0.5]
    let (l, r) = play("drone", base.merging(loop) { $1 }, held, seconds: 6)
    let finite = l.allSatisfy { $0.isFinite && abs($0) < 4 } && r.allSatisfy { $0.isFinite && abs($0) < 4 }
    #expect(finite)
    #expect(rms(l[s(3)..<s(6)]) > 0.001)
}

@Test func everyDroneFilterTypeShapesTheSoundAndBothFiltersCombine() {
    // A bright saw chord through each type at 800 Hz. Low-pass keeps the lows, high-pass the highs; every type and
    // both routings stay finite and sound.
    let chord: [(Int, UInt8, UInt8, UInt8)] = [36, 48, 55].map { (0, 0x90, $0, 100) }
    let base: [String: Double] = ["shape": 1, "attack": 10, "cutoff": 800, "resonance": 0.3, "keyTrack": 0,
                                  "motionFilter": 0, "motionLevel": 0, "drift": 0, "noise": 0]
    func brightness(_ p: [String: Double]) -> (Float, Float) {
        let (l, r) = play("drone", base.merging(p) { $1 }, chord, seconds: 1.5)
        let finite = l.allSatisfy { $0.isFinite && abs($0) < 8 } && r.allSatisfy { $0.isFinite && abs($0) < 8 }
        #expect(finite)
        let x = l[s(0.5)..<s(1.5)]
        let diff = zip(x.dropFirst(), x).map { $0 - $1 }
        return (rms(x), rms(diff[...]) / max(1e-9, rms(x)))
    }
    let low = brightness(["filterType": 0]), high = brightness(["filterType": 3])
    #expect(high.1 > low.1 * 2)
    for type in 0...5 {
        let (level, _) = brightness(["filterType": Double(type)])
        #expect(level > 0.0005, "type \(type) sounds")
    }
    for routing in 0...1 {
        for type2 in 1...6 {
            let (level, _) = brightness(["filterType": 5, "filter2Type": Double(type2), "filterRouting": Double(routing),
                                         "filter2Offset": 7, "filterBalance": 0.6])
            #expect(level > 0.0003, "routing \(routing) type \(type2) sounds")
        }
    }
}
