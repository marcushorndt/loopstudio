import LoopStudioCore
import LoopStudioEngine
import SwiftUI

/// One knob of a built-in device, wired to the project: its value, undo, the automation menu, MIDI Learn,
/// and the tempo switch of a synced knob.
struct ParamKnob: View {
    @Environment(AppModel.self) private var model
    @Environment(\.enclosingRacks) private var racks
    let track: Track
    let device: DeviceSlot
    let spec: EffectSpec
    let key: String
    var tint: Color = Theme.accent

    var body: some View {
        // While the transport runs, an automated knob redraws ten times a second, so its mark follows the curve.
        let moves = spec.param(key).map { model.mayAutomate(track, node: device.id.rawValue, parameter: $0.key) } ?? false
        TimelineView(.animation(minimumInterval: 0.1, paused: !(model.transportPlaying && moves))) { _ in knob }
    }

    @ViewBuilder private var knob: some View {
        if let free = spec.param(key) {
            // A synced knob shows its note value instead of the free value.
            let synced = free.syncable && (device.params[free.syncKey] ?? 0) >= 0.5
            let param = synced ? spec.param(free.divisionKey) ?? free : free
            let address = ParameterAddress(node: device.id.rawValue, parameter: param.key)
            // A knob a macro drives shows the macro's value and takes no drag; the badge leads to the mapping.
            let driven = model.macroDriving(address, on: track)
            let knob = Knob(param: param, value: driven?.value ?? (device.params[param.key] ?? param.def), tint: tint,
                            onChange: { model.setDeviceParam(track.id, device.id, param.key, param.clamp($0)) },
                            onReset: { model.setDeviceParam(track.id, device.id, param.key, nil) },
                            automation: param.fixed ? nil : automation(param),
                            macros: param.fixed ? nil : model.knobMacros(address, racks: racks, on: track),
                            automated: param.fixed ? nil : model.automatedValue(track, address),
                            sync: free.syncable ? KnobSync(synced: synced, unit: free.unit) {
                                model.setDeviceParam(track.id, device.id, free.syncKey, synced ? 0 : 1)
                            } : nil,
                            attachment: { model.attachment(param: param, value: device.params[param.key] ?? param.def, device: device, track: track) })
            .allowsHitTesting(driven == nil)
            .overlay(alignment: .topTrailing) { if let driven { MacroBadge(track: track, address: address, driving: driven) } }
            .midiLearnable(.deviceParam(track.id, device.id, param.key))
            // A fixed parameter (a look-ahead) takes no macro: it sets the latency the plan is compiled with.
            if param.fixed { knob.hint("\(param.name) sets the latency of this device. It cannot be automated or mapped to a macro.") }
            else { knob.macroMappable(address, track: track) }
        }
    }

    private func automation(_ param: EffectParam) -> KnobAutomation {
        model.knobAutomation(track, ParameterAddress(node: device.id.rawValue, parameter: param.key))
    }
}

/// A named group of knobs on an instrument, like the sections printed on a hardware panel: a title and a
/// faint box. The panels place these in a grid of two rows, wide and narrow groups side by side.
struct KnobSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title.uppercased()).font(.system(size: 8.5, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.dim)
                .lineLimit(1).padding(.leading, 6).padding(.top, 3)
            HStack(alignment: .top, spacing: 0) { content() }
                .padding(.horizontal, 2).padding(.bottom, 2)
        }
        // Every section is the same height, so the rows of every device line up.
        .frame(height: DeviceLayout.sectionHeight, alignment: .top)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line.opacity(0.7), lineWidth: 1))
    }
}

/// The measures every device card shares, so instruments and effects are one height and their top knobs line up.
enum DeviceLayout {
    /// The gap between the groups of a panel.
    static let groupGap: CGFloat = 6
    /// One `KnobSection`: its title and one row of knobs.
    static let sectionHeight: CGFloat = 90
    /// The body of every device: two rows of sections. A display beside the sections takes the same height.
    static let bodyHeight: CGFloat = sectionHeight * 2 + groupGap
    /// A device card: its header row, the body and the card padding.
    static let cardHeight: CGFloat = 20 + 6 + bodyHeight + 16
    /// The inspector on the device view: one card high plus the chain's padding. It never resizes there,
    /// so no empty room sits under the devices.
    static let panelHeight: CGFloat = cardHeight + 20
}

private let groupGap = DeviceLayout.groupGap

/// The knobs of an effect in its titled groups: a row's groups side by side, the rows under each other.
struct GroupedKnobs: View {
    let track: Track
    let device: DeviceSlot
    let spec: EffectSpec

    var body: some View {
        // A group can belong to one setting of a knob (the procedure of the cutter): only that one shows.
        // The sidechain's gain, filters and Listen only matter with a source: without one the group stays away.
        let groups = spec.groups.filter { $0.shown(device.params, spec: spec) && ($0.title != "Sidechain" || device.sidechain != nil) }
        let rows = Array(Set(groups.map(\.row))).sorted()
        VStack(alignment: .leading, spacing: groupGap) {
            ForEach(rows, id: \.self) { row in
                HStack(alignment: .top, spacing: groupGap) {
                    ForEach(groups.filter { $0.row == row }, id: \.self) { group in
                        KnobSection(title: group.title) {
                            ForEach(group.keys, id: \.self) { ParamKnob(track: track, device: device, spec: spec, key: $0) }
                        }
                    }
                }
            }
        }
    }
}

/// The panel of a built-in instrument: a view of its own per instrument, a plain knob row for any other.
struct InstrumentView: View {
    let track: Track
    let device: DeviceSlot
    let spec: EffectSpec

    var body: some View {
        switch device.identifier {
        case "acid": AcidBassView(track: track, device: device, spec: spec)
        case "drum808": Drum808View(track: track, device: device, spec: spec)
        case "dx7": DX7View(track: track, device: device, spec: spec)
        case "drone": DroneView(track: track, device: device, spec: spec)
        default:
            if !spec.groups.isEmpty {
                GroupedKnobs(track: track, device: device, spec: spec)
            } else {
                KnobSection(title: spec.name) {
                    ForEach(spec.shownParams, id: \.key) { ParamKnob(track: track, device: device, spec: spec, key: $0.key) }
                }
            }
        }
    }
}

// MARK: Acid Bass

private let acidTint = Color(red: 0.98, green: 0.62, blue: 0.22)

struct AcidBassView: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let device: DeviceSlot
    let spec: EffectSpec

    private func knob(_ key: String) -> some View { ParamKnob(track: track, device: device, spec: spec, key: key, tint: acidTint) }

    /// The scope, the oscillator and accent/slide in the top row, the wide filter group under them, and the
    /// output at the right, as on every instrument.
    var body: some View {
        HStack(alignment: .top, spacing: groupGap) {
            VStack(alignment: .leading, spacing: groupGap) {
                HStack(alignment: .top, spacing: groupGap) {
                    AcidScope(device: device)
                        .frame(width: 150, height: 80)
                        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line.opacity(0.7), lineWidth: 1))
                        .hint("The filter as it sounds: the curve follows the envelope and the accent. Orange: the cutoff knob.")
                    KnobSection(title: "Oscillator") { knob("wave"); knob("tune"); knob("sub") }
                    KnobSection(title: "Accent · Slide") { knob("accent"); knob("slide") }
                        .hint("Accent: a note at velocity \(BuiltInInstruments.accentVelocity) or more is louder, with a filter kick. Slide: a note that overlaps the one before glides to it.")
                }
                KnobSection(title: "Filter") { knob("cutoff"); knob("resonance"); knob("envMod"); knob("keyTrack"); knob("decay") }
            }
            KnobSection(title: "Out") { knob("drive"); knob("volume") }
        }
    }
}

struct AcidScope: View {
    @Environment(AppModel.self) private var model
    let device: DeviceSlot

    var body: some View {
        let synth = model.engine.builtInInstrument(device.id)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: synth == nil)) { _ in
            Canvas { ctx, size in
                let knobCutoff = device.params["cutoff"] ?? 700
                let resonance = device.params["resonance"] ?? 0.65
                let live = synth.map { Double($0.telemetryValue(0)) } ?? knobCutoff
                let level = synth.map { Double($0.telemetryValue(1)) } ?? 0
                let gate = (synth?.telemetryValue(2) ?? 0) > 0.5
                let accent = (synth?.telemetryValue(3) ?? 0) > 0.5
                let plot = CGRect(x: 0, y: 0, width: size.width, height: size.height - 14)
                ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: Theme.radius + 1), with: .color(.black.opacity(0.35)))
                // Octave lines from 20 Hz to 20 kHz.
                for k in 1..<10 {
                    let x = plot.width * CGFloat(k) / 10
                    ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: plot.height)) }, with: .color(.white.opacity(0.06)), lineWidth: 1)
                }
                func curve(_ cutoff: Double) -> Path {
                    var p = Path()
                    for i in 0...Int(plot.width) {
                        let x = CGFloat(i)
                        let f = 20 * pow(2, Double(x / plot.width) * 10)
                        let ratio = f / max(20, cutoff)
                        var mag = 1 / (1 + pow(ratio, 8)).squareRoot()
                        let bump = log2(ratio)
                        mag *= 1 + resonance * resonance * 9 * exp(-bump * bump * 10)
                        let db = max(-42, min(18, 20 * log10(max(mag, 1e-6))))
                        let y = plot.height * CGFloat((18 - db) / 60)
                        if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                    }
                    return p
                }
                ctx.stroke(curve(knobCutoff), with: .color(acidTint.opacity(0.35)), lineWidth: 1)
                var fill = curve(live)
                fill.addLine(to: CGPoint(x: plot.width, y: plot.height)); fill.addLine(to: CGPoint(x: 0, y: plot.height)); fill.closeSubpath()
                ctx.fill(fill, with: .color(acidTint.opacity(0.08 + 0.25 * min(1, level * 2))))
                ctx.stroke(curve(live), with: .color(acidTint.opacity(0.55 + 0.45 * min(1, level * 2))), lineWidth: 1.5)
                // The level bar and the two lights.
                let barY = size.height - 9
                ctx.fill(Path(roundedRect: CGRect(x: 4, y: barY, width: plot.width - 48, height: 4), cornerRadius: 2), with: .color(.white.opacity(0.08)))
                ctx.fill(Path(roundedRect: CGRect(x: 4, y: barY, width: (plot.width - 48) * CGFloat(min(1, level)), height: 4), cornerRadius: 2), with: .color(acidTint))
                func light(_ x: CGFloat, _ on: Bool, _ text: String) {
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: barY - 1, width: 6, height: 6)), with: .color(on ? Theme.automationDot : .white.opacity(0.12)))
                    ctx.draw(Text(text).font(.system(size: 7, weight: .semibold)).foregroundStyle(Theme.dim), at: CGPoint(x: x + 9, y: barY + 2), anchor: .leading)
                }
                light(plot.width - 40, gate, "GATE")
                light(plot.width - 14, accent, "ACC")
            }
        }
    }
}

// MARK: 808 Drums

private let drumTint = Color(red: 0.93, green: 0.33, blue: 0.30)

struct Drum808View: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let device: DeviceSlot
    let spec: EffectSpec
    @State private var selected = 0

    private var pad: BuiltInInstruments.DrumPad { BuiltInInstruments.drumPads[min(selected, BuiltInInstruments.drumPads.count - 1)] }

    private func knob(_ key: String) -> some View { ParamKnob(track: track, device: device, spec: spec, key: key, tint: drumTint) }

    /// The pads on the left. Then two rows: the pad's own knobs (and a second group when the pad has more,
    /// like the clap's tail and noise), the pad's random knobs under them. The kit output sits at the right.
    var body: some View {
        HStack(alignment: .top, spacing: groupGap) {
            DrumPadGrid(track: track, device: device, selected: $selected) { note in model.auditionNote(note, on: track.id) }
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: groupGap) {
                HStack(alignment: .top, spacing: groupGap) {
                    KnobSection(title: "\(pad.name) · \(MIDIControl.noteName(pad.notes[0]))") {
                        ForEach(pad.params, id: \.self) { knob($0) }
                    }
                    .id(pad.key)
                    if !pad.more.isEmpty {
                        KnobSection(title: pad.moreTitle) { ForEach(pad.more, id: \.self) { knob($0) } }
                            .id(pad.key + "-more")
                    }
                }
                if !pad.random.isEmpty {
                    KnobSection(title: "Random") { ForEach(pad.random, id: \.self) { knob($0) } }
                        .id(pad.key + "-random")
                        .hint("Chance per clap: its timing and level, its shape, its tune, its filter, its place left or right")
                }
            }
            KnobSection(title: "Kit · Out") { ForEach(BuiltInInstruments.drumKitParams, id: \.self) { knob($0) } }
        }
    }
}

/// The afterglow of the pad lights: a hit lights the pad in full and fades over a quarter second.
private final class PadFlashes {
    private var last: [Date?] = Array(repeating: nil, count: 16)

    func level(pad: Int, lit: Bool, voice: Double, at now: Date) -> Double {
        if lit { last[pad] = now }
        let glow = last[pad].map { max(0, 1 - now.timeIntervalSince($0) / 0.25) } ?? 0
        return max(glow, min(1, voice))
    }

    static func isSet(_ mask: (low: UInt64, high: UInt64), _ pitch: Int) -> Bool {
        pitch < 64 ? mask.low & (1 << UInt64(pitch)) != 0 : mask.high & (1 << UInt64(pitch - 64)) != 0
    }
}

private struct DrumPadGrid: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let device: DeviceSlot
    @Binding var selected: Int
    let play: (UInt8) -> Void
    /// When each pad last got a note, from the clips or live: the light holds for a moment, so a short hit shows.
    @State private var flashes = PadFlashes()

    var body: some View {
        let synth = model.engine.builtInInstrument(device.id)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: synth == nil)) { context in
            let held = model.engine.heldNotes(track: track.id)
            let now = context.date
            Grid(horizontalSpacing: 3, verticalSpacing: 3) {
                ForEach(0..<3, id: \.self) { row in
                    GridRow {
                        ForEach(0..<4, id: \.self) { column in
                            let i = row * 4 + column
                            let pad = BuiltInInstruments.drumPads[i]
                            let lit = pad.notes.contains { PadFlashes.isSet(held, Int($0)) }
                            let level = flashes.level(pad: i, lit: lit, voice: Double(synth?.telemetryValue(i) ?? 0), at: now)
                            padButton(pad, index: i, level: level)
                        }
                    }
                }
            }
        }
    }

    private func padButton(_ pad: BuiltInInstruments.DrumPad, index i: Int, level: Double) -> some View {
        Button {
            selected = i
            play(pad.notes[0])
        } label: {
            VStack(spacing: 1) {
                Text(pad.name).font(.system(size: 9, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                Text(MIDIControl.noteName(pad.notes[0])).font(.system(size: 8, design: .monospaced)).foregroundStyle(Theme.dim)
            }
            .frame(width: 50, height: 28)
            .background(
                RoundedRectangle(cornerRadius: Theme.radius + 1)
                    .fill(drumTint.opacity(0.12 + 0.75 * min(1, level)))
            )
            .overlay(RoundedRectangle(cornerRadius: Theme.radius + 1).stroke(selected == i ? Theme.text : Theme.line, lineWidth: selected == i ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hint("\(pad.name): plays on \(pad.notes.map { MIDIControl.noteName($0) }.joined(separator: ", ")). Click to hear it and to show its knobs.")
    }
}

extension AppModel {
    /// A short note on one track, for the pads of an instrument. It plays whatever the track is armed for.
    func auditionNote(_ pitch: UInt8, on track: TrackID, velocity: UInt8 = 110) {
        engine.sendLiveMIDI(track: track, 0x90, pitch, velocity)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            engine.sendLiveMIDI(track: track, 0x80, pitch, 0)
        }
    }

    /// The name a pitch has on a track, when the track's instrument is a drum kit: "Kick", "Snare"...
    func drumNames(ofTrack track: TrackID?) -> [Int: String] {
        guard let track, let t = project.track(track) else { return [:] }
        let kit = t.devices.first { !$0.bypassed && $0.format == "builtin" && BuiltInEffects.spec($0.identifier)?.isInstrument == true }
        guard kit?.identifier == "drum808" else { return [:] }
        var names: [Int: String] = [:]
        for pad in BuiltInInstruments.drumPads { for note in pad.notes { names[Int(note)] = pad.name } }
        return names
    }
}

// MARK: Drone

/// The Drone: the sound groups on the left, the three mod oscillators and their patch view on the right.
struct DroneView: View {
    let track: Track
    let device: DeviceSlot
    let spec: EffectSpec

    private func section(_ title: String) -> some View {
        let keys = spec.groups.first { $0.title == title }?.keys ?? []
        return KnobSection(title: title) {
            ForEach(keys, id: \.self) { ParamKnob(track: track, device: device, spec: spec, key: $0) }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: groupGap) {
            VStack(alignment: .leading, spacing: groupGap) {
                HStack(alignment: .top, spacing: groupGap) { section("Oscillators"); section("Layers"); section("Filter"); section("Filter 2") }
                HStack(alignment: .top, spacing: groupGap) { section("Envelope"); section("Motion"); section("Output") }
            }
            VStack(alignment: .leading, spacing: groupGap) {
                section("Mod 1")
                section("Mod 2")
            }
            VStack(alignment: .leading, spacing: groupGap) {
                section("Mod 3")
                DronePatchView(device: device)
                    .frame(height: DeviceLayout.sectionHeight)
                    .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line.opacity(0.7), lineWidth: 1))
                    .hint("The patch: M1 to M3 move as they sound. A line runs to each destination, thicker for more amount, dashed for a negative one. A curve between oscillators drives a rate or a depth.")
            }
        }
    }
}

/// The three mod oscillators as moving dots and their routes as lines: to a sound destination on the right,
/// or to another oscillator (its rate or depth) as a curve on the left.
struct DronePatchView: View {
    @Environment(AppModel.self) private var model
    let device: DeviceSlot

    private func p(_ key: String, _ def: Double) -> Double { device.params[key] ?? def }

    var body: some View {
        let synth = model.engine.builtInInstrument(device.id)
        let targets = BuiltInInstruments.droneModTargets
        // Every route that does something: source oscillator, destination index, amount.
        let routes: [(Int, Int, Double)] = (0..<3).flatMap { i in
            ["A", "B"].compactMap { r -> (Int, Int, Double)? in
                let d = Int(p("m\(i + 1)Dest\(r)", 0).rounded()), a = p("m\(i + 1)Amt\(r)", 0)
                return d > 0 && a != 0 ? (i, d, a) : nil
            }
        }
        let soundTargets = Array(Set(routes.map(\.1).filter { $0 < 12 })).sorted()
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: synth == nil)) { _ in
            Canvas { ctx, size in
                let nodeX: CGFloat = 34, labelX = size.width - 8
                func nodeY(_ i: Int) -> CGFloat { 14 + CGFloat(i) * (size.height - 28) / 2 }
                func targetY(_ k: Int) -> CGFloat {
                    soundTargets.count == 1 ? size.height / 2 : 10 + CGFloat(k) * (size.height - 20) / CGFloat(max(1, soundTargets.count - 1))
                }
                for (src, dest, amt) in routes {
                    var path = Path()
                    let from = CGPoint(x: nodeX + 7, y: nodeY(src))
                    if dest >= 12 {
                        let other = (dest - 12) % 3
                        let to = CGPoint(x: nodeX - 7, y: nodeY(other))
                        path.move(to: CGPoint(x: nodeX - 7, y: nodeY(src)))
                        path.addQuadCurve(to: to, control: CGPoint(x: 4, y: (nodeY(src) + to.y) / 2))
                    } else if let k = soundTargets.firstIndex(of: dest) {
                        let to = CGPoint(x: labelX - 62, y: targetY(k))
                        path.move(to: from)
                        path.addCurve(to: to, control1: CGPoint(x: from.x + 40, y: from.y), control2: CGPoint(x: to.x - 40, y: to.y))
                    }
                    let width = 0.8 + abs(amt) * 2.4
                    ctx.stroke(path, with: .color(Theme.accent.opacity(0.75)),
                               style: StrokeStyle(lineWidth: width, lineCap: .round, dash: amt < 0 ? [3, 3] : []))
                }
                for i in 0..<3 {
                    let v = CGFloat(synth?.telemetryValue(2 + i) ?? 0)
                    let c = CGPoint(x: nodeX, y: nodeY(i))
                    let r: CGFloat = 7
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                             with: .color(Theme.accent.opacity(0.25 + 0.6 * Double(abs(v)))))
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(Theme.accent), lineWidth: 1)
                    ctx.draw(Text("M\(i + 1)").font(.system(size: 8, weight: .semibold)).foregroundStyle(Theme.text), at: c)
                    // The value as a small bar right of the node.
                    let bar = CGRect(x: c.x + r + 3, y: c.y - 1.5, width: max(1, 18 * (v + 1) / 2), height: 3)
                    ctx.fill(Path(bar), with: .color(Theme.dim))
                }
                for (k, t) in soundTargets.enumerated() {
                    ctx.draw(Text(targets[t]).font(.system(size: 9)).foregroundStyle(Theme.text),
                             at: CGPoint(x: labelX, y: targetY(k)), anchor: .trailing)
                }
                if routes.isEmpty {
                    ctx.draw(Text("Set a Dest and an Amount to patch").font(.system(size: 9)).foregroundStyle(Theme.dim),
                             at: CGPoint(x: size.width / 2 + 20, y: size.height / 2))
                }
            }
        }
    }
}
