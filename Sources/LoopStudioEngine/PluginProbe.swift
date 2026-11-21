import AVFoundation
import LoopStudioCore

/// One parameter of a hosted plugin as an agent reads it: the automation key, the name, the range, the
/// plugin's default and the value now.
public struct PluginParameterInfo: Sendable, Hashable {
    /// "au.<address>", the key of `setDeviceParam` and of automation.
    public var key: String
    public var name: String
    /// The group in the plugin's parameter tree ("Filter / Envelope"); empty outside every group.
    public var group: String
    public var min: Double
    public var max: Double
    public var unit: String
    /// The names of an indexed parameter's values, one per step from `min`. Empty for a continuous one.
    public var choices: [String]
    /// The value of a fresh instance, before any saved state. `nil` when it is not known.
    public var defaultValue: Double?
    public var value: Double
    /// The plugin's own text for `value` ("2.5 kHz").
    public var shown: String?

    public init(key: String, name: String, group: String, min: Double, max: Double, unit: String, choices: [String],
                defaultValue: Double?, value: Double, shown: String?) {
        self.key = key; self.name = name; self.group = group; self.min = min; self.max = max; self.unit = unit
        self.choices = choices; self.defaultValue = defaultValue; self.value = value; self.shown = shown
    }
}

/// A factory preset of a hosted plugin.
public struct PluginPresetInfo: Sendable, Hashable {
    public var number: Int
    public var name: String
    public init(number: Int, name: String) { self.number = number; self.name = name }
}

public extension AudioUnitEffect {
    /// The parameters the device card shows as knobs (named, writable, a range, no meter), in the order of
    /// the parameter tree, with their values now. Main thread.
    func parameterList(defaults: [AUParameterAddress: Double]? = nil) -> [PluginParameterInfo] {
        guard let tree = unit.parameterTree else { return [] }
        return Self.knobGroups(of: tree).flatMap { group in
            group.knobs.map { knob in
                let value = parameterValue(knob.address) ?? knob.def
                return PluginParameterInfo(key: knob.key, name: knob.name, group: group.name, min: knob.min, max: knob.max,
                                           unit: knob.unit, choices: knob.choices, defaultValue: defaults?[knob.address],
                                           value: value, shown: displayString(knob.address, value))
            }
        }
    }

    /// Every parameter value now, by address. A fresh instance gives the plugin's defaults.
    func allParameterValues() -> [AUParameterAddress: Double] {
        var values: [AUParameterAddress: Double] = [:]
        for p in unit.parameterTree?.allParameters ?? [] { values[p.address] = Double(p.value) }
        return values
    }

    /// The plugin's factory presets. Empty for a plugin that has none.
    var factoryPresetList: [PluginPresetInfo] {
        (unit.factoryPresets ?? []).map { PluginPresetInfo(number: $0.number, name: $0.name) }
    }

    /// The preset the plugin reports as loaded, if any.
    var currentPresetInfo: PluginPresetInfo? {
        unit.currentPreset.map { PluginPresetInfo(number: $0.number, name: $0.name) }
    }

    /// Loads a factory preset by its number. False when the plugin has no such preset.
    @discardableResult
    func selectFactoryPreset(_ number: Int) -> Bool {
        guard let preset = unit.factoryPresets?.first(where: { $0.number == number }) else { return false }
        unit.currentPreset = preset
        return true
    }
}

/// Loads hosted plugins outside the live engine, in the way an offline render loads them (out of process,
/// the saved state, then the device's "au." values), to read and change parameters and presets without
/// the app. The file mode of the MCP uses it; it never touches the instances the audio thread runs.
@MainActor
public final class PluginProbe {
    public static let shared = PluginProbe()

    private struct Entry {
        var identifier: String
        var sampleRate: Double
        var state: Data?
        var unit: AudioUnitEffect
        var defaults: [AUParameterAddress: Double]
    }

    /// The last few instances, by device: a second call for the same device reuses its instance.
    private var entries: [DeviceID: Entry] = [:]
    private var order: [DeviceID] = []
    private var defaultsByIdentifier: [String: [AUParameterAddress: Double]] = [:]
    private let keep = 6

    /// Plugins load in a separate process (crash isolation), as in an offline render.
    public var outOfProcess = true

    public init() {}

    /// An instance of the device's plugin, set as an offline render sets it, with the plugin's defaults.
    public func instance(for device: DeviceSlot, sampleRate: Double) async throws -> (unit: AudioUnitEffect, defaults: [AUParameterAddress: Double]) {
        guard device.format == "audiounit" else { throw ProbeError.notAPlugin(device.name) }
        if let e = entries[device.id], e.identifier == device.identifier, e.sampleRate == sampleRate, e.state == device.state {
            reset(e.unit, defaults: e.defaults, state: device.state)
            PluginHost.apply(device, to: e.unit)
            touch(device.id)
            return (e.unit, e.defaults)
        }
        let unit: AudioUnitEffect
        do { unit = try await AudioUnitEffect.instantiate(identifier: device.identifier, sampleRate: sampleRate, outOfProcess: outOfProcess) }
        catch { throw ProbeError.loadFailed(device.identifier, "\(error)") }
        let defaults = unit.allParameterValues()
        defaultsByIdentifier[device.identifier] = defaults
        PluginHost.apply(device, to: unit)
        entries[device.id] = Entry(identifier: device.identifier, sampleRate: sampleRate, state: device.state, unit: unit, defaults: defaults)
        touch(device.id)
        return (unit, defaults)
    }

    /// The values of a fresh instance of a plugin, by address. Loaded once per plugin and kept.
    public func defaults(identifier: String, sampleRate: Double) async -> [AUParameterAddress: Double]? {
        if let known = defaultsByIdentifier[identifier] { return known }
        guard let unit = try? await AudioUnitEffect.instantiate(identifier: identifier, sampleRate: sampleRate, outOfProcess: outOfProcess) else { return nil }
        let values = unit.allParameterValues()
        defaultsByIdentifier[identifier] = values
        return values
    }

    /// Drops every kept instance.
    public func removeAll() { entries = [:]; order = [] }

    /// A kept instance goes back to the saved state (or to the defaults without one) before the values apply.
    private func reset(_ unit: AudioUnitEffect, defaults: [AUParameterAddress: Double], state: Data?) {
        if state == nil { for (address, value) in defaults { unit.setParameter(address, value) } }
    }

    private func touch(_ id: DeviceID) {
        order.removeAll { $0 == id }
        order.append(id)
        while order.count > keep { entries[order.removeFirst()] = nil }
    }

    public enum ProbeError: Error, CustomStringConvertible {
        case notAPlugin(String)
        case loadFailed(String, String)
        public var description: String {
            switch self {
            case .notAPlugin(let name): "\(name) is not an Audio Unit"
            case .loadFailed(let identifier, let reason): "the Audio Unit \(identifier) did not load: \(reason)"
            }
        }
    }
}
