import AVFoundation

/// An Audio Unit found on this Mac (instrument, effect, or MIDI processor).
public struct AudioUnitInfo: Sendable {
    public let name: String
    public let manufacturer: String
    public let kind: String
    /// "type/subtype/manufacturer", four characters each. Stored in the project to find the plugin again.
    public let identifier: String
    public var isInstrument: Bool { identifier.hasPrefix("aumu") }
    public var isEffect: Bool { identifier.hasPrefix("aufx") || identifier.hasPrefix("aumf") }
    /// What a track can host it as: "instrument" (aumu), "effect" (aufx), or "music effect" (aumf, an effect
    /// that also takes the track's notes). `nil` for the other kinds (MIDI processors, generators, mixers,
    /// format converters, outputs): the mix graph does not host them.
    public var hostKind: String? {
        switch identifier.prefix(4) {
        case "aumu": "instrument"
        case "aufx": "effect"
        case "aumf": "music effect"
        default: nil
        }
    }
}

func fourCCString(_ code: FourCharCode) -> String {
    String(bytes: [UInt8((code >> 24) & 255), UInt8((code >> 16) & 255), UInt8((code >> 8) & 255), UInt8(code & 255)], encoding: .macOSRoman) ?? "????"
}

public enum AudioUnitCatalog {
    public static func list() -> [AudioUnitInfo] {
        let any = AudioComponentDescription(componentType: 0, componentSubType: 0,
                                            componentManufacturer: 0, componentFlags: 0,
                                            componentFlagsMask: 0)
        return AVAudioUnitComponentManager.shared().components(matching: any).map {
            let d = $0.audioComponentDescription
            return AudioUnitInfo(name: $0.name, manufacturer: $0.manufacturerName, kind: $0.typeName,
                                 identifier: "\(fourCCString(d.componentType))/\(fourCCString(d.componentSubType))/\(fourCCString(d.componentManufacturer))")
        }
    }
}
