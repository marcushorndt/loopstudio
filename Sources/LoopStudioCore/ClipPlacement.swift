import Foundation

// Clips on one arrangement track never overlap, as in Live. A new clip fills only free space; a placed clip
// (moved, copied, pasted, resized, inserted by an agent) wins, and the clips it covers give way. Old projects
// that hold overlapping clips load as they are: the rule acts only on new edits.

extension Track {
    /// The room for a new clip at `tick`: `wanted`, or less when the next clip starts sooner. `nil` when
    /// `tick` lies inside a clip or the room is shorter than `minimum` (one grid step).
    public func room(at tick: Tick, wanted: Tick, minimum: Tick = 1) -> Tick? {
        if clips.contains(where: { $0.start <= tick && tick < $0.start + $0.length }) { return nil }
        let next = clips.map(\.start).filter { $0 > tick }.min()
        let room = next.map { min(wanted, $0 - tick) } ?? wanted
        return room >= max(Tick(1), minimum) ? room : nil
    }

    /// How far the edges of clip `id` may go without covering a neighbour: the end of the clip before it
    /// and the start of the clip after it (`nil`: none). A clip that overlaps already (an old project) does not count.
    public func edgeLimits(of id: ClipID) -> (earliest: Tick, latest: Tick?) {
        guard let clip = clips.first(where: { $0.id == id }) else { return (0, nil) }
        let end = clip.start + clip.length
        let others = clips.filter { $0.id != id }
        let earliest = others.map { $0.start + $0.length }.filter { $0 <= clip.start }.max() ?? 0
        let latest = others.map(\.start).filter { $0 >= end }.min()
        return (earliest, latest)
    }
}

extension Project {
    /// The commands that cut the time [start, end) out of the other clips on `track`. A clip covered at its
    /// end gets shorter, one covered at its start starts later with its content in place, one covered in the
    /// middle splits in two, one covered fully goes. The clips in `except` stay as they are.
    public func clearing(from start: Tick, to end: Tick, on track: TrackID, except: Set<ClipID> = []) -> [Command] {
        guard end > start, let t = self.track(track) else { return [] }
        var commands: [Command] = []
        for c in t.clips where !except.contains(c.id) {
            let clipEnd = c.start + c.length
            guard c.start < end, clipEnd > start else { continue }
            if start <= c.start && end >= clipEnd {
                commands.append(.removeClip(clip: c.id))
                continue
            }
            if start > c.start, let head = c.endingAt(start) {
                commands.append(.setClip(clip: head))
                if end < clipEnd, let rest = c.tail(from: end - c.start) {
                    commands.append(.insertClip(track: track, clip: rest.withNewID()))
                }
            } else if let rest = c.tail(from: end - c.start) {
                // Covered at its start: the same clip goes on from `end`.
                commands.append(.setClip(clip: rest))
            }
        }
        return commands
    }
}

extension Project {
    /// The commands that place several clips at once (a group move, a paste, a copy). The clips that move
    /// leave their old places first, so a group never cuts itself; each placed clip then cuts what it covers.
    public func placing(_ clips: [(track: TrackID, clip: Clip)]) -> [Command] {
        let moving = clips.filter { item in
            guard let (t, _) = findClip(item.clip.id), let owner = track(t) else { return false }
            return owner.clips.contains { $0.id == item.clip.id }
        }
        return moving.map { .removeClip(clip: $0.clip.id) } + clips.map { .placeClip(track: $0.track, clip: $0.clip) }
    }
}
