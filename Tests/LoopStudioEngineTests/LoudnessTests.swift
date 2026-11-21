import Foundation
import Testing
@testable import LoopStudioEngine

private func sine(_ frequency: Double, seconds: Double, amplitude: Double = 1, phase: Double = 0, sampleRate: Double = 48_000) -> [Float] {
    (0..<Int(seconds * sampleRate)).map { Float(amplitude * sin(2 * .pi * frequency * Double($0) / sampleRate + phase)) }
}

private func dB(_ x: Double) -> Double { pow(10, x / 20) }

@Test func aFullScaleSineInBothChannelsIsZeroLUFS() {
    for rate in [44_100.0, 48_000, 96_000] {
        let s = sine(997, seconds: 5, sampleRate: rate)
        let m = Loudness.measure(left: s, right: s, sampleRate: rate)
        #expect(abs(m.integrated) < 0.1, "\(rate) Hz: \(m.integrated) LUFS")
    }
}

@Test func aFullScaleSineInOneChannelIsMinus3LUFS() {
    let s = sine(997, seconds: 5)
    let silent = [Float](repeating: 0, count: s.count)
    let m = Loudness.measure(left: s, right: silent, sampleRate: 48_000)
    #expect(abs(m.integrated + 3.01) < 0.1, "\(m.integrated) LUFS")
    let mono = Loudness.measure(left: s, right: nil, sampleRate: 48_000)
    #expect(abs(mono.integrated + 3.01) < 0.1, "mono: \(mono.integrated) LUFS")
}

@Test func aMinus20SineReadsMinus20() {
    let s = sine(997, seconds: 10, amplitude: dB(-20), sampleRate: 44_100)
    let m = Loudness.measure(left: s, right: s, sampleRate: 44_100)
    #expect(abs(m.integrated + 20) < 0.1, "\(m.integrated) LUFS")
    #expect(abs(m.samplePeakDb + 20) < 0.01)
    #expect(m.range < 0.1, "a steady tone has no range: \(m.range) LU")
}

@Test func theKWeightingAt48kMatchesTheTable() {
    let (shelf, highPass) = Loudness.kWeighting(sampleRate: 48_000)
    #expect(abs(shelf.b0 - 1.53512485958697) < 1e-6)
    #expect(abs(shelf.b1 + 2.69169618940638) < 1e-6)
    #expect(abs(shelf.b2 - 1.19839281085285) < 1e-6)
    #expect(abs(shelf.a1 + 1.69065929318241) < 1e-6)
    #expect(abs(shelf.a2 - 0.73248077421585) < 1e-6)
    #expect(abs(highPass.a1 + 1.99004745483398) < 1e-6)
    #expect(abs(highPass.a2 - 0.99007225036621) < 1e-6)
}

@Test func theGatesDropSilenceAndQuietParts() {
    // 10 s of tone at -20, then 10 s of silence: the absolute gate drops the silence.
    let tone = sine(997, seconds: 10, amplitude: dB(-20))
    let both = tone + [Float](repeating: 0, count: tone.count)
    let m = Loudness.measure(left: both, right: both, sampleRate: 48_000)
    #expect(abs(m.integrated + 20) < 0.1, "\(m.integrated)")
    // A part 30 dB quieter falls under the relative gate (10 LU under the mean).
    let quiet = sine(997, seconds: 10, amplitude: dB(-50))
    let mixed = tone + quiet
    let g = Loudness.measure(left: mixed, right: mixed, sampleRate: 48_000)
    #expect(abs(g.integrated + 20) < 0.2, "\(g.integrated)")
    #expect(Loudness.measure(left: [Float](repeating: 0, count: 48_000), right: nil, sampleRate: 48_000).integrated == Loudness.silence)
}

@Test func theLoudnessRangeOfTwoLevels() {
    // EBU Tech 3342 test idea: 20 s at -20 and 20 s at -30 have a range of 10 LU.
    let a = sine(1000, seconds: 20, amplitude: dB(-20)), b = sine(1000, seconds: 20, amplitude: dB(-30))
    let s = a + b
    let m = Loudness.measure(left: s, right: s, sampleRate: 48_000)
    #expect(abs(m.range - 10) < 0.2, "\(m.range) LU")
}

@Test func theTruePeakSeesAPeakBetweenTheSamples() {
    // A sine at fs/4 with a 45 degree phase: every sample sits at 0.707 of the peak.
    let s = sine(12_000, seconds: 1, amplitude: 1, phase: .pi / 4)
    let m = Loudness.measure(left: s, right: s, sampleRate: 48_000)
    #expect(abs(m.samplePeakDb + 3.01) < 0.05, "sample peak \(m.samplePeakDb)")
    #expect(m.truePeakDb > m.samplePeakDb + 2.5, "true peak \(m.truePeakDb)")
    #expect(abs(m.truePeakDb) < 0.2, "true peak \(m.truePeakDb)")
    // A low tone has no peak between samples to speak of.
    let low = sine(100, seconds: 1, amplitude: 0.5)
    let l = Loudness.measure(left: low, right: low, sampleRate: 48_000)
    #expect(abs(l.truePeakDb - l.samplePeakDb) < 0.05)
}

@Test func theEnvelopeCoversTheTruePeak() {
    let s = sine(12_000, seconds: 0.2, amplitude: 0.5, phase: .pi / 4)
    let env = Loudness.truePeakEnvelope([s, s])
    #expect(env.count == s.count)
    let peak = Loudness.truePeak([s, s])
    #expect(abs(Double(env.max()! - peak)) < 1e-6)
    #expect(env[100] > abs(s[100]))
}

@Test func masteringBringsALoudSignalToTheTarget() {
    // Noise with clicks: about -9 LUFS with peaks at 0 dBFS. Normalization must bring it to -16 LUFS
    // with the true peak at or under -1 dBTP.
    var rng = SystemRandomNumberGenerator()
    let n = 48_000 * 12
    var left = (0..<n).map { _ in Float.random(in: -0.6...0.6, using: &rng) }
    var right = (0..<n).map { _ in Float.random(in: -0.6...0.6, using: &rng) }
    for i in stride(from: 1000, to: n, by: 24_000) { left[i] = 1; right[i + 1] = -1 }
    var audio = RenderedAudio(left: left, right: right, sampleRate: 48_000)
    let report = Mastering.normalize(&audio, settings: .init(targetLUFS: -16, ceilingDb: -1))
    let after = Loudness.measure(audio)
    #expect(abs(after.integrated + 16) < 0.5, "\(after.integrated) LUFS")
    #expect(after.truePeakDb <= -1, "\(after.truePeakDb) dBTP")
    #expect(report.gainDb < 0)
    #expect(abs(report.lufsAfter - after.integrated) < 1e-6)
}

@Test func masteringLimitsPeaksOfAQuietSignal() {
    // A quiet steady tone at -30 dBFS with a few spikes: +16 dB of gain pushes the spikes over the ceiling,
    // so the limiter must work, yet the loudness reaches the target.
    var s = sine(220, seconds: 20, amplitude: dB(-30), sampleRate: 44_100)
    for i in stride(from: 22_050, to: s.count, by: 88_200) { s[i] = 0.5 }
    var audio = RenderedAudio(left: s, right: s, sampleRate: 44_100)
    let report = Mastering.normalize(&audio, settings: .init(targetLUFS: -16, ceilingDb: -1))
    let after = Loudness.measure(audio)
    #expect(report.limiterMaxReductionDb > 1, "the limiter worked: \(report.limiterMaxReductionDb) dB")
    #expect(abs(after.integrated + 16) < 0.5, "\(after.integrated) LUFS")
    #expect(after.truePeakDb <= -1, "\(after.truePeakDb) dBTP")
    // 1.6 s after a spike the tone is back at its level: the limiter recovers and does not pump.
    let quiet = audio.left[92_000..<92_000 + 4410].map { abs($0) }.max()!
    let expected = Float(dB(-30 + report.gainDb))
    #expect(abs(quiet - expected) / expected < 0.02, "steady part \(quiet), expected \(expected)")
}

@Test func masteringLeavesAQuietSteadySignalUnlimited() {
    let s = sine(330, seconds: 10, amplitude: dB(-24))
    var audio = RenderedAudio(left: s, right: s, sampleRate: 48_000)
    let report = Mastering.normalize(&audio)
    #expect(report.limiterMaxReductionDb == 0)
    #expect(abs(report.lufsAfter + 16) < 0.05, "\(report.lufsAfter)")
}

@Test func theMP3EncoderArgumentsAndAMissingEncoder() throws {
    let args = MP3Encoder.arguments(input: URL(fileURLWithPath: "/a/in.wav"), output: URL(fileURLWithPath: "/a/out.mp3"),
                                    quality: 1, tags: .init(title: "Ruhe; rm -rf", artist: "Me", comment: nil))
    #expect(args == ["--silent", "-V", "1", "--id3v2-only", "--id3v2-utf16", "--tt", "Ruhe; rm -rf", "--ta", "Me", "/a/in.wav", "/a/out.mp3"])
    #expect(MP3Encoder.arguments(input: URL(fileURLWithPath: "/i.wav"), output: URL(fileURLWithPath: "/o.mp3"), quality: 42,
                                 tags: .init(title: "x"))[2] == "9")
    // With an empty PATH the Homebrew folders are the only places left.
    let found = MP3Encoder.locate(environment: ["PATH": ""])
    #expect(found == nil || ["/opt/homebrew/bin/lame", "/usr/local/bin/lame"].contains(found!.path))
}

@Test func theMP3EncoderWritesATaggedFile() throws {
    guard MP3Encoder.locate() != nil else { return }  // lame is not installed: skip
    let s = sine(440, seconds: 3, amplitude: 0.3, sampleRate: 44_100)
    let audio = RenderedAudio(left: s, right: s, sampleRate: 44_100)
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("mp3-\(UUID().uuidString).mp3")
    defer { try? FileManager.default.removeItem(at: out) }
    try MP3Encoder.encode(audio, to: out, quality: 1, tags: .init(title: "Stille Übung", artist: "LoopStudio", comment: "test"))
    let data = try Data(contentsOf: out)
    #expect(data.prefix(3) == Data("ID3".utf8), "an ID3v2 tag comes first")
    #expect(data.count > 10_000)
}
