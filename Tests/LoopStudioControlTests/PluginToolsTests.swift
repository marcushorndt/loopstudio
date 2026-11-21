import Foundation
import Testing
@testable import LoopStudioControl
@testable import LoopStudioCore
import LoopStudioEngine

/// A minimal MCP client for this file, like the one in `SoundTests.swift`.
private struct Client {
    let server = LoopStudioServer.make()
    var id = 0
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

private func temp(_ ext: String) -> String {
    FileManager.default.temporaryDirectory.appendingPathComponent("plugins-\(UUID().uuidString).\(ext)").path
}

private let lowpass = "aufx/lpas/appl"
private let sampler = "aumu/samp/appl"

/// The third-party plugin route in file mode, with Apple's AULowpass (on every Mac): the catalog lists it,
/// device_add adds it, plugin_params reads its tree from an instance loaded like a bounce loads it, param_set
/// checks the value against that tree and stores it, and a bounce applies it after the saved state: a cutoff
/// of 40 Hz makes a bass line much quieter than the plugin's default cutoff.
@Test func anAgentAddsAnAudioUnitAndItsParameterReachesTheBounce() async throws {
    guard AudioUnitCatalog.list().contains(where: { $0.identifier == lowpass }) else { return }
    var client = Client()

    let catalog = try await client.call("plugin_catalog", ["filter": .string("lpas")])
    #expect(!catalog.isError, Comment(rawValue: catalog.text))
    let entry = try #require(catalog.data["plugins"]?.arrayValue?.first { $0["identifier"]?.stringValue == lowpass })
    #expect(entry["kind"]?.stringValue == "effect")
    #expect(entry["manufacturer"]?.stringValue?.isEmpty == false)
    let instruments = try await client.call("plugin_catalog", ["kind": .string("instrument")])
    #expect(instruments.data["plugins"]?.arrayValue?.allSatisfy { $0["kind"]?.stringValue == "instrument" } == true)

    _ = try await client.call("project_new", ["path": .string(temp("loopstudio"))])
    _ = try await client.call("track_add", ["name": .string("Bass"), "kind": .string("midi")])
    _ = try await client.call("device_add", ["track": .string("Bass"), "device": .string("acid")])
    let clip = try await client.call("clip_create", ["track": .string("Bass"), "kind": .string("midi"), "length": .number(3840)])
    let clipID = try #require(clip.data["clip"]?.stringValue)
    let notes: [JSONValue] = [0, 960, 1920, 2880].map {
        .object(["tick": .number(Double($0)), "length": .number(720), "pitch": .number(48), "velocity": .number(90)])
    }
    _ = try await client.call("notes_set", ["clip": .string(clipID), "notes": .array(notes)])

    let added = try await client.call("device_add", ["track": .string("Bass"), "plugin": .string(lowpass)])
    #expect(!added.isError, Comment(rawValue: added.text))
    let device = try #require(added.data["device"]?.stringValue)
    #expect((added.data["parameters"]?.doubleValue ?? 0) > 0, "file mode loads the plugin once and stores its parameter list")
    #expect(added.data["receipt"]?["changes"]?.arrayValue?.isEmpty == false)

    let params = try await client.call("plugin_params", ["track": .string("Bass"), "device": .string(device)])
    #expect(!params.isError, Comment(rawValue: params.text))
    let list = try #require(params.data["params"]?.arrayValue)
    let cutoff = try #require(list.first { $0["name"]?.stringValue?.localizedCaseInsensitiveContains("cutoff") == true })
    let key = try #require(cutoff["key"]?.stringValue)
    #expect(key.hasPrefix("au."))
    let initial = try #require(cutoff["value"]?.doubleValue)
    #expect(initial > 1000, "AULowpass starts open")
    #expect(cutoff["default"]?.doubleValue == initial)
    #expect((cutoff["min"]?.doubleValue ?? 1) < 40)

    // Paging and the filter.
    let paged = try await client.call("plugin_params", ["track": .string("Bass"), "device": .string(device), "limit": .number(1)])
    #expect(paged.data["count"]?.doubleValue == 1)
    if (paged.data["total"]?.doubleValue ?? 0) > 1 { #expect(paged.data["nextOffset"]?.doubleValue == 1) }
    let filtered = try await client.call("plugin_params", ["track": .string("Bass"), "device": .string(device), "filter": .string("cutoff")])
    #expect(filtered.data["params"]?.arrayValue?.allSatisfy { $0["name"]?.stringValue?.localizedCaseInsensitiveContains("cutoff") == true } == true)

    let open = try await client.call("render_bounce", ["path": .string(temp("wav")), "endTick": .number(3840)])
    #expect(!open.isError, Comment(rawValue: open.text))
    let openRMS = try #require(open.data["rmsDb"]?.doubleValue)
    #expect(openRMS > -60, "the bass sounds through the open filter")

    // Out of range: refused, nothing changes.
    let tooLow = try await client.call("param_set", ["track": .string("Bass"), "device": .string(device), "param": .string(key), "value": .number(-5)])
    #expect(tooLow.isError)

    // By name; the receipt and the plugin read the value back.
    let set = try await client.call("param_set", ["track": .string("Bass"), "device": .string(device),
                                                  "param": .string(try #require(cutoff["name"]?.stringValue)), "value": .number(40)])
    #expect(!set.isError, Comment(rawValue: set.text))
    #expect(set.data["key"]?.stringValue == key)
    #expect(abs((set.data["value"]?.doubleValue ?? 0) - 40) < 0.01, "the plugin reads 40 back")
    #expect(set.data["receipt"]?["changes"]?.arrayValue?.last?["after"]?.stringValue == "40.000")

    let again = try await client.call("plugin_params", ["track": .string("Bass"), "device": .string(device), "filter": .string(key)])
    #expect(abs((again.data["params"]?.arrayValue?.first?["value"]?.doubleValue ?? 0) - 40) < 0.01)

    let closed = try await client.call("render_bounce", ["path": .string(temp("wav")), "endTick": .number(3840)])
    #expect(!closed.isError, Comment(rawValue: closed.text))
    let closedRMS = try #require(closed.data["rmsDb"]?.doubleValue)
    #expect(closedRMS < openRMS - 10, "a 40 Hz cutoff darkens the bounce: \(openRMS) dB to \(closedRMS) dB")

    // Undo takes the value out again; the bounce is open again.
    _ = try await client.call("undo")
    let undone = try await client.call("plugin_params", ["track": .string("Bass"), "device": .string(device), "filter": .string(key)])
    #expect(abs((undone.data["params"]?.arrayValue?.first?["value"]?.doubleValue ?? 0) - initial) < 0.5)

    // AULowpass has no factory presets: the tool says so and points at a program change.
    let presets = try await client.call("plugin_preset", ["track": .string("Bass"), "device": .string(device)])
    #expect(!presets.isError, Comment(rawValue: presets.text))
    if presets.data["presets"]?.arrayValue?.isEmpty == true {
        #expect(presets.data["note"]?.stringValue?.contains("program change") == true)
    }
}

/// An Audio Unit instrument takes the place of the track's instrument, as a drop in the app does; a built-in
/// instrument takes the place of a hosted one. An instrument needs a MIDI track; a name finds a plugin.
@Test func anAudioUnitInstrumentTakesThePlaceOfTheTracksInstrument() async throws {
    guard let info = AudioUnitCatalog.list().first(where: { $0.identifier == sampler }) else { return }
    var client = Client()
    _ = try await client.call("project_new", ["path": .string(temp("loopstudio"))])
    _ = try await client.call("track_add", ["name": .string("Keys"), "kind": .string("midi")])
    _ = try await client.call("track_add", ["name": .string("Audio"), "kind": .string("audio")])
    _ = try await client.call("device_add", ["track": .string("Keys"), "device": .string("acid")])
    _ = try await client.call("device_add", ["track": .string("Keys"), "device": .string("delay")])

    let onAudio = try await client.call("device_add", ["track": .string("Audio"), "plugin": .string(sampler)])
    #expect(onAudio.isError && onAudio.text.contains("MIDI track"))

    let byName = try await client.call("device_add", ["track": .string("Keys"), "plugin": .string(info.name)])
    #expect(!byName.isError, Comment(rawValue: byName.text))
    #expect(byName.data["replaced"]?.stringValue == "Acid Bass")
    let project = try await client.call("track_get", ["id": .string(try trackID(&client, "Keys"))])
    let devices = project.data["devices"]?.arrayValue ?? []
    #expect(devices.first?["identifier"]?.stringValue == sampler)
    #expect(devices.count == 2)

    let back = try await client.call("device_add", ["track": .string("Keys"), "device": .string("drum808")])
    #expect(back.data["replaced"]?.stringValue == info.name)

    let unknown = try await client.call("device_add", ["track": .string("Keys"), "plugin": .string("no such plugin anywhere")])
    #expect(unknown.isError)
    let both = try await client.call("device_add", ["track": .string("Keys"), "plugin": .string(sampler), "device": .string("acid")])
    #expect(both.isError)
}

private func trackID(_ client: inout Client, _ name: String) async throws -> String {
    let list = try await client.call("track_list")
    let track = try #require(list.data["tracks"]?.arrayValue?.first { $0["name"]?.stringValue == name })
    return try #require(track["id"]?.stringValue)
}

/// Factory presets in file mode, with Apple's AUDistortion (it has some on every Mac): plugin_preset lists them,
/// loads one by name into the device's saved state (one undo step), and the preset wins over a stored value.
@Test func anAgentLoadsAFactoryPresetOfAnAudioUnit() async throws {
    let distortion = "aufx/dist/appl"
    guard AudioUnitCatalog.list().contains(where: { $0.identifier == distortion }) else { return }
    var client = Client()
    _ = try await client.call("project_new", ["path": .string(temp("loopstudio"))])
    _ = try await client.call("track_add", ["name": .string("Drums"), "kind": .string("audio")])
    let added = try await client.call("device_add", ["track": .string("Drums"), "plugin": .string(distortion)])
    let device = try #require(added.data["device"]?.stringValue)

    let listed = try await client.call("plugin_preset", ["track": .string("Drums"), "device": .string(device)])
    #expect(!listed.isError, Comment(rawValue: listed.text))
    let presets = try #require(listed.data["presets"]?.arrayValue)
    guard presets.count > 2, let name = presets[2]["name"]?.stringValue else { return }

    // A stored value is replaced by the preset.
    let before = try await client.call("plugin_params", ["track": .string("Drums"), "device": .string(device), "limit": .number(512)])
    let firstKey = try #require(before.data["params"]?.arrayValue?.first?["key"]?.stringValue)
    let firstMin = try #require(before.data["params"]?.arrayValue?.first?["min"]?.doubleValue)
    let set = try await client.call("param_set", ["track": .string("Drums"), "device": .string(device), "param": .string(firstKey), "value": .number(firstMin)])
    #expect(!set.isError, Comment(rawValue: set.text))

    let loaded = try await client.call("plugin_preset", ["track": .string("Drums"), "device": .string(device), "preset": .string(name)])
    #expect(!loaded.isError, Comment(rawValue: loaded.text))
    #expect(loaded.data["loaded"]?["name"]?.stringValue == name)
    #expect(loaded.data["receipt"]?["command"]?.stringValue == "setDevices")
    #expect((loaded.data["stateBytes"]?.doubleValue ?? 0) > 0)

    let after = try await client.call("plugin_params", ["track": .string("Drums"), "device": .string(device), "limit": .number(512)])
    let valuesBefore = before.data["params"]?.arrayValue?.compactMap { $0["value"]?.doubleValue } ?? []
    let valuesAfter = after.data["params"]?.arrayValue?.compactMap { $0["value"]?.doubleValue } ?? []
    #expect(valuesBefore != valuesAfter, "the preset changes the plugin's values")

    let project = try await client.call("track_get", ["id": .string(try trackID(&client, "Drums"))])
    let slot = try #require(project.data["devices"]?.arrayValue?.first)
    #expect(slot["params"]?.objectValue?.keys.contains(firstKey) != true, "the preset wins over the stored value")

    let missing = try await client.call("plugin_preset", ["track": .string("Drums"), "device": .string(device), "preset": .string("no such preset at all")])
    #expect(missing.isError)
}
