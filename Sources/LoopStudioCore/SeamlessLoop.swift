import Foundation

/// A piece that a player loops: the render plays it several times in a row, keeps one cycle from the middle, and
/// folds the sound that follows the cycle's end into its start. The file then loops without a seam: the reverb
/// tails, the held notes and the slow modulation run on across the loop point as in an endless performance.
public enum SeamlessLoop {
    /// The arrangement repeated `times` times, one copy every `length` ticks, for a render only.
    /// - The MIDI clips of a track become one clip; a note that ends on a seam where the same pitch starts again holds
    ///   on (the drone does not strike again). Looped MIDI clips and audio clips are copied as they are.
    /// - Program changes and bank selects stay only in the first copy, so a synth does not load its preset again;
    ///   the notes such a clip starts in its first beat start on the seam in the later copies.
    /// - Automation lanes repeat; a point on a seam that the copy before already has is left out.
    public static func repeated(_ project: Project, every length: Int64, times: Int) -> Project {
        guard length > 0, times > 1 else { return project }
        var p = project
        func repeatLanes(_ lanes: [AutomationLane]) -> [AutomationLane] {
            lanes.map { lane in
                var lane = lane
                var points: [AutomationPoint] = []
                for k in 0..<times {
                    for var point in lane.points where point.tick.rawValue <= length {
                        point.tick = Tick(point.tick.rawValue + Int64(k) * length)
                        if let last = points.last, last.tick >= point.tick { continue }
                        points.append(point)
                    }
                }
                lane.points = points
                return lane
            }
        }
        func repeatTrack(_ track: Track) -> Track {
            var t = track
            t.automation = repeatLanes(track.automation)
            var clips: [Clip] = []
            var notes: [MIDINote] = []
            var controls: [MIDIControlEvent] = []
            var first: MIDIClip?
            for clip in track.clips {
                switch clip {
                case .midi(let c) where !c.loop:
                    if first == nil { first = c }
                    // A clip that loads a preset starts its notes a little late, so the synth has loaded; in the
                    // copies after the first the preset is there already, so those notes start on the seam.
                    let late = c.controls.contains(where: isPresetChange)
                    for k in 0..<times {
                        let shift = c.start.rawValue + Int64(k) * length
                        for n in c.notes where n.tick.rawValue < c.length.rawValue {
                            var n = n
                            n.length = Tick(min(n.length.rawValue, c.length.rawValue - n.tick.rawValue))
                            if k > 0, late, n.tick.rawValue > 0, n.tick.rawValue <= Tick.perQuarter {
                                n.length = Tick(n.length.rawValue + n.tick.rawValue)
                                n.tick = 0
                            }
                            n.tick = Tick(n.tick.rawValue + shift)
                            notes.append(n)
                        }
                        for e in c.controls where k == 0 || !isPresetChange(e) {
                            var e = e
                            e.tick = Tick(e.tick.rawValue + shift)
                            controls.append(e)
                        }
                    }
                default:
                    for k in 0..<times { clips.append(shifted(clip, by: Int64(k) * length)) }
                }
            }
            if var c = first {
                c.start = 0
                c.length = Tick(Int64(times) * length)
                c.notes = mergedAcrossSeams(notes, every: length)
                c.controls = controls.sorted { $0.tick < $1.tick }
                c.lanes = nil
                clips.append(.midi(c))
            }
            t.clips = clips
            return t
        }
        p.tracks = p.tracks.map(repeatTrack)
        p.master = repeatTrack(p.master)
        return p
    }

    /// A bank select (CC 0 or 32) or a program change.
    static func isPresetChange(_ e: MIDIControlEvent) -> Bool {
        let kind = e.status & 0xF0
        return kind == 0xC0 || (kind == 0xB0 && (e.data1 == 0 || e.data1 == 32))
    }

    /// A note that ends on a seam where a note of the same pitch starts becomes one long note.
    static func mergedAcrossSeams(_ notes: [MIDINote], every length: Int64) -> [MIDINote] {
        let sorted = notes.sorted { ($0.pitch, $0.tick) < ($1.pitch, $1.tick) }
        var out: [MIDINote] = []
        for n in sorted {
            if let last = out.last, last.pitch == n.pitch, last.channel == n.channel, n.tick.rawValue > 0, n.tick.rawValue % length == 0,
               last.tick.rawValue + last.length.rawValue == n.tick.rawValue {
                out[out.count - 1].length = Tick(last.length.rawValue + n.length.rawValue)
            } else {
                out.append(n)
            }
        }
        return out.sorted { ($0.tick, $0.pitch) < ($1.tick, $1.pitch) }
    }

    static func shifted(_ clip: Clip, by ticks: Int64) -> Clip {
        guard ticks != 0 else { return clip }
        switch clip {
        case .audio(var c): c.id = ClipID(); c.start = Tick(c.start.rawValue + ticks); return .audio(c)
        case .midi(var c): c.id = ClipID(); c.start = Tick(c.start.rawValue + ticks); return .midi(c)
        case .dummy(var c): c.id = ClipID(); c.start = Tick(c.start.rawValue + ticks); return .dummy(c)
        }
    }

    /// Folds the sound after a cycle into its start. `samples` holds the cycle (`cycle` frames) and then at least
    /// `fade` frames of what follows. The result is `cycle` frames long: its first `fade` frames cross from the
    /// sound after the end (which continues the last frame seamlessly) to the cycle's own start, in a straight line,
    /// because the two are nearly the same music.
    public static func fold(_ samples: [Float], cycle: Int, fade: Int) -> [Float] {
        guard cycle > 0, samples.count >= cycle else { return samples }
        var out = Array(samples[0..<cycle])
        let n = min(fade, samples.count - cycle, cycle)
        guard n > 0 else { return out }
        for i in 0..<n {
            let w = Float(i) / Float(n)
            out[i] = samples[cycle + i] * (1 - w) + samples[i] * w
        }
        return out
    }
}
