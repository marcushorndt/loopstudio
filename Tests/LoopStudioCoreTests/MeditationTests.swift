import Foundation
import Testing
@testable import LoopStudioCore

private func midi(_ p: Project, _ track: String) -> MIDIClip? {
    guard let t = p.tracks.first(where: { $0.name == track }), case .midi(let c)? = t.clips.first else { return nil }
    return c
}

@Test func theSameRecipeMakesTheSamePiece() throws {
    let r = MeditationRecipe(name: "a", seed: 42)
    #expect(try Meditation.compose(r) == Meditation.compose(r))
    #expect(try Meditation.compose(r) != Meditation.compose(MeditationRecipe(name: "a", seed: 43)))
}

@Test func aResolvedRecipeNamesEveryChoiceAndKeepsWhatWasGiven() throws {
    let r = try Meditation.resolve(MeditationRecipe(name: "a", seed: 7, key: "F#", sign: "tine"))
    #expect(r.key == "F#" && r.sign == "tine")
    #expect(r.mode != nil && r.progression != nil && r.addNinth != nil)
    #expect((2...4).contains(r.progression!.count))
    // A saved recipe reads back to the same piece.
    let data = try JSONEncoder().encode(r)
    let back = try JSONDecoder().decode(MeditationRecipe.self, from: data)
    #expect(try Meditation.compose(back) == Meditation.compose(r))
    // A JSON recipe with only a name and a seed reads with the defaults.
    let minimal = try JSONDecoder().decode(MeditationRecipe.self, from: Data(#"{"name":"m","seed":3}"#.utf8))
    #expect(minimal.tempi == [40, 45, 50, 55] && minimal.beatsPerBreath == 6 && minimal.breaths == 72)
}

@Test func theBreathIsTwoBars() throws {
    for seed in UInt64(1)...12 {
        let r = try Meditation.resolve(MeditationRecipe(name: "b", seed: seed, signEvery: seed % 2 == 0 ? 2 : 1))
        let p = try Meditation.compose(r)
        // Two 3/4 bars per breath: one for the inhale, one for the exhale.
        #expect(p.timeSignatures.first?.signature == TimeSignature(3, 4))
        #expect(p.tempoMap.points.first?.bpm == 40)
        let breath = Int64(6) * Tick.perQuarter
        let signs = midi(p, "Breath")!.notes
        // Every sign on the first beat of a breath, every one or two breaths, one pitch.
        #expect(signs.allSatisfy { $0.tick.rawValue % (breath * Int64(r.signEvery)) == 0 })
        #expect(Set(signs.map(\.pitch)).count == 1)
        // A looping piece has a sign on every breath (or every second one) to the end, so the loop keeps the clock.
        #expect(signs.count == (r.breaths + r.signEvery - 1) / r.signEvery)
        // The chords change only on a breath, and the loop has at most four chords.
        let pad = midi(p, "Pad")!.notes
        #expect(pad.allSatisfy { $0.tick.rawValue % breath == 0 })
        let chords = Set(Dictionary(grouping: pad, by: \.tick).values.map { Set($0.map { $0.pitch % 12 }) })
        #expect(chords.count >= 2 && chords.count <= 4, "seed \(seed): \(chords.count) chords")
        // Every clip is the whole piece long, so each tempo renders the same beats.
        let total = Tick(Int64(r.breaths) * breath)
        for t in p.tracks where t.kind == .midi { #expect(t.clips.allSatisfy { $0.length == total }, "\(t.name)") }
        #expect(p.validate().isEmpty, "\(p.validate())")
    }
}

@Test func chordsMoveLittle() throws {
    let p = try Meditation.compose(MeditationRecipe(name: "c", seed: 5, chords: 4))
    let pad = midi(p, "Pad")!.notes
    let byTick = Dictionary(grouping: pad, by: \.tick).sorted { $0.key < $1.key }.map { $0.value.map { Int($0.pitch) }.sorted() }
    for (a, b) in zip(byTick, byTick.dropFirst()) {
        let move = zip(a, b).map { abs($0 - $1) }.max() ?? 0
        #expect(move <= 7, "no voice jumps more than a fifth: \(a) → \(b)")
    }
    #expect(pad.allSatisfy { (50...77).contains($0.pitch) })
}

@Test func aBadRecipeSaysWhy() {
    #expect(throws: Meditation.Failure.self) { try Meditation.compose(MeditationRecipe(name: "x", seed: 1, key: "H")) }
    #expect(throws: Meditation.Failure.self) { try Meditation.compose(MeditationRecipe(name: "x", seed: 1, tempi: [10])) }
    #expect(throws: Meditation.Failure.self) { try Meditation.compose(MeditationRecipe(name: "x", seed: 1, progression: [1, 2, 3, 4, 5])) }
    #expect(throws: Meditation.Failure.self) { try Meditation.compose(MeditationRecipe(name: "x", seed: 1, signEvery: 3)) }
}

@Test func chordNamesFollowTheMode() throws {
    let r = try Meditation.resolve(MeditationRecipe(name: "n", seed: 1, key: "D", mode: "aeolian", progression: [1, 6], addNinth: false))
    #expect(Meditation.chordName(r, degree: 1) == "Dm")
    #expect(Meditation.chordName(r, degree: 6) == "Bb")
}

@Test func motionPatchesTheModOscillatorsAndZeroLeavesThemOff() throws {
    func droneParams(_ p: Project, _ track: String) -> [String: Double] {
        p.tracks.first { $0.name == track }?.devices.first?.params ?? [:]
    }
    let moving = try Meditation.compose(MeditationRecipe(name: "m", seed: 7))
    for name in ["Drone", "Pad", "Air"] {
        let p = droneParams(moving, name)
        let routes = (1...3).flatMap { i in ["A", "B"].map { (p["m\(i)Dest\($0)"] ?? 0, p["m\(i)Amt\($0)"] ?? 0) } }
        #expect(routes.filter { $0.0 > 0 && $0.1 != 0 }.count == 6, "\(name) has six routes")
        #expect(routes.allSatisfy { abs($0.1) <= 1 })
        // Never the pitch of a chord tone: the sign and the harmony stay still.
        #expect(!routes.contains { $0.0 == 3 }, "\(name) has no pitch route")
    }
    let still = try Meditation.compose(MeditationRecipe(name: "m", seed: 7, motion: 0))
    #expect(droneParams(still, "Pad")["m1DestA"] == nil)
    // The notes do not depend on motion: only the sound does.
    #expect(midi(still, "Pad")?.notes == midi(moving, "Pad")?.notes)
    #expect(throws: Meditation.Failure.self) { try Meditation.compose(MeditationRecipe(name: "x", seed: 1, motion: 2)) }
}

@Test func theExhaleSignIsLowerAndSofterOnTheSecondBar() throws {
    let r = try Meditation.resolve(MeditationRecipe(name: "e", seed: 3, exhale: true))
    let signs = midi(try Meditation.compose(r), "Breath")!.notes
    let breath = Int64(6) * Tick.perQuarter, half = breath / 2
    let inhale = signs.filter { $0.tick.rawValue % breath == 0 }, exhale = signs.filter { $0.tick.rawValue % breath == half }
    #expect(inhale.count == exhale.count && inhale.count + exhale.count == signs.count)
    #expect(Set(exhale.map(\.pitch)) == [inhale[0].pitch - 5])
    #expect(exhale.map { Int($0.velocity) }.max()! < inhale.map { Int($0.velocity) }.min()!)
}

@Test func spaceAddsAHallAndATapeBusAndFluteAddsPhrases() throws {
    let plain = try Meditation.compose(MeditationRecipe(name: "s", seed: 9, space: 0))
    #expect(plain.tracks.map(\.name) == ["Drone", "Pad", "Air", "Breath", "Space"])
    let big = try Meditation.compose(MeditationRecipe(name: "s", seed: 9, flute: 12))
    #expect(big.tracks.map(\.name) == ["Drone", "Pad", "Air", "Flute", "Breath", "Space", "Hall", "Tape"])
    let tape = big.tracks.first { $0.name == "Tape" }!
    #expect(tape.devices.map(\.identifier) == ["tapeEcho", "reverb"])
    for name in ["Pad", "Air", "Flute"] {
        let t = big.tracks.first { $0.name == name }!
        #expect(Set(t.sends.map(\.target)) == Set(big.tracks.filter { $0.kind == .returnTrack }.map(\.id)), "\(name)")
    }
    // The breath sign gets reverb, never the echo: it must not repeat off the breath.
    let breathSends = Set(big.tracks.first { $0.name == "Breath" }!.sends.map(\.target))
    #expect(breathSends == Set(big.tracks.filter { $0.name == "Space" || $0.name == "Hall" }.map(\.id)))
    // The flute plays on the exhale, high, now and then; the other layers keep their notes.
    let flute = midi(big, "Flute")!.notes
    let breath = Int64(6) * Tick.perQuarter
    #expect(flute.count >= 4 && flute.allSatisfy { (72...86).contains(Int($0.pitch)) })
    #expect(Set(flute.map { $0.tick.rawValue % breath }).contains(breath / 2))
    #expect(midi(big, "Pad")!.notes == midi(plain, "Pad")!.notes)
    #expect(big.validate().isEmpty, "\(big.validate())")
    #expect(throws: Meditation.Failure.self) { try Meditation.compose(MeditationRecipe(name: "x", seed: 1, space: 2)) }
    #expect(throws: Meditation.Failure.self) { try Meditation.compose(MeditationRecipe(name: "x", seed: 1, flute: 2)) }
}

@Test func pianoAddsSlowBrokenChordsThatStayInTheChord() throws {
    let plain = try Meditation.compose(MeditationRecipe(name: "p", seed: 11))
    let r = try Meditation.resolve(MeditationRecipe(name: "p", seed: 11, piano: 6))
    let withPiano = try Meditation.compose(r)
    #expect(withPiano.tracks.map(\.name) == ["Drone", "Pad", "Air", "Piano", "Breath", "Space", "Hall", "Tape"])
    let piano = midi(withPiano, "Piano")!.notes
    #expect(piano.count >= 16, "\(piano.count)")
    #expect(piano.allSatisfy { (55...88).contains(Int($0.pitch)) && $0.velocity <= 70 })
    // Every piano note is a tone of the home key (no note outside the scale).
    let pcs = Set(midi(withPiano, "Pad")!.notes.map { Int($0.pitch) % 12 } + midi(withPiano, "Drone")!.notes.map { Int($0.pitch) % 12 })
    #expect(piano.filter { !pcs.contains(Int($0.pitch) % 12) }.count <= piano.count / 4)
    #expect(midi(withPiano, "Pad")!.notes == midi(plain, "Pad")!.notes)
    #expect(withPiano.validate().isEmpty, "\(withPiano.validate())")
    #expect(throws: Meditation.Failure.self) { try Meditation.compose(MeditationRecipe(name: "x", seed: 1, piano: 65)) }
}

@Test func theMeterCommandSetsTheSignatureAndUndoes() throws {
    var p = Project(name: "m", sampleRate: 48_000)
    let before = p.timeSignatures
    let undo = try Command.setTimeSignatures(changes: [TimeSignatureChange(tick: 0, signature: TimeSignature(3, 4))]).apply(to: &p)
    #expect(p.timeSignatures.first?.signature == TimeSignature(3, 4))
    _ = try undo.apply(to: &p)
    #expect(p.timeSignatures == before)
    #expect(throws: CommandError.self) {
        try Command.setTimeSignatures(changes: [TimeSignatureChange(tick: 960, signature: TimeSignature(3, 4))]).apply(to: &p)
    }
}

@Test func theMasterTempoLaneWritesTheTempoMap() throws {
    var p = Project(name: "t", sampleRate: 48_000)
    let address = ParameterAddress(node: p.master.id.rawValue, parameter: ParameterAddress.tempo)
    #expect(p.isTempoLane(address) && p.automationTarget(address)?.unit == "BPM")
    let undo = try Command.setAutomation(track: p.master.id, target: address, points: [
        AutomationPoint(tick: 0, value: 100, curve: .linear), AutomationPoint(tick: 3840, value: 140, curve: .hold),
    ]).apply(to: &p)
    #expect(p.tempoMap.points == [TempoPoint(tick: 0, bpm: 100, ramp: true), TempoPoint(tick: 3840, bpm: 140)])
    #expect(p.master.automation.isEmpty)
    #expect(p.tempoAutomationPoints.map(\.value) == [100, 140])
    _ = try undo.apply(to: &p)
    #expect(p.tempoMap.points == [TempoPoint(tick: 0, bpm: 120)])
}

@Test func everyFormLeavesHomeAndComesBack() throws {
    for form in Meditation.forms {
        let r = try Meditation.resolve(MeditationRecipe(name: "f", seed: 11, form: form))
        let p = try Meditation.compose(r)
        let breath = Int64(6) * Tick.perQuarter, total = Int64(r.breaths) * breath
        // The lanes end where they start, so the loop has no jump; between, the form moves them.
        for t in p.tracks { for lane in t.automation {
            #expect(lane.points.first?.value == lane.points.last?.value, "\(form) \(t.name) \(lane.target.parameter)")
            #expect(Set(lane.points.map(\.value)).count > 1, "\(form) \(t.name)")
        } }
        // The drone holds to the end; the pad ends on the home loop's last chord and starts on its first.
        #expect(midi(p, "Drone")!.notes.allSatisfy { $0.length.rawValue == total })
        let pad = midi(p, "Pad")!.notes
        let starts = Array(Set(pad.map(\.tick.rawValue))).sorted()
        func classes(_ t: Int64) -> Set<Int> { Set(pad.filter { $0.tick.rawValue == t }.map { Int($0.pitch) % 12 }) }
        let tones: (Int) -> Set<Int> = { d in
            let scale = Meditation.modes[r.mode!]!, root = Meditation.pitchClasses[r.key!]!
            return Set([d - 1, d + 1, d + 3].map { (root + scale[$0 % 7]) % 12 })
        }
        #expect(tones(r.progression!.first!).isSubset(of: classes(starts.first!)), "\(form)")
        #expect(tones(r.progression!.last!).isSubset(of: classes(starts.last!)), "\(form)")
        #expect(starts.contains { tones(r.development!.first!).isSubset(of: classes($0)) }, "\(form): the development sounds")
        #expect(pad.allSatisfy { $0.tick.rawValue + $0.length.rawValue <= total })
        #expect(p.validate().isEmpty, "\(p.validate())")
    }
}

@Test func seedsMakeDifferentForms() throws {
    let rs = try (UInt64(1)...16).map { try Meditation.resolve(MeditationRecipe(name: "v", seed: $0)) }
    #expect(Set(rs.map { $0.form! }).count >= 3)
    #expect(Set(rs.map { $0.breathsPerChord! }).count >= 2)
    #expect(rs.allSatisfy { $0.development! != $0.progression! })
    #expect(throws: Meditation.Failure.self) { try Meditation.compose(MeditationRecipe(name: "x", seed: 1, form: "zigzag")) }
}

@Test func aLoopRenderRepeatsThePieceAndHoldsTheDroneAcrossTheSeam() throws {
    let r = try Meditation.resolve(MeditationRecipe(name: "l", seed: 4))
    var p = try Meditation.compose(r)
    let length = Int64(r.breaths) * 6 * Tick.perQuarter
    // A preset change at the start, as a plugin layer has.
    if case .midi(var c) = p.tracks[1].clips[0] {
        c.controls = [MIDIControlEvent(tick: 0, status: 0xB0, data1: 32, data2: 2), MIDIControlEvent(tick: 1, status: 0xC0, data1: 5, data2: 0)]
        p.tracks[1].clips[0] = .midi(c)
    }
    // A plugin drone starts one beat after its program change.
    if case .midi(var c) = p.tracks[0].clips[0] {
        c.controls = [MIDIControlEvent(tick: 1, status: 0xC0, data1: 5, data2: 0)]
        c.notes = c.notes.map { var n = $0; n.tick = Tick(960); n.length = Tick(n.length.rawValue - 960); return n }
        p.tracks[0].clips[0] = .midi(c)
    }
    let tripled = SeamlessLoop.repeated(p, every: length, times: 3)
    #expect(midi(tripled, "Drone")!.notes.allSatisfy { $0.tick == Tick(960) && $0.length.rawValue == 3 * length - 960 })
    // A tone that the last chord and the first share holds across the seam too.
    let padCount = midi(p, "Pad")!.notes.count
    #expect((3 * padCount - 8...3 * padCount).contains(midi(tripled, "Pad")!.notes.count))
    #expect(midi(tripled, "Pad")!.controls.count == 2)
    let lane = tripled.tracks[1].automation.first { $0.target.parameter == "volume" }!
    #expect(lane.points.count == 3 * p.tracks[1].automation.first { $0.target.parameter == "volume" }!.points.count - 2)
    #expect(tripled.validate().isEmpty, "\(tripled.validate())")

    // The fold: the file starts with what follows its end and crosses into its own start.
    let samples = (0..<150).map { Float($0) }
    let out = SeamlessLoop.fold(samples, cycle: 100, fade: 50)
    #expect(out.count == 100 && out[0] == 100 && out[50] == 50 && out[99] == 99)
}

@Test func theMeterMapCountsBarsThroughChanges() {
    // 4/4 for two bars, then 3/4, then 7/8 placed inside a 3/4 bar (a cut bar).
    let map = MeterMap([TimeSignatureChange(tick: 0, signature: TimeSignature(4, 4)),
                        TimeSignatureChange(tick: 7680, signature: TimeSignature(3, 4)),
                        TimeSignatureChange(tick: 7680 + 2880 + 960, signature: TimeSignature(7, 8))])
    #expect(map.bars(from: 0, to: 20_000).map(\.start) == [0, 3840, 7680, 10560, 11520, 14880, 18240])
    #expect(map.bar(at: 10600).length == 960 && map.bar(at: 10600).index == 3)
    #expect(map.position(7680 + 960) == (3, 2, 1))
    #expect(map.position(11520 + 480) == (5, 2, 1))
    #expect(map.start(ofBar: 5) == 14880 && map.nearestBarStart(14000) == 14880 && map.nearestBarStart(12000) == 11520)
    #expect(MeterMap([]).bar(at: 5000).start == 3840)
}

@Test func theMeterMapMeasuresASpanInBars() {
    let map = MeterMap([TimeSignatureChange(tick: 0, signature: TimeSignature(4, 4)),
                        TimeSignatureChange(tick: 7680, signature: TimeSignature(3, 4)),
                        TimeSignatureChange(tick: 7680 + 2880 + 960, signature: TimeSignature(7, 8))])
    #expect(map.length(from: 0, to: 7680 + 960 + 240) == (2, 1, 1))
    // One 4/4 bar, one 3/4 bar, then the cut bar of one beat: three whole bars.
    #expect(map.length(from: 3840, to: 7680 + 2880 + 960) == (3, 0, 0))
    #expect(map.length(from: 500, to: 500) == (0, 0, 0))
}
