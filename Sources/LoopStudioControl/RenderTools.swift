import Foundation
import LoopStudioCore
import LoopStudioEngine

/// Export tools beyond `render_bounce`: the tempo variants of a piece (`TempoVariants`).
public extension StandardTools {
    static func renderTools(session: any EditSession) -> [Tool] {
        func bool(_ description: String) -> JSONValue { .object(["type": .string("boolean"), "description": .string(description)]) }
        return [Tool(
            name: "render_variants", title: "Render tempo variants",
            description: """
            Render the open project at several tempi: one MP3 per tempo, named <name>-<bpm>_bpm.mp3, and <name>.manifest.json \
            in the folder. Each version is a copy of the project with one constant tempo (the open project does not change), \
            so every version has the same beats; MIDI and synths follow the tempo, audio clips need warp. Each file is normalized \
            to targetLUFS (one static gain) with a true-peak limiter at ceilingDb, then encoded with lame VBR (-V mp3Quality). \
            The values come from the written files: lufs, lra, truePeakDb, plus gainDb and limiterMaxReductionDb. \
            Default tempi: the "tempi" array of meditation.json in the project folder, else 40, 45, 50, 55. \
            MP3 needs the lame encoder (brew install lame); mp3: false writes 24-bit WAV files only. A long piece takes minutes.
            """,
            inputSchema: Schema.object([
                "folder": Schema.string("Absolute output folder, made when it is missing. Default: a folder renders beside the project."),
                "name": Schema.string("Base file name. Default: the project name. Made safe: lowercase letters, digits, underscore."),
                "tempi": .object(["type": .string("array"), "items": .object(["type": .string("number")]),
                                  "description": .string("Tempi in BPM (20 to 999). Default: tempi from meditation.json, else [40, 45, 50, 55].")]),
                "tailSeconds": Schema.number("Seconds after the arrangement end (reverb tail), 0 to 600. Default 0. For a loop: the crossfade length (default 12)."),
                "loop": .object(["type": .string("boolean"), "description": .string("Write files that loop seamlessly: the piece plays three times, the middle cycle is kept, and the sound after its end crosses into its start. Default: the loop field of meditation.json, false without one.")]),
                "normalize": bool("Normalize loudness and limit the true peak. Default true. false keeps the rendered level."),
                "targetLUFS": Schema.number("Integrated loudness to reach, -40 to -5. Default -16."),
                "ceilingDb": Schema.number("True-peak ceiling in dBTP, -12 to 0. Default -1."),
                "mp3": bool("Write MP3 files. Default true. false writes WAV files only."),
                "mp3Quality": Schema.integer("lame VBR quality -V, 0 (best) to 9. Default 1 (about 200 kbps).", minimum: 0, maximum: 9),
                "wav": bool("Also keep a 24-bit WAV per tempo beside the MP3. Default false."),
                "artist": Schema.string("Artist for the ID3 tag. Default: \"artist\" from meditation.json, else none."),
                "overwrite": bool("Replace existing files. Default false: an existing file stops the export before it renders."),
            ], required: []),
            annotations: ToolAnnotations(destructive: true)
        ) { args in
            guard let package = await session.packageURL else { throw ToolFailure("no project is open") }
            // In the app: the plugin states as they are now, as render_bounce takes them.
            let project = try await session.projectForRender()
            let folder = try args.optionalString("folder").map { try fileURL($0) } ?? TempoVariants.defaultFolder(for: package)
            var options = TempoVariants.Options(folder: folder)
            options.name = args.optionalString("name")
            if let raw = args.raw["tempi"], raw != .null {
                guard let list = raw.arrayValue, list.allSatisfy({ $0.doubleValue != nil }) else {
                    throw ToolFailure("tempi must be an array of numbers")
                }
                options.tempi = list.compactMap(\.doubleValue)
            }
            options.tailSeconds = args.optionalDouble("tailSeconds") ?? 0
            options.loop = args.raw["loop"]?.boolValue
            options.normalize = args.raw["normalize"]?.boolValue ?? true
            options.mastering = Mastering.Settings(targetLUFS: args.optionalDouble("targetLUFS") ?? -16,
                                                   ceilingDb: args.optionalDouble("ceilingDb") ?? -1)
            options.mp3 = args.raw["mp3"]?.boolValue ?? true
            if let q = args.raw["mp3Quality"], q != .null {
                guard let v = q.intValue else { throw ToolFailure("mp3Quality must be an integer 0 to 9") }
                options.mp3Quality = v
            }
            options.keepWAV = args.raw["wav"]?.boolValue ?? false
            options.artist = args.optionalString("artist")
            options.overwrite = args.raw["overwrite"]?.boolValue ?? false
            return try await TempoVariants.run(project: project, package: package, options: options)
        }]
    }
}
