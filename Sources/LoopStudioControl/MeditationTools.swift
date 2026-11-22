import Foundation
import LoopStudioCore
import LoopStudioProject

/// Writes a composed meditation piece: the project package and its recipe (`meditation.json`) beside it.
public enum MeditationWriter {
    public static let recipeFile = "meditation.json"

    /// Today as a seed (20261122), so one piece a day needs no seed of its own.
    public static func todaySeed(_ date: Date = Date()) -> UInt64 {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return UInt64(c.year! * 10_000 + c.month! * 100 + c.day!)
    }

    /// A recipe from JSON fields (every field but the name may be left out; the seed defaults to today).
    public static func recipe(from json: [String: Any]) throws -> MeditationRecipe {
        var fields = json
        if fields["seed"] == nil { fields["seed"] = todaySeed() }
        if fields["name"] == nil { fields["name"] = "meditation-\(fields["seed"]!)" }
        let data = try JSONSerialization.data(withJSONObject: fields)
        do { return try JSONDecoder().decode(MeditationRecipe.self, from: data) }
        catch { throw ToolFailure("the recipe does not read: \(error)") }
    }

    /// Where the project goes. A path that ends in .loopstudio is the project itself. Any other path is a folder of
    /// pieces: the project goes to `<folder>/<name>/<name>.loopstudio`, one folder per piece, so its renders can stay
    /// beside it.
    public static func target(for url: URL, name: String) -> URL {
        if url.pathExtension == "loopstudio" { return url.standardizedFileURL }
        return url.appendingPathComponent(name, isDirectory: true).appendingPathComponent(name + ".loopstudio").standardizedFileURL
    }

    /// Composes the recipe and writes the project to `url`. A folder there is replaced only with `overwrite`, and only
    /// when it is a composed piece (it holds a recipe).
    @discardableResult
    public static func write(_ recipe: MeditationRecipe, to url: URL, overwrite: Bool) throws -> (recipe: MeditationRecipe, project: Project) {
        guard url.pathExtension == "loopstudio" else { throw ToolFailure("the path must end in .loopstudio") }
        let resolved: MeditationRecipe, project: Project
        do {
            resolved = try Meditation.resolve(recipe)
            project = try Meditation.compose(resolved)
        } catch let failure as Meditation.Failure { throw ToolFailure(failure.description) }
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            guard overwrite else { throw ToolFailure("\(url.path) exists; pass overwrite to replace it") }
            guard fm.fileExists(atPath: url.appendingPathComponent(recipeFile).path) else {
                throw ToolFailure("\(url.path) is not a composed piece (it has no \(recipeFile)); it stays as it is")
            }
            try fm.removeItem(at: url)
        }
        try ProjectPackage.write(project, to: url)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(resolved).write(to: url.appendingPathComponent(recipeFile), options: .atomic)
        return (resolved, project)
    }

    /// What a person reads about the piece: the choices and the length per tempo.
    public static func summary(_ r: MeditationRecipe, path: URL) -> JSONValue {
        let chords = (r.progression ?? []).map { Meditation.chordName(r, degree: $0) }
        var lengths: [String: JSONValue] = [:]
        for bpm in r.tempi {
            let seconds = Meditation.breathSeconds(r, bpm: bpm) * Double(r.breaths)
            lengths[bpm == bpm.rounded() ? "\(Int(bpm))" : "\(bpm)"] = .number((seconds / 60 * 10).rounded() / 10)
        }
        var tracks = ["Drone", "Pad", "Air"]
        if r.flute > 0 { tracks.append("Flute") }
        if r.piano > 0 { tracks.append("Piano") }
        tracks += ["Breath", "Space"]
        if r.space > 0 { tracks += ["Hall", "Tape"] }
        let development = (r.development ?? []).map { Meditation.chordName(r, degree: $0) }
        var out: [String: JSONValue] = [
            "path": .string(path.path),
            "name": .string(r.name),
            "seed": .number(Double(r.seed)),
            "key": .string(r.key ?? ""),
            "mode": .string(r.mode ?? ""),
            "progression": .array((r.progression ?? []).map { .number(Double($0)) }),
            "chords": .array(chords.map { .string($0) }),
            "breathsPerChord": .number(Double(r.breathsPerChord ?? 0)),
            "sign": .string(r.sign ?? ""),
            "signEvery": .number(Double(r.signEvery)),
            "signLevel": .number(r.signLevel),
            "motion": .number(r.motion),
            "exhale": .bool(r.exhale),
            "space": .number(r.space),
            "flute": .number(Double(r.flute)),
            "piano": .number(Double(r.piano)),
            "beatsPerBreath": .number(Double(r.beatsPerBreath)),
            "breaths": .number(Double(r.breaths)),
            "tempi": .array(r.tempi.map { .number($0) }),
            "minutesPerTempo": .object(lengths),
            "tracks": .array(tracks.map { .string($0) }),
        ]
        out["form"] = .string(r.form ?? "")
        out["loop"] = .bool(r.loop)
        out["development"] = .array((r.development ?? []).map { .number(Double($0)) })
        out["developmentChords"] = .array(development.map { .string($0) })
        return .object(out)
    }
}

public extension StandardTools {
    static let meditationToolsNote = """
    Meditation music: compose_meditation writes a complete breath-paced piece (drone, chord pad, high layer, a bell \
    on the inhale, reverb, a mastering chain) from a short recipe, and opens it. Load the skill loopstudio-meditation first.
    """

    static func meditationTools(session: any EditSession) -> [Tool] {
        func int(_ d: String) -> JSONValue { Schema.integer(d) }
        return [
            Tool(
                name: "compose_meditation", title: "Compose a meditation piece",
                description: """
                Writes a new project with a meditation piece for breath practice and opens it. One breath is two bars \
                (beatsPerBreath beats, half in, half out: two 3/4 bars at 6 beats); a bell sign sounds on the first beat of the \
                inhale every signEvery breaths, and with exhale a lower one on the exhale. \
                A drone holds the root; a pad loops 2 to 4 chords; a high layer comes and goes; the pad filter moves slowly. \
                The recipe goes into <project>/meditation.json, and fields left out come from the seed (default: today as \
                yyyymmdd), so the same recipe makes the same piece. render_variants renders it in every tempo of `tempi`.
                """,
                inputSchema: Schema.object([
                    "path": Schema.string("Absolute path: the new project (ends in .loopstudio), or a folder of pieces; then the project goes to <folder>/<name>/<name>.loopstudio, and render_variants puts its renders beside it."),
                    "name": Schema.string("The piece's name. Default: meditation-<seed>."),
                    "seed": int("Seed for every open choice. Default: today as yyyymmdd."),
                    "tempi": .object(["type": .string("array"), "items": .object(["type": .string("number")]),
                                      "description": .string("Delivery tempi in BPM. Default [40, 45, 50, 55]. The project opens at the first.")]),
                    "beatsPerBreath": int("Beats per breath cycle. Default 6 (3 in, 3 out)."),
                    "breaths": int("Length in breath cycles. Default 72 (about 8 to 11 minutes at 55 to 40 BPM)."),
                    "key": Schema.string("Root note name: C, D, Eb, F#... Default: from the seed."),
                    "mode": Schema.string("ionian, dorian, lydian, mixolydian or aeolian. Default: from the seed."),
                    "progression": .object(["type": .string("array"), "items": .object(["type": .string("integer")]),
                                            "description": .string("Chord loop as scale degrees 1-7, 2 to 4 chords. Default: a calm loop from the seed.")]),
                    "chords": int("How many chords the seed picks when progression is left out: 2 to 4. Default 2."),
                    "breathsPerChord": int("Breaths per chord. Default: from the seed (3, 4 or 6)."),
                    "loop": .object(["type": .string("boolean"), "description": .string("The piece ends as it starts, with no fades, so a player can loop it seamlessly; render_variants folds the end into the start. Default true. False: a fade-in and a fade-out.")]),
                    "form": .object(["type": .string("string"), "enum": .array(Meditation.forms.map { .string($0) }), "description": .string("The shape of the development, from home and back home: arch (one rise), wave (two swells), drift (thins out to drone and bell, then blooms), rise (a long climb, a quicker return). Default: from the seed.")]),
                    "development": .object(["type": .string("array"), "items": .object(["type": .string("integer")]), "description": .string("The second chord loop, which sounds in the development, as 2 to 4 scale degrees. Default: from the seed.")]),
                    "addNinth": .object(["type": .string("boolean"), "description": .string("Add the ninth to each chord. Default: from the seed.")]),
                    "sign": Schema.string("The breath sign: bowl, gong, chime or tine. Default: from the seed."),
                    "signEvery": int("A sign every 1 or 2 breaths. Default 1."),
                    "signOctave": int("MIDI octave of the sign note (4 holds middle C). Default: from the sign."),
                    "signLevel": Schema.number("The sign louder (+) or softer (-) in dB, -24 to 12. Default 0."),
                    "motion": Schema.number("How much the Drone's mod oscillators move the drone, pad and high layer: 0 none, 1 the most. Default 0.6."),
                    "exhale": .object(["type": .string("boolean"), "description": .string("A second, lower and softer sign on the exhale (a fourth under the inhale note). Default false: one sign per breath, on the inhale.")]),
                    "space": Schema.number("How big the room is, 0 to 1: 0 only the Space reverb; more sends the layers to a long Hall reverb and a Tape echo bus with its own reverb. Default 0.7."),
                    "flute": int("Breaths between flute phrases (two or three long notes from the chord, on the exhale), 4 to 64; 0 leaves the flute out. Default 0."),
                    "piano": int("Breaths between piano phrases (a slow broken chord of the chord of the moment, high and soft, into the hall; 2 notes where the form is low, up to 5 where it is high), 2 to 64; 0 leaves the piano out. The built-in part plays a tine bell; load a sampled piano plugin on the Piano track for a real piano. Default 0."),
                    "introBreaths": int("Breaths of fade-in. Default 4."),
                    "outroBreaths": int("Breaths of fade-out. Default 6."),
                    "airBlock": int("The high layer comes and goes in blocks of this many breaths; 0 leaves it out. Default 16."),
                    "overwrite": .object(["type": .string("boolean"), "description": .string("Replace an earlier composed piece at path. Default false.")]),
                    "open": .object(["type": .string("boolean"), "description": .string("Open the new project (in live mode: in the app). Default true.")]),
                ], required: ["path"]),
                annotations: ToolAnnotations(destructive: true)
            ) { args in
                let given = try fileURL(try args.string("path"))
                guard case .object(let object) = args.raw else { throw ToolFailure("arguments must be an object") }
                var fields: [String: Any] = [:]
                for (k, v) in object where !["path", "overwrite", "open"].contains(k) {
                    if let any = v.foundationValue { fields[k] = any }
                }
                let recipe = try MeditationWriter.recipe(from: fields)
                let url = MeditationWriter.target(for: given, name: recipe.name)
                let written = try MeditationWriter.write(recipe, to: url, overwrite: args.raw["overwrite"]?.boolValue == true)
                if args.raw["open"]?.boolValue != false { try await session.open(at: url) }
                return MeditationWriter.summary(written.recipe, path: url)
            },
        ]
    }
}

extension JSONValue {
    /// The value as Foundation types, for JSONSerialization.
    var foundationValue: Any? {
        switch self {
        case .null: return nil
        case .bool(let b): return b
        case .number(let n): return n == n.rounded() && abs(n) < 9e15 ? Int64(n) as Any : n
        case .string(let s): return s
        case .array(let a): return a.map { $0.foundationValue ?? NSNull() }
        case .object(let o): return o.compactMapValues { $0.foundationValue }
        }
    }
}

public extension JSONValue {
    /// The value as indented JSON with sorted keys, for a person to read.
    var prettyString: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
