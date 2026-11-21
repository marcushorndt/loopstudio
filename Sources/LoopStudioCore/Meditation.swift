import Foundation

/// The recipe of a meditation piece for breath practice (the yogasphere app). The breath is the clock: one bar is
/// one breath cycle (`beatsPerBreath` beats, half in, half out), and a soft sign (a bowl, a gong, a chime or a tine)
/// marks the start of the inhale every `signEvery` breaths. The harmony is a loop of two to four chords over a
/// drone on the root; the only development is in the sound (a filter that opens and closes over minutes, a high
/// layer that comes and goes). The piece is written in beats, so each tempo of `tempi` renders the same notes.
///
/// Fields left out (nil) are chosen from `seed`. `Meditation.resolve` fills them in, so a saved recipe
/// (`meditation.json` in the project) names every choice and makes the same piece again.
public struct MeditationRecipe: Codable, Hashable, Sendable {
    public var name: String
    public var seed: UInt64
    /// The tempi the piece is delivered in. The project opens at the first one.
    public var tempi: [Double]
    /// Beats per breath cycle: 6 is 3 beats in and 3 beats out (the yogasphere app).
    public var beatsPerBreath: Int
    /// The length in breath cycles. 188 cycles of 6 beats are 28 minutes at 40 BPM and 20.5 minutes at 55 BPM.
    public var breaths: Int
    /// The root as a note name ("D", "Eb", "F#").
    public var key: String?
    /// "ionian", "dorian", "lydian", "mixolydian" or "aeolian".
    public var mode: String?
    /// The chord loop as scale degrees of the mode (1 to 7), two to four chords, for example [1, 6].
    public var progression: [Int]?
    /// How many chords the seed picks when `progression` is nil: 2 to 4.
    public var chords: Int
    /// Breaths per chord.
    public var breathsPerChord: Int
    /// Each chord also has the ninth (a softer, open sound).
    public var addNinth: Bool?
    /// "bowl", "gong", "chime" or "tine".
    public var sign: String?
    /// A sign every 1 or 2 breaths, on the first beat of the inhale.
    public var signEvery: Int
    /// The octave of the sign note (MIDI octave: 4 is middle C). Nil: from the sign sound.
    public var signOctave: Int?
    /// The sign's level in dB against the default, for a louder (+) or softer (-) sign.
    public var signLevel: Double
    /// Breaths of fade-in and fade-out.
    public var introBreaths: Int
    public var outroBreaths: Int
    /// A high layer that comes and goes in blocks of this many breaths (0: no high layer).
    public var airBlock: Int
    /// How much the Drone's mod oscillators move the drone, the pad and the high layer: 0 none, 1 the most.
    public var motion: Double
    /// A second, lower and softer sign on the exhale (a fourth under the inhale note, the fifth of the key).
    public var exhale: Bool
    /// How big the room is: 0 only the Space reverb; more sends the layers to a long Hall reverb and to a Tape echo
    /// bus with its own reverb. Default 0.7.
    public var space: Double
    /// Breaths between the flute phrases (two or three long notes from the chord, on the exhale); 0 leaves it out.
    public var flute: Int

    public init(name: String, seed: UInt64, tempi: [Double] = [40, 45, 50, 55], beatsPerBreath: Int = 6, breaths: Int = 188,
                key: String? = nil, mode: String? = nil, progression: [Int]? = nil, chords: Int = 2, breathsPerChord: Int = 4,
                addNinth: Bool? = nil, sign: String? = nil, signEvery: Int = 1, signOctave: Int? = nil, signLevel: Double = 0,
                introBreaths: Int = 4, outroBreaths: Int = 6, airBlock: Int = 16, motion: Double = 0.6,
                exhale: Bool = false, space: Double = 0.7, flute: Int = 0) {
        self.name = name; self.seed = seed; self.tempi = tempi; self.beatsPerBreath = beatsPerBreath; self.breaths = breaths
        self.key = key; self.mode = mode; self.progression = progression; self.chords = chords; self.breathsPerChord = breathsPerChord
        self.addNinth = addNinth; self.sign = sign; self.signEvery = signEvery; self.signOctave = signOctave; self.signLevel = signLevel
        self.introBreaths = introBreaths; self.outroBreaths = outroBreaths; self.airBlock = airBlock
        self.motion = motion
        self.exhale = exhale; self.space = space; self.flute = flute
    }

    private enum CodingKeys: String, CodingKey {
        case name, seed, tempi, beatsPerBreath, breaths, key, mode, progression, chords, breathsPerChord, addNinth
        case sign, signEvery, signOctave, signLevel, introBreaths, outroBreaths, airBlock, motion
        case exhale, space, flute
    }

    /// Every field but `name` and `seed` may be left out of a JSON recipe.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MeditationRecipe(name: try c.decode(String.self, forKey: .name), seed: try c.decodeIfPresent(UInt64.self, forKey: .seed) ?? 1)
        self = d
        tempi = try c.decodeIfPresent([Double].self, forKey: .tempi) ?? d.tempi
        beatsPerBreath = try c.decodeIfPresent(Int.self, forKey: .beatsPerBreath) ?? d.beatsPerBreath
        breaths = try c.decodeIfPresent(Int.self, forKey: .breaths) ?? d.breaths
        key = try c.decodeIfPresent(String.self, forKey: .key)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        progression = try c.decodeIfPresent([Int].self, forKey: .progression)
        chords = try c.decodeIfPresent(Int.self, forKey: .chords) ?? d.chords
        breathsPerChord = try c.decodeIfPresent(Int.self, forKey: .breathsPerChord) ?? d.breathsPerChord
        addNinth = try c.decodeIfPresent(Bool.self, forKey: .addNinth)
        sign = try c.decodeIfPresent(String.self, forKey: .sign)
        signEvery = try c.decodeIfPresent(Int.self, forKey: .signEvery) ?? d.signEvery
        signOctave = try c.decodeIfPresent(Int.self, forKey: .signOctave)
        signLevel = try c.decodeIfPresent(Double.self, forKey: .signLevel) ?? 0
        introBreaths = try c.decodeIfPresent(Int.self, forKey: .introBreaths) ?? d.introBreaths
        outroBreaths = try c.decodeIfPresent(Int.self, forKey: .outroBreaths) ?? d.outroBreaths
        airBlock = try c.decodeIfPresent(Int.self, forKey: .airBlock) ?? d.airBlock
        exhale = try c.decodeIfPresent(Bool.self, forKey: .exhale) ?? d.exhale
        space = try c.decodeIfPresent(Double.self, forKey: .space) ?? d.space
        flute = try c.decodeIfPresent(Int.self, forKey: .flute) ?? d.flute
        motion = try c.decodeIfPresent(Double.self, forKey: .motion) ?? d.motion
    }
}

public enum Meditation {
    public static let modes: [String: [Int]] = [
        "ionian": [0, 2, 4, 5, 7, 9, 11],
        "dorian": [0, 2, 3, 5, 7, 9, 10],
        "lydian": [0, 2, 4, 6, 7, 9, 11],
        "mixolydian": [0, 2, 4, 5, 7, 9, 10],
        "aeolian": [0, 2, 3, 5, 7, 8, 10],
    ]

    /// Calm chord loops per mode and length: no diminished chord, no dominant pull to the root.
    public static let loops: [String: [Int: [[Int]]]] = [
        "ionian": [2: [[1, 4], [1, 6]], 3: [[1, 6, 4], [1, 4, 6]], 4: [[1, 3, 6, 4], [1, 6, 4, 6]]],
        "dorian": [2: [[1, 4], [1, 7]], 3: [[1, 4, 7], [1, 7, 4]], 4: [[1, 4, 7, 4], [1, 3, 4, 7]]],
        "lydian": [2: [[1, 2], [1, 5]], 3: [[1, 2, 5], [1, 6, 2]], 4: [[1, 2, 6, 2], [1, 5, 6, 2]]],
        "mixolydian": [2: [[1, 7], [1, 4]], 3: [[1, 7, 4], [1, 4, 7]], 4: [[1, 5, 7, 4], [1, 7, 4, 7]]],
        "aeolian": [2: [[1, 6], [1, 4], [1, 7]], 3: [[1, 6, 7], [1, 6, 3]], 4: [[1, 6, 3, 7], [1, 4, 6, 4]]],
    ]

    public static let signs = ["bowl", "gong", "chime", "tine"]
    static let keys = ["C", "D", "Eb", "E", "F", "G", "A", "Bb"]
    static let pitchClasses: [String: Int] = [
        "C": 0, "C#": 1, "Db": 1, "D": 2, "D#": 3, "Eb": 3, "E": 4, "F": 5, "F#": 6, "Gb": 6,
        "G": 7, "G#": 8, "Ab": 8, "A": 9, "A#": 10, "Bb": 10, "B": 11,
    ]

    public struct Failure: Error, CustomStringConvertible {
        public let description: String
        init(_ d: String) { description = d }
    }

    /// The recipe with every open choice made from the seed, checked.
    public static func resolve(_ recipe: MeditationRecipe) throws -> MeditationRecipe {
        var r = recipe
        var rng = SeededRandom(r.seed)
        guard !r.tempi.isEmpty, r.tempi.allSatisfy({ TempoMap.bpmRange.contains($0) }) else {
            throw Failure("tempi must be 1 or more values from 20 to 999 BPM")
        }
        guard (2...16).contains(r.beatsPerBreath) else { throw Failure("beatsPerBreath must be 2 to 16") }
        guard (8...2000).contains(r.breaths) else { throw Failure("breaths must be 8 to 2000") }
        guard (1...2).contains(r.signEvery) else { throw Failure("signEvery must be 1 or 2") }
        guard (1...64).contains(r.breathsPerChord) else { throw Failure("breathsPerChord must be 1 to 64") }
        guard (2...4).contains(r.chords) else { throw Failure("chords must be 2 to 4") }
        guard (0...1).contains(r.motion) else { throw Failure("motion must be 0 to 1") }
        guard (-24...12).contains(r.signLevel) else { throw Failure("signLevel must be -24 to 12 dB") }
        guard (0...1).contains(r.space) else { throw Failure("space must be 0 to 1") }
        guard r.flute == 0 || (4...64).contains(r.flute) else { throw Failure("flute must be 0 (none) or 4 to 64 breaths") }
        r.introBreaths = max(0, min(r.introBreaths, r.breaths / 4))
        r.outroBreaths = max(1, min(r.outroBreaths, r.breaths / 4))
        r.airBlock = max(0, r.airBlock)
        // The seed's choices come in a fixed order, so a recipe that names some fields keeps the others.
        let key = keys[rng.int(keys.count)], mode = ["aeolian", "dorian", "ionian", "lydian", "mixolydian", "aeolian", "dorian"][rng.int(7)]
        let ninth = rng.int(2) == 0, sign = ["bowl", "bowl", "tine", "chime", "gong"][rng.int(5)]
        if r.key == nil { r.key = key }
        guard let k = r.key, pitchClasses[k] != nil else { throw Failure("key must be a note name such as D, Eb or F#") }
        if r.mode == nil { r.mode = mode }
        guard let m = r.mode, let options = loops[m] else { throw Failure("mode must be one of \(modes.keys.sorted().joined(separator: ", "))") }
        let loopPick = rng.int(1000)
        if r.progression == nil, let list = options[r.chords] { r.progression = list[loopPick % list.count] }
        guard let p = r.progression, (2...4).contains(p.count), p.allSatisfy({ (1...7).contains($0) }) else {
            throw Failure("progression must be 2 to 4 scale degrees from 1 to 7")
        }
        if r.addNinth == nil { r.addNinth = ninth }
        if r.sign == nil { r.sign = sign }
        guard let s = r.sign, signs.contains(s) else { throw Failure("sign must be one of \(signs.joined(separator: ", "))") }
        return r
    }

    /// The name of the chord on a scale degree of the recipe's key and mode, such as "Dm" or "Bb(add9)".
    public static func chordName(_ r: MeditationRecipe, degree d: Int) -> String {
        guard let key = r.key, let rootPC = pitchClasses[key], let scale = r.mode.flatMap({ modes[$0] }), (1...7).contains(d) else { return "?" }
        let names = ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
        let i = d - 1
        let root = scale[i], third = scale[(i + 2) % 7] + ((i + 2) >= 7 ? 12 : 0), fifth = scale[(i + 4) % 7] + ((i + 4) >= 7 ? 12 : 0)
        let quality = third - root == 3 ? (fifth - root == 6 ? "dim" : "m") : (fifth - root == 8 ? "aug" : "")
        return names[(rootPC + root) % 12] + quality + (r.addNinth == true ? "(add9)" : "")
    }

    /// A seconds value for one breath at a tempo.
    public static func breathSeconds(_ recipe: MeditationRecipe, bpm: Double) -> Double { Double(recipe.beatsPerBreath) * 60 / bpm }

    /// The piece as a project. The recipe must come from `resolve`.
    public static func compose(_ recipe: MeditationRecipe) throws -> Project {
        let r = try resolve(recipe)
        var ids = SeededRandom(r.seed &* 0x9E37_79B9_7F4A_7C15 &+ 7)
        var rng = SeededRandom(r.seed &+ 0x5851_F42D)
        func uuid() -> UUID { ids.uuid() }

        let scale = modes[r.mode!]!
        let root = pitchClasses[r.key!]!
        let breath = Int64(r.beatsPerBreath) * Tick.perQuarter
        let total = Int64(r.breaths) * breath
        let slowest = r.tempi.min()!
        let breathSec = breathSeconds(r, bpm: slowest)

        var project = Project(name: r.name, sampleRate: 44_100)
        project.tempoMap = TempoMap(bpm: r.tempi[0])
        // One bar for the inhale and one for the exhale (3/4 at 6 beats per breath), as a breathing app counts them.
        let barBeats = r.beatsPerBreath % 2 == 0 ? r.beatsPerBreath / 2 : r.beatsPerBreath
        project.timeSignatures = [TimeSignatureChange(tick: 0, signature: TimeSignature(barBeats, 4))]
        project.randomSeed = UInt32(truncatingIfNeeded: r.seed)
        // Every ID from the seed too, so the same recipe writes the same files.
        project.ports = project.ports.map { var p = $0; p.id = PortID(uuid()); return p }
        project.master = Track(id: TrackID(uuid()), name: "Master", kind: .master)
        project.master.hardwareOutput = project.ports.first?.id

        func slot(_ id: String, _ params: [String: Double], name: String? = nil) -> DeviceSlot {
            var s = BuiltInEffects.makeSlot(id)!
            s = DeviceSlot(id: DeviceID(uuid()), format: s.format, identifier: s.identifier, name: name ?? s.name, params: params)
            return s
        }
        func note(_ tick: Int64, _ length: Int64, _ pitch: Int, _ velocity: Int) -> MIDINote {
            MIDINote(tick: Tick(tick), length: Tick(max(1, length)), pitch: UInt8(max(0, min(127, pitch))), velocity: UInt8(max(1, min(127, velocity))))
        }
        func clip(_ name: String, _ notes: [MIDINote], length: Int64 = total) -> Clip {
            var c = MIDIClip(id: ClipID(uuid()), start: 0, length: Tick(length), notes: notes)
            c.name = name
            return .midi(c)
        }
        /// A scale degree (1-based, may pass 7) as a pitch above `base` (the root's pitch in some octave).
        func degree(_ d: Int, base: Int) -> Int {
            let i = d - 1
            return base + scale[((i % 7) + 7) % 7] + 12 * Int((Double(i) / 7).rounded(.down))
        }

        // The mod oscillators: a patch per layer, scaled by `motion`. Their rates and amounts vary a little with the
        // seed, from a random source of their own, so the other choices of a seed stay as they were.
        var modRng = SeededRandom(r.seed ^ 0x6D6F_7469_6F6E)
        let targets = BuiltInInstruments.droneModTargets
        /// Routes as (oscillator 1-3, slot "A" or "B", destination name, amount); rates in Hz; shapes by name.
        func patch(_ base: [String: Double], rates: [Double], shapes: [String], spread: Double,
                   _ routes: [(Int, String, String, Double)]) -> [String: Double] {
            guard r.motion > 0 else { return base }
            var p = base
            for i in 0..<3 {
                p["m\(i + 1)Rate"] = rates[i] * (0.75 + 0.5 * modRng.double())
                p["m\(i + 1)Shape"] = Double(BuiltInInstruments.droneModShapes.firstIndex(of: shapes[i]) ?? 0)
            }
            for (osc, slotName, dest, amount) in routes {
                p["m\(osc)Dest\(slotName)"] = Double(targets.firstIndex(of: dest)!)
                // Routes between oscillators keep their amount; the sound routes follow `motion`.
                let scale = dest.hasPrefix("M") ? 1 : r.motion / 0.6
                p["m\(osc)Amt\(slotName)"] = min(1, max(-1, amount * scale * (0.8 + 0.4 * modRng.double())))
            }
            p["modVoices"] = spread
            return p
        }

        // The space: one shared reverb, long and dark.
        let spaceID = TrackID(uuid())
        let space = Track(id: spaceID, name: "Space", kind: .returnTrack, colorIndex: 9, volumeDb: 1,
                          devices: [slot("reverb", ["size": 0.92, "damping": 0.62, "lowCut": 140, "highCut": 6_500, "mix": 1])])
        // A bigger room with `space`: a long, dark hall, and a tape echo on the beat with a reverb of its own.
        // The IDs come from a source of their own, so the other tracks of a seed keep theirs.
        var roomIDs = SeededRandom(r.seed ^ 0x726F_6F6D)
        let hallID = TrackID(roomIDs.uuid()), tapeID = TrackID(roomIDs.uuid())
        let roomOffset = r.space > 0 ? 20 * log10(r.space / 0.7) : -60
        /// Sends to the Space, and with `space` also to the Hall and the Tape, at levels for space 0.7.
        func sends(space s: Double, hall: Double, tape: Double) -> [Send] {
            var list = [Send(target: spaceID, levelDb: s)]
            if r.space > 0 {
                list.append(Send(target: hallID, levelDb: max(-60, hall + roomOffset)))
                list.append(Send(target: tapeID, levelDb: max(-60, tape + roomOffset)))
            }
            return list
        }
        var roomTracks: [Track] = []
        if r.space > 0 {
            var hall = Track(id: hallID, name: "Hall", kind: .returnTrack, colorIndex: 10, volumeDb: -2,
                             devices: [slot("reverb", ["preDelayMs": 80, "size": 0.98, "damping": 0.72, "lowCut": 220, "highCut": 4_800, "mix": 1])])
            hall.devices = hall.devices.map { var d = $0; d.id = DeviceID(roomIDs.uuid()); return d }
            var tape = Track(id: tapeID, name: "Tape", kind: .returnTrack, colorIndex: 11, volumeDb: -5, devices: [
                slot("tapeEcho", ["timeMsSync": 1, "timeMsDivision": Double(NoteDivision.index("1/2.")), "feedback": 0.55,
                                  "wow": 0.35, "flutter": 0.2, "tone": 2_800, "lowCut": 250, "drive": 0.25, "spread": 0.6, "mix": 1]),
                slot("reverb", ["size": 0.85, "damping": 0.6, "lowCut": 200, "highCut": 6_000, "mix": 0.45]),
            ])
            tape.devices = tape.devices.map { var d = $0; d.id = DeviceID(roomIDs.uuid()); return d }
            roomTracks = [hall, tape]
        }

        // Drone: the root, low, the whole piece, with its fifth inside the sound.
        let bodyEnd = total - Int64(r.outroBreaths) * breath
        let droneBase = 36 + root   // octave 2
        let drone = slot("drone", [
            "shape": 0.12, "unison": 4, "detune": 6, "spread": 0.5, "sub": 0.45, "fifth": 0.3, "shimmer": 0.05, "noise": 0.03,
            "cutoff": 650, "resonance": 0.1, "keyTrack": 0.3, "attack": min(20_000, breathSec * 1000 * 1.2), "decay": 4_000,
            "sustain": 0.9, "release": min(30_000, breathSec * 1000 * 2), "motionRate": 0.03, "motionFilter": 0.35,
            "motionLevel": 0.12, "drift": 0.4, "velocity": 0, "volume": -6,
            // Warm and round, with a soft vowel beside it an octave and more above.
            "filterType": 1, "filter2Type": 6, "filterRouting": 1, "filter2Offset": 12 + Double(modRng.int(8)), "filterBalance": 0.22,
            "filter2Resonance": 0.3,
        ].merging(patch([:], rates: [0.021, 0.009, 0.13], shapes: ["Sine", "Drift", "Sine"], spread: 0.3, [
            // The filter breathes slowly, the octave layer swells, the picture sways; M3 makes M1 uneven.
            (1, "A", "Cutoff", 0.18), (1, "B", "Detune", 0.4),
            (2, "A", "Octave", 0.3), (2, "B", "M3 Depth", 0.6),
            (3, "A", "Pan", 0.25), (3, "B", "M1 Rate", 0.35),
        ])) { $1 })
        let droneEnd = total - breath * 2
        let droneTrack = Track(id: TrackID(uuid()), name: "Drone", kind: .midi, colorIndex: 4, volumeDb: -4,
                               clips: [clip("Drone", [note(0, droneEnd, droneBase, 90), note(0, droneEnd, droneBase + 12, 70)])],
                               devices: [drone], sends: sends(space: -14, hall: -18, tape: -40))

        // Pad: the chord loop, each chord for `breathsPerChord` breaths, voiced close to the one before.
        let segment = Int64(r.breathsPerChord) * breath
        var padNotes: [MIDINote] = []
        var previous: [Int] = []
        var t: Int64 = 0, index = 0
        let chordTones: (Int) -> [Int] = { d in
            var tones = [degree(d, base: 48 + root), degree(d + 2, base: 48 + root), degree(d + 4, base: 48 + root)]
            if r.addNinth! { tones.append(degree(d + 8, base: 48 + root)) }
            return tones
        }
        while t < bodyEnd {
            let d = r.progression![index % r.progression!.count]
            let voiced = voice(chordTones(d), near: previous, low: 50, high: 77)
            let length = min(segment, bodyEnd - t)
            for p in voiced { padNotes.append(note(t, length, p, 72 + rng.int(6))) }
            previous = voiced
            t += segment
            index += 1
        }
        let pad = slot("drone", [
            "shape": 0.42, "unison": 5, "detune": 11, "spread": 0.85, "sub": 0, "fifth": 0, "shimmer": 0.12, "noise": 0.04,
            "cutoff": 1_300, "resonance": 0.12, "keyTrack": 0.4, "attack": min(20_000, breathSec * 1000 * 0.8), "decay": 3_000,
            "sustain": 0.85, "release": min(30_000, breathSec * 1000 * 1.1), "motionRate": 0.05, "motionFilter": 0.3,
            "motionLevel": 0.15, "drift": 0.3, "velocity": 0.2, "volume": -8,
            // A band beside the low-pass, which a mod oscillator sweeps on its own.
            "filterType": 0, "filter2Type": 3, "filterRouting": 1, "filter2Offset": 19, "filterBalance": 0.3, "filter2Resonance": 0.35,
        ].merging(patch([:], rates: [0.034, 0.011, 0.17], shapes: ["Sine", "Drift", "Triangle"], spread: 0.7, [
            // The colour of each chord tone moves on its own: shape, detune and level, never the pitch.
            (1, "A", "Shape", 0.22), (1, "B", "Cutoff 2", 0.35),
            (2, "A", "Detune", 0.5), (2, "B", "M1 Rate", 0.5),
            (3, "A", "Level", -0.18), (3, "B", "M2 Depth", 0.4),
        ])) { $1 })
        // The development: the pad's filter opens and closes over minutes, never more than a little at a time.
        var cutoffPoints: [AutomationPoint] = []
        var level = 1.0
        var at: Int64 = 0
        let step = Int64(max(8, r.breathsPerChord * 2)) * breath
        while at <= total {
            cutoffPoints.append(AutomationPoint(tick: Tick(at), value: (1_300 * level).rounded(), curve: .easeInOut))
            level = min(1.6, max(0.65, level + (rng.double() - 0.5) * 0.5))
            at += step
        }
        var padTrack = Track(id: TrackID(uuid()), name: "Pad", kind: .midi, colorIndex: 6, volumeDb: -5,
                             clips: [clip("Chords", padNotes)], devices: [pad], sends: sends(space: -6, hall: -10, tape: -22))
        padTrack.automation = [AutomationLane(id: LaneID(uuid()), target: ParameterAddress(node: pad.id.rawValue, parameter: "cutoff"), points: cutoffPoints)]

        // Air: a high fifth and ninth that come and go in blocks: the second texture change.
        var airNotes: [MIDINote] = []
        if r.airBlock > 0 {
            let block = Int64(r.airBlock) * breath
            var b = Int64(r.introBreaths) * breath + block
            var on = true
            while b + block <= bodyEnd {
                if on {
                    airNotes.append(note(b, block, degree(5, base: 72 + root), 64))
                    airNotes.append(note(b, block, degree(9, base: 72 + root), 56))
                }
                // Mostly every other block, sometimes two in a row: the seed decides.
                on = on ? rng.int(4) == 0 : rng.int(3) != 0
                b += block
            }
        }
        let air = slot("drone", [
            "shape": 0, "unison": 3, "detune": 7, "spread": 1, "sub": 0, "fifth": 0, "shimmer": 0.35, "noise": 0.06,
            "cutoff": 3_200, "resonance": 0.3, "keyTrack": 0, "attack": min(20_000, breathSec * 1000 * 2), "decay": 3_000,
            "sustain": 0.8, "release": min(30_000, breathSec * 1000 * 2), "motionRate": 0.04, "motionFilter": 0.2,
            "motionLevel": 0.3, "drift": 0.25, "velocity": 0, "volume": -10,
            // A vowel filter: the cutoff route glides it between the vowels.
            "filterType": 5,
        ].merging(patch([:], rates: [0.027, 0.015, 0.09], shapes: ["Triangle", "Drift", "Sine"], spread: 1, [
            // The high layer drifts across the picture and in and out of the breath noise.
            (1, "A", "Pan", 0.6), (1, "B", "Breath", 0.25),
            (2, "A", "Level", 0.3), (2, "B", "Octave", 0.3),
            (3, "A", "Cutoff", 0.15), (3, "B", "M1 Rate", 0.4),
        ])) { $1 })
        let airTrack = Track(id: TrackID(uuid()), name: "Air", kind: .midi, colorIndex: 7, volumeDb: -11,
                             clips: [clip("Air", airNotes)], devices: [air], sends: sends(space: -2, hall: -6, tape: -12))

        // Sign: the breath. One soft strike on the first beat of the inhale, every one or two breaths, always the
        // same pitch and nearly the same strength.
        let type = signs.firstIndex(of: r.sign!)!
        // Above the pad (its notes reach F5), or the pad hides it: a bowl, chime or tine in octave 5, a gong in 4.
        let octave = r.signOctave ?? [5, 4, 5, 5][type]
        let signPitch = 12 * (octave + 1) + root
        var signNotes: [MIDINote] = []
        var b = 0
        var exhaleRng = SeededRandom(r.seed ^ 0x6578_6861_6C65)
        let half = Int64(r.beatsPerBreath / 2) * Tick.perQuarter
        while b < r.breaths - 1 {
            signNotes.append(note(Int64(b) * breath, Tick.perQuarter, signPitch, 84 + rng.int(5)))
            // The exhale: a fourth lower and softer, on the first beat of the second bar.
            if r.exhale, r.beatsPerBreath % 2 == 0 {
                signNotes.append(note(Int64(b) * breath + half, Tick.perQuarter, signPitch - 5, 72 + exhaleRng.int(5)))
            }
            b += r.signEvery
        }
        let ring = min(30, max(3, breathSec * Double(r.signEvery) * 1.3))
        let bell = slot("bell", [
            "type": Double(type), "tone": [0.45, 0.35, 0.4, 0.3][type], "decay": ring, "damping": 0.55,
            "strike": [0.4, 0.35, 0.4, 0.3][type], "beat": [0.45, 0.3, 0.15, 0.05][type], "velocity": 0.4, "spread": 0.35, "volume": -6,
        ])
        // The bright signs sound louder at the same level: the chime 6 dB and the tine 4 dB under the bowl and the gong.
        let brightTrim = [0.0, 0.0, -6.0, -4.0][type]
        let signTrack = Track(id: TrackID(uuid()), name: "Breath", kind: .midi, colorIndex: 2, volumeDb: -4 + brightTrim + r.signLevel,
                              clips: [clip("Sign", signNotes)], devices: [bell], sends: sends(space: -11, hall: -16, tape: -12))

        // The fade-in: the tracks rise over the intro (the sign is there from the first breath, as the clock).
        let intro = Int64(r.introBreaths) * breath
        func fadeIn(_ track: inout Track) {
            guard intro > 0 else { return }
            let lane = AutomationLane(id: LaneID(uuid()), target: ParameterAddress(node: track.id.rawValue, parameter: "volume"),
                                      points: [AutomationPoint(tick: 0, value: -40, curve: .easeOut), AutomationPoint(tick: Tick(intro), value: track.volumeDb)])
            track.automation.append(lane)
        }
        // Flute: now and then a phrase of two or three long notes from the chord of the moment, high, on the exhale.
        // A built-in Drone with breath noise and a slow attack; a flute preset of a plugin synth fits the same notes.
        var fluteTracks: [Track] = []
        if r.flute > 0 {
            var fluteRng = SeededRandom(r.seed ^ 0x666C_7574_65)
            var fluteNotes: [MIDINote] = []
            var fb = r.introBreaths + max(2, r.flute / 2)
            while fb + 5 < r.breaths - r.outroBreaths {
                let d = r.progression![(fb / r.breathsPerChord) % r.progression!.count]
                let tones = [d, d + 2, d + 4, d + 1].map { t -> Int in
                    var p = degree(t, base: 60 + root)
                    while p < 72 { p += 12 }
                    while p > 86 { p -= 12 }
                    return p
                }.sorted()
                var i = fluteRng.int(tones.count)
                var at = Int64(fb) * breath + half
                let count = 2 + fluteRng.int(2)
                for n in 0..<count {
                    let beats = n == count - 1 ? 6 + fluteRng.int(4) : 3 + fluteRng.int(3)
                    let length = Int64(beats) * Tick.perQuarter
                    fluteNotes.append(note(at, length - 120, tones[i], 64 + fluteRng.int(10)))
                    at += length
                    // The next note is a neighbour in the chord, so the line moves by small steps.
                    i = max(0, min(tones.count - 1, i + (fluteRng.int(2) == 0 ? -1 : 1)))
                }
                fb += r.flute + fluteRng.int(r.flute / 2 + 1) - r.flute / 4
            }
            let flute = slot("drone", [
                "shape": 0, "unison": 1, "detune": 3, "spread": 0.3, "sub": 0, "fifth": 0, "octave": 0, "shimmer": 0,
                "noise": 0.18, "cutoff": 2_600, "resonance": 0.2, "keyTrack": 0.5, "attack": 450, "decay": 1_500,
                "sustain": 0.85, "release": 1_800, "drift": 0.15, "velocity": 0.5, "volume": -8,
            ], name: "Flute")
            var fluteTrack = Track(id: TrackID(roomIDs.uuid()), name: "Flute", kind: .midi, colorIndex: 4, volumeDb: -12,
                                   clips: [clip("Flute", fluteNotes)], devices: [flute], sends: sends(space: -6, hall: -8, tape: -6))
            fluteTrack.devices = fluteTrack.devices.map { var dv = $0; dv.id = DeviceID(roomIDs.uuid()); return dv }
            fluteTracks = [fluteTrack]
        }

        var droneT = droneTrack, airT = airTrack
        fadeIn(&droneT); fadeIn(&padTrack); fadeIn(&airT)
        project.tracks = [droneT, padTrack, airT] + fluteTracks + [signTrack, space] + roomTracks

        // The master: a low cut, a little less of the bright band the ear watches, and a limiter last, ready for
        // the final loudness at export.
        project.master.devices = [
            slot("filter", ["type": 1, "cutoff": 32, "resonance": 0.707]),
            slot("eq3", ["low": 0, "mid": -1.5, "midFreq": 3_200, "high": -1]),
            slot("limiter", ["gain": 0, "ceiling": -1, "release": 250]),
        ]
        project.markers = []
        return project
    }

    /// The chord tones moved by octaves into `low...high`, as close as the notes allow to `previous`.
    static func voice(_ tones: [Int], near previous: [Int], low: Int, high: Int) -> [Int] {
        let centre = previous.isEmpty ? Double(low + high) / 2 - 3 : Double(previous.reduce(0, +)) / Double(previous.count)
        var out: [Int] = []
        for p in tones {
            var best = p, bestDistance = Double.infinity
            for o in -3...3 {
                let q = p + 12 * o
                guard q >= low, q <= high else { continue }
                let target = previous.min { abs($0 - q) < abs($1 - q) }.map(Double.init) ?? centre
                let distance = abs(Double(q) - target) + abs(Double(q) - centre) * 0.3
                if distance < bestDistance, !out.contains(q) { best = q; bestDistance = distance }
            }
            out.append(best)
        }
        return out.sorted()
    }
}

/// SplitMix64: the same seed gives the same numbers on every machine.
public struct SeededRandom: Sendable {
    private var state: UInt64
    public init(_ seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    public mutating func int(_ upper: Int) -> Int { Int(next() % UInt64(max(1, upper))) }
    public mutating func double() -> Double { Double(next() >> 11) / Double(1 << 53) }
    public mutating func uuid() -> UUID {
        let a = next(), b = next()
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 { bytes[i] = UInt8(truncatingIfNeeded: a >> (8 * UInt64(i))); bytes[8 + i] = UInt8(truncatingIfNeeded: b >> (8 * UInt64(i))) }
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
