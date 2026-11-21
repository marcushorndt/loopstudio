import Foundation
import Testing
@testable import LoopStudioCore

// Clips on one arrangement track never overlap: a new clip fills free space, a placed clip wins.

private let bar: Int64 = 3_840

private func track(_ clips: [MIDIClip]) throws -> (Project, TrackID) {
    var p = Project(name: "P")
    let t = Track(name: "Keys", kind: .midi)
    try Command.insertTrack(track: t, index: 0).apply(to: &p)
    for c in clips { try Command.insertClip(track: t.id, clip: .midi(c)).apply(to: &p) }
    return (p, t.id)
}

private func ranges(_ p: Project) -> [(Int64, Int64)] {
    p.tracks[0].clips.map { ($0.start.rawValue, ($0.start + $0.length).rawValue) }.sorted { $0.0 < $1.0 }
}

private func plain(_ start: Int64, _ length: Int64, notes: [MIDINote] = []) -> MIDIClip {
    MIDIClip(start: Tick(start), length: Tick(length), notes: notes)
}

@Test func aNewClipFillsOnlyTheFreeGap() throws {
    let (p, _) = try track([plain(bar, bar)])
    // Two bars wanted half a bar before the next clip: the clip ends at that clip.
    #expect(p.tracks[0].room(at: Tick(bar / 2), wanted: Tick(2 * bar), minimum: 960) == Tick(bar / 2))
    // Room enough: the default length.
    #expect(p.tracks[0].room(at: Tick(2 * bar), wanted: Tick(2 * bar), minimum: 960) == Tick(2 * bar))
    // Inside a clip, or a gap shorter than one grid step: no clip.
    #expect(p.tracks[0].room(at: Tick(bar + 10), wanted: Tick(2 * bar), minimum: 960) == nil)
    #expect(p.tracks[0].room(at: Tick(bar - 480), wanted: Tick(2 * bar), minimum: 960) == nil)
}

@Test func aPlacedClipShortensTheClipItCoversAtTheEnd() throws {
    var (p, t) = try track([plain(0, 2 * bar)])
    try Command.placeClip(track: t, clip: .midi(plain(bar, 2 * bar))).apply(to: &p)
    #expect(ranges(p).map(\.0) == [0, bar] && ranges(p).map(\.1) == [bar, 3 * bar])
}

@Test func aPlacedClipStartsTheClipItCoversAtTheStartLaterWithItsNotesInPlace() throws {
    let other = plain(bar, 2 * bar, notes: [MIDINote(tick: 0, length: 480, pitch: 60), MIDINote(tick: 1_920, length: 480, pitch: 62)])
    var (p, t) = try track([other])
    try Command.placeClip(track: t, clip: .midi(plain(0, bar + bar / 2))).apply(to: &p)
    #expect(ranges(p).map(\.0) == [0, bar + bar / 2] && ranges(p).map(\.1) == [bar + bar / 2, 3 * bar])
    guard case .midi(let rest)? = p.tracks[0].clips.first(where: { $0.id == other.id }) else { Issue.record("the clip went"); return }
    // The note on beat 3 of the old clip still sounds at tick bar + 1920; it is now the clip's first tick.
    #expect(rest.notes.map(\.tick) == [0] && rest.notes.map(\.pitch) == [62])
}

@Test func aPlacedClipSplitsTheClipItCoversInTheMiddle() throws {
    let other = MIDIClip.arrangement(start: 0, length: Tick(4 * bar), notes: [MIDINote(tick: 0, length: 480, pitch: 60)])
    var (p, t) = try track([other])
    try Command.placeClip(track: t, clip: .midi(plain(bar, bar))).apply(to: &p)
    #expect(ranges(p).map(\.0) == [0, bar, 2 * bar] && ranges(p).map(\.1) == [bar, 2 * bar, 4 * bar])
    // The right piece of the looped clip goes on in its loop: its first tick is the cycle start again.
    let right = p.tracks[0].clips.first { $0.start == Tick(2 * bar) }
    guard case .midi(let r)? = right else { Issue.record("no right piece"); return }
    #expect(r.loop && r.loopLength == Tick(4 * bar) && r.loopOffset == Tick(2 * bar))
}

@Test func aPlacedClipRemovesTheClipItCoversFully() throws {
    var (p, t) = try track([plain(bar, bar)])
    try Command.placeClip(track: t, clip: .midi(plain(0, 3 * bar))).apply(to: &p)
    #expect(ranges(p).map(\.0) == [0] && p.tracks[0].clips.count == 1)
}

@Test func placingIsOneUndoStep() throws {
    let a = plain(0, 2 * bar), b = plain(3 * bar, 2 * bar)
    var (p, t) = try track([a, b])
    let before = p
    let moved = Clip.midi(a).with(start: Tick(2 * bar), length: Tick(2 * bar))
    let inverse = try Command.batch(commands: p.placing([(t, moved)])).apply(to: &p)
    #expect(ranges(p).map(\.0) == [2 * bar, 4 * bar], "the moved clip cut the start of the other one")
    try inverse.apply(to: &p)
    #expect(p == before)
}

@Test func aGroupMoveDoesNotCutItself() throws {
    let a = plain(0, bar), b = plain(bar, bar)
    var (p, t) = try track([a, b])
    let moves: [(track: TrackID, clip: Clip)] = [(t, Clip.midi(a).with(start: Tick(bar / 2), length: Tick(bar))),
                                                 (t, Clip.midi(b).with(start: Tick(bar + bar / 2), length: Tick(bar)))]
    try Command.batch(commands: p.placing(moves)).apply(to: &p)
    #expect(ranges(p).map(\.0) == [bar / 2, bar + bar / 2] && ranges(p).map(\.1) == [bar + bar / 2, 2 * bar + bar / 2])
}

@Test func edgesStopAtTheNeighbours() throws {
    let a = plain(0, bar), b = plain(2 * bar, bar), c = plain(4 * bar, bar)
    let (p, _) = try track([a, b, c])
    let limits = p.tracks[0].edgeLimits(of: b.id)
    #expect(limits.earliest == Tick(bar) && limits.latest == Tick(4 * bar))
}

@Test func oldOverlappingClipsLoadAsTheyAre() throws {
    // A project from before the rule: two clips on each other. Plain inserts keep them.
    let (p, _) = try track([plain(0, 2 * bar), plain(bar, 2 * bar)])
    #expect(p.tracks[0].clips.count == 2)
    let data = try JSONEncoder().encode(p)
    let back = try JSONDecoder().decode(Project.self, from: data)
    #expect(back.tracks[0].clips.count == 2)
}
