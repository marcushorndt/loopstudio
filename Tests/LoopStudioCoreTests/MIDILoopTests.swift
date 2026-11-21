import Foundation
import Testing
@testable import LoopStudioCore

// Arrangement MIDI clips loop as in Live: a new clip loops its own length, the right edge repeats the
// cycle, the left edge runs the loop on to the left, and a split or a copy keeps the sound.

private let bar: Int64 = 3_840

private func project(with clip: MIDIClip) throws -> (Project, TrackID) {
    var p = Project(name: "L")
    let t = Track(name: "Keys", kind: .midi)
    try Command.insertTrack(track: t, index: 0).apply(to: &p)
    try Command.insertClip(track: t.id, clip: .midi(clip)).apply(to: &p)
    return (p, t.id)
}

/// One bar with a note on beat 1 and a note on beat 3.
private func oneBar(start: Int64 = 0) -> MIDIClip {
    MIDIClip.arrangement(start: Tick(start), length: Tick(bar),
                         notes: [MIDINote(tick: 0, length: 480, pitch: 60), MIDINote(tick: 1_920, length: 480, pitch: 64)])
}

/// The notes as they sound on the timeline: (tick, pitch).
private func sounding(_ c: MIDIClip) -> [(Int64, UInt8)] {
    c.sounding(c.arrangementPlacement).map { ($0.tick.rawValue, $0.pitch) }.sorted { $0.0 < $1.0 }
}

@Test func aNewArrangementClipLoopsItsOwnLength() {
    let c = oneBar()
    #expect(c.loop && c.loopLength == Tick(bar) && c.loopOffset == nil)
    #expect(sounding(c).map(\.0) == [0, 1_920])
}

@Test func theRightEdgeRepeatsTheCycle() throws {
    let (p, _) = try project(with: oneBar())
    guard case .midi(let longer)? = p.tracks[0].clips[0].endingAt(Tick(4 * bar)) else { Issue.record("no clip"); return }
    #expect(longer.length == Tick(4 * bar) && longer.loopLength == Tick(bar))
    #expect(sounding(longer).map(\.0) == [0, 1_920, 3_840, 5_760, 7_680, 9_600, 11_520, 13_440])
    #expect(longer.notes.count == 2, "the clip keeps one cycle of notes")
}

@Test func theRightEdgePinsTheCycleOfAnOldLoopedClip() {
    var old = MIDIClip(start: 0, length: Tick(bar), loop: true, notes: [MIDINote(tick: 0, length: 480, pitch: 60)])
    old.loopLength = nil
    guard case .midi(let longer)? = Clip.midi(old).endingAt(Tick(2 * bar)) else { Issue.record("no clip"); return }
    #expect(longer.loopLength == Tick(bar))
    #expect(sounding(longer).map(\.0) == [0, 3_840])
}

@Test func theLeftEdgeRunsTheLoopOnToTheLeft() throws {
    // The clip starts at bar 2; its left edge goes half a bar to the left.
    let c = oneBar(start: bar)
    guard case .midi(let wider)? = Clip.midi(c).trimmingStart(to: Tick(bar - bar / 2)) else { Issue.record("no clip"); return }
    #expect(wider.start == Tick(1_920) && wider.length == Tick(bar + bar / 2))
    #expect(wider.loopOffset == Tick(1_920), "the clip starts in the second half of its cycle")
    // The second half of the cycle plays first, then the whole cycle where it was before.
    #expect(sounding(wider).map(\.0) == [1_920, 3_840, 5_760])
    #expect(sounding(wider).map(\.1) == [64, 60, 64])
    #expect(wider.notes == c.notes, "the notes stay where they are in the cycle")
}

@Test func theLeftEdgeTrimsALoopInsideItsCycle() {
    guard case .midi(let shorter)? = Clip.midi(oneBar()).trimmingStart(to: 960) else { Issue.record("no clip"); return }
    #expect(shorter.loopOffset == Tick(960))
    #expect(sounding(shorter).map(\.0) == [1_920])
}

@Test func aSplitOfALoopedClipKeepsTheSound() throws {
    var (p, t) = try project(with: oneBar())
    let long = p.tracks[0].clips[0].endingAt(Tick(4 * bar))!
    try Command.setClip(clip: long).apply(to: &p)
    let before = sounding(try #require({ if case .midi(let m) = p.tracks[0].clips[0] { m } else { nil } }()))
    // Cut in the middle of the second bar.
    let clip = p.tracks[0].clips[0]
    let cut = Tick(bar + 960)
    guard let head = clip.endingAt(cut), let tail = clip.tail(from: cut - clip.start) else { Issue.record("no pieces"); return }
    try Command.batch(commands: [.setClip(clip: head), .insertClip(track: t, clip: tail.withNewID())]).apply(to: &p)
    var after: [(Int64, UInt8)] = []
    for case .midi(let m) in p.tracks[0].clips { after += sounding(m) }
    after.sort { $0.0 < $1.0 }
    #expect(after.map(\.0) == before.map(\.0))
    #expect(after.map(\.1) == before.map(\.1))
    guard case .midi(let right) = tail else { return }
    #expect(right.loopOffset == Tick(960) && right.loopLength == Tick(bar))
}

@Test func turningTheLoopOffPlaysTheContentOnce() {
    var c = Clip.midi(oneBar()).endingAt(Tick(2 * bar)).flatMap { if case .midi(let m) = $0 { m } else { nil } }!
    c.loop = false
    #expect(c.start == 0 && c.length == Tick(2 * bar))
    #expect(sounding(c).map(\.0) == [0, 1_920])
}

@Test func setMIDILoopIsUndoable() throws {
    var (p, _) = try project(with: oneBar())
    let id = p.tracks[0].clips[0].id
    let inverse = try Command.setMIDILoop(clip: id, length: Tick(bar / 2), offset: Tick(bar)).apply(to: &p)
    guard case .midi(let m) = p.tracks[0].clips[0] else { return }
    #expect(m.loopLength == Tick(bar / 2) && m.loopOffset == 0, "the offset is kept inside the cycle")
    try inverse.apply(to: &p)
    guard case .midi(let back) = p.tracks[0].clips[0] else { return }
    #expect(back.loopLength == Tick(bar) && back.loopOffset == nil)
    #expect(throws: CommandError.self) { try Command.setMIDILoop(clip: id, length: 0, offset: nil).apply(to: &p) }
}

@Test func oldProjectJSONWithoutLoopFieldsDecodesAsBefore() throws {
    let json = #"{"id":"00000000-0000-0000-0000-000000000004","start":0,"length":3840,"loop":true,"notes":[{"tick":0,"length":480,"pitch":60,"velocity":100,"channel":0}]}"#
    let c = try JSONDecoder().decode(MIDIClip.self, from: Data(json.utf8))
    #expect(c.loopLength == nil && c.loopOffset == nil)
    #expect(c.cycle == Tick(bar) && c.loopPhase == 0)
    // Nil fields are not written.
    let written = String(decoding: try JSONEncoder().encode(c), as: UTF8.self)
    #expect(!written.contains("loopLength") && !written.contains("loopOffset"))
    #expect(sounding(c).map(\.0) == [0])
}

@Test func theSessionCycleIsTheLoopLength() {
    var c = MIDIClip(start: 0, length: Tick(4 * bar), loop: true, notes: [MIDINote(tick: 0, length: 480, pitch: 60)])
    c.loopLength = Tick(bar)
    let place = c.sessionPlacement(startTick: 0, endTick: Tick(4 * bar))
    #expect(c.sounding(place).map(\.tick.rawValue) == [0, 3_840, 7_680, 11_520])
}

@Test func aBoxDuplicateCopiesTheWholeBoxTime() {
    // A box from just after the bar line to most of the bar, at a one-bar grid, is that bar.
    let range = NoteRangeDuplicate.range(from: 100, to: 3_700, grid: bar)
    #expect(range == 0..<bar)
    // A finer grid takes the grid lines around the box.
    #expect(NoteRangeDuplicate.range(from: 100, to: 3_700, grid: 960) == 0..<3_840)
    #expect(NoteRangeDuplicate.range(from: 1_000, to: 1_900, grid: 960) == 960..<1_920)
    #expect(NoteRangeDuplicate.range(from: 1_000, to: 1_010, grid: 960) == 960..<1_920)
    // One note on 1: each press puts one note on the next bar's 1.
    let one = [MIDINote(tick: 0, length: 240, pitch: 36)]
    let first = NoteRangeDuplicate.duplicate(one, range: range, limit: 4 * bar)
    #expect(first.copies.map(\.tick.rawValue) == [3_840] && first.range == bar..<(2 * bar))
    let second = NoteRangeDuplicate.duplicate(first.copies, range: first.range, limit: 4 * bar)
    #expect(second.copies.map(\.tick.rawValue) == [7_680])
    // Past the end of the clip nothing is copied.
    #expect(NoteRangeDuplicate.duplicate([MIDINote(tick: 11_520, length: 240, pitch: 36)], range: 3 * bar..<(4 * bar), limit: 4 * bar).copies.isEmpty)
}
