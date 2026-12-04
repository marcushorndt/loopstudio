import LoopStudioCore
import LoopStudioEngine
import SwiftUI

/// dB to meter position: -60 dB at the bottom, +6 dB at the top.
func meterPosition(linear: Float) -> Double {
    guard linear > 0.000_001 else { return 0 }
    return min(1, max(0, (20 * log10(Double(linear)) + 60) / 66))
}

struct LevelBar: View {
    let level: Float
    var horizontal = false

    var body: some View {
        GeometryReader { geo in
            let p = meterPosition(linear: level)
            ZStack(alignment: horizontal ? .leading : .bottom) {
                Rectangle().fill(Color.black.opacity(0.5))
                Rectangle()
                    .fill(LinearGradient(colors: [.green, .green, .yellow, .red], startPoint: horizontal ? .leading : .bottom,
                                         endPoint: horizontal ? .trailing : .top))
                    .frame(width: horizontal ? geo.size.width * p : nil, height: horizontal ? nil : geo.size.height * p)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 2))
    }
}

/// Left and right meters side by side, with a peak line that holds for a moment and a clip light that stays
/// on once a channel reached 0 dBFS, until it is clicked.
///
/// The bars are Core Animation layers in an AppKit view that reads the levels on its own display link. A
/// SwiftUI meter in a `TimelineView` changed the view graph 30 times a second, and every change laid out the
/// whole window: the app used a third of a core while it stood still. Layers that move do not lay out.
struct StereoMeter: View {
    @Environment(AppModel.self) private var model
    /// The track, or nil for the master.
    let track: TrackID?
    /// Shows -inf, -12, -6, 0 marks beside the bars (the master).
    var scale = false

    var body: some View {
        HStack(spacing: scale ? 3 : 0) {
            MeterLayers(read: { [weak model] in model?.meterLevels(track: track) ?? (0, 0) })
            if scale { marks }
        }
        .hint(scale ? "Master level, left and right. The red light stays on after a clip; click to reset it." : "Level, left and right. The red light stays on after a clip; click to reset it.")
    }

    /// dB marks along the bar.
    private var marks: some View {
        GeometryReader { geo in
            ForEach([0, -6, -12, -24, -48], id: \.self) { db in
                let p = meterPosition(linear: Float(pow(10, Double(db) / 20)))
                Text(db == 0 ? "0" : "\(db)").font(.system(size: 7, design: .monospaced)).foregroundStyle(Theme.dim)
                    .position(x: 8, y: geo.size.height * (1 - p))
            }
        }
        .frame(width: 16)
    }}

private struct MeterLayers: NSViewRepresentable {
    let read: @MainActor () -> (left: Float, right: Float)

    func makeNSView(context: Context) -> MeterView { MeterView(read: read) }
    func updateNSView(_ view: MeterView, context: Context) { view.read = read }
}

/// The two bars of a meter. The display link runs only while the view is in a window.
final class MeterView: NSView {
    var read: @MainActor () -> (left: Float, right: Float)
    private let bars = [Bar(), Bar()]
    private var link: CADisplayLink?
    /// The last drawn state, in points, so a still meter changes no layer.
    private var shown: [CGFloat] = [-1, -1, -1, -1]
    private var hold: [(level: Float, at: TimeInterval)] = [(0, 0), (0, 0)]
    private var clipped = [false, false]

    private final class Bar {
        let root = CALayer(), gradient = CAGradientLayer(), mask = CALayer(), peak = CALayer(), clip = CALayer()
        init() {
            root.backgroundColor = NSColor.black.withAlphaComponent(0.5).cgColor
            root.cornerRadius = 1.5
            root.masksToBounds = true
            gradient.colors = [NSColor.systemGreen, .systemGreen, .systemYellow, .systemRed].map(\.cgColor)
            gradient.startPoint = CGPoint(x: 0.5, y: 0)
            gradient.endPoint = CGPoint(x: 0.5, y: 1)
            mask.backgroundColor = NSColor.black.cgColor
            gradient.mask = mask
            clip.backgroundColor = NSColor.systemRed.cgColor
            clip.isHidden = true
            [gradient, peak, clip].forEach(root.addSublayer)
        }
    }

    init(read: @escaping @MainActor () -> (left: Float, right: Float)) {
        self.read = read
        super.init(frame: .zero)
        wantsLayer = true
        bars.forEach { layer?.addSublayer($0.root) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        let l = displayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        l.add(to: .main, forMode: .common)
        link = l
    }

    override func layout() {
        super.layout()
        let w = max(1, (bounds.width - 1) / 2)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.root.frame = CGRect(x: CGFloat(i) * (w + 1), y: 0, width: w, height: bounds.height)
            bar.gradient.frame = bar.root.bounds
            bar.clip.frame = CGRect(x: 0, y: bounds.height - 4, width: w, height: 4)
        }
        CATransaction.commit()
        shown = [-1, -1, -1, -1]
        tick()
    }

    /// A click clears the clip lights.
    override func mouseDown(with event: NSEvent) {
        clipped = [false, false]
        bars.forEach { $0.clip.isHidden = true }
    }

    @objc private func tick() {
        let levels = MainActor.assumeIsolated { read() }
        let now = ProcessInfo.processInfo.systemUptime
        let h = bounds.height
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (i, level) in [levels.left, levels.right].enumerated() {
            if level >= hold[i].level || now - hold[i].at > 1.2 { hold[i] = (level, now) }
            let bar = bars[i], w = bar.root.bounds.width
            let fill = (h * meterPosition(linear: level)).rounded()
            let peak = (h * meterPosition(linear: hold[i].level)).rounded()
            if fill != shown[2 * i] {
                bar.mask.frame = CGRect(x: 0, y: 0, width: w, height: fill)
                shown[2 * i] = fill
            }
            if peak != shown[2 * i + 1] {
                bar.peak.frame = CGRect(x: 0, y: max(0, peak - 1.5), width: w, height: 1.5)
                bar.peak.backgroundColor = (peak >= h * 0.98 ? NSColor.systemRed : NSColor(Theme.text).withAlphaComponent(0.9)).cgColor
                bar.peak.isHidden = peak <= 0
                shown[2 * i + 1] = peak
            }
            if level >= 1, !clipped[i] { clipped[i] = true; bar.clip.isHidden = false }
        }
        CATransaction.commit()
    }
}

/// Vertical fader. The scale puts 0 dB at 71 % of the travel and +6 dB at the top.
struct Fader: View {
    let db: Double
    let onChange: (Double) -> Void
    @State private var startPosition: Double?

    static func position(db: Double) -> Double { min(1, max(0, (pow(10, db / 20) / 2).squareRoot())) }
    static func db(position p: Double) -> Double { p <= 0.003 ? -96 : 20 * log10(p * p * 2) }

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let y = h * (1 - Self.position(db: db))
            ZStack(alignment: .top) {
                Capsule().fill(Color.black.opacity(0.6)).frame(width: 4).frame(maxWidth: .infinity)
                RoundedRectangle(cornerRadius: 2)
                    .fill(LinearGradient(colors: [Theme.text.opacity(0.95), Theme.text.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                    .overlay(Rectangle().fill(.black.opacity(0.7)).frame(height: 1))
                    .frame(width: 26, height: 14)
                    .offset(y: min(max(0, y - 7), h - 14))
            }
            .contentShape(Rectangle())
            // The fader moves with the hand from where it is, like Live: a click does not jump it.
            .gesture(DragGesture(minimumDistance: 1).onChanged { g in
                if startPosition == nil { startPosition = Self.position(db: db) }
                onChange(Self.db(position: min(max(0, (startPosition ?? 0) - g.translation.height / h), 1)))
            }.onEnded { _ in startPosition = nil })
            .simultaneousGesture(TapGesture(count: 2).onEnded { onChange(0) })
        }
    }
}

/// The pan control: a line with a center mark and a handle. A drag moves the handle from where it is, like
/// the fader; a double-click centers it. A system slider takes the clicks itself, so it cannot do that.
struct PanSlider: View {
    let pan: Double
    let onChange: (Double) -> Void
    @State private var startPan: Double?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let x = (pan + 1) / 2 * w
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line).frame(height: 3).frame(maxHeight: .infinity)
                Rectangle().fill(Theme.dim).frame(width: 1, height: 7).offset(x: w / 2 - 0.5)
                Circle().fill(Theme.text).frame(width: 9, height: 9).offset(x: min(max(0, x - 4.5), w - 9))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1).onChanged { g in
                if startPan == nil { startPan = pan }
                onChange(min(1, max(-1, (startPan ?? 0) + g.translation.width / w * 2)))
            }.onEnded { _ in startPan = nil })
            .simultaneousGesture(TapGesture(count: 2).onEnded { onChange(0) })
        }
        .frame(height: 12)
    }
}

/// A mixer strip: pan, fader with meter, and the mute and solo buttons.
struct MixerStrip: View {
    /// Room for Audio From, the monitor buttons and Audio To.
    static let ioHeight: CGFloat = 92
    /// The send knobs: rows of four, each 42 points high.
    /// Three 36 pt knobs fit the 128 pt strip with its padding; a fourth would cover the next strip.
    static let sendsPerRow = 3
    static func sendsHeight(_ returns: Int) -> CGFloat {
        returns == 0 ? 0 : CGFloat((returns + sendsPerRow - 1) / sendsPerRow) * 46 - 4
    }
    @Environment(AppModel.self) private var model
    let track: Track
    let isMaster: Bool
    let width: CGFloat

    var body: some View {
        VStack(spacing: 5) {
            PanSlider(pan: track.pan) { model.apply(.setPan(id: track.id, pan: $0), key: "pan\(track.id)") }
                .midiLearnable(.pan(track.id))
                .contextMenu { Button("Center") { model.apply(.setPan(id: track.id, pan: 0)) } }
                .hint("Pan. Drag to pan, double-click to center.")

            // Every strip has the same rows at the same heights, so faders line up across the mixer.
            let returns = model.project.tracks.filter { $0.kind == .returnTrack }
            // The sends as knobs, like Live: one per return track, three to a row.
            HStack(alignment: .top, spacing: 0) {
                if !isMaster && track.kind != .returnTrack {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 4), count: min(Self.sendsPerRow, max(1, returns.count))),
                              alignment: .leading, spacing: 4) {
                        ForEach(returns, id: \.id) { ret in SendKnob(track: track, ret: ret) }
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(height: Self.sendsHeight(returns.count), alignment: .top)

            Group {
                if isMaster {
                    MasterOutputSection()
                } else {
                    TrackIOSection(track: track)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Self.ioHeight, alignment: .top)

            HStack(spacing: 6) {
                Fader(db: track.volumeDb) { model.apply(.setVolume(id: track.id, db: $0), key: "vol\(track.id)") }
                    .frame(width: 44, height: 100)
                    .hint("\(track.name) volume: \(track.volumeDb <= -90 ? "-inf" : String(format: "%.1f dB", track.volumeDb)). Drag; double-click sets 0 dB.")
                    .midiLearnable(.volume(track.id))
                StereoMeter(track: isMaster ? nil : track.id, scale: isMaster)
                    .frame(width: isMaster ? 30 : 11, height: 100)
            }

            Text(track.volumeDb <= -90 ? "-inf" : String(format: "%.1f dB", track.volumeDb))
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.dim)

            HStack(spacing: 4) {
                if !isMaster {
                    toggle("S", on: track.solo, tint: Theme.track(5)) {
                        model.toggleSolo(track)
                    }
                    .hint("Solo this track only. ⌘-click adds it to the soloed tracks.")
                    .midiLearnable(.solo(track.id))
                    toggle("M", on: track.mute, tint: Theme.accent) {
                        model.apply(.setMute(id: track.id, mute: !track.mute))
                    }
                    .midiLearnable(.mute(track.id))
                    if track.kind == .audio || track.kind == .midi {
                        toggle("●", on: model.armedTracks.contains(track.id), tint: .red) { model.toggleArm(track.id) }
                            .hint("Arm this track only: it records and plays the MIDI keyboard. ⌘-click adds it to the armed tracks.")
                            .midiLearnable(.arm(track.id))
                    }
                }
            }
            .frame(height: 22)
        }
        .padding(6)
        .frame(width: width)
        .background(model.selectedTrack == track.id ? Theme.panelRaised : Theme.panel, in: RoundedRectangle(cornerRadius: Theme.radius))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(model.selectedTrack == track.id ? Theme.text.opacity(0.35) : Theme.line, lineWidth: 1))
        .onTapGesture { model.focusTrack(track.id) }
        .contextMenu {
            Button("Reset Volume to 0 dB") { model.apply(.setVolume(id: track.id, db: 0)) }
            Button("Center Pan") { model.apply(.setPan(id: track.id, pan: 0)) }
            Divider()
            Button(model.isLaneShown(track, ParameterAddress(node: track.id.rawValue, parameter: "volume")) ? "Hide Volume Automation" : "Show Volume Automation") {
                model.toggleLaneAndReveal(track, ParameterAddress(node: track.id.rawValue, parameter: "volume"))
            }
            Button(model.isLaneShown(track, ParameterAddress(node: track.id.rawValue, parameter: "pan")) ? "Hide Pan Automation" : "Show Pan Automation") {
                model.toggleLaneAndReveal(track, ParameterAddress(node: track.id.rawValue, parameter: "pan"))
            }
            Divider()
            if !isMaster { TrackMenuItems(track: track) }
        }
        .dropDestination(for: String.self) { items, _ in drop(items) }
    }

    private func drop(_ items: [String]) -> Bool {
        return model.dropDevices(items, on: track.id)
    }

    /// For mute, the lit state means "audible", as in Live (the activator).
    private func toggle(_ label: String, on: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 11, weight: .bold)).frame(width: 34, height: 22)
                .foregroundStyle(on ? tint : Theme.dim)
                .background(on ? tint.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: Theme.radius))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(on ? tint.opacity(0.55) : Theme.line, lineWidth: 1))
                // A clear background takes no clicks; the whole frame must, not only the letter.
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The master's "Audio To": the output pair of the sound card. The device itself is chosen in Settings > Audio.
struct MasterOutputSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Audio To").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.dim)
            let names = model.outputChannelNames
            Picker("", selection: Binding(get: { model.outputLeft }, set: { model.outputLeft = $0; model.applyAudioSettings() })) {
                if names.count < 2 {
                    Text(names.isEmpty ? "No output" : names[0]).tag(model.outputLeft)
                } else {
                    ForEach(Array(stride(from: 0, to: names.count - 1, by: 2)), id: \.self) { i in
                        Text(pairName(names, i)).tag(i)
                    }
                    if model.outputLeft + 1 >= names.count { Text("\(model.outputLeft + 1)/\(model.outputLeft + 2) (not on this device)").tag(model.outputLeft) }
                }
            }
            .labelsHidden().controlSize(.mini)
            .hint(names.count < 2 ? "The playback device has no stereo pair. Choose a device in Settings > Audio."
                  : "The sound card pair the master plays on. The device is chosen in Settings > Audio.")
            Button {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } label: {
                Text(deviceName).font(.system(size: 9)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            .buttonStyle(.plain).hint("The playback device. Click to open the audio settings.")
        }
    }

    /// "1/2", or the driver's names when they say more than numbers.
    private func pairName(_ names: [String], _ i: Int) -> String {
        let a = names[i], b = names[i + 1]
        let plain = a == "\(i + 1)" || a.hasPrefix("Output") || a.hasPrefix("Channel") || a.isEmpty
        return plain ? "\(i + 1)/\(i + 2)" : "\(a) + \(b)"
    }

    private var deviceName: String {
        AudioDeviceCatalog.devices().first { $0.uid == (model.outputUID ?? AudioDeviceCatalog.defaultOutputUID()) }?.name ?? "Default output"
    }
}

/// One send as a small knob in the colour of its return track. Drag up or down; double-click turns it off.
struct SendKnob: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let ret: Track
    @State private var start: Double?
    @State private var entering = false
    @State private var entry = ""

    /// -48 dB to 0 dB over the knob; the bottom is off.
    private var position: Double { (model.sendLevel(track, to: ret.id) + 48) / 48 }
    private var address: ParameterAddress { ParameterAddress(node: track.id.rawValue, parameter: "send.\(ret.id.rawValue.uuidString)") }

    private func set(_ p: Double) {
        let q = min(max(p, 0), 1)
        model.setSend(from: track, to: ret.id, db: q <= 0.01 ? -96 : -48 + 48 * q)
    }

    var body: some View {
        let db = model.sendLevel(track, to: ret.id)
        let muted = model.sendMuted(track, to: ret.id)
        VStack(spacing: 1) {
            KnobDial(position: max(0, min(1, position)), tint: muted ? Theme.dim : Theme.track(ret.colorIndex), lineWidth: 3)
                .frame(width: 28, height: 28)
                .opacity(muted ? 0.5 : 1)
                // A muted send: a line across the knob, so the level is still visible underneath.
                .overlay { if muted { Rectangle().fill(Theme.text).frame(width: 22, height: 2).rotationEffect(.degrees(-45)) } }
                .contentShape(Rectangle())
                // ⌘-click: the send is off for the moment, the level stays.
                .simultaneousGesture(TapGesture().onEnded {
                    if NSEvent.modifierFlags.contains(.command) { model.setSendMuted(from: track, to: ret.id, !muted) }
                })
                .gesture(DragGesture(minimumDistance: KnobEntry.dragStart)
                    .onChanged { g in
                        if start == nil { start = max(0, min(1, position)) }
                        set((start ?? 0) - Double(g.translation.height) / 140)
                    }
                    .onEnded { _ in start = nil })
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    if NSEvent.modifierFlags.contains(.option) { set(0); return }
                    entry = db <= -47.5 ? "-inf" : String(format: "%.1f", db); entering = true
                })
                .popover(isPresented: $entering, arrowEdge: .bottom) {
                    KnobEntry(title: "Send to \(ret.name)", unit: "dB", text: $entry, shown: $entering) {
                        // Typed in dB: anything under the knob's floor turns the send off.
                        guard let typed = KnobEntry.number(from: entry) else { return }
                        set(typed <= -48 ? 0 : (min(typed, 0) + 48) / 48)
                    }
                }
                .midiLearnable(.send(track.id, ret.id))
            Text(start != nil ? (db <= -47.5 ? "-inf" : String(format: "%.0f", db)) : String(ret.name.prefix(1)))
                .font(.system(size: 9, weight: .bold, design: start != nil ? .monospaced : .default))
                .foregroundStyle(start != nil ? Theme.text : (muted ? Theme.dim : Theme.track(ret.colorIndex)))
                .lineLimit(1)
        }
        .frame(width: 36)
        .hint("Send to \(ret.name): \(db <= -47.5 ? "off" : String(format: "%.1f dB", db))\(muted ? ", muted" : ""). Drag up or down; double-click to type a level; Option-double-click turns it off; ⌘-click mutes it for the moment and keeps the level.")
        .contextMenu {
            Toggle("Mute Send", isOn: Binding(get: { model.sendMuted(track, to: ret.id) },
                                              set: { model.setSendMuted(from: track, to: ret.id, $0) }))
            Button("Send Off") { set(0) }
            Button("Send at 0 dB") { set(1) }
            Toggle("Pre-Fader", isOn: Binding(get: { model.sendPreFader(track, to: ret.id) },
                                              set: { model.setSendPreFader(from: track, to: ret.id, $0) }))
            Divider()
            Button(model.isLaneShown(track, address) ? "Hide Send Automation" : "Show Send Automation") {
                // A lane needs a send to automate: an untouched knob gets one, still off.
                if !track.sends.contains(where: { $0.target == ret.id }) { model.setSend(from: track, to: ret.id, db: -96) }
                if let fresh = model.project.track(track.id) { model.toggleLaneAndReveal(fresh, address) }
            }
        }
    }
}

/// Inputs and outputs of a track, like the I/O section in Live.
struct TrackIOSection: View {
    @Environment(AppModel.self) private var model
    let track: Track

    private enum Out: Hashable { case master, sendsOnly, track(TrackID), port(PortID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if track.kind == .audio { audioFrom }
            if track.kind == .midi { midiFrom; midiTo }
            label("Audio To")
            outputPicker
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.dim)
    }

    @ViewBuilder private var audioFrom: some View {
        label("Audio From")
        let source = track.audioSource
        // Live puts the channel chooser beside the source: "Ext. In" and "1/2" on one line.
        HStack(spacing: 3) {
            Picker("", selection: Binding(get: { source }, set: { choice in
                switch choice {
                case .external: model.apply(.batch(commands: [.setNoInput(id: track.id, noInput: false), .setInputTrack(id: track.id, source: nil)]))
                case .track(let id): model.apply(.setInputTrack(id: track.id, source: id))
                case .noInput: model.apply(.batch(commands: [.setInputTrack(id: track.id, source: nil), .setNoInput(id: track.id, noInput: true)]))
                }
            })) {
                Text("Ext. In").tag(AudioSource.external)
                Divider()
                ForEach(model.project.tracks.filter { $0.id != track.id && $0.kind != .returnTrack }, id: \.id) { Text($0.name).tag(AudioSource.track($0.id)) }
                Divider()
                Text("Resampling").tag(AudioSource.track(model.project.master.id))
                Divider()
                Text("No Input").tag(AudioSource.noInput)
            }
            .labelsHidden().controlSize(.mini)
            .hint("Ext. In records the sound card input. A track records that track's sound. Resampling records the master mix; it is not monitored, because this track feeds the master. No Input: the track takes only what other tracks send to it with Audio To, and records that.")
            if source == .external { inputChannelPicker.fixedSize() }
        }
        HStack(spacing: 2) {
            ForEach([(MonitorMode.input, "In"), (.auto, "Auto"), (.off, "Off")], id: \.1) { mode, name in
                Button { model.apply(.setMonitor(id: track.id, mode: mode)) } label: {
                    Text(name).font(.system(size: 9, weight: .bold)).frame(maxWidth: .infinity, minHeight: 16)
                        .foregroundStyle(track.monitorMode == mode ? .black : Theme.dim)
                        .background(track.monitorMode == mode ? Theme.accent : Theme.panelRaised, in: RoundedRectangle(cornerRadius: 3))
                }
                .buttonStyle(.plain)
            }
        }
        .hint(source == .external
              ? "Monitor. In: the input plays always, in place of the clips. Auto: it plays while the track is armed. Off: never."
              : "Monitor. In and Auto pass the sound of the other tracks. Off mutes it.")
    }

    /// The sound card channels of "Ext. In": one channel, or a pair. The device is chosen in the audio settings.
    @ViewBuilder private var inputChannelPicker: some View {
        let names = model.inputChannelNames
        let current = model.inputChannels(of: track.id)
        Picker("", selection: Binding(get: { current }, set: { model.apply(.setInputChannels(id: track.id, channels: $0)) })) {
            if names.isEmpty { Text(current.label).tag(current) }
            ForEach(Array(stride(from: 0, to: max(0, names.count - 1), by: 2)), id: \.self) {
                Text(InputChannels(first: $0, stereo: true).label).tag(InputChannels(first: $0, stereo: true))
            }
            if names.count > 1 { Divider() }
            ForEach(names.indices, id: \.self) { Text(InputChannels(first: $0, stereo: false).label).tag(InputChannels(first: $0, stereo: false)) }
            // A choice the present device does not have (another sound card was used before) stays visible.
            if !names.isEmpty, current.first + (current.stereo ? 1 : 0) >= names.count {
                Text("\(current.label) (not on this device)").tag(current)
            }
        }
        .labelsHidden().controlSize(.mini)
        .hint(names.isEmpty ? "No audio input found. Choose the input device in Settings > Audio."
              : "Input channels to record: a pair (1/2) or one channel (1). Armed tracks on different channels record at the same time.")
    }

    @ViewBuilder private var midiFrom: some View {
        label("MIDI From")
        let sources = model.midiDevices
        // As in the audio strip: the channel sits beside the device on one line, so the strip stays as tall.
        HStack(spacing: 3) {
        Picker("", selection: Binding(
            get: { track.midiInput?.sourceUID.map { Optional($0) } ?? (track.midiInput == nil ? Int32?.none : Int32?.some(Int32.min)) },
            set: { choice in
                if let choice, choice != Int32.min {
                    let name = sources.first { $0.uniqueID == choice }?.name
                    model.apply(.setMIDIInput(id: track.id, selection: MIDIInputSelection(sourceUID: choice, sourceName: name, channel: track.midiInput?.channel)))
                } else if choice == Int32.min {
                    model.apply(.setMIDIInput(id: track.id, selection: MIDIInputSelection(channel: track.midiInput?.channel)))
                } else {
                    model.apply(.setMIDIInput(id: track.id, selection: nil))
                }
            })) {
            Text("All Ins").tag(Optional(Int32.min))
            ForEach(sources, id: \.uniqueID) { Text($0.name).tag(Optional($0.uniqueID)) }
            // The chosen device is unplugged: keep its name, so the choice is not lost.
            if let uid = track.midiInput?.sourceUID, !sources.contains(where: { $0.uniqueID == uid }) {
                Text("\(track.midiInput?.sourceName ?? "Device") (offline)").tag(Optional(uid))
            }
            Divider()
            Text("No Input").tag(Int32?.none)
        }
        .labelsHidden().controlSize(.mini)
        .hint(sources.isEmpty ? "No MIDI device found. Plug one in; it shows here at once." : "The MIDI device this track listens to, when armed or selected.")
        if let input = track.midiInput {
            Picker("", selection: Binding(get: { input.channel.map { Int($0) } ?? -1 },
                                          set: { model.apply(.setMIDIInput(id: track.id, selection: MIDIInputSelection(sourceUID: input.sourceUID, sourceName: input.sourceName, channel: $0 < 0 ? nil : UInt8($0)))) })) {
                Text("All").tag(-1)
                ForEach(0..<16, id: \.self) { Text("\($0 + 1)").tag($0) }
            }
            .labelsHidden().controlSize(.mini).fixedSize()
            .hint("The MIDI channel the track listens to. All: every channel.")
        }
        }
    }

    /// "MIDI To": a hardware destination for the notes, with the channel and a time shift in ms.
    @ViewBuilder private var midiTo: some View {
        label("MIDI To")
        let outs = model.midiDestinations
        let current = track.midiOutput
        Picker("", selection: Binding(
            get: { current?.destinationUID },
            set: { choice in
                if let choice {
                    let name = outs.first { $0.uniqueID == choice }?.name
                    model.apply(.setMIDIOutput(id: track.id, selection: MIDIOutputSelection(
                        destinationUID: choice, destinationName: name, channel: current?.channel, latencyMs: current?.latencyMs ?? 0)))
                } else {
                    model.apply(.setMIDIOutput(id: track.id, selection: nil))
                }
            })) {
            Text("No Output").tag(Int32?.none)
            ForEach(outs, id: \.uniqueID) { Text($0.name).tag(Optional($0.uniqueID)) }
            if let uid = current?.destinationUID, !outs.contains(where: { $0.uniqueID == uid }) {
                Text("\(current?.destinationName ?? "Device") (offline)").tag(Optional(uid))
            }
        }
        .labelsHidden().controlSize(.mini)
        .hint(outs.isEmpty ? "No MIDI output found. Plug a device in; it shows here at once."
              : "The hardware this track's notes go to: its clips, the live notes and the piano roll. An instrument on the track plays too.")
        if let out = current {
            HStack(spacing: 3) {
                Picker("", selection: Binding(get: { out.channel.map { Int($0) } ?? -1 }, set: { ch in
                    model.apply(.setMIDIOutput(id: track.id, selection: MIDIOutputSelection(
                        destinationUID: out.destinationUID, destinationName: out.destinationName,
                        channel: ch < 0 ? nil : UInt8(ch), latencyMs: out.latencyMs)))
                })) {
                    Text("Clip Ch").tag(-1)
                    ForEach(0..<16, id: \.self) { Text("Ch \($0 + 1)").tag($0) }
                }
                .labelsHidden().controlSize(.mini)
                .hint("The MIDI channel the notes go out on. \"Clip Ch\" keeps the channel of each note.")
                MIDILatencyField(ms: out.latencyMs) { ms in
                    model.apply(.setMIDIOutput(id: track.id, selection: MIDIOutputSelection(
                        destinationUID: out.destinationUID, destinationName: out.destinationName, channel: out.channel, latencyMs: ms)), key: "midiLatency")
                }
                .hint("Time shift in ms: a positive value sends the notes later, a negative one earlier, so a slow synth lines up with the tracks.")
            }
        }
    }

    private var outputPicker: some View {
        let busses = model.project.tracks.filter { ($0.kind == .group || $0.kind == .returnTrack) && $0.id != track.id }
        // Live: the output can go into the input of an audio track, after this track's fader.
        let audioTracks = model.project.tracks.filter { $0.kind == .audio && $0.id != track.id }
        let current: Out = track.isSendsOnly ? .sendsOnly
            : track.hardwareOutput.map { .port($0) } ?? (track.output.map { .track($0) } ?? .master)
        // Leaving a direct output clears it first: a track goes to one place only.
        let clearPort: [Command] = track.hardwareOutput == nil ? [] : [.setHardwareOutput(id: track.id, port: nil)]
        return Picker("", selection: Binding(get: { current }, set: { choice in
            switch choice {
            case .master: model.apply(.batch(commands: clearPort + [.setSendsOnly(id: track.id, sendsOnly: false), .setOutput(id: track.id, target: nil)]))
            case .sendsOnly: model.apply(.batch(commands: clearPort + [.setSendsOnly(id: track.id, sendsOnly: true)]))
            case .track(let id): model.apply(.batch(commands: clearPort + [.setSendsOnly(id: track.id, sendsOnly: false), .setOutput(id: track.id, target: id)]))
            case .port(let id): model.apply(.batch(commands: [.setSendsOnly(id: track.id, sendsOnly: false), .setOutput(id: track.id, target: nil),
                                                              .setHardwareOutput(id: track.id, port: id)]))
            }
        })) {
            Text("Master").tag(Out.master)
            ForEach(busses, id: \.id) { Text($0.name).tag(Out.track($0.id)) }
            if !audioTracks.isEmpty {
                Divider()
                ForEach(audioTracks, id: \.id) { Text($0.name).tag(Out.track($0.id)) }
            }
            if !model.assignablePorts.isEmpty {
                Divider()
                ForEach(model.assignablePorts, id: \.id) { Text("Ext. Out: \($0.name)").tag(Out.port($0.id)) }
            }
            Divider()
            Text("Sends Only").tag(Out.sendsOnly)
        }
        .labelsHidden().controlSize(.mini)
        .hint("Audio To: the master, a group or return, an audio track (the sound enters its input, after this fader; its monitor must not be Off), a sound card output, or the sends only.")
    }
}

/// A small "ms" field for the MIDI output time shift. It commits on Return or when the focus leaves.
struct MIDILatencyField: View {
    let ms: Double
    let commit: (Double) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 2) {
            TextField("0", text: $text)
                .textFieldStyle(.plain).font(.system(size: 9, design: .monospaced)).multilineTextAlignment(.trailing)
                .frame(width: 30).padding(.horizontal, 3).padding(.vertical, 1)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.line, lineWidth: 1))
                .focused($focused)
                .onSubmit { apply() }
                .onChange(of: focused) { _, now in if !now { apply() } }
                .onAppear { text = Self.format(ms) }
                .onChange(of: ms) { if !focused { text = Self.format(ms) } }
                .dragsValue(focus: $focused) { n, fine in commit(max(-500, min(500, ms + Double(n) * (fine ? 0.1 : 1)))) }
            Text("ms").font(.system(size: 9)).foregroundStyle(Theme.dim)
        }
    }

    private static func format(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }

    private func apply() {
        guard let v = Double(text.replacingOccurrences(of: ",", with: ".")) else { text = Self.format(ms); return }
        let clamped = max(-500, min(500, v))
        if clamped != ms { commit(clamped) }
        text = Self.format(clamped)
    }
}
