import Foundation
import Testing
import LoopStudioCore
@testable import LoopStudioEngine

// The chase: playback that starts inside a piece still gets its program change, its controllers and its held notes.

private let rate = 48_000.0

private func synthProject(notes: [MIDINote]) -> Project {
    var project = Project(name: "C", sampleRate: rate)
    let t = Track(name: "Synth", kind: .midi)
    try! Command.insertTrack(track: t, index: 0).apply(to: &project)
    var slot = BuiltInEffects.makeSlot("acid")!
    slot.params = ["cutoff": 2_000, "drive": 0]
    try! Command.insertDevice(track: t.id, device: slot, index: 0).apply(to: &project)
    var clip = MIDIClip(start: 0, length: Tick(7680), notes: notes)
    clip.loop = false
    try! Command.insertClip(track: t.id, clip: .midi(clip)).apply(to: &project)
    return project
}

private func peak(_ x: ArraySlice<Float>) -> Float { x.reduce(0) { max($0, abs($1)) } }

@Test func aBounceThatStartsInsideALongNoteStrikesIt() {
    // At 120 BPM a beat is 0.5 s. The note holds from the start for 3 s; the bounce starts at 1 s.
    let project = synthProject(notes: [MIDINote(tick: 0, length: Tick(5760), pitch: 40, velocity: 100)])
    let plan = RenderPlan.compile(project, bank: AudioBank())
    let out = Bounce.render(plan, startFrame: Int64(rate), endFrame: Int64(1.5 * rate))
    #expect(peak(out.left[..<Int(0.3 * rate)]) > 0.02, "the held note sounds from the start of the bounce")
}

@Test func aNoteThatEndedBeforeTheStartStaysSilent() {
    let project = synthProject(notes: [MIDINote(tick: 0, length: Tick(960), pitch: 40, velocity: 100)])
    let plan = RenderPlan.compile(project, bank: AudioBank())
    let out = Bounce.render(plan, startFrame: Int64(rate), endFrame: Int64(1.5 * rate))
    #expect(peak(out.left[...]) < 0.002)
}

@Test func theChaseSendsTheLastValuesInTimeOrder() {
    let events: [MIDIEvent] = [
        MIDIEvent(frame: 0, status: 0xB0, data1: 32, data2: 2),     // bank C, replaced below
        MIDIEvent(frame: 1, status: 0xC0, data1: 10, data2: 0),     // program 10, replaced below
        MIDIEvent(frame: 5, status: 0x90, data1: 50, data2: 90),    // a note that ends before the start
        MIDIEvent(frame: 8, status: 0x80, data1: 50, data2: 0),
        MIDIEvent(frame: 10, status: 0xB0, data1: 32, data2: 5),    // bank F
        MIDIEvent(frame: 11, status: 0xC0, data1: 28, data2: 0),    // program 28
        MIDIEvent(frame: 20, status: 0x90, data1: 62, data2: 80),   // held across the start
        MIDIEvent(frame: 30, status: 0xB0, data1: 40, data2: 70),   // cutoff
        MIDIEvent(frame: 100, status: 0x80, data1: 62, data2: 0),   // after the start: not chased
        MIDIEvent(frame: 120, status: 0xB0, data1: 40, data2: 20),
    ]
    let seen = UnsafeMutablePointer<UInt8>.allocate(capacity: Renderer.chaseSlots)
    let list = UnsafeMutablePointer<Int>.allocate(capacity: Renderer.chaseSlots)
    defer { seen.deallocate(); list.deallocate() }
    let count = Renderer.chaseEvents(events, before: 50, seen: seen, list: list)
    let inOrder = (0..<count).reversed().map { list[$0] }
    #expect(inOrder == [4, 5, 6, 7], "bank F, then program 28, the held note, the cutoff: \(inOrder)")
    #expect(Renderer.chaseEvents(events, before: 0, seen: seen, list: list) == 0, "nothing before the first event")
}

@Test func afterAChasedProgramChangeTheHeldNotesWaitHalfASecond() {
    // A synth loads its sound after a program change; notes in the same moment sound wrong. The chase waits.
    var project = synthProject(notes: [MIDINote(tick: 0, length: Tick(5760), pitch: 40, velocity: 100)])
    let track = project.tracks[0]
    guard case .midi(var clip) = track.clips[0] else { Issue.record("no MIDI clip"); return }
    clip.controls = [MIDIControlEvent(tick: 0, status: 0xB0, data1: 32, data2: 5), MIDIControlEvent(tick: 1, status: 0xC0, data1: 28, data2: 0)]
    try! Command.removeClip(clip: clip.id).apply(to: &project)
    try! Command.insertClip(track: track.id, clip: .midi(clip)).apply(to: &project)
    let plan = RenderPlan.compile(project, bank: AudioBank())
    let out = Bounce.render(plan, startFrame: Int64(rate), endFrame: Int64(2 * rate), block: 512)
    #expect(peak(out.left[..<Int(0.45 * rate)]) < 0.002, "silent while the sound loads")
    #expect(peak(out.left[Int(0.6 * rate)...]) > 0.02, "the held note sounds after the wait")
}
