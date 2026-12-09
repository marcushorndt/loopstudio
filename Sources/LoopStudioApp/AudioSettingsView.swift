import LoopStudioCore
import LoopStudioEngine
import SwiftUI

/// Sound card, output channels, buffer size and MIDI devices. Opens with ⌘,.
struct AudioSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var devices: [AudioDeviceInfo] = []
    @State private var midi: [MIDIEndpointInfo] = []

    private var outputs: [AudioDeviceInfo] { devices.filter { !$0.outputs.isEmpty } }
    private var current: AudioDeviceInfo? {
        let uid = model.outputUID ?? AudioDeviceCatalog.defaultOutputUID()
        return outputs.first { $0.uid == uid }
    }

    var body: some View {
        Form {
            Section("Audio output") {
                Picker("Device", selection: Binding(get: { model.outputUID ?? "" }, set: { model.outputUID = $0.isEmpty ? nil : $0; model.outputLeft = 0; model.applyAudioSettings() })) {
                    Text("System default").tag("")
                    ForEach(outputs, id: \.uid) { Text("\($0.name) (\($0.outputs.count) out)").tag($0.uid) }
                }
                if let device = current, device.outputs.count > 2 {
                    Picker("Master out", selection: Binding(get: { model.outputLeft }, set: { model.outputLeft = $0; model.applyAudioSettings() })) {
                        ForEach(Array(stride(from: 0, to: device.outputs.count - 1, by: 2)), id: \.self) { i in
                            Text("\(device.outputs[i].name) + \(device.outputs[i + 1].name)").tag(i)
                        }
                    }
                }
                if let device = current {
                    Picker("Buffer size", selection: Binding(get: { model.bufferFrames }, set: { model.bufferFrames = $0; model.applyAudioSettings() })) {
                        Text("Device default").tag(0)
                        ForEach([32, 64, 128, 256, 512, 1024, 2048].filter { $0 >= device.bufferMin && $0 <= device.bufferMax }, id: \.self) {
                            Text("\($0) frames (\(String(format: "%.1f", Double($0) / model.sampleRate * 1000)) ms)").tag($0)
                        }
                    }
                    Text("Latency of the device: \(device.outputLatencyFrames) frames. Sample rates: \(device.sampleRates.map { "\(Int($0))" }.joined(separator: ", ")).")
                        .font(.caption).foregroundStyle(Theme.dim)
                }
            }
            Section("Metronome") {
                HStack {
                    Text("Click volume")
                    Slider(value: Binding(get: { max(-40, model.clickVolumeDb) }, set: { model.clickVolumeDb = $0 <= -39.75 ? -60 : ($0 * 2).rounded() / 2 }), in: -40...6)
                    Text(model.clickVolumeDb <= -40 ? "off" : String(format: "%+.1f dB", model.clickVolumeDb))
                        .font(.system(size: 11, design: .monospaced)).frame(width: 64, alignment: .trailing)
                }
                if let device = current, device.outputs.count > 2 {
                    Picker("Click out", selection: Binding(get: { model.clickLeft }, set: { model.clickLeft = $0; model.applyAudioSettings() })) {
                        Text("With the master").tag(-1)
                        ForEach(Array(stride(from: 0, to: device.outputs.count - 1, by: 2)), id: \.self) { i in
                            Text("\(device.outputs[i].name) + \(device.outputs[i + 1].name)").tag(i)
                        }
                    }
                }
                Text("The click never reaches a track, the master or a meter. A mic in the room still hears it from the speakers: choose your headphone pair as Click out, so only the headphones play it, like Live's Cue out.")
                    .font(.caption).foregroundStyle(Theme.dim)
            }
            Section("Direct outputs") {
                let ports = model.assignablePorts
                if let device = current, device.outputs.count > 2 {
                    ForEach(ports, id: \.id) { port in
                        Picker(port.name, selection: Binding(get: { model.portLeft(port) }, set: { model.setPortLeft(port, $0) })) {
                            ForEach(Array(stride(from: 0, to: device.outputs.count - 1, by: 2)), id: \.self) { i in
                                Text("\(device.outputs[i].name) + \(device.outputs[i + 1].name)").tag(i)
                            }
                        }
                    }
                    Text("A track set to \"Ext. Out\" plays on these channels, past the master.")
                        .font(.caption).foregroundStyle(Theme.dim)
                } else {
                    Text("This sound card has two outputs. A track set to \"Ext. Out\" plays on the master pair, past the master fader.")
                        .font(.caption).foregroundStyle(Theme.dim)
                }
            }
            Section("Audio input (recording)") {
                Text("The channels below are the default. Each audio track can choose its own under Audio From.")
                    .font(.caption).foregroundStyle(Theme.dim)
                let inputs = devices.filter { !$0.inputs.isEmpty }
                Picker("Device", selection: Binding(get: { model.inputUID ?? "" }, set: { model.inputUID = $0.isEmpty ? nil : $0; model.inputLeft = 0 })) {
                    Text("System default").tag("")
                    ForEach(inputs, id: \.uid) { Text("\($0.name) (\($0.inputs.count) in)").tag($0.uid) }
                }
                let device = inputs.first { $0.uid == (model.inputUID ?? AudioDeviceCatalog.defaultInputUID()) }
                if let device {
                    Picker("Channels", selection: Binding(get: { "\(model.inputStereo ? 1 : 0)-\(model.inputLeft)" }, set: { v in
                        let p = v.split(separator: "-"); model.inputStereo = p[0] == "1"; model.inputLeft = Int(p[1]) ?? 0
                    })) {
                        ForEach(device.inputs.indices, id: \.self) { Text("Mono: \(device.inputs[$0].name)").tag("0-\($0)") }
                        ForEach(Array(stride(from: 0, to: max(0, device.inputs.count - 1), by: 2)), id: \.self) {
                            Text("Stereo: \(device.inputs[$0].name) + \(device.inputs[$0 + 1].name)").tag("1-\($0)")
                        }
                    }
                    Text("Input latency: \(device.inputLatencyFrames) frames. A take is moved earlier by the round trip, so it lines up.")
                        .font(.caption).foregroundStyle(Theme.dim)
                }
            }
            Section("MIDI inputs") {
                if midi.isEmpty { Text("No MIDI device found").foregroundStyle(Theme.dim) }
                ForEach(midi, id: \.uniqueID) { Text("\($0.name)\($0.isOffline ? " (offline)" : "")") }
                Text("Each MIDI track chooses its device and channel in the mixer (MIDI From). Armed tracks get the notes.").font(.caption).foregroundStyle(Theme.dim)
            }
            Section("Network MIDI") {
                let network = (midi + MIDIEndpointCatalog.destinations()).filter(\.isNetwork)
                let names = Array(Set(network.map(\.name))).sorted()
                if names.isEmpty {
                    Text("No Network MIDI session is on. macOS has one built in: notes and clock travel over the network to another Mac, to Live for example, with a few milliseconds of latency on a wired network.")
                        .font(.caption).foregroundStyle(Theme.dim)
                } else {
                    ForEach(names, id: \.self) { Text("\($0) (network session)") }
                    Text("The session is a MIDI device like any other: choose it under MIDI From or MIDI To on a track, or as the clock port above.")
                        .font(.caption).foregroundStyle(Theme.dim)
                }
                Stepper("Input delay: \(model.networkMIDIDelayMs) ms", value: Binding(get: { model.networkMIDIDelayMs }, set: { model.networkMIDIDelayMs = $0 }), in: 0...200, step: 5)
                Text("Notes from a network session sound exactly this long after they were sent, so the network's jitter is hidden. Wi-Fi needs 20 to 50 ms, a cable between the Macs 5 ms. Cables and USB devices get no delay.")
                    .font(.caption).foregroundStyle(Theme.dim)
                Button("Open Audio MIDI Setup") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Audio MIDI Setup.app"))
                }
                Text("In Audio MIDI Setup: Window > Show MIDI Studio, then the Network button. Turn on a session, set \"Who may connect to me\" to Anyone, and connect the other Mac from the Directory. The steps are in docs/midi.md.")
                    .font(.caption).foregroundStyle(Theme.dim)
            }
            Section("MIDI clock out") {
                let outs = MIDIEndpointCatalog.destinations()
                Picker("Send clock to", selection: Binding(get: { model.midiClockUID ?? Int32.min }, set: { model.midiClockUID = $0 == Int32.min ? nil : $0 })) {
                    Text("Off").tag(Int32.min)
                    ForEach(outs, id: \.uniqueID) { Text($0.name).tag($0.uniqueID) }
                    if let uid = model.midiClockUID, !outs.contains(where: { $0.uniqueID == uid }) { Text("Device offline").tag(uid) }
                }
                Text("Hardware on this port follows the tempo and the transport: Start, Stop and the song position go with the clock.")
                    .font(.caption).foregroundStyle(Theme.dim)
            }
            Section("MIDI clock in") {
                Picker("Follow clock from", selection: Binding(get: { model.midiClockInUID ?? Int32.min }, set: { model.midiClockInUID = $0 == Int32.min ? nil : $0 })) {
                    Text("Off").tag(Int32.min)
                    ForEach(midi, id: \.uniqueID) { Text($0.name).tag($0.uniqueID) }
                    if let uid = model.midiClockInUID, !midi.contains(where: { $0.uniqueID == uid }) { Text("Device offline").tag(uid) }
                }
                Text("LoopStudio follows that device: Start plays from the top, Continue plays on, Stop pauses, and the tempo follows the clock every quarter note. The EXT light in the transport bar shows the clock coming in.")
                    .font(.caption).foregroundStyle(Theme.dim)
                if let clock = model.externalClock, let bpm = clock.bpm {
                    Text("Clock now: \(String(format: "%.2f", bpm)) BPM, \(clock.running ? "running" : "stopped").")
                        .font(.caption).foregroundStyle(Theme.dim)
                }
            }
            Section("Ableton Link") {
                Toggle("Link", isOn: Binding(get: { model.linkEnabled }, set: { model.linkEnabled = $0 }))
                Toggle("Start/stop sync", isOn: Binding(get: { model.linkStartStop }, set: { model.linkStartStop = $0 }))
                Text(model.linkEnabled
                     ? "Sharing the tempo and the beat grid with \(model.linkPeers) other app\(model.linkPeers == 1 ? "" : "s") on the network. A tempo change here reaches them, theirs reaches the project. Play starts on the shared bar. With start/stop sync, play and stop are shared too."
                     : "Link shares the tempo and the beat grid with Live, Push and other Link apps on the same network. The Link button in the transport bar turns it on.")
                    .font(.caption).foregroundStyle(Theme.dim)
            }
            Section("Plugins") {
                Toggle("Run plugins in a separate process", isOn: Binding(
                    get: { model.host.outOfProcess },
                    set: { model.host.outOfProcess = $0; UserDefaults.standard.set($0, forKey: "pluginsOutOfProcess") }))
                Text("A plugin that crashes then cannot take LoopStudio down. It costs a little latency and CPU. Applies to plugins loaded from now on; reopen the project for the ones already loaded.")
                    .font(.caption).foregroundStyle(Theme.dim)
            }
            Section {
                Button("Rescan Devices") { rescan() }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 420)
        .onAppear { rescan() }
    }

    private func rescan() {
        devices = AudioDeviceCatalog.devices()
        midi = MIDIEndpointCatalog.sources()
    }
}
