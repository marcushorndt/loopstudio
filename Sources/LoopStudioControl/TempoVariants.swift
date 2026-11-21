import AVFoundation
import CryptoKit
import Foundation
import LoopStudioCore
import LoopStudioEngine
import LoopStudioProject

/// One piece rendered at several tempi: one MP3 (or WAV) per tempo, normalized to a target loudness, and a
/// manifest beside them. Every version has the same beats; only the tempo map changes (MIDI and synths
/// follow it, so no time-stretch). The MCP tool `render_variants` and the CLI `render-variants` both call this.
public enum TempoVariants {
    /// Where the renders go when no folder is given: `renders` beside the project, so a piece keeps its project
    /// and its files in one folder.
    public static func defaultFolder(for package: URL) -> URL {
        package.standardizedFileURL.deletingLastPathComponent().appendingPathComponent("renders")
    }

    public static let defaultTempi: [Double] = [40, 45, 50, 55]
    /// The composer's recipe in the project folder. Its `tempi` array is the default list of tempi; the
    /// whole object goes into the manifest as `recipe`.
    public static let recipeFile = "meditation.json"
    public static let schemaVersion = 1

    public struct Options: Sendable {
        /// Absolute output folder. Made when it is missing.
        public var folder: URL
        /// Base file name. Nil: the project name. Always made safe (lowercase letters, digits, underscore).
        public var name: String?
        /// Nil: the `tempi` of meditation.json, else `defaultTempi`.
        public var tempi: [Double]?
        public var tailSeconds: Double = 0
        public var normalize = true
        public var mastering = Mastering.Settings()
        /// False writes only WAV files (no lame needed).
        public var mp3 = true
        /// lame -V, 0 (best) to 9.
        public var mp3Quality = 1
        /// Also keep a 24-bit WAV per tempo.
        public var keepWAV = false
        public var overwrite = false
        public var artist: String?
        /// Render a file that loops seamlessly. Nil: the `loop` of meditation.json (false without one).
        public var loop: Bool?

        public init(folder: URL) { self.folder = folder }
    }

    /// Renders every tempo, writes the files and the manifest, and returns the manifest.
    /// `progress` gets one line per step, for a CLI.
    public static func run(project: Project, package: URL, options: Options,
                           progress: @Sendable (String) -> Void = { _ in }) async throws -> JSONValue {
        let recipe = try readRecipe(package)
        let tempi = try checkedTempi(options.tempi ?? recipeTempi(recipe) ?? defaultTempi)
        let tail = options.tailSeconds
        guard tail.isFinite, tail >= 0, tail <= 600 else { throw ToolFailure("tailSeconds must be between 0 and 600") }
        let m = options.mastering
        guard m.targetLUFS.isFinite, (-40.0 ... -5).contains(m.targetLUFS) else { throw ToolFailure("targetLUFS must be between -40 and -5") }
        guard m.ceilingDb.isFinite, (-12.0 ... 0).contains(m.ceilingDb) else { throw ToolFailure("ceilingDb must be between -12 and 0") }
        guard (0...9).contains(options.mp3Quality) else { throw ToolFailure("mp3Quality must be 0 to 9 (lame -V)") }
        guard options.folder.path.hasPrefix("/") else { throw ToolFailure("folder must be an absolute path") }

        let name = safeName(options.name ?? project.name)
        var lame: URL?
        if options.mp3 {
            guard let found = MP3Encoder.locate() else { throw ToolFailure(MP3Encoder.missingMessage) }
            lame = found
        }

        // Check every target before the first render: nothing is half written over.
        let folder = options.folder.standardizedFileURL
        let manifestURL = folder.appendingPathComponent("\(name).manifest.json")
        var targets = [manifestURL]
        for bpm in tempi {
            let base = fileBase(name, bpm)
            if options.mp3 { targets.append(folder.appendingPathComponent(base + ".mp3")) }
            if !options.mp3 || options.keepWAV { targets.append(folder.appendingPathComponent(base + ".wav")) }
        }
        if !options.overwrite, let existing = targets.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            throw ToolFailure("\(existing.lastPathComponent) exists in \(folder.path); pass overwrite: true to replace it")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("loopstudio-variants-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let loaded = AudioBank.load(project: project) { AssetStore.fileURL(for: $0, in: package) }
        var warnings: [String] = []
        for (id, reason) in loaded.failed.sorted(by: { $0.key.description < $1.key.description }) { warnings.append("asset \(id): \(reason)") }
        let title = recipe?["title"]?.stringValue ?? project.name
        let artist = options.artist ?? recipe?["artist"]?.stringValue
        var files: [JSONValue] = []
        var beats: Double?
        let loop = options.loop ?? recipe?["loop"]?.boolValue ?? false
        // A looping piece crosses from the sound after its end into its start over this many seconds.
        let loopFade = tail > 0 ? tail : 12

        for bpm in tempi {
            let label = bpmText(bpm)
            progress("\(label) BPM: rendering")
            var variant = project
            var cycleTicks: Int64 = 0
            if loop {
                if let breaths = recipe?["breaths"]?.intValue, let perBreath = recipe?["beatsPerBreath"]?.intValue, breaths > 0, perBreath > 0 {
                    cycleTicks = Int64(breaths * perBreath) * Tick.perQuarter
                } else {
                    cycleTicks = project.tracks.flatMap(\.clips).map { $0.start.rawValue + $0.length.rawValue }.max() ?? 0
                }
                guard cycleTicks > 0 else { throw ToolFailure("nothing to loop: the project has no clips") }
                // Three cycles in a row: the middle one has the first cycle's tails before it and the third after it.
                variant = SeamlessLoop.repeated(project, every: cycleTicks, times: 3)
            }
            variant.tempoMap = TempoMap(bpm: bpm)
            let prepared = await OfflineRender.prepare(variant, bank: loaded.bank)
            let tailFrames = Int64((tail * variant.sampleRate).rounded())
            // A composed piece is its breaths long, also when its last note ends sooner: every tempo then has
            // exactly the same beats.
            var end = prepared.endFrame
            if let breaths = recipe?["breaths"]?.intValue, let perBreath = recipe?["beatsPerBreath"]?.intValue, breaths > 0, perBreath > 0 {
                end = variant.tempoMap.frame(at: Tick(Int64(breaths * perBreath) * Tick.perQuarter), sampleRate: variant.sampleRate).rawValue
            }
            var pieceEnd = end
            var audio: RenderedAudio
            if loop {
                let rate = variant.sampleRate
                let cycleStart = Int(variant.tempoMap.frame(at: Tick(cycleTicks), sampleRate: rate).rawValue)
                let cycleEnd = Int(variant.tempoMap.frame(at: Tick(2 * cycleTicks), sampleRate: rate).rawValue)
                let fadeFrames = min(Int((loopFade * rate).rounded()), (cycleEnd - cycleStart) / 4)
                let whole = withExtendedLifetime(prepared.host) {
                    Bounce.render(prepared.plan, startFrame: 0, endFrame: Int64(cycleEnd + fadeFrames))
                }
                guard whole.frames >= cycleEnd + fadeFrames else { throw ToolFailure("the loop render came out short") }
                let cycle = cycleEnd - cycleStart
                audio = RenderedAudio(left: SeamlessLoop.fold(Array(whole.left[cycleStart..<(cycleEnd + fadeFrames)]), cycle: cycle, fade: fadeFrames),
                                      right: SeamlessLoop.fold(Array(whole.right[cycleStart..<(cycleEnd + fadeFrames)]), cycle: cycle, fade: fadeFrames),
                                      sampleRate: rate)
                pieceEnd = Int64(cycleStart)
            } else {
                let renderEnd = pieceEnd + tailFrames
                audio = withExtendedLifetime(prepared.host) {
                    Bounce.render(prepared.plan, startFrame: 0, endFrame: renderEnd)
                }
            }
            guard audio.frames > 0 else { throw ToolFailure("nothing to render: the project has no clips on audible tracks") }
            for w in prepared.plan.warnings + prepared.warnings where !warnings.contains(w) { warnings.append(w) }

            // The length in beats of the arrangement (without the tail). The same for every tempo when all
            // clips follow the tempo; an audio clip without warp does not.
            let length = variant.tempoMap.tickAt(seconds: Double(pieceEnd) / variant.sampleRate) / Double(Tick.perQuarter)
            if let beats, abs(beats - length) > 0.01 {
                warnings.append("\(label) BPM is \(round3(length)) beats long, not \(round3(beats)): a clip does not follow the tempo")
            }
            if beats == nil { beats = length }

            let report: Mastering.Report
            if options.normalize {
                progress("\(label) BPM: normalizing")
                report = Mastering.normalize(&audio, settings: m)
            } else {
                let before = Loudness.measure(audio)
                report = Mastering.Report(lufsBefore: before.integrated, truePeakBeforeDb: before.truePeakDb, gainDb: 0,
                                          limiterMaxReductionDb: 0, lufsAfter: before.integrated, lraAfter: before.range,
                                          truePeakAfterDb: before.truePeakDb)
            }

            let base = fileBase(name, bpm)
            let wavURL = (options.mp3 && !options.keepWAV) ? scratch.appendingPathComponent(base + ".wav") : folder.appendingPathComponent(base + ".wav")
            try? FileManager.default.removeItem(at: wavURL)
            try Bounce.writeWAV(audio, to: wavURL)
            let frames = audio.frames, rate = audio.sampleRate
            audio = RenderedAudio(left: [], right: [], sampleRate: rate)  // free the buffer before the encode

            var primary = wavURL
            if options.mp3, let lame {
                progress("\(label) BPM: encoding MP3")
                let mp3URL = folder.appendingPathComponent(base + ".mp3")
                try? FileManager.default.removeItem(at: mp3URL)
                let tags = MP3Encoder.Tags(title: "\(title) (\(label) BPM)", artist: artist,
                                           comment: "\(label) BPM, \(round1(report.lufsAfter)) LUFS, made with LoopStudio")
                do { try MP3Encoder.encode(wav: wavURL, to: mp3URL, quality: options.mp3Quality, tags: tags, lame: lame) }
                catch let f as MP3Encoder.Failure { throw ToolFailure(f.message) }
                primary = mp3URL
            }

            // Measure what was written: the decoded file, not the buffer.
            progress("\(label) BPM: measuring \(primary.lastPathComponent)")
            let written = try measureFile(primary)
            var entry: [String: JSONValue] = [
                "file": .string(primary.lastPathComponent),
                "format": .string(primary.pathExtension),
                "bpm": .number(bpm),
                "seconds": .number(round3(Double(frames) / rate)),
                "frames": .number(Double(frames)),
                "lufs": .number(round2(written.integrated)),
                "lra": .number(round2(written.range)),
                "truePeakDb": .number(round2(written.truePeakDb)),
                "gainDb": .number(round2(report.gainDb)),
                "limiterMaxReductionDb": .number(round2(report.limiterMaxReductionDb)),
                "renderedLufs": .number(round2(report.lufsBefore)),
                "renderedTruePeakDb": .number(round2(report.truePeakBeforeDb)),
                "bytes": .number(Double(try fileSize(primary))),
                "sha256": .string(try sha256(primary)),
            ]
            if options.mp3 && options.keepWAV {
                entry["wav"] = .object(["file": .string(wavURL.lastPathComponent), "bytes": .number(Double(try fileSize(wavURL))),
                                        "sha256": .string(try sha256(wavURL))])
            }
            files.append(.object(entry))
            progress("\(label) BPM: \(primary.lastPathComponent), \(round1(written.integrated)) LUFS, \(round1(written.truePeakDb)) dBTP")
        }

        var mastering: [String: JSONValue] = [
            "normalize": .bool(options.normalize),
            "targetLUFS": .number(m.targetLUFS),
            "ceilingDb": .number(m.ceilingDb),
            "tailSeconds": .number(loop ? 0 : tail),
            "loop": .bool(loop),
            "loopCrossfadeSeconds": .number(loop ? loopFade : 0),
            "format": .string(options.mp3 ? "mp3" : "wav"),
        ]
        if options.mp3, let lame {
            mastering["mp3Quality"] = .number(Double(options.mp3Quality))
            mastering["encoder"] = .string(MP3Encoder.version(lame) ?? "lame")
        }
        var manifest: [String: JSONValue] = [
            "schemaVersion": .number(Double(schemaVersion)),
            "name": .string(name),
            "created": .string(ISO8601DateFormatter().string(from: Date())),
            "projectName": .string(project.name),
            "sampleRate": .number(project.sampleRate),
            "beats": .number(round3(beats ?? 0)),
            "tempi": .array(tempi.map { .number($0) }),
            "mastering": .object(mastering),
            "files": .array(files),
            "warnings": .array(warnings.map { .string($0) }),
        ]
        if let recipe { manifest["recipe"] = recipe }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(JSONValue.object(manifest)).write(to: manifestURL, options: .atomic)
        manifest["folder"] = .string(folder.path)
        manifest["manifest"] = .string(manifestURL.path)
        return .object(manifest)
    }

    /// Reads a project folder for an export without opening it for edits: the saved project plus the
    /// unsaved commands in its journal, like `project_open`, but nothing is written.
    public static func loadProject(at url: URL) throws -> Project {
        try ProjectSession.checkPath(url)
        let loaded: LoadedProject
        do { loaded = try ProjectPackage.read(from: url) } catch { throw ToolFailure("cannot open project: \(error)") }
        let contents = try Journal.read(url: url.appendingPathComponent("journal.jsonl"))
        guard !contents.commands.isEmpty else { return loaded.project }
        return Journal.replay(contents.commands, onto: loaded.project).project
    }

    // MARK: Names and values

    /// Lowercase ASCII letters, digits and underscores. Other characters become one underscore;
    /// accents are dropped first ("Morgen Ruhe" gives "morgen_ruhe", "Übung" gives "ubung").
    public static func safeName(_ text: String) -> String {
        let ascii = text.applyingTransform(StringTransform("Any-Latin; Latin-ASCII; Lower"), reverse: false) ?? text.lowercased()
        var out = ""
        for c in ascii.unicodeScalars {
            if ("a"..."z").contains(c) || ("0"..."9").contains(c) { out.unicodeScalars.append(c) }
            else if !out.hasSuffix("_") { out += "_" }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return trimmed.isEmpty ? "piece" : String(trimmed.prefix(80))
    }

    /// "40" for a whole tempo, "42.5" otherwise (at most three decimals).
    public static func bpmText(_ bpm: Double) -> String {
        if bpm == bpm.rounded() { return String(Int(bpm)) }
        var s = String(format: "%.3f", bpm)
        while s.hasSuffix("0") { s.removeLast() }
        return s
    }

    /// `<name>-<bpm>_bpm`: the yogasphere app reads the tempo from the `<bpm>_bpm` suffix.
    public static func fileBase(_ name: String, _ bpm: Double) -> String { "\(name)-\(bpmText(bpm))_bpm" }

    static func checkedTempi(_ tempi: [Double]) throws -> [Double] {
        guard !tempi.isEmpty else { throw ToolFailure("tempi is empty") }
        guard tempi.count <= 32 else { throw ToolFailure("at most 32 tempi") }
        for t in tempi where !(t.isFinite && TempoMap.bpmRange.contains(t)) {
            throw ToolFailure("tempo \(t) is outside 20 to 999 BPM")
        }
        let labels = tempi.map(bpmText)
        guard Set(labels).count == labels.count else { throw ToolFailure("tempi has a tempo twice: \(labels.joined(separator: ", "))") }
        return tempi
    }

    /// The recipe object, or nil when the project has no meditation.json.
    public static func readRecipe(_ package: URL) throws -> JSONValue? {
        let url = package.appendingPathComponent(recipeFile)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let value: JSONValue
        do { value = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url)) }
        catch { throw ToolFailure("\(recipeFile) is not valid JSON: \(error.localizedDescription)") }
        guard case .object = value else { throw ToolFailure("\(recipeFile) must hold a JSON object") }
        return value
    }

    static func recipeTempi(_ recipe: JSONValue?) -> [Double]? {
        guard let list = recipe?["tempi"]?.arrayValue else { return nil }
        let values = list.compactMap(\.doubleValue)
        return values.isEmpty ? nil : values
    }

    // MARK: Files

    /// Loudness, range and true peak of an audio file as it decodes (MP3 or WAV).
    public static func measureFile(_ url: URL) throws -> Loudness.Measurement {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            return Loudness.Measurement(integrated: Loudness.silence, range: 0, truePeakDb: Loudness.silence, samplePeakDb: Loudness.silence)
        }
        try file.read(into: buffer)
        let n = Int(buffer.frameLength)
        guard let data = buffer.floatChannelData else { throw ToolFailure("cannot decode \(url.lastPathComponent)") }
        let left = Array(UnsafeBufferPointer(start: data[0], count: n))
        let right = format.channelCount > 1 ? Array(UnsafeBufferPointer(start: data[1], count: n)) : nil
        return Loudness.measure(left: left, right: right, sampleRate: format.sampleRate)
    }

    static func fileSize(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
    }

    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func round1(_ x: Double) -> Double { (x * 10).rounded() / 10 }
    static func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }
    static func round3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
}
