import Foundation
import Testing
@testable import LoopStudioControl
@testable import LoopStudioCore
import LoopStudioEngine

/// A minimal MCP client for this file, like the one in `SoundTests.swift`.
private struct Client {
    let session = ProjectSession()
    let server: MCPServer
    var id = 0
    init() { server = LoopStudioServer.make(session: session) }
    struct Result { var isError: Bool; var text: String; var data: JSONValue }

    mutating func call(_ name: String, _ arguments: [String: JSONValue] = [:]) async throws -> Result {
        id += 1
        let message = JSONValue.object(["jsonrpc": .string("2.0"), "id": .number(Double(id)), "method": .string("tools/call"),
                                        "params": .object(["name": .string(name), "arguments": .object(arguments)])])
        let data = try #require(await server.handle(Data(message.text.utf8)))
        let response = try JSONDecoder().decode(JSONValue.self, from: data)
        let result = try #require(response["result"], "protocol error: \(response.text)")
        return Result(isError: result["isError"]?.boolValue ?? false,
                      text: result["content"]?.arrayValue?.first?["text"]?.stringValue ?? "",
                      data: result["structuredContent"] ?? .null)
    }
}

private func temp(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
}

/// One MIDI track with the acid synth and one bar of notes, at 44.1 kHz.
private func tinyProject(_ client: inout Client, name: String = "Morgen Ruhe") async throws -> URL {
    let package = temp("variants").appendingPathExtension("loopstudio")
    _ = try await client.call("project_new", ["path": .string(package.path), "name": .string(name), "sampleRate": .number(44_100)])
    _ = try await client.call("track_add", ["name": .string("Lead"), "kind": .string("midi")])
    let device = try await client.call("device_add", ["track": .string("Lead"), "device": .string("acid")])
    #expect(!device.isError, Comment(rawValue: device.text))
    let clip = try await client.call("clip_create", ["track": .string("Lead"), "kind": .string("midi"), "length": .number(3840)])
    let clipID = try #require(clip.data["clip"]?.stringValue)
    let notes: [JSONValue] = [0, 960, 1920, 2880].map {
        .object(["tick": .number(Double($0)), "length": .number(720), "pitch": .number(45), "velocity": .number(100)])
    }
    let written = try await client.call("notes_set", ["clip": .string(clipID), "notes": .array(notes)])
    #expect(!written.isError, Comment(rawValue: written.text))
    return package
}

@Test func renderVariantsWritesOneFilePerTempoAndAManifest() async throws {
    var client = Client()
    let package = try await tinyProject(&client)
    let folder = temp("variants-out")
    let result = try await client.call("render_variants", ["folder": .string(folder.path), "tempi": .array([.number(40), .number(55)]),
                                                         "mp3": .bool(false)])
    #expect(!result.isError, Comment(rawValue: result.text))
    #expect(result.data["name"]?.stringValue == "morgen_ruhe")
    let files = try #require(result.data["files"]?.arrayValue)
    #expect(files.map { $0["file"]?.stringValue } == ["morgen_ruhe-40_bpm.wav", "morgen_ruhe-55_bpm.wav"])
    for f in files {
        let lufs = try #require(f["lufs"]?.doubleValue), peak = try #require(f["truePeakDb"]?.doubleValue)
        #expect(abs(lufs + 16) < 0.5, "normalized to -16 LUFS: \(lufs)")
        #expect(peak <= -0.95, "true peak under the ceiling: \(peak)")
        #expect(f["sha256"]?.stringValue?.count == 64)
        #expect((f["bytes"]?.doubleValue ?? 0) > 1000)
    }
    // Same beats at both tempi: the 40 BPM file is 55/40 times as long as the 55 BPM one, within a block.
    let slow = try #require(files[0]["frames"]?.doubleValue), fast = try #require(files[1]["frames"]?.doubleValue)
    #expect(abs(slow - fast * 55 / 40) <= 4096, "\(slow) frames against \(fast * 55 / 40)")
    // The arrangement ends at the last note-off: the last note starts on beat 4 and lasts 3/4 of a beat.
    #expect(abs((result.data["beats"]?.doubleValue ?? 0) - 3.75) < 0.01, "\(result.data["beats"] ?? .null)")

    // The manifest on disk holds the same data.
    let manifestURL = folder.appendingPathComponent("morgen_ruhe.manifest.json")
    let manifest = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: manifestURL))
    #expect(manifest["schemaVersion"]?.doubleValue == 1)
    #expect(manifest["files"]?.arrayValue?.count == 2)
    #expect(manifest["sampleRate"]?.doubleValue == 44_100)
    #expect(manifest["mastering"]?["targetLUFS"]?.doubleValue == -16)
    #expect(manifest["recipe"] == nil, "no meditation.json, no recipe")

    // The open project keeps its tempo.
    #expect(try await client.session.project().tempoMap.points.map(\.bpm) == [120])

    // A second run does not overwrite without the flag.
    let again = try await client.call("render_variants", ["folder": .string(folder.path), "tempi": .array([.number(40)]), "mp3": .bool(false)])
    #expect(again.isError && again.text.contains("overwrite"))
    try? FileManager.default.removeItem(at: folder)
    try? FileManager.default.removeItem(at: package)
}

@Test func renderVariantsReadsTheRecipeAndWritesMP3() async throws {
    guard MP3Encoder.locate() != nil else { return }  // lame is not installed: skip
    var client = Client()
    let package = try await tinyProject(&client, name: "Abend")
    let recipe = #"{"tempi": [50, 62.5], "title": "Abendstille", "mood": "calm"}"#
    try Data(recipe.utf8).write(to: package.appendingPathComponent("meditation.json"))
    let folder = temp("variants-mp3")
    let result = try await client.call("render_variants", ["folder": .string(folder.path), "wav": .bool(true), "tailSeconds": .number(1)])
    #expect(!result.isError, Comment(rawValue: result.text))
    let files = try #require(result.data["files"]?.arrayValue)
    #expect(files.map { $0["file"]?.stringValue } == ["abend-50_bpm.mp3", "abend-62.5_bpm.mp3"])
    #expect(files.allSatisfy { $0["wav"]?["file"]?.stringValue?.hasSuffix("_bpm.wav") == true })
    #expect(result.data["recipe"]?["mood"]?.stringValue == "calm")
    #expect(result.data["mastering"]?["mp3Quality"]?.doubleValue == 1)
    for f in files {
        let lufs = try #require(f["lufs"]?.doubleValue)
        #expect(abs(lufs + 16) < 0.7, "the decoded MP3 is near -16 LUFS: \(lufs)")
        let url = folder.appendingPathComponent(try #require(f["file"]?.stringValue))
        #expect(try Data(contentsOf: url).prefix(3) == Data("ID3".utf8))
    }
    try? FileManager.default.removeItem(at: folder)
    try? FileManager.default.removeItem(at: package)
}

@Test func renderVariantsChecksItsArguments() async throws {
    var client = Client()
    _ = try await tinyProject(&client)
    let folder = temp("variants-bad").path
    for (args, words) in [
        (["tempi": JSONValue.array([.number(10)])], "outside"),
        (["tempi": .array([.number(40), .number(40)])], "twice"),
        (["tempi": .array([.string("x")])], "numbers"),
        (["targetLUFS": .number(3)], "targetLUFS"),
        (["tailSeconds": .number(1000)], "tailSeconds"),
        (["mp3Quality": .number(12)], "mp3Quality"),
    ] as [([String: JSONValue], String)] {
        var a = args
        a["folder"] = .string(folder)
        a["mp3"] = .bool(false)
        let r = try await client.call("render_variants", a)
        #expect(r.isError && r.text.contains(words), "\(args): \(r.text)")
    }
    let relative = try await client.call("render_variants", ["folder": .string("out")])
    #expect(relative.isError)
}

@Test func safeNamesAndTempoLabels() {
    #expect(TempoVariants.safeName("Morgen Ruhe") == "morgen_ruhe")
    #expect(TempoVariants.safeName("Übung: Atem & Herz!") == "ubung_atem_herz")
    #expect(TempoVariants.safeName("***") == "piece")
    #expect(TempoVariants.bpmText(40) == "40")
    #expect(TempoVariants.bpmText(42.5) == "42.5")
    #expect(TempoVariants.bpmText(33.333333) == "33.333")
    #expect(TempoVariants.fileBase("x", 45) == "x-45_bpm")
}
