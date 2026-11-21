import AudioToolbox
import Foundation
import LoopStudioCore
import LoopStudioEngine

/// Third-party plugins (Audio Units): the catalog of installed ones, their parameters and their presets.
/// The app answers from the instances it plays. File mode loads its own instance, as an offline render does
/// (`PluginProbe`: out of process, the saved state, then the device's "au." values).
public extension StandardTools {
    static let pluginToolsNote = """
    Audio Units: plugin_catalog lists the installed ones (instruments and effects). device_add with plugin adds one. \
    plugin_params lists a plugin's parameters (key "au.<address>", name, range, default, value now); param_set takes \
    the key or the name. plugin_preset lists and loads factory presets.
    """

    static func pluginTools(session: any EditSession) -> [Tool] {
        let trackArg = Schema.string("The track: id, name, \"master\" or position from 1")
        let deviceArg = Schema.string("The device: id, name or position in the chain from 1")
        var tools: [Tool] = []

        tools.append(Tool(
            name: "plugin_catalog", title: "Installed Audio Units",
            description: """
            The Audio Units installed on this Mac that a track can host: name, manufacturer, identifier \
            ("type/subtype/manufacturer"), and kind: instrument (goes first on a MIDI track and plays its notes), effect, \
            or music effect (an effect that also takes the track's notes). filter: text in the name, the manufacturer or \
            the identifier. kind: only that kind. Give the identifier or the exact name to device_add as plugin.
            """,
            inputSchema: Schema.object(["filter": Schema.string("Text to look for, case does not matter"),
                                        "kind": Schema.string("instrument | effect | music effect")]),
            annotations: .read
        ) { args in
            let filter = args.optionalString("filter")?.trimmingCharacters(in: .whitespaces) ?? ""
            let kind = args.optionalString("kind")?.lowercased()
            if let kind, !["instrument", "effect", "music effect"].contains(kind) {
                throw ToolFailure("kind must be instrument, effect or music effect")
            }
            let shown = PluginAccess.catalog().filter { u in
                (kind == nil || u.hostKind == kind)
                    && (filter.isEmpty || [u.name, u.manufacturer, u.identifier].contains { $0.localizedCaseInsensitiveContains(filter) })
            }
            return .object(["count": .number(Double(shown.count)),
                            "plugins": .array(shown.map { u in
                                .object(["name": .string(u.name), "manufacturer": .string(u.manufacturer),
                                         "identifier": .string(u.identifier), "kind": .string(u.hostKind ?? u.kind)])
                            })])
        })

        tools.append(Tool(
            name: "plugin_params", title: "Parameters of an Audio Unit",
            description: """
            The parameters of an Audio Unit on a track, as its device card shows them: key ("au.<address>"), name, group, \
            min, max, unit, choices, default (a fresh instance's value), value now and the plugin's text for it. In the \
            app the values come from the plugin that plays; in file mode from an instance loaded like a bounce loads it. \
            A plugin can have hundreds of parameters: filter takes text in the name, key or group; offset and limit page \
            the list (limit default 64). Use a key or a name with param_set.
            """,
            inputSchema: Schema.object(["track": trackArg, "device": deviceArg,
                                        "filter": Schema.string("Text in the name, key or group"),
                                        "offset": Schema.integer("First parameter to return, from 0", minimum: 0),
                                        "limit": Schema.integer("How many, default 64", minimum: 1, maximum: 512)],
                                       required: ["track", "device"]),
            annotations: .read
        ) { args in
            let project = try await session.project()
            let t = try Resolve.track(try args.string("track"), in: project)
            let d = try Resolve.device(try args.string("device"), on: t)
            let found = try await PluginAccess.parameters(session: session, track: t, device: d, sampleRate: project.sampleRate)
            let filter = args.optionalString("filter")?.trimmingCharacters(in: .whitespaces) ?? ""
            let matching = filter.isEmpty ? found.params : found.params.filter { p in
                [p.name, p.key, p.group].contains { $0.localizedCaseInsensitiveContains(filter) }
            }
            let offset = max(0, args.optionalInt("offset") ?? 0), limit = min(max(1, args.optionalInt("limit") ?? 64), 512)
            let page = matching.dropFirst(offset).prefix(limit)
            var o: [String: JSONValue] = [
                "device": .string(d.id.description), "name": .string(d.name), "identifier": .string(d.identifier),
                "source": .string(found.live ? "the plugin that plays in the app" : "an instance loaded for this call, as a bounce loads it"),
                "total": .number(Double(found.params.count)), "matching": .number(Double(matching.count)),
                "offset": .number(Double(offset)), "count": .number(Double(page.count)),
                "params": .array(page.map(PluginAccess.json)),
            ]
            if offset + page.count < matching.count { o["nextOffset"] = .number(Double(offset + page.count)) }
            return .object(o)
        })

        tools.append(Tool(
            name: "plugin_preset", title: "Factory presets of an Audio Unit",
            description: """
            Without preset: the factory presets of an Audio Unit on a track (number, name) and the one that is loaded. \
            With preset (its number or its name): loads it. The preset replaces the plugin's settings and the values \
            param_set stored for it. In the app the playing plugin loads it, as its own window would (no undo step; the \
            state is saved with the project). In file mode the new state goes into the project as one undo step. Many \
            plugins have no factory presets; then a MIDI program change in a clip may choose a sound.
            """,
            inputSchema: Schema.object(["track": trackArg, "device": deviceArg,
                                        "preset": Schema.string("The preset's number or name; omitted: list them")],
                                       required: ["track", "device"]),
            annotations: ToolAnnotations()
        ) { args in
            let project = try await session.project()
            let t = try Resolve.track(try args.string("track"), in: project)
            let d = try Resolve.device(try args.string("device"), on: t)
            guard d.format == "audiounit" else { throw ToolFailure("\(d.name) is not an Audio Unit; built-in devices have no factory presets") }
            func list(_ presets: [PluginPresetInfo]) -> JSONValue {
                .array(presets.map { .object(["number": .number(Double($0.number)), "name": .string($0.name)]) })
            }
            func current(_ p: PluginPresetInfo?) -> JSONValue {
                p.map { .object(["number": .number(Double($0.number)), "name": .string($0.name)]) } ?? .null
            }
            let ref = args.optionalString("preset")?.trimmingCharacters(in: .whitespaces)

            if let live = await session.livePluginPresets(device: d.id) {
                guard let ref, !ref.isEmpty else {
                    return .object(["device": .string(d.id.description), "presets": list(live.presets), "current": current(live.current),
                                    "note": .string(live.presets.isEmpty ? PluginAccess.noPresets : "give preset to load one")])
                }
                let preset = try PluginAccess.preset(ref, in: live.presets, device: d)
                guard await session.selectLivePluginPreset(device: d.id, number: preset.number) else {
                    throw ToolFailure("\(d.name) did not load the preset \(preset.name)")
                }
                let after = await session.livePluginPresets(device: d.id)
                return .object(["device": .string(d.id.description), "loaded": current(preset), "current": current(after?.current),
                                "note": .string("The playing plugin loaded the preset. Its state is saved with the project; there is no undo step, as with the plugin's own window.")])
            }

            let (unit, _) = try await PluginAccess.instance(d, sampleRate: project.sampleRate)
            let (presets, loaded) = await MainActor.run { (unit.factoryPresetList, unit.currentPresetInfo) }
            guard let ref, !ref.isEmpty else {
                return .object(["device": .string(d.id.description), "presets": list(presets), "current": current(loaded),
                                "note": .string(presets.isEmpty ? PluginAccess.noPresets : "give preset to load one")])
            }
            let preset = try PluginAccess.preset(ref, in: presets, device: d)
            let state: Data? = await MainActor.run {
                unit.selectFactoryPreset(preset.number)
                return unit.savedState()
            }
            guard let state else { throw ToolFailure("\(d.name) loaded the preset but gave no state to save") }
            var changed = d
            changed.state = state
            // The preset wins over the values param_set stored for this plugin.
            changed.params = d.params.filter { !$0.key.hasPrefix("au.") }
            let chain = t.chainHolding(d.id)
            var devices = chain?.devices ?? t.devices
            guard let index = devices.firstIndex(where: { $0.id == d.id }) else { throw ToolFailure("\(d.name) is not on \(t.name)") }
            devices[index] = changed
            var result = try await session.receipt(.setDevices(track: t.id, chain: chain?.id, devices: devices))
            // Read back: a new instance from the saved state.
            let (check, _) = try await PluginAccess.instance(changed, sampleRate: project.sampleRate)
            let reported = await MainActor.run { check.currentPresetInfo }
            if case .object(var o) = result {
                o["loaded"] = current(preset)
                o["current"] = current(reported)
                o["stateBytes"] = .number(Double(state.count))
                result = .object(o)
            }
            return result
        })

        return tools
    }
}

/// The pieces the plugin tools, `device_add` and `param_set` share.
enum PluginAccess {
    static let noPresets = "This plugin has no factory presets. A MIDI program change in a clip (setMIDIControls, status 192 + channel, data1 = program) may choose a sound, if the plugin takes one."

    /// The installed Audio Units a track can host, sorted by name.
    static func catalog() -> [AudioUnitInfo] {
        AudioUnitCatalog.list().filter { $0.hostKind != nil }
            .sorted { ($0.name.lowercased(), $0.manufacturer.lowercased()) < ($1.name.lowercased(), $1.manufacturer.lowercased()) }
    }

    /// An installed plugin by identifier, by exact name, or by a part of the name that only one plugin has.
    static func plugin(_ ref: String) throws -> AudioUnitInfo {
        let key = ref.trimmingCharacters(in: .whitespaces)
        let all = catalog()
        if let byID = all.first(where: { $0.identifier == key }) { return byID }
        if key.split(separator: "/", omittingEmptySubsequences: false).count == 3, key.count == 14 {
            if let other = AudioUnitCatalog.list().first(where: { $0.identifier == key }) {
                throw ToolFailure("\(other.name) (\(key)) is a \(other.kind); a track hosts instruments, effects and music effects only")
            }
            throw ToolFailure("no Audio Unit \(key) is installed. plugin_catalog lists the installed ones.")
        }
        func listed(_ list: [AudioUnitInfo]) -> String {
            list.prefix(20).map { "\($0.name) by \($0.manufacturer) (\($0.identifier))" }.joined(separator: ", ")
        }
        let exact = all.filter { $0.name.caseInsensitiveCompare(key) == .orderedSame }
        if exact.count == 1 { return exact[0] }
        if exact.count > 1 { throw ToolFailure("\(exact.count) Audio Units are named '\(key)': \(listed(exact)). Use the identifier.") }
        let part = all.filter { $0.name.localizedCaseInsensitiveContains(key) }
        if part.count == 1 { return part[0] }
        if part.count > 1 { throw ToolFailure("\(part.count) Audio Units match '\(key)': \(listed(part))\(part.count > 20 ? " …" : ""). Use the identifier or the exact name.") }
        throw ToolFailure("no Audio Unit matches '\(key)'. plugin_catalog lists the installed ones.")
    }

    /// An instance loaded as an offline render loads it, with the plugin's defaults.
    static func instance(_ device: DeviceSlot, sampleRate: Double) async throws -> (unit: AudioUnitEffect, defaults: [AUParameterAddress: Double]) {
        do { return try await PluginProbe.shared.instance(for: device, sampleRate: sampleRate) }
        catch { throw ToolFailure("\(error)") }
    }

    /// The parameters of a device's plugin now: from the running plugin in the app, else from an instance
    /// loaded for the call.
    static func parameters(session: any EditSession, track: Track, device: DeviceSlot, sampleRate: Double) async throws -> (params: [PluginParameterInfo], live: Bool) {
        guard device.format == "audiounit" else {
            throw ToolFailure("\(device.name) is a built-in device; effect_catalog lists its parameters")
        }
        if let live = await session.livePluginParameters(track: track.id, device: device.id) { return (live, true) }
        let (unit, defaults) = try await instance(device, sampleRate: sampleRate)
        let params = await MainActor.run { unit.parameterList(defaults: defaults) }
        return (params, false)
    }

    /// A parameter by key, or by name (case does not matter). A name that several parameters have is an error
    /// that lists their keys.
    static func param(_ ref: String, in params: [PluginParameterInfo], device: DeviceSlot) throws -> PluginParameterInfo {
        let key = ref.trimmingCharacters(in: .whitespaces)
        if let p = params.first(where: { $0.key == key }) { return p }
        if let n = Int(key), let p = params.first(where: { $0.key == "au.\(n)" }) { return p }
        let named = params.filter { $0.name.caseInsensitiveCompare(key) == .orderedSame }
        if named.count == 1 { return named[0] }
        if named.count > 1 {
            throw ToolFailure("\(named.count) parameters of \(device.name) are named '\(key)': " +
                              named.map { "\($0.key) (\($0.group.isEmpty ? $0.name : $0.group + " / " + $0.name))" }.joined(separator: ", ") + ". Use the key.")
        }
        let some = params.filter { $0.name.localizedCaseInsensitiveContains(key) }.prefix(12)
        throw ToolFailure("no parameter '\(key)' on \(device.name)." +
                          (some.isEmpty ? " plugin_params lists them." : " Near: " + some.map { "\($0.key) (\($0.name))" }.joined(separator: ", ") + "."))
    }

    static func preset(_ ref: String, in presets: [PluginPresetInfo], device: DeviceSlot) throws -> PluginPresetInfo {
        guard !presets.isEmpty else { throw ToolFailure("\(device.name) has no factory presets. " + noPresets) }
        if let n = Int(ref), let p = presets.first(where: { $0.number == n }) { return p }
        let named = presets.filter { $0.name.caseInsensitiveCompare(ref) == .orderedSame }
        if let p = named.first { return p }
        let part = presets.filter { $0.name.localizedCaseInsensitiveContains(ref) }
        if part.count == 1 { return part[0] }
        let names = (part.isEmpty ? presets : part).prefix(30).map { "\($0.number) \($0.name)" }.joined(separator: ", ")
        throw ToolFailure("no single preset '\(ref)' on \(device.name). Presets: \(names).")
    }

    static func round(_ v: Double) -> Double { (v * 1_000_000).rounded() / 1_000_000 }

    static func json(_ p: PluginParameterInfo) -> JSONValue {
        var o: [String: JSONValue] = ["key": .string(p.key), "name": .string(p.name), "min": .number(round(p.min)),
                                      "max": .number(round(p.max)), "value": .number(round(p.value))]
        if !p.group.isEmpty { o["group"] = .string(p.group) }
        if !p.unit.isEmpty { o["unit"] = .string(p.unit) }
        if let d = p.defaultValue { o["default"] = .number(round(d)) }
        if let s = p.shown, !s.isEmpty { o["shown"] = .string(s) }
        if !p.choices.isEmpty { o["choices"] = .array(p.choices.map(JSONValue.string)) }
        return .object(o)
    }

    /// "0.25 (250 Hz)": the value and the plugin's text for it.
    static func text(_ p: PluginParameterInfo) -> String {
        let v = String(format: "%.3f", p.value)
        guard let s = p.shown, !s.isEmpty else { return v }
        return "\(v) (\(s)\(p.unit.isEmpty || s.contains(p.unit) ? "" : " " + p.unit))"
    }

    // MARK: device_add and param_set

    /// True for a device that plays notes: a built-in instrument or a hosted one.
    static func isInstrument(_ d: DeviceSlot) -> Bool {
        if d.format == "builtin" { return BuiltInEffects.spec(d.identifier)?.isInstrument == true }
        return d.format == "audiounit" && d.identifier.hasPrefix("aumu")
    }

    /// `device_add` with `plugin`: an Audio Unit into the chain. An instrument takes the place of the track's
    /// instrument (built-in or hosted), or goes first, as a drop in the app does. File mode loads the plugin once
    /// to check it and stores its parameter list, so param_set and automation know it at once.
    static func add(session: any EditSession, ref: String, track t: Track, index: Int?, sampleRate: Double) async throws -> JSONValue {
        let info = try plugin(ref)
        var slot = DeviceSlot(format: "audiounit", identifier: info.identifier, name: info.name)
        var extra: [String: JSONValue] = ["device": .string(slot.id.description), "identifier": .string(info.identifier),
                                          "kind": .string(info.hostKind ?? info.kind)]
        if !(await session.hostsPlugins) {
            do {
                let (unit, _) = try await PluginProbe.shared.instance(for: slot, sampleRate: sampleRate)
                slot.pluginParams = await MainActor.run { unit.automatableParameters() }
                extra["parameters"] = .number(Double(slot.pluginParams?.count ?? 0))
            } catch {
                extra["warning"] = .string("\(error). The device is added; a bounce plays the track without it.")
            }
        }
        if info.hostKind == "instrument" {
            guard t.kind == .midi else { throw ToolFailure("\(info.name) is an instrument; it needs a MIDI track (\(t.name) is \(t.kind.rawValue))") }
            if let old = t.devices.firstIndex(where: isInstrument) {
                extra["replaced"] = .string(t.devices[old].name)
                return try await session.receipt(.batch(commands: [.removeDevice(track: t.id, device: t.devices[old].id),
                                                                    .insertDevice(track: t.id, device: slot, index: old)]), extra: extra)
            }
            return try await session.receipt(.insertDevice(track: t.id, device: slot, index: 0), extra: extra)
        }
        return try await session.receipt(.insertDevice(track: t.id, device: slot, index: index), extra: extra)
    }

    /// `param_set` on an Audio Unit: checked against the plugin's own parameter tree. In the app the playing
    /// plugin takes the value, as its knob does. In file mode the value goes into the device ("au." keys, one
    /// undo step); every load of the plugin (a bounce, the app) sets it after the saved state.
    static func set(session: any EditSession, ref: String, value v: Double, track t: Track, device d: DeviceSlot, sampleRate: Double) async throws -> JSONValue {
        let found: (params: [PluginParameterInfo], live: Bool)
        do { found = try await parameters(session: session, track: t, device: d, sampleRate: sampleRate) }
        catch {
            // A plugin that is not installed here: its saved parameter list still checks the key.
            guard d.pluginParams?.isEmpty == false else { throw error }
            let p = try Resolve.param(ref, of: d)
            guard v >= p.min, v <= p.max else { throw ToolFailure("\(p.name) takes \(p.min) to \(p.max); \(v) is outside") }
            return try await session.receipt(.setDeviceParam(track: t.id, device: d.id, key: p.key, value: v),
                                             extra: ["warning": .string("\(error). The value is stored and applies when the plugin loads.")])
        }
        let p = try param(ref, in: found.params, device: d)
        // The plugin's range is in single precision: 0.1 comes back as 0.10000000149. A value that close counts as inside.
        let slack = max(abs(p.min), abs(p.max), 1) * 1e-6
        guard v >= p.min - slack, v <= p.max + slack else {
            throw ToolFailure("\(p.name) takes \(round(p.min)) to \(round(p.max)); \(v) is outside")
        }
        let v = min(max(v, p.min), p.max)
        let path = "\(t.name) › \(d.name) › \(p.name)"

        if found.live {
            let revision = await session.revision()
            guard await session.setLivePluginParameter(track: t.id, device: d.id, key: p.key, value: v) else {
                throw ToolFailure("\(d.name) is not running in the app any more; read plugin_params again")
            }
            let after = await session.livePluginParameters(track: t.id, device: d.id)?.first { $0.key == p.key }
            let receipt = Receipt(command: "setDeviceParam", revisionBefore: revision, revisionAfter: revision,
                                  changes: [.init(path: path, before: text(p), after: after.map(text))])
            var o: [String: JSONValue] = ["receipt": receipt.json, "key": .string(p.key), "live": .bool(true),
                                          "note": .string("The playing plugin took the value, as its knob would. Its state carries it and is saved with the project; there is no undo step.")]
            if let after { o["value"] = .number(round(after.value)); if let s = after.shown, !s.isEmpty { o["shown"] = .string(s) } }
            return .object(o)
        }

        var commands: [Command] = []
        // The parameter list makes the key known to the project (automation lanes, the command's own check).
        if d.pluginParams?.contains(where: { $0.key == p.key }) != true {
            let (unit, _) = try await instance(d, sampleRate: sampleRate)
            let list = await MainActor.run { () -> [PluginParam] in
                let first = unit.automatableParameters()
                return first.contains { $0.key == p.key } ? first : unit.automatableParameters(limit: .max)
            }
            commands.append(.setPluginParams(track: t.id, device: d.id, params: list))
        }
        commands.append(.setDeviceParam(track: t.id, device: d.id, key: p.key, value: v))
        var result = try await session.receipt(commands.count == 1 ? commands[0] : .batch(commands: commands))
        // Read back from the plugin: an instance with the device as it is stored now.
        let project = try await session.project()
        if let stored = try? Resolve.track(t.id.description, in: project).device(d.id),
           let after = try? await parameters(session: session, track: t, device: stored, sampleRate: sampleRate).params.first(where: { $0.key == p.key }),
           case .object(var o) = result {
            o["key"] = .string(p.key)
            o["value"] = .number(round(after.value))
            if let s = after.shown, !s.isEmpty { o["shown"] = .string(s) }
            o["plugin"] = .string("\(path): \(text(p)) to \(text(after)), read from the plugin")
            result = .object(o)
        }
        return result
    }
}
