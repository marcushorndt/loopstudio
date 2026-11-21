import Foundation
import Testing
import LoopStudioCore
@testable import LoopStudioEngine

// The plan plays a looped arrangement MIDI clip as Live does: its cycle again and again over the clip.

private let bar: Int64 = 3_840
/// A bar at 120 BPM and 48 kHz.
private let barFrames: Int64 = 96_000

private func plan(_ clips: [MIDIClip], session: (MIDIClip, SessionEvent)? = nil) -> (RenderPlan, Project) {
    var project = Project(name: "L", sampleRate: 48_000)
    var track = Track(name: "Keys", kind: .midi)
    track.clips = clips.map { .midi($0) }
    if let (clip, _) = session { track.slots = [SessionSlot(clip: .midi(clip))] }
    try! Command.insertTrack(track: track, index: 0).apply(to: &project)
    let sim = session.map { s in
        var e = s.1; e.track = track.id
        return SessionSimulation(events: [e])
    }
    let p = RenderPlan.compile(project, bank: AudioBank(), session: sim, midiOutputs: [track.id: MIDIOutTarget(endpoint: 1)])
    return (p, project)
}

private func ons(_ p: RenderPlan) -> [(Int64, UInt8)] {
    p.nodes[0].midi.filter { $0.status & 0xF0 == 0x90 }.map { ($0.frame, $0.data1) }
}

private func oneBar(start: Int64 = 0) -> MIDIClip {
    MIDIClip.arrangement(start: Tick(start), length: Tick(bar),
                         notes: [MIDINote(tick: 0, length: 480, pitch: 60), MIDINote(tick: 1_920, length: 480, pitch: 64)])
}

@Test func aLoopedClipOfOneBarExtendedToFourBarsPlaysFourTimes() {
    guard case .midi(let long)? = Clip.midi(oneBar()).endingAt(Tick(4 * bar)) else { Issue.record("no clip"); return }
    let (p, _) = plan([long])
    let played = ons(p)
    #expect(played.count == 8)
    var expected: [Int64] = []
    for pass in Int64(0)..<4 { expected += [pass * barFrames, pass * barFrames + barFrames / 2] }
    #expect(played.map(\.0) == expected)
    // Every note-off lands before the next pass.
    let offs = p.nodes[0].midi.filter { $0.status & 0xF0 == 0x80 }.map(\.frame)
    #expect(offs.count == 8 && offs.max()! < 4 * barFrames)
}

@Test func aLeftEdgeExtendedByHalfACyclePlaysTheSecondHalfFirst() {
    guard case .midi(let wide)? = Clip.midi(oneBar(start: bar)).trimmingStart(to: Tick(bar / 2)) else { Issue.record("no clip"); return }
    let (p, _) = plan([wide])
    let played = ons(p)
    #expect(played.map(\.1) == [64, 60, 64])
    #expect(played.map(\.0) == [barFrames / 2, barFrames, barFrames + barFrames / 2])
}

@Test func anOldClipWithoutTheNewFieldsPlaysAsBefore() throws {
    let json = #"{"id":"00000000-0000-0000-0000-000000000004","start":3840,"length":3840,"loop":false,"notes":[{"tick":0,"length":480,"pitch":60,"velocity":100,"channel":0},{"tick":3840,"length":480,"pitch":62,"velocity":100,"channel":0}]}"#
    let old = try JSONDecoder().decode(MIDIClip.self, from: Data(json.utf8))
    let (p, _) = plan([old])
    // The note past the clip end stays silent, as before.
    #expect(ons(p).map(\.0) == [barFrames] && ons(p).map(\.1) == [60])
}

@Test func aSplitOfALoopedClipPlaysTheSameEvents() {
    guard case .midi(let long)? = Clip.midi(oneBar()).endingAt(Tick(3 * bar)) else { Issue.record("no clip"); return }
    let whole = plan([long]).0.nodes[0].midi.map { "\($0.frame) \($0.status) \($0.data1)" }.sorted()
    let cut = Tick(bar + 960)
    guard case .midi(let head)? = Clip.midi(long).endingAt(cut), case .midi(let tail)? = Clip.midi(long).tail(from: cut)?.withNewID() else {
        Issue.record("no pieces"); return
    }
    let split = plan([head, tail]).0.nodes[0].midi.map { "\($0.frame) \($0.status) \($0.data1)" }.sorted()
    #expect(split == whole)
}

@Test func aSessionClipLoopsItsLoopLength() {
    var clip = MIDIClip(start: 0, length: Tick(4 * bar), loop: true, notes: [MIDINote(tick: 0, length: 480, pitch: 60)])
    clip.loopLength = Tick(bar)
    let event = SessionEvent(track: TrackID(), slot: 0, clip: clip.id, startTick: 0, endTick: Tick(2 * bar), cause: .launch)
    let (p, _) = plan([], session: (clip, event))
    let played = p.nodes[0].sessionMidi.filter { $0.status & 0xF0 == 0x90 }.map(\.frame)
    #expect(played == [0, barFrames])
}

@Test func aControlBeforeTheClipStartIsSentAtTheStart() {
    var c = oneBar(start: bar)
    c.controls = [MIDIControlEvent.controller(64, 127, tick: 0)]
    guard case .midi(let wide)? = Clip.midi(c).trimmingStart(to: Tick(bar / 2)) else { return }
    let (p, _) = plan([wide])
    let sustain = p.nodes[0].midi.filter { $0.status & 0xF0 == 0xB0 && $0.data1 == 64 }.map(\.frame)
    // The pedal of the cycle start is down from the clip's first tick, and again at the next cycle.
    #expect(sustain == [barFrames / 2, barFrames])
}
