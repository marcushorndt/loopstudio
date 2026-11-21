import Foundation

/// MP3 files through the `lame` command-line encoder. macOS has no MP3 encoder of its own.
/// The encoder runs as a process with an argument list (no shell), on a 24-bit WAV file.
public enum MP3Encoder {
    public static let missingMessage = "MP3 needs the lame encoder: brew install lame"

    public struct Tags: Sendable, Hashable {
        public var title: String
        public var artist: String?
        public var comment: String?

        public init(title: String, artist: String? = nil, comment: String? = nil) {
            self.title = title
            self.artist = artist
            self.comment = comment
        }
    }

    public struct Failure: Error, CustomStringConvertible {
        public let message: String
        public var description: String { message }
    }

    /// The `lame` binary: first on PATH, then the Homebrew folders. Nil when there is none.
    public static func locate(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        var candidates = (environment["PATH"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)).appendingPathComponent("lame") }
        candidates += [URL(fileURLWithPath: "/opt/homebrew/bin/lame"), URL(fileURLWithPath: "/usr/local/bin/lame")]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// The first line of `lame --version`, for the manifest.
    public static func version(_ lame: URL) -> String? {
        guard let output = try? run(lame, ["--version"]) else { return nil }
        return output.split(separator: "\n").first.map(String.init)
    }

    /// The arguments for one encode, in order. VBR with quality `quality` (lame -V, 0 best to 9),
    /// an ID3v2 tag only, in UTF-16 so any title works. The sample rate stays as it is.
    public static func arguments(input: URL, output: URL, quality: Int, tags: Tags) -> [String] {
        var a = ["--silent", "-V", String(min(9, max(0, quality))), "--id3v2-only", "--id3v2-utf16", "--tt", tags.title]
        if let artist = tags.artist, !artist.isEmpty { a += ["--ta", artist] }
        if let comment = tags.comment, !comment.isEmpty { a += ["--tc", comment] }
        a += [input.path, output.path]
        return a
    }

    /// Encodes a WAV file to an MP3 file. Fails with `missingMessage` when lame is not installed.
    public static func encode(wav: URL, to mp3: URL, quality: Int = 1, tags: Tags, lame: URL? = nil) throws {
        guard let lame = lame ?? locate() else { throw Failure(message: missingMessage) }
        try run(lame, arguments(input: wav, output: mp3, quality: quality, tags: tags))
        guard FileManager.default.fileExists(atPath: mp3.path) else { throw Failure(message: "lame wrote no file at \(mp3.path)") }
    }

    /// Encodes a buffer: a temporary 24-bit WAV file, then lame. The temporary file is removed.
    public static func encode(_ audio: RenderedAudio, to mp3: URL, quality: Int = 1, tags: Tags, lame: URL? = nil) throws {
        guard let lame = lame ?? locate() else { throw Failure(message: missingMessage) }
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("loopstudio-mp3-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: wav) }
        try Bounce.writeWAV(audio, to: wav)
        try encode(wav: wav, to: mp3, quality: quality, tags: tags, lame: lame)
    }

    /// Runs the encoder and returns what it printed on stdout. Stderr goes to a temporary file, so
    /// only one pipe exists and it is read to the end before the wait: a full pipe cannot block the process.
    @discardableResult
    static func run(_ executable: URL, _ arguments: [String]) throws -> String {
        let errURL = FileManager.default.temporaryDirectory.appendingPathComponent("loopstudio-lame-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: errURL) }
        let errHandle = try FileHandle(forWritingTo: errURL)
        defer { try? errHandle.close() }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = errHandle
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let text = ((try? String(contentsOf: errURL, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(message: "lame failed (exit \(process.terminationStatus))\(text.isEmpty ? "" : ": \(text.prefix(500))")")
        }
        return String(decoding: outData, as: UTF8.self)
    }
}
