import Foundation
import LoopStudioCore
import LoopStudioProject
import LoopStudioEngine

/// What a project open came back with.
public struct SessionOpened: Sendable {
    public var path: String
    /// Commands replayed from the journal after a crash.
    public var recoveredCommands: Int
    public var recoveryFailed: Bool
    public var journalTailDropped: Bool
    public var issues: [ProjectIssue]
    public var migratedFrom: Int?

    public init(path: String, recoveredCommands: Int = 0, recoveryFailed: Bool = false, journalTailDropped: Bool = false,
                issues: [ProjectIssue] = [], migratedFrom: Int? = nil) {
        self.path = path
        self.recoveredCommands = recoveredCommands
        self.recoveryFailed = recoveryFailed
        self.journalTailDropped = journalTailDropped
        self.issues = issues
        self.migratedFrom = migratedFrom
    }
}

/// The project the tools work on. Two kinds exist: `ProjectSession` edits project files on its own, and the
/// app binds its open project, so an agent's edit shows on screen and sounds at once. The tools cannot
/// tell them apart, so a script that works on files works on the running app too.
public protocol EditSession: Sendable {
    var isOpen: Bool { get async }
    var path: String? { get async }
    var packageURL: URL? { get async }

    func create(at url: URL, name: String, sampleRate: Double) async throws
    @discardableResult
    func open(at url: URL) async throws -> SessionOpened
    func save() async throws
    func project() async throws -> Project
    func isDirty() async -> Bool
    func revision() async -> Int
    func apply(_ command: Command, coalescingKey: String?) async throws
    func undo() async throws -> Bool
    func redo() async throws -> Bool

    // Hosted plugins. File mode has no running plugin: the defaults below say so, and the plugin tools load
    // their own instances (`PluginProbe`). The app answers from the instances it plays.

    /// True when the session plays the plugins itself and loads a new one on its own (the app).
    var hostsPlugins: Bool { get async }
    /// The parameters of a device's running plugin, with their values now. `nil`: no running instance.
    func livePluginParameters(track: TrackID, device: DeviceID) async -> [PluginParameterInfo]?
    /// Moves a parameter of the running plugin, as its knob does. False: no running instance.
    func setLivePluginParameter(track: TrackID, device: DeviceID, key: String, value: Double) async -> Bool
    /// The factory presets of the running plugin and the loaded one. `nil`: no running instance.
    func livePluginPresets(device: DeviceID) async -> (presets: [PluginPresetInfo], current: PluginPresetInfo?)?
    /// Loads a factory preset into the running plugin. False: no running instance or no such preset.
    func selectLivePluginPreset(device: DeviceID, number: Int) async -> Bool
    /// The project as a render must see it. The app first writes the states of its running plugins into it.
    func projectForRender() async throws -> Project
}

public extension EditSession {
    func apply(_ command: Command) async throws { try await apply(command, coalescingKey: nil) }

    var hostsPlugins: Bool { get async { false } }
    func livePluginParameters(track: TrackID, device: DeviceID) async -> [PluginParameterInfo]? { nil }
    func setLivePluginParameter(track: TrackID, device: DeviceID, key: String, value: Double) async -> Bool { false }
    func livePluginPresets(device: DeviceID) async -> (presets: [PluginPresetInfo], current: PluginPresetInfo?)? { nil }
    func selectLivePluginPreset(device: DeviceID, number: Int) async -> Bool { false }
    func projectForRender() async throws -> Project { try await project() }
}

extension ProjectSession: EditSession {}
