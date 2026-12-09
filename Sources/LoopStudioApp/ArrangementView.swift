import LoopStudioCore
import SwiftUI

private let headerWidth: CGFloat = 176
private let rulerHeight: CGFloat = 28

/// The arrangement: the tracks scroll; the returns and the master are pinned to the bottom, as in Live,
/// and scroll sideways with the tracks.
struct ArrangementView: View {
    @Environment(AppModel.self) private var model
    @State private var marquee: CGRect?
    /// The marquee's start, snapped once with the Command key as it was at the press.
    @State private var marqueeStart: Tick?
    /// Where the marquee drag began, in points: the other edge is the one that follows the pointer.
    @State private var marqueeX0: CGFloat = 0
    @State private var tracksScroll = ScrollPosition(x: 0)
    @State private var verticalScroll = ScrollPosition(y: 0)
    @State private var pinnedScroll = ScrollPosition(x: 0)
    @State private var tracksX: CGFloat = 0
    @State private var pinnedX: CGFloat = 0
    /// A pinch in progress: the zoom at its start, the content x under the fingers, and the scroll then.
    @State private var pinch: (pixelsPerBar: Double, x: CGFloat, scroll: CGFloat)?
    @State private var rulerScroll = ScrollPosition(x: 0)
    @State private var rulerX: CGFloat = 0
    /// The visible width of the timeline, for the zoom-out limit.
    @State private var viewWidth: CGFloat = 1_000
    /// The lanes' content and the visible part of their scroll view, in window points: the watchdog needs both.
    @State private var laneContent: CGRect = .zero
    @State private var laneVisible: CGRect = .zero
    @State private var watchdog = LaneWatchdog()

    var body: some View {
        let tracks = model.arrangementTracks
        let returns = model.returnTracks
        let bars = totalBars
        let width = CGFloat(Double(bars) * model.pixelsPerBar)
        let pinnedHeight = model.pinnedRowsHeight

        VStack(spacing: 0) {
            // The ruler row stays at the top while the tracks scroll under it; it scrolls in time with them.
            HStack(alignment: .top, spacing: 0) {
                        HStack {
                            Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(Theme.dim)
                            Slider(value: Bindable(model).pixelsPerBar, in: minZoom...420).controlSize(.mini)
                            Button { model.perform(.snapNotes) } label: {
                                Image(systemName: "grid").font(.system(size: 11))
                                    .foregroundStyle(model.snapNotes ? Theme.accent : Theme.dim)
                                    .frame(width: 22, height: 18)
                                    .overlay(RoundedRectangle(cornerRadius: Theme.radius)
                                        .stroke(model.snapNotes ? Theme.accent.opacity(0.55) : Theme.line, lineWidth: 1))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).hint("Snap to grid (⌘4): clips, the selection and a click that places the playhead land on the grid. Off, they land on the exact tick.")
                            Text(model.gridLabel(model.arrangementGrid)).font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(model.snapNotes ? Theme.accent : Theme.dim).lineLimit(1).frame(width: 34, alignment: .leading)
                                .hint(model.gridFixed ? "Fixed grid. ⌘1 narrower, ⌘2 wider, ⌘3 triplets, ⌘5 back to the adaptive grid that follows the zoom."
                                      : "Adaptive grid: it follows the zoom. ⌘1 narrower, ⌘2 wider, ⌘3 triplets, ⌘5 fixes it.")
                            Button { model.toggleAutomationView() } label: {
                                Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 11))
                                    .foregroundStyle(model.anyLanesShown ? Theme.accent : Theme.dim)
                                    .frame(width: 22, height: 18)
                                    .overlay(RoundedRectangle(cornerRadius: Theme.radius)
                                        .stroke(model.anyLanesShown ? Theme.accent.opacity(0.55) : Theme.line, lineWidth: 1))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).hint("Show or hide automation lanes on all tracks (A)")
                            Button { model.perform(.automationEditMode) } label: {
                                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").font(.system(size: 11))
                                    .foregroundStyle(model.automationEdit ? Theme.automationDot : Theme.dim)
                                    .frame(width: 22, height: 18)
                                    .overlay(RoundedRectangle(cornerRadius: Theme.radius)
                                        .stroke(model.automationEdit ? Theme.automationDot.opacity(0.7) : Theme.line, lineWidth: 1))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).hint("Automation mode (⌥A): the curve over the clips takes the clicks; click to add a point, click a point to remove it, drag to move. The pen (B) draws there too. Clips still move by their headers.")
                        }
                        .padding(.horizontal, 8).frame(width: headerWidth, height: rulerHeight)
                ScrollView(.horizontal, showsIndicators: false) {
                    ZStack(alignment: .topLeading) {
                        Ruler(bars: bars).frame(width: width, height: rulerHeight)
                        LoopBrace(width: width)
                        Playhead(height: rulerHeight)
                    }
                    .frame(width: width, height: rulerHeight, alignment: .topLeading)
                }
                .scrollPosition($rulerScroll)
                .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.x }) { _, x in
                    rulerX = x
                    if abs(x - tracksX) > 0.5 { tracksScroll.scrollTo(x: x) }
                }
            }
            .frame(height: rulerHeight)
            Rectangle().fill(Theme.line).frame(height: 1)

            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(tracks, id: \.id) { ArrangementHeader(track: $0) }
                        Button { model.addTrack() } label: {
                            Label("Add track", systemImage: "plus").font(.caption).frame(maxWidth: .infinity).frame(height: 36).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).foregroundStyle(Theme.dim)
                    }
                    .frame(width: headerWidth)

                    ScrollView(.horizontal) {
                        ZStack(alignment: .topLeading) {
                            VStack(spacing: 0) {
                                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                                    Lane(track: track, index: index, count: tracks.count, width: width)
                                }
                            }
                            if let loop = model.project.loop, loop.enabled {
                                Rectangle().fill(Theme.accent.opacity(0.07))
                                    .frame(width: max(1, tickX(loop.end, model) - tickX(loop.start, model)), height: model.rowsHeight)
                                    .offset(x: tickX(loop.start, model)).allowsHitTesting(false)
                            }
                            SelectionOverlay(tracks: tracks)
                            if let m = marquee, let start = marqueeStart, !tracks.isEmpty {
                                // What the drag will select, not a free rectangle: the grid steps of the time range on
                                // each track row it covers, and the clips it touches.
                                MarqueePreview(tracks: tracks, start: start, end: model.snapPointer(xTick(m.minX == marqueeX0 ? m.maxX : m.minX, model)),
                                               first: model.rowIndex(atY: max(0, m.minY)), last: model.rowIndex(atY: max(0, m.maxY)))
                                    .allowsHitTesting(false)
                            }
                            Playhead(height: model.rowsHeight)
                        }
                        .frame(width: width, alignment: .topLeading)
                        .gesture(DragGesture(minimumDistance: 5)
                            .onChanged { g in
                                model.laneAnswered()
                                if marqueeStart == nil { marqueeStart = model.snapPointer(xTick(g.startLocation.x, model)); marqueeX0 = g.startLocation.x }
                                marquee = CGRect(x: min(g.startLocation.x, g.location.x), y: min(g.startLocation.y, g.location.y),
                                                 width: abs(g.location.x - g.startLocation.x), height: abs(g.location.y - g.startLocation.y))
                                if let s0 = marqueeStart {
                                    let e = model.snapPointer(xTick(g.location.x, model))
                                    model.rangePreview = (min(s0, e), max(s0, e))
                                }
                            }
                            .onEnded { g in
                                defer { marquee = nil; marqueeStart = nil; model.rangePreview = nil }
                                guard let m = marquee, !tracks.isEmpty else { return }
                                let first = model.rowIndex(atY: max(0, m.minY))
                                let last = model.rowIndex(atY: max(0, m.maxY))
                                guard first <= last else { return }
                                let ids = Set(tracks[first...last].map(\.id))
                                // Command counts at the press for the start and at the release for the end.
                                let start = marqueeStart ?? model.snapPointer(xTick(g.startLocation.x, model))
                                let end = model.snapPointer(xTick(g.location.x, model))
                                let a = min(start, end), b = max(start, end)
                                model.selectRange(from: a, to: b > a ? b : a + Tick(Tick.perQuarter), tracks: ids)
                            })
                        // A pinch zooms in time; the bar under the fingers stays under them.
                        .simultaneousGesture(MagnifyGesture()
                            .onChanged { g in
                                if pinch == nil { pinch = (model.pixelsPerBar, g.startLocation.x, tracksX) }
                                guard let p = pinch else { return }
                                let zoom = min(4_000, max(minZoom, p.pixelsPerBar * g.magnification))
                                model.pixelsPerBar = zoom
                                let x = p.x * zoom / p.pixelsPerBar
                                tracksScroll.scrollTo(x: max(0, x - (p.x - p.scroll)))
                            }
                            .onEnded { _ in pinch = nil })
                        // A new identity builds the lanes and all their gestures again: the watchdog does it when a
                        // click in the lanes reached no gesture.
                        .id(model.laneEpoch)
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { r in
                            laneContent = r
                            model.laneRect = r.intersection(laneVisible)
                        }
                    }
                    .scrollPosition($tracksScroll)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { r in
                        laneVisible = r
                        model.laneRect = laneContent.intersection(r)
                    }
                    .onScrollGeometryChange(for: CGFloat.self, of: { $0.containerSize.width }) { _, w in
                        if w > 0 { viewWidth = w }
                    }
                    .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.x }) { _, x in
                        tracksX = x
                        model.arrangementScroll.x = max(0, x)
                        model.rememberView()
                        if abs(x - pinnedX) > 0.5 { pinnedScroll.scrollTo(x: x) }
                        if abs(x - rulerX) > 0.5 { rulerScroll.scrollTo(x: x) }
                    }
                }
            }
            .scrollPosition($verticalScroll)
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { _, y in
                model.arrangementScroll.y = max(0, y)
                model.rememberView()
            }
            // When a track opens its automation lanes the rows get taller. The top edge stays where it is, so the
            // lanes open below the track; without this the scroll view keeps its bottom edge and the track jumps up.
            .defaultScrollAnchor(.top)
            .defaultScrollAnchor(.top, for: .sizeChanges)

            // The pinned rows: returns and master. They hold automation and the session's dummy clips; no
            // clips are dragged into them, so the marquee stays above. The playhead runs through them too.
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    ForEach(returns, id: \.id) { ArrangementHeader(track: $0) }
                    ArrangementHeader(track: model.project.master)
                }
                .frame(width: headerWidth)
                ScrollView(.horizontal, showsIndicators: false) {
                    ZStack(alignment: .topLeading) {
                        VStack(spacing: 0) {
                            ForEach(Array(returns.enumerated()), id: \.element.id) { index, track in
                                Lane(track: track, index: tracks.count + index, count: tracks.count, width: width)
                            }
                            Lane(track: model.project.master, index: tracks.count + returns.count, count: tracks.count, width: width)
                        }
                        if let loop = model.project.loop, loop.enabled {
                            Rectangle().fill(Theme.accent.opacity(0.07))
                                .frame(width: max(1, tickX(loop.end, model) - tickX(loop.start, model)), height: pinnedHeight)
                                .offset(x: tickX(loop.start, model)).allowsHitTesting(false)
                        }
                        Playhead(height: pinnedHeight)
                    }
                    .frame(width: width, alignment: .topLeading)
                }
                .scrollPosition($pinnedScroll)
                .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.x }) { _, x in
                    pinnedX = x
                    if abs(x - tracksX) > 0.5 { tracksScroll.scrollTo(x: x) }
                }
            }
            .frame(height: pinnedHeight)
            .background(Theme.panel)
        }
        .background(Theme.background)
        .onAppear { watchdog.install(model); restoreScroll() }
        .onChange(of: model.scrollRestoreRevision) { restoreScroll() }
        .onDisappear { watchdog.remove() }
    }

    /// Scrolls to where the project was left. The content gets its size in the next layout pass, so the scroll
    /// waits for it.
    private func restoreScroll() {
        let p = model.scrollRestore
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            tracksScroll.scrollTo(x: p.x)
            verticalScroll.scrollTo(y: p.y)
        }
    }

    /// The end of the last clip, in bars.
    private var clipBars: Double {
        var end: Int64 = 0
        for t in model.project.tracks { for c in t.clips { end = max(end, (c.start + c.length).rawValue) } }
        return Double(end) / Double(max(1, model.barTicks))
    }

    /// The timeline runs on after the last clip: 16 bars, or an eighth of the piece when that is more, so the view
    /// zoomed out all the way still has room on the right.
    private var totalBars: Int {
        let bars = clipBars
        return max(48, Int(bars.rounded(.up)) + max(16, Int((bars / 8).rounded(.up))))
    }

    /// Zoomed out all the way, every clip fits into the view with about 8 % free space after the last one. A short
    /// piece keeps the old limit of 24 points per bar.
    private var minZoom: Double {
        let bars = clipBars
        guard bars > 0 else { return 24 }
        return min(24, max(1, Double(viewWidth) / (bars * 1.08)))
    }
}

@MainActor func tickX(_ tick: Tick, _ model: AppModel) -> CGFloat {
    CGFloat(Double(tick.rawValue) / Double(model.barTicks) * model.pixelsPerBar)
}

@MainActor func xTick(_ x: CGFloat, _ model: AppModel) -> Tick {
    Tick(Int64(max(0, Double(x) / model.pixelsPerBar * Double(model.barTicks))))
}

private struct ArrangementHeader: View {
    @Environment(AppModel.self) private var model
    let track: Track
    /// The clip row's height when a drag of the bottom edge began.
    @State private var heightStart: CGFloat?

    /// The bottom edge of the header: drag it to make the track taller or shorter.
    private var heightHandle: some View {
        Rectangle().fill(Color.clear).frame(height: 7).contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    if heightStart == nil { heightStart = model.laneHeight(track) }
                    model.setLaneHeight(track.id, (heightStart ?? AppModel.clipRow) + g.translation.height)
                }
                .onEnded { _ in heightStart = nil })
            .hint("Drag to change the height of the track.")
    }

    /// The triangle that folds the track to a slim row and opens it again.
    private var foldButton: some View {
        let folded = model.isCollapsed(track)
        return Button { model.toggleCollapsed(track) } label: {
            Image(systemName: folded ? "chevron.right" : "chevron.down").font(.system(size: 8, weight: .bold))
                .foregroundStyle(Theme.dim).frame(width: 10, height: 12).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hint(folded ? "Open the track." : "Fold the track to a slim row with its name and level.")
    }

    /// A folded track: the colour, the triangle, the name and a small level meter in one slim row.
    private var foldedBody: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(Theme.track(track.colorIndex)).frame(width: 6, height: AppModel.collapsedRow - 6)
            foldButton
            Text(track.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture(count: 2).onEnded { model.openTrackInspector(track.id) })
            Spacer(minLength: 2)
            if track.mute { Text("M").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.accent) }
            StereoMeter(track: track.kind == .master ? nil : track.id)
                .frame(width: 7, height: AppModel.collapsedRow - 8)
            // The same place as the meter of the open header: 6 points of padding and 2 more.
            .padding(.trailing, 8)
        }
        .padding(.leading, 6)
        .frame(height: AppModel.collapsedRow)
        .background(model.selectedTrack == track.id ? Theme.panelRaised : Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    var body: some View {
        if model.isCollapsed(track) {
            foldedBody
                .contentShape(Rectangle())
                .onTapGesture { model.focusTrack(track.id) }
                .contextMenu {
                    if track.kind == .master { AutomationLanesMenu(track: track) } else { TrackMenuItems(track: track, showsAutomation: true) }
                }
        } else {
            openBody
        }
    }

    private var openBody: some View {
        HStack(alignment: .top, spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(Theme.track(track.colorIndex)).frame(width: 6)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 3) {
                    foldButton
                    Text(track.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    // A double-click on the name opens the inspector; on the buttons it would toggle them twice.
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture(count: 2).onEnded { model.openTrackInspector(track.id) })
                }
                HStack(spacing: 4) {
                    if track.kind != .master {
                        pill("S", on: track.solo, tint: Theme.track(5)) { model.toggleSolo(track) }.midiLearnable(.solo(track.id))
                            .hint("Solo this track only. ⌘-click adds it to the soloed tracks.")
                    }
                    pill("M", on: track.mute, tint: Theme.accent) { model.apply(.setMute(id: track.id, mute: !track.mute)) }.midiLearnable(.mute(track.id))
                    if track.kind == .audio || track.kind == .midi {
                        pill("●", on: model.armedTracks.contains(track.id), tint: .red) { model.toggleArm(track.id) }.midiLearnable(.arm(track.id))
                            .hint("Arm this track only: it records and plays the MIDI keyboard. ⌘-click adds it to the armed tracks.")
                    }
                }
            }
            Spacer()
            // The track's level, left and right, as in Live's track header: post fader, with a peak hold.
            StereoMeter(track: track.kind == .master ? nil : track.id)
                .frame(width: 7, height: max(14, model.laneHeight(track) - 30)) // above the automation chevron
            .padding(.trailing, 2)
        }
        .padding(6).frame(height: model.laneHeight(track), alignment: .top)
        .overlay(alignment: .bottomLeading) { MainLaneChooser(track: track).padding(.leading, 14).padding(.bottom, 3) }
        .overlay(alignment: .bottomTrailing) { automationDisclosure.padding(.trailing, 4).padding(.bottom, 3) }
        .frame(height: model.rowHeight(track), alignment: .top)
        .background(model.selectedTrack == track.id ? Theme.panelRaised : Theme.panel)
        .overlay(alignment: .bottom) { AutomationLabels(track: track) }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        // At the bottom of the clip row; with lanes below, each lane has its own handle (`LaneHeightHandle`).
        .overlay(alignment: .top) { heightHandle.offset(y: model.laneHeight(track) - 7) }
        // The single click acts at once; a double-click also opens the inspector. A double-click handler that
        // runs first would hold every single click back until the double-click time has passed.
        .onTapGesture { model.focusTrack(track.id) }
        .contextMenu {
            if track.kind == .master { AutomationLanesMenu(track: track) } else { TrackMenuItems(track: track, showsAutomation: true) }
        }
        // The header drags the track: dropped on another header it moves in front of that track.
        .draggable(track.kind == .master ? "" : AppModel.trackDrag(track.id))
        .dropDestination(for: String.self) { items, _ in
            if track.kind == .master { return model.dropOnNewTrack(items.map(DropItem.device)) }
            return model.dropOnTrackHeader(items, track: track.id)
        }
    }

    /// The small expander at the bottom right of the track label: a chevron that points down while the lanes
    /// are closed and up while they are open. A red dot next to it says the track holds automation points.
    private var automationDisclosure: some View {
        let open = !model.shownLanes(track).isEmpty
        return Button { model.toggleAutomation(track) } label: {
            HStack(spacing: 3) {
                if model.hasAutomation(track) {
                    Circle().fill(Theme.automationDot).frame(width: 5, height: 5)
                }
                Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold))
                    .foregroundStyle(open ? Theme.text : Theme.dim)
            }
            .padding(.horizontal, 4).frame(height: 14)
            .background(Theme.panelRaised.opacity(open ? 1 : 0.6), in: RoundedRectangle(cornerRadius: Theme.radius))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hint(model.laneList(track).isEmpty ? "Open the automation lanes of this track. The A key opens every track's."
              : open ? "Fold the automation lanes away; they are kept." : "Open the automation lanes again.")
    }

    private func pill(_ label: String, on: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 10, weight: .bold)).frame(minWidth: 24, maxWidth: 32).frame(height: 18)
                .foregroundStyle(on ? tint : Theme.dim)
                .background(on ? tint.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: Theme.radius))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(on ? tint.opacity(0.55) : Theme.line, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct Ruler: View {
    @Environment(AppModel.self) private var model
    let bars: Int

    var body: some View {
        Canvas { ctx, size in
            let ppb = model.pixelsPerBar
            // A label every 1, 2, 4, 8 ... bars, at least 36 points apart, also zoomed out far on a long piece.
            // The bars follow the meter changes; a bar where the meter changes always has its number.
            var every = 1
            while Double(every) * ppb < 36, every < 1_024 { every *= 2 }
            let map = model.meterMap
            let changes = Set(map.changes.map(\.tick.rawValue))
            for bar in map.bars(from: 0, to: xTick(size.width, model).rawValue + 1) where bar.index % every == 0 || changes.contains(bar.start) {
                let x = tickX(Tick(bar.start), model)
                ctx.fill(Path(CGRect(x: x, y: size.height - 10, width: 1, height: 10)), with: .color(Theme.dim))
                ctx.draw(Text("\(bar.index + 1)").font(.system(size: 10)).foregroundStyle(Theme.dim), at: CGPoint(x: x + 4, y: 8), anchor: .leading)
            }
        }
        .background(Theme.panel)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { model.seek(to: xTick($0.location.x, model)) })
        .overlay(alignment: .topLeading) {
            ForEach(model.project.timeSignatures.filter { $0.tick.rawValue > 0 }, id: \.tick) { change in
                MeterMarker(change: change)
            }
        }
        .contextMenu { RulerMenu() }
    }
}

/// A meter change in the ruler, beside its bar number. Drag it to another bar, click it to type the meter
/// (or drag the numbers up and down), Delete in its menu removes it.
private struct MeterMarker: View {
    @Environment(AppModel.self) private var model
    let change: TimeSignatureChange
    @State private var editing = false
    @State private var dragX: CGFloat = 0
    @State private var numeratorText = ""
    @State private var denominatorText = ""
    @FocusState private var numeratorFocus: Bool
    @FocusState private var denominatorFocus: Bool

    var body: some View {
        let x = tickX(change.tick, model) + dragX
        Text("\(change.signature.numerator)/\(change.signature.denominator)")
            .font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(Theme.background)
            .padding(.horizontal, 3).padding(.vertical, 1)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 3))
            .fixedSize()
            .offset(x: x + 22, y: 2)
            .gesture(DragGesture(minimumDistance: 3)
                .onChanged { dragX = $0.translation.width }
                .onEnded { g in
                    dragX = 0
                    model.moveMeterChange(from: change.tick, to: xTick(tickX(change.tick, model) + g.translation.width, model))
                })
            .onTapGesture { editing = true }
            .popover(isPresented: $editing, arrowEdge: .bottom) { editor }
            .contextMenu {
                Button("Edit Meter…") { editing = true }
                Button("Delete Meter Change") { model.removeMeterChange(at: change.tick) }
            }
            .hint("Meter change at bar \(model.meterMap.position(change.tick.rawValue).bar). Drag it to another bar, click to type the meter.")
    }

    private var editor: some View {
        let values = [1, 2, 4, 8, 16, 32]
        return HStack(spacing: 4) {
            TextField("", text: $numeratorText).textFieldStyle(.roundedBorder).frame(width: 40).focused($numeratorFocus)
                .onSubmit { if let v = Int(numeratorText) { model.setMeterChange(at: change.tick, numerator: v) } }
                .dragsValue(focus: $numeratorFocus, pixelsPerStep: 8) { n, _ in
                    model.setMeterChange(at: change.tick, numerator: current.numerator + n)
                }
            Text("/")
            TextField("", text: $denominatorText).textFieldStyle(.roundedBorder).frame(width: 40).focused($denominatorFocus)
                .onSubmit { if let v = Int(denominatorText), values.contains(v) { model.setMeterChange(at: change.tick, denominator: v) } }
                .dragsValue(focus: $denominatorFocus, pixelsPerStep: 14) { n, _ in
                    let i = values.firstIndex(of: current.denominator) ?? 2
                    model.setMeterChange(at: change.tick, denominator: values[min(values.count - 1, max(0, i + n))])
                }
        }
        .padding(10)
        .onAppear { numeratorText = "\(change.signature.numerator)"; denominatorText = "\(change.signature.denominator)" }
        .onChange(of: current) { _, s in
            if !numeratorFocus { numeratorText = "\(s.numerator)" }
            if !denominatorFocus { denominatorText = "\(s.denominator)" }
        }
    }

    /// The meter of this change as the project has it now (a drag in the editor changes it step by step).
    private var current: TimeSignature {
        model.project.timeSignatures.first { $0.tick == change.tick }?.signature ?? change.signature
    }
}

/// Where a dragged file would land on a lane: the snapped start, the file's length and its name.
struct DropMark: Equatable {
    var track: TrackID
    var tick: Tick
    var length: Tick
    var name: String
}

/// The lane's drop: a file makes a clip at the pointer, a device lands on the track. While the drag hovers,
/// the lane shows the mark; the drop itself loads the items and hands them to the model.
@MainActor private struct LaneDrop: DropDelegate {
    let model: AppModel
    let track: TrackID

    private func update(_ info: DropInfo) {
        if DragPasteboard.carriesDevices { model.setDropMark(nil); return }
        let tick = model.snapPointer(xTick(info.location.x, model))
        guard let file = DragPasteboard.files.first else { model.setDropMark(DropMark(track: track, tick: tick, length: Tick(model.barTicks), name: "")); return }
        let seconds = DragPasteboard.audioSeconds(file) ?? 2
        let map = model.project.tempoMap
        let length = Tick(max(1, (map.tick(atSeconds: map.seconds(at: tick) + seconds) - tick).rawValue))
        model.setDropMark(DropMark(track: track, tick: tick, length: length, name: file.deletingPathExtension().lastPathComponent))
    }

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL, .text]) }
    func dropEntered(info: DropInfo) { update(info) }
    func dropUpdated(info: DropInfo) -> DropProposal? { update(info); return DropProposal(operation: .copy) }
    func dropExited(info: DropInfo) { if model.dropMark?.track == track { model.setDropMark(nil) } }

    func performDrop(info: DropInfo) -> Bool {
        // The clip lands where the placeholder showed it: the same snapped start.
        let tick = model.dropMark?.track == track ? model.dropMark!.tick : model.snapPointer(xTick(info.location.x, model))
        model.setDropMark(nil)
        nonisolated(unsafe) let providers = info.itemProviders(for: [.fileURL, .text])
        guard !providers.isEmpty else { return false }
        let model = model, track = track
        Task { @MainActor in
            let items = await loadDropItems(providers)
            model.dropOnTimeline(items, track: track, at: tick)
        }
        return true
    }
}

private struct Lane: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let index: Int
    let count: Int
    let width: CGFloat
    /// The placeholder under a dragged file: a dashed clip of the file's length at the snapped start, a line
    /// down the lane, and the name with the position.
    private func dropPlaceholder(_ m: DropMark) -> some View {
        let x = tickX(m.tick, model)
        let w = max(24, tickX(m.tick + m.length, model) - x)
        let at = model.meterMap.position(m.tick.rawValue), bar = at.bar, beat = at.beat
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.accent.opacity(0.18))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
                .frame(width: w, height: model.laneHeight(track) - 4).offset(x: x, y: 2)
            Rectangle().fill(Theme.accent).frame(width: 1.5, height: model.rowHeight(track)).offset(x: x)
            Text((m.name.isEmpty ? "" : m.name + "  ") + "\(bar).\(beat)")
                .font(.system(size: 10, weight: .semibold)).lineLimit(1).foregroundStyle(Theme.text)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(Theme.background.opacity(0.8), in: RoundedRectangle(cornerRadius: 3))
                .offset(x: x + 4, y: 5)
        }
        .allowsHitTesting(false)
    }

    /// The arrangement's time selection on this track: the automation there drags up and down as a box.
    private var selectedStretch: ClosedRange<Int64>? {
        guard let r = model.rangeSelection, r.tracks.contains(track.id), r.end > r.start else { return nil }
        return r.start.rawValue...r.end.rawValue
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                let ppb = model.pixelsPerBar
                // The grid lines: bars strong, the grid steps faint. Steps under 5 points apart stay unseen.
                // The bars follow the meter changes.
                let step = model.arrangementGrid
                let stepPx = CGFloat(step) / CGFloat(model.barTicks) * ppb
                // Zoomed out far, a bar line every 2, 4, 8 ... bars, at least 8 points apart.
                var everyBars = 1
                while Double(everyBars) * ppb < 8, everyBars < 1_024 { everyBars *= 2 }
                let map = model.meterMap
                for bar in map.bars(from: 0, to: xTick(size.width, model).rawValue + 1) where bar.index % everyBars == 0 || map.changes.contains(where: { $0.tick.rawValue == bar.start }) {
                    let x = tickX(Tick(bar.start), model)
                    ctx.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(.white.opacity(0.10)))
                    let perBar = stepPx >= 5 && everyBars == 1 ? Int(bar.length / max(1, step)) : 0
                    if perBar > 1 {
                        for i in 1..<perBar {
                            ctx.fill(Path(CGRect(x: x + CGFloat(i) * stepPx, y: 0, width: 1, height: size.height)), with: .color(.white.opacity(0.04)))
                        }
                    }
                }
            }
            if model.isCollapsed(track) {
                // Folded: each clip is a thin bar in the track colour; open the track to edit it.
                ForEach(track.clips, id: \.id) { clip in
                    RoundedRectangle(cornerRadius: 2).fill(Theme.track(clip.colorIndex ?? track.colorIndex).opacity(0.6))
                        .frame(width: max(1, tickX(clip.start + clip.length, model) - tickX(clip.start, model)), height: AppModel.collapsedRow - 8)
                        .offset(x: tickX(clip.start, model), y: 4)
                        .allowsHitTesting(false)
                }
            } else {
                ForEach(track.clips, id: \.id) { clip in
                    ArrangementClip(clip: clip, track: track, trackIndex: index, trackCount: count)
                }
            }
            // A take that records into the arrangement shows at once: a clip that grows with the playhead and
            // draws the sound or the notes as they come in. It covers what it will replace.
            if model.recording, model.recordSlots.isEmpty, model.takeTracks.contains(track.id), !model.isCollapsed(track) {
                LiveTakeClip(track: track)
            }
            // The first lane lies in the track row, over the clips and under their headers. In the automation
            // mode it takes the clicks there; otherwise it only shows and the clips keep their drags.
            // The lane edits inside its limits (`laneTarget`), and the pen draws one step per cell of the grid shown.
            if let first = model.shownLanes(track).first, let target = model.project.automationTarget(first).map(model.laneTarget) {
                let h = max(8, model.laneHeight(track) - ArrangementClip.headerHeight - 4)
                let ppt = model.pixelsPerBar / Double(model.barTicks)
                let points = model.automationPoints(track, first)
                // A click on the curve adds a point, a click on a point removes it, a drag moves it. Beside the
                // curve the clicks go to the clips. The automation mode (⌥A) and the pen (B) take the whole row,
                // and so does a track without clips (the master's tempo lane): a drag there marks points.
                let whole = model.automationEdit || model.drawMode || track.clips.isEmpty
                ZStack(alignment: .topLeading) {
                    MainLaneCurve(target: target, points: points, ppt: ppt).allowsHitTesting(false)
                    AutomationEditor(target: target, points: points, pixelsPerTick: ppt,
                                     width: width, height: h, tint: Theme.automationDot, pen: model.drawMode, penGrid: max(1, model.arrangementGrid),
                                     backgroundOpacity: 0,
                                     hitShape: whole ? nil : AnyShape(CurveHitShape(target: target, points: points, ppt: ppt)),
                                     outerRange: selectedStretch) { pts in
                        model.apply(.setAutomation(track: track.id, target: first, points: pts))
                    }
                }
                .frame(width: width, height: h)
                .overlay(alignment: .topLeading) {
                    // Which parameter lies over the clips.
                    Text(LaneGroup.shortName(target)).font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.automationDot)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Theme.background.opacity(0.75), in: RoundedRectangle(cornerRadius: 3))
                        .padding(.leading, 4).padding(.top, 2)
                        .allowsHitTesting(false)
                }
                .offset(y: ArrangementClip.headerHeight + 2)
            }
            // The lanes after the first, below the track row.
            ForEach(Array(model.shownLanes(track).enumerated()).dropFirst(), id: \.element) { i, address in
                let laneRow = model.automationHeight(track)
                if let target = model.project.automationTarget(address).map(model.laneTarget) {
                    // Under each lane a faint copy of the track's clips: where the sound is, under the curve.
                    ZStack(alignment: .topLeading) {
                        ClipGhosts(track: track, height: laneRow)
                        AutomationEditor(target: target, points: model.automationPoints(track, address),
                                         pixelsPerTick: model.pixelsPerBar / Double(model.barTicks),
                                         width: width, height: laneRow, tint: Theme.track(track.colorIndex), pen: model.drawMode, penGrid: max(1, model.arrangementGrid),
                                         backgroundOpacity: 0.3, outerRange: selectedStretch) { pts in
                            model.apply(.setAutomation(track: track.id, target: address, points: pts))
                        }
                    }
                    .frame(width: width, height: laneRow, alignment: .topLeading)
                    .overlay(alignment: .topLeading) { ClipOverrideSpans(address: address, height: laneRow) }
                    .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
                    .offset(y: model.laneHeight(track) + CGFloat(i - 1) * laneRow)
                }
            }
        }
        .frame(width: width, height: model.rowHeight(track), alignment: .topLeading)
        .background(Theme.background)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        .contentShape(Rectangle())
        // A click on empty space picks the track and puts the playhead there, snapped: play goes on from
        // there, or starts there later while stopped. Simultaneous, so the double click of a MIDI track and
        // the marquee of the view above do not hold it back; a click on a clip is the clip's and is skipped here.
        .simultaneousGesture(SpatialTapGesture().onEnded { v in
            model.laneAnswered()
            let onClip = v.location.y < model.laneHeight(track)
                && track.clips.contains { tickX($0.start, model) <= v.location.x && v.location.x < tickX($0.start + $0.length, model) }
            guard !onClip else { return }
            model.selectedTrack = track.id
            model.clearSelection()
            if v.location.y < model.laneHeight(track) {
                model.seekFromClick(to: model.snap(xTick(v.location.x, model), alt: NSEvent.modifierFlags.contains(.command)))
            }
        })
        .contextMenu { LaneMenu(track: track) }
        // A double-click on a clip opens it in the panel (this gesture takes the double-click from the clip's own
        // tap); on empty space of a MIDI track it makes a new clip.
        .gesture(SpatialTapGesture(count: 2).onEnded { v in
            model.laneAnswered()
            let hit = v.location.y < model.laneHeight(track)
                ? track.clips.first { tickX($0.start, model) <= v.location.x && v.location.x < tickX($0.start + $0.length, model) } : nil
            if let clip = hit {
                model.select(clip: clip.id, extend: false)
                model.selectedTrack = track.id
                model.showClip(clip.id, open: true)
            } else if track.kind == .midi {
                model.createMIDIClip(track: track.id, at: xTick(v.location.x, model))
            }
        })
        .onDrop(of: [.fileURL, .text], delegate: LaneDrop(model: model, track: track.id))
        .overlay(alignment: .topLeading) { if let m = model.dropMark, m.track == track.id { dropPlaceholder(m) } }
    }
}

extension Clip {
    /// An audio clip switched off with 0 or "Deactivate Clip": it is drawn grey.
    var isDeactivated: Bool { if case .audio(let a) = self { return a.muted }; return false }
}

private struct ArrangementClip: View {
    @Environment(AppModel.self) private var model
    let clip: Clip
    let track: Track
    let trackIndex: Int
    let trackCount: Int
    @State private var drag: CGSize = .zero
    /// Command at the start of a header drag copies, as in Live; pressed later it skips the grid. `nil`: no drag.
    @State private var commandAtStart: Bool?
    /// While the left edge is dragged: the new start, snapped and kept within the file. The content stays in place.
    @State private var trimStart: Tick?
    /// While the right edge is dragged: the new end, snapped.
    @State private var resizeEnd: Tick?
    /// A drag in the body marks a range; a plain click there places the playhead instead.
    @State private var marking = false
    /// The range start, snapped once with the Command key as it was at the press.
    @State private var markStart: Tick?

    /// The earliest start of the left edge: the first sample of an audio file, else the timeline start. A looping
    /// audio clip goes round its file, so it can start anywhere. The edge may run over the clip before: at the
    /// drop the clip wins and cuts that one away, as a moved clip does.
    private var earliestStart: Tick {
        if case .audio(let a) = clip, !a.loop || model.sourceTicks(of: a) == nil { return max(0, clip.start - a.offset) }
        return 0
    }

    /// The left edge position for a drag of `dx` points: snapped (Command skips the grid), and stopped at
    /// the file start and one grid step before the end.
    private func trimTarget(_ dx: CGFloat) -> Tick {
        let end = clip.start + clip.length
        let wanted = model.snap(xTick(tickX(clip.start, model) + dx, model), alt: NSEvent.modifierFlags.contains(.command))
        let latest = end - Tick(max(1, min(clip.length.rawValue - 1, Int64(Tick.perQuarter / 4))))
        return min(max(wanted, earliestStart), latest)
    }

    /// The right edge position for a drag of `dx` points: snapped (Command skips the grid) and after the start.
    /// It may run over the next clip: at the drop this clip wins and cuts that one away.
    private func resizeTarget(_ dx: CGFloat) -> Tick {
        let end = model.snap(xTick(tickX(clip.start + clip.length, model) + dx, model), alt: NSEvent.modifierFlags.contains(.command))
        return max(end, clip.start + Tick(1))
    }

    /// A MIDI clip as it will be after the edges move to `start` and `end`, for drawing during the drag.
    static func preview(_ m: MIDIClip, start: Tick, end: Tick) -> MIDIClip {
        guard start != m.start || end != m.start + m.length else { return m }
        var clip = Clip.midi(m)
        if start != m.start, let c = clip.trimmingStart(to: start) { clip = c }
        if end != m.start + m.length, let c = clip.endingAt(end) { clip = c }
        if case .midi(let out) = clip { return out }
        return m
    }

    /// The clip being dragged follows its own gesture; the rest of a marked group follows it.
    /// Where a header drag puts the clip: its new start (on the grid unless Command is held) and the
    /// number of track rows it moves.
    private func moveTarget(_ t: CGSize) -> (start: Tick, shift: Int) {
        let flags = NSEvent.modifierFlags
        let start = model.snap(xTick(tickX(clip.start, model) + t.width, model), alt: flags.contains(.command) && commandAtStart != true)
        let shift = model.rowIndex(atY: model.rowTop(trackIndex) + model.laneHeight(track) / 2 + t.height) - trackIndex
        return (start, shift)
    }

    /// The marked range this clip's header drags: the range covers the clip's track and part of the clip.
    private var draggedRange: RangeSelection? {
        guard let r = model.rangeSelection, r.end > r.start, r.tracks.contains(track.id),
              clip.start < r.end, clip.start + clip.length > r.start else { return nil }
        return r
    }

    /// Where a header drag puts the marked range: its start on the grid (Command pressed during the drag skips
    /// it) and the rows it moves.
    private func rangeTarget(_ r: RangeSelection, _ t: CGSize) -> (delta: Int64, shift: Int) {
        let flags = NSEvent.modifierFlags
        let start = model.snap(xTick(tickX(r.start, model) + t.width, model), alt: flags.contains(.command) && commandAtStart != true)
        let shift = model.rowIndex(atY: model.rowTop(trackIndex) + model.laneHeight(track) / 2 + t.height) - trackIndex
        return (start.rawValue - r.start.rawValue, shift)
    }

    private var shown: CGSize { drag != .zero ? drag : (model.selectedClips.contains(clip.id) ? model.groupDrag : .zero) }

    var body: some View {
        let tint = Theme.track(clip.colorIndex ?? track.colorIndex)
        let x = tickX(clip.start, model)
        // While an edge is dragged, the clip shows its new range: the start, the length and the file offset move together.
        let shownStart = trimStart ?? clip.start
        let shownEnd = resizeEnd ?? (clip.start + clip.length)
        let shownLength = max(Tick(1), shownEnd - shownStart)
        let trim = tickX(shownStart, model) - x
        let w = max(6, tickX(shownLength, model))
        let selected = model.selectedClips.contains(clip.id) || model.selectedClip == clip.id
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.clipBody(clip.colorIndex ?? track.colorIndex))
            // The header strip in the clip colour, like Live's: it is the grip of the clip.
            // A selected clip shows it at a glance, as in Live: a light header with dark text and a lighter body.
            UnevenRoundedRectangle(topLeadingRadius: Theme.radius, topTrailingRadius: Theme.radius)
                .fill(selected ? Theme.text.opacity(0.92) : tint.opacity(0.7)).frame(height: Self.headerHeight)
            if selected { RoundedRectangle(cornerRadius: Theme.radius).fill(Color.white.opacity(0.08)).allowsHitTesting(false) }
            if case .midi(let m) = clip {
                // Where a looped clip starts its cycle again: a faint line in the header, as in Live.
                let p = Self.preview(m, start: shownStart, end: shownEnd)
                if p.loop, p.cycle < p.length {
                    let ppt = model.pixelsPerBar / Double(model.barTicks)
                    Canvas { ctx, size in
                        let cycle = p.cycle.rawValue
                        var t = cycle - p.loopPhase.rawValue
                        if t == cycle && p.loopPhase.rawValue != 0 { t = 0 }
                        var last = -CGFloat.infinity
                        while t < p.length.rawValue {
                            let x = (CGFloat(Double(t) * ppt)).rounded() + 0.5
                            // Zoomed far out the lines would fill the header: keep at least 4 points between them.
                            if t > 0, x - last >= 4 { ctx.fill(Path(CGRect(x: x - 0.5, y: 2, width: 1, height: size.height - 4)), with: .color(Theme.onTint.opacity(0.35))); last = x }
                            t += cycle
                        }
                    }
                    .frame(width: w, height: Self.headerHeight).allowsHitTesting(false)
                }
            }
            if case .audio(let a) = clip, let peaks = model.waveforms[a.asset], let asset = model.project.asset(a.asset) {
                // Drawn through the clip's warp mapping, so a warped clip keeps its beats where they sound at any
                // tempo. A looping clip dragged out past the file start shows the end of the file there.
                WaveformView(peaks: peaks, color: tint.opacity(0.9),
                             sourceAt: model.waveMap(a, asset, elapsed: (shownStart - clip.start).rawValue, length: shownLength), gainDb: a.gainDb)
                    .padding(.top, 16).padding(.bottom, 3)
            }
            if case .audio(let a) = clip, let env = a.gainEnvelope, !env.isEmpty {
                EnvelopeLine(points: env, length: a.length, color: Theme.text.opacity(0.85)).padding(.top, 16).padding(.bottom, 3)
            }
            if !clip.lanes.isEmpty { MiniCurves(clip: clip, owner: track).padding(.top, 16).padding(.bottom, 3).padding(.horizontal, 2) }
            if case .midi(let m) = clip {
                // While an edge is dragged, a looped clip shows its loop running on into the new range.
                MiniNotes(clip: Self.preview(m, start: shownStart, end: shownEnd)).padding(.top, 16).padding(.bottom, 3).padding(.horizontal, 2)
            }
            Text(model.clipName(clip)).font(.system(size: 10, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Theme.background : Theme.onTint)
                .padding(.horizontal, 6).padding(.top, 3).lineLimit(1)
        }
        .frame(width: w, height: model.laneHeight(track) - 6)
        // A deactivated clip goes grey, as in Live: it stays in place but does not play.
        .saturation(clip.isDeactivated ? 0 : 1).opacity(clip.isDeactivated ? 0.5 : 1)
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(selected ? Theme.text : tint.opacity(0.55), lineWidth: selected ? 2 : 1))
        // The header: a click marks the clip, a drag moves it. The body: a click places the playhead, a drag
        // marks a time range in the clip. Both honour the grid; Command does the opposite.
        .overlay(alignment: .top) {
            Rectangle().fill(.clear).frame(height: Self.headerHeight).contentShape(Rectangle())
                .onTapGesture {
                    model.laneAnswered()
                    let extend = NSEvent.modifierFlags.contains(.shift) || NSEvent.modifierFlags.contains(.command)
                    model.select(clip: clip.id, extend: extend)
                    model.selectedTrack = track.id
                    // The playhead goes to the clip start, so play starts with the clip.
                    if !extend { model.seekFromClick(to: clip.start) }
                    // Every click shows the clip in the panel, also when it was selected already and the panel
                    // showed the track; a double-click also opens the panel on the clip's notes or waveform.
                    if !extend { model.showClip(clip.id, open: NSApp.currentEvent?.clickCount == 2) }
                }
                // Measured in the window: the header moves with the drag, and a drag measured in it fed its own
                // movement back, so the clip flickered and fell behind the pointer. While it is dragged the clip
                // shows where it will land: on the grid and on a track row.
                .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .onChanged { g in
                        model.laneAnswered()
                        if commandAtStart == nil { commandAtStart = NSEvent.modifierFlags.contains(.command) }
                        // A marked range over this clip: the header drags the range, not the whole clip.
                        if let r = draggedRange {
                            let t = rangeTarget(r, g.translation)
                            let tracks = model.orderedTracks
                            let rows = tracks.indices.filter { r.tracks.contains(tracks[$0].id) }
                            let shift = min(max(t.shift, -(rows.first ?? 0)), tracks.count - 1 - (rows.last ?? 0))
                            let start = Tick(max(0, r.start.rawValue + t.delta))
                            model.rangeDrag = RangeSelection(start: start, end: start + (r.end - r.start),
                                                             tracks: Set(rows.map { tracks[$0 + shift].id }))
                            return
                        }
                        if !model.selectedClips.contains(clip.id) { model.select(clip: clip.id, extend: false) }
                        let target = moveTarget(g.translation)
                        let rows = model.arrangementTracks.count
                        let dy = trackIndex < rows ? model.rowTop(min(rows - 1, max(0, trackIndex + target.shift))) - model.rowTop(trackIndex) : 0
                        // Never exactly zero: zero means "no drag" to the other clips of the selection.
                        let moved = CGSize(width: tickX(target.start, model) - tickX(clip.start, model) + 0.0001, height: dy)
                        drag = moved
                        model.groupDrag = moved
                    }
                    .onEnded { g in
                        // Option at the drop copies; so does Command held from the start of the drag, as in Live.
                        let copy = NSEvent.modifierFlags.contains(.option) || commandAtStart == true
                        defer { commandAtStart = nil }
                        if let r = draggedRange {
                            model.rangeDrag = nil
                            let t = rangeTarget(r, g.translation)
                            model.moveRange(r, delta: t.delta, trackShift: t.shift, copy: copy)
                            return
                        }
                        drag = .zero
                        model.groupDrag = .zero
                        let target = moveTarget(g.translation)
                        model.moveClips(Array(model.selectedClips.union([clip.id])), deltaTicks: target.start.rawValue - clip.start.rawValue,
                                        trackShift: target.shift, copy: copy)
                    })
                .hint("Header: click to mark the clip (while stopped, the playhead goes to its start), drag to move it. With a range marked over the clip, the drag moves the marked part of every marked track. Command held before the drag, or Option at the drop, copies; Command pressed during the drag skips the grid. A clip placed over another cuts that one away.")
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(.clear).frame(height: max(0, model.laneHeight(track) - 6 - Self.headerHeight)).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        model.laneAnswered()
                        // Command counts at the press for the start, and at each moment for the end.
                        if markStart == nil { markStart = model.snapPointer(bodyTick(g.startLocation.x)) }
                        guard abs(g.translation.width) > 3, let start = markStart else { return }
                        marking = true
                        model.selectRange(from: start, to: model.snapPointer(bodyTick(g.location.x)), tracks: [track.id])
                    }
                    .onEnded { g in
                        let alt = NSEvent.modifierFlags.contains(.command)
                        defer { markStart = nil }
                        if marking, let start = markStart {
                            model.selectRange(from: start, to: model.snap(bodyTick(g.location.x), alt: alt), tracks: [track.id])
                        } else if NSApp.currentEvent?.clickCount ?? 1 >= 2 {
                            // A double-click on the body opens the clip in the panel, as in Live.
                            model.select(clip: clip.id, extend: false)
                            model.selectedTrack = track.id
                            model.showClip(clip.id, open: true)
                        } else {
                            model.selectedTrack = track.id
                            model.seekFromClick(to: model.snap(bodyTick(g.location.x), alt: alt))
                        }
                        marking = false
                    })
                .hint("Body: click to place the playhead (while playing, the insert marker: Space or Stop goes there), drag to mark a range (Command at the press frees the start, Command at the release frees the end). ⌘E splits the clip at its ends, Delete takes it out and leaves a gap, ⇧⌘Delete takes the time out of the arrangement. Command skips the grid.")
        }
        // A clip narrower than its two grips has no body to grab: the grips go, the clip can still be moved.
        .overlay(alignment: .leading) {
            if w >= 24 { Rectangle().fill(.clear).frame(width: 8).contentShape(Rectangle())
                // Measured in the window, not in the edge itself: the edge moves with the drag, which made it flicker.
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged {
                        model.laneAnswered()
                        trimStart = trimTarget($0.translation.width)
                        model.edgeDrag = EdgeDrag(track: track.id, clip: clip.id, start: trimStart!, end: clip.start + clip.length)
                    }
                    .onEnded { g in
                        // A clip only shows part of its file. Dragged out past the file start, it stops there.
                        let start = trimTarget(g.translation.width)
                        trimStart = nil
                        model.edgeDrag = nil
                        guard start != clip.start else { return }
                        let period: Tick? = { if case .audio(let a) = clip { return model.sourceTicks(of: a) }; return nil }()
                        if let trimmed = clip.trimmingStart(to: start, period: period) { model.apply(.placeClip(track: track.id, clip: trimmed)) }
                        else { model.status = "The clip cannot start there" }
                    })
                // SwiftUI's pointer style, not a push and pop of NSCursor: from one clip's edge straight onto the
                // next clip's edge the pop of the old edge came after the push of the new one and took it away.
                .pointerStyle(.frameResize(position: .leading, directions: [.outward]))
                .hint("Drag to trim the start. The sound stays in place; a looped MIDI clip runs its loop on to the left. The edge may run over the clip before: at the release this clip cuts it away. Command skips the grid.")
            }
        }
        .overlay(alignment: .trailing) {
            if w >= 24 { Rectangle().fill(.clear).frame(width: 8).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { g in
                        model.laneAnswered()
                        resizeEnd = resizeTarget(g.translation.width)
                        model.edgeDrag = EdgeDrag(track: track.id, clip: clip.id, start: clip.start, end: resizeEnd!)
                    }
                    .onEnded { g in
                        let end = resizeTarget(g.translation.width)
                        resizeEnd = nil
                        model.edgeDrag = nil
                        // A looped MIDI clip keeps its cycle, so a longer clip repeats it.
                        guard end != clip.start + clip.length, let resized = clip.endingAt(end) else { return }
                        model.apply(.placeClip(track: track.id, clip: resized))
                    })
                .pointerStyle(.frameResize(position: .trailing, directions: [.outward]))
                .hint("Drag to set the end. A looped MIDI clip repeats its loop. The edge may run over the next clip: at the release this clip cuts it away. Command skips the grid.")
            }
        }
        // A neighbour's edge dragged over this clip: the part it will cut away is not drawn, so only the
        // notes and sound that stay show.
        .mask(alignment: .leading) { coveredMask(width: w, from: shownStart) }
        .offset(x: x + trim + shown.width, y: 3 + shown.height)
        .zIndex(shown == .zero && trimStart == nil && resizeEnd == nil ? 0 : 10)
        .contextMenu { ArrangementClipMenu(clip: clip, track: track) }
    }

    /// The height of the header strip with the name; the body is the rest.
    static let headerHeight: CGFloat = 16

    /// What of this clip stays visible while another clip's edge on the track covers part of it.
    @ViewBuilder private func coveredMask(width: CGFloat, from start: Tick) -> some View {
        if let e = model.edgeDrag, e.track == track.id, e.clip != clip.id,
           e.start < clip.start + clip.length, e.end > clip.start {
            let left = max(0, tickX(e.start, model) - tickX(start, model))
            let right = max(0, tickX(start, model) + width - tickX(e.end, model))
            ZStack(alignment: .leading) {
                Rectangle().frame(width: min(width, left))
                Rectangle().frame(width: min(width, right)).offset(x: width - min(width, right))
            }
            .frame(width: width, alignment: .leading)
        } else {
            Rectangle()
        }
    }

    /// The tick under an x in the clip body; a drag may leave the clip to the left or the right.
    private func bodyTick(_ x: CGFloat) -> Tick {
        Tick(max(0, clip.start.rawValue + Int64(Double(x) / model.pixelsPerBar * Double(model.barTicks))))
    }
}

private struct Playhead: View {
    @Environment(AppModel.self) private var model
    let height: CGFloat

    var body: some View {
        // A seek while stopped moves the playhead too: the timeline is paused then, so the view reads the
        // seek count and redraws on it.
        let _ = model.seekRevision
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !model.transportPlaying)) { _ in
            Rectangle().fill(.white).frame(width: 1.5, height: height)
                .offset(x: tickX(model.currentTick, model))
        }
        // The insert marker of a click while playing: a dashed line where Space or Stop will go.
        .overlay(alignment: .topLeading) {
            if model.transportPlaying, let m = model.insertMarker {
                Path { p in p.move(to: CGPoint(x: 0.75, y: 0)); p.addLine(to: CGPoint(x: 0.75, y: height)) }
                    .stroke(Theme.text.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .frame(width: 2, height: height)
                    .offset(x: tickX(m, model))
            }
        }
        .allowsHitTesting(false)
    }
}

/// The loop brace in the ruler, like Live's: drag its ends to resize the loop, drag its middle to move it,
/// click it to turn the loop on or off. It stays visible, dimmed, while the loop is off.
private struct LoopBrace: View {
    @Environment(AppModel.self) private var model
    let width: CGFloat
    @State private var dragStart: CGFloat = 0
    @State private var dragEnd: CGFloat = 0

    var body: some View {
        if let loop = model.project.loop {
            let on = loop.enabled
            let tint = on ? Theme.accent : Theme.dim
            let x0 = tickX(loop.start, model) + dragStart
            let x1 = tickX(loop.end, model) + dragEnd
            let length = loop.end.rawValue - loop.start.rawValue
            ZStack(alignment: .topLeading) {
                if on {
                    Rectangle().fill(Theme.accent.opacity(0.07)).frame(width: max(1, x1 - x0)).offset(x: x0).allowsHitTesting(false)
                }
                // The brace itself. Its hit zone is the lower part of the ruler; the part above still scrubs.
                Rectangle().fill(tint.opacity(on ? 1 : 0.5)).frame(width: max(1, x1 - x0), height: 5)
                    .frame(width: max(1, x1 - x0), height: 10, alignment: .bottom)
                    .contentShape(Rectangle())
                    .offset(x: x0, y: rulerHeight - 10)
                    .gesture(DragGesture().onChanged { dragStart = $0.translation.width; dragEnd = $0.translation.width }.onEnded { g in
                        dragStart = 0; dragEnd = 0
                        let start = model.snapPointer(xTick(tickX(loop.start, model) + g.translation.width, model))
                        model.setLoop(start: start, end: Tick(start.rawValue + length))
                    })
                    .onTapGesture { model.toggleLoop() }
                    .hint(on ? "Loop brace: drag to move the loop, drag an end to resize it, click to turn the loop off (⇧⌘L)."
                          : "Loop is off. Click the brace to turn it on (⇧⌘L); drag it or its ends to set the range first.")
                handle(x: x0, tint: tint).gesture(DragGesture().onChanged { dragStart = $0.translation.width }.onEnded { g in
                    dragStart = 0
                    model.setLoop(start: model.snapPointer(xTick(tickX(loop.start, model) + g.translation.width, model)), end: loop.end)
                })
                .hint("Loop start")
                handle(x: x1 - 6, tint: tint).gesture(DragGesture().onChanged { dragEnd = $0.translation.width }.onEnded { g in
                    dragEnd = 0
                    model.setLoop(start: loop.start, end: model.snapPointer(xTick(tickX(loop.end, model) + g.translation.width, model)))
                })
                .hint("Loop end")
            }
        }
    }

    private func handle(x: CGFloat, tint: Color) -> some View {
        Rectangle().fill(tint).frame(width: 6, height: 14).offset(x: x, y: rulerHeight - 14).contentShape(Rectangle())
    }
}

/// The marked time range, drawn over each marked track.
/// The marquee while it is dragged: the grid steps it will select on each track row, as faint cells, and a frame
/// round each clip it touches. The selection itself is made at the release, as before.
private struct MarqueePreview: View {
    @Environment(AppModel.self) private var model
    let tracks: [Track]
    let start: Tick
    let end: Tick
    let first: Int
    let last: Int

    var body: some View {
        let a = min(start, end), b = max(max(start, end), min(start, end) + Tick(1))
        let lo = max(0, min(first, tracks.count - 1)), hi = max(lo, min(last, tracks.count - 1))
        let ppb = model.pixelsPerBar * Double(Tick.perQuarter) / Double(model.barTicks)
        let step = max(1, model.gridStep(pxPerBeat: CGFloat(ppb)))
        Canvas { ctx, _ in
            for i in lo...hi {
                let track = tracks[i]
                let top = model.rowTop(i), h = model.laneHeight(track)
                let x0 = tickX(a, model), x1 = tickX(b, model)
                // The range as a whole, faint, so a range finer than the grid still shows.
                ctx.fill(Path(CGRect(x: x0, y: top + 1, width: max(1, x1 - x0), height: h - 2)), with: .color(Theme.accent.opacity(0.08)))
                // One cell per grid step, with a gap between cells; too many to tell apart: the range alone.
                let cells = (b.rawValue - a.rawValue) / step
                let cellPx = CGFloat(Double(step) * model.pixelsPerBar / Double(model.barTicks))
                if cells <= 512, cellPx >= 4 {
                    var t = (a.rawValue / step) * step
                    while t < b.rawValue {
                        let c0 = max(t, a.rawValue), c1 = min(t + step, b.rawValue)
                        let r = CGRect(x: tickX(Tick(c0), model) + 1, y: top + 3, width: max(1, tickX(Tick(c1), model) - tickX(Tick(c0), model) - 2), height: h - 6)
                        ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(Theme.accent.opacity(0.16)))
                        t += step
                    }
                }
                // The clips the range touches.
                for clip in track.clips where clip.start < b && clip.start + clip.length > a {
                    let r = CGRect(x: tickX(clip.start, model), y: top + 3, width: tickX(clip.length, model), height: h - 6)
                    ctx.stroke(Path(roundedRect: r, cornerRadius: Theme.radius), with: .color(Theme.accent), lineWidth: 1.5)
                }
            }
            // The range edges, across every row it covers.
            let yTop = model.rowTop(lo), yBottom = model.rowTop(hi) + model.rowHeight(tracks[hi])
            for x in [tickX(a, model), tickX(b, model)] {
                ctx.fill(Path(CGRect(x: x - 0.5, y: yTop, width: 1, height: yBottom - yTop)), with: .color(Theme.accent.opacity(0.9)))
            }
        }
        .frame(width: tickX(max(b, Tick(1)), model) + 4, height: model.rowsHeight, alignment: .topLeading)
    }
}

private struct SelectionOverlay: View {
    @Environment(AppModel.self) private var model
    let tracks: [Track]

    var body: some View {
        // Where a dragged range will land: an outline on each row it reaches.
        if let d = model.rangeDrag {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                if d.tracks.contains(track.id) {
                    Rectangle().fill(Theme.accent.opacity(0.10))
                        .overlay(Rectangle().stroke(Theme.accent, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        .frame(width: max(1, tickX(d.end, model) - tickX(d.start, model)), height: model.rowHeight(track))
                        .offset(x: tickX(d.start, model), y: model.rowTop(index))
                        .allowsHitTesting(false)
                }
            }
        }
        if let r = model.rangeSelection {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                if r.tracks.contains(track.id) {
                    Rectangle().fill(.white.opacity(0.10))
                        .frame(width: max(1, tickX(r.end, model) - tickX(r.start, model)), height: model.rowHeight(track))
                        .offset(x: tickX(r.start, model), y: model.rowTop(index))
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

/// A tiny picture of the notes of a MIDI clip.
/// A faint copy of a track's clips for an automation lane: the waveform or the notes of each clip at its
/// place on the timeline, low in contrast so the curve stays in front.
private struct ClipGhosts: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let height: CGFloat

    var body: some View {
        let tint = Theme.track(track.colorIndex)
        ZStack(alignment: .topLeading) {
            ForEach(track.clips, id: \.id) { clip in
                let x = tickX(clip.start, model), w = max(2, tickX(clip.start + clip.length, model) - x)
                ZStack {
                    RoundedRectangle(cornerRadius: 2).fill(tint.opacity(0.07))
                    switch clip {
                    case .audio(let a):
                        if let peaks = model.waveforms[a.asset], let asset = model.project.asset(a.asset) {
                            WaveformView(peaks: peaks, color: tint.opacity(0.22), sourceAt: model.waveMap(a, asset, elapsed: 0, length: a.length), gainDb: a.gainDb)
                        }
                    case .midi(let m):
                        MiniNotes(clip: m).opacity(0.25)
                    default:
                        EmptyView()
                    }
                }
                .frame(width: w, height: height - 6)
                .offset(x: x, y: 3)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The click area of a curve over clips: a band of 14 points around the line and a circle around each point.
private struct CurveHitShape: Shape {
    let target: AutomationTarget
    let points: [AutomationPoint]
    let ppt: Double

    func path(in rect: CGRect) -> Path {
        func y(_ v: Double) -> CGFloat { rect.height * (1 - CGFloat(target.position(v))) }
        var line = Path()
        var x: CGFloat = 0
        while x <= rect.width + 4 {
            let p = CGPoint(x: x, y: y(AutomationMath.value(points, at: Tick(Int64(Double(x) / ppt))) ?? target.def))
            if x == 0 { line.move(to: p) } else { line.addLine(to: p) }
            x += 4
        }
        // One union: a circle laid over the band in the other direction would cut a hole at the point.
        var area = line.strokedPath(StrokeStyle(lineWidth: 14, lineCap: .round, lineJoin: .round))
        for p in points {
            let px = CGFloat(Double(p.tick.rawValue) * ppt)
            area = area.union(Path(ellipseIn: CGRect(x: px - 8, y: y(p.value) - 8, width: 16, height: 16)))
        }
        return area
    }
}

/// The first automation lane of a track drawn over its clips: the curve and its points.
private struct MainLaneCurve: View {
    let target: AutomationTarget
    let points: [AutomationPoint]
    let ppt: Double

    var body: some View {
        Canvas { ctx, size in
            func y(_ v: Double) -> CGFloat { size.height * (1 - CGFloat(target.position(v))) }
            // No points yet: the default value as a dotted line, like in a lane.
            guard !points.isEmpty else {
                let line = Path { p in p.move(to: CGPoint(x: 0, y: y(target.def))); p.addLine(to: CGPoint(x: size.width, y: y(target.def))) }
                ctx.stroke(line, with: .color(.black.opacity(0.45)), style: StrokeStyle(lineWidth: 3, dash: [4, 3]))
                ctx.stroke(line, with: .color(Theme.automationDot.opacity(0.8)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                return
            }
            var path = Path()
            var x: CGFloat = 0
            while x <= size.width {
                let v = AutomationMath.value(points, at: Tick(Int64(Double(x) / ppt))) ?? target.def
                let p = CGPoint(x: x, y: y(v))
                if x == 0 { path.move(to: p) } else { path.addLine(to: p) }
                x += 2
            }
            ctx.stroke(path, with: .color(.black.opacity(0.5)), lineWidth: 3)
            ctx.stroke(path, with: .color(Theme.automationDot), lineWidth: 1.4)
            for p in points {
                let px = CGFloat(Double(p.tick.rawValue) * ppt)
                guard px >= -4, px <= size.width + 4 else { continue }
                let r = CGRect(x: px - 2.5, y: y(p.value) - 2.5, width: 5, height: 5)
                ctx.fill(Path(ellipseIn: r), with: .color(Theme.automationDot))
                ctx.stroke(Path(ellipseIn: r), with: .color(.black.opacity(0.6)), lineWidth: 1)
            }
        }
    }
}

/// The notes of a MIDI clip as they sound: a looped clip shows its cycle again and again over the whole
/// clip, with a faint line where each cycle starts.
private struct MiniNotes: View {
    let clip: MIDIClip

    var body: some View {
        Canvas { ctx, size in
            let total = Double(max(1, clip.length.rawValue))
            if clip.loop {
                let cycle = clip.cycle.rawValue
                var t = cycle - clip.loopPhase.rawValue
                while t < clip.length.rawValue {
                    let x = CGFloat(Double(t) / total) * size.width
                    ctx.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(Theme.text.opacity(0.18)))
                    t += cycle
                }
            }
            let notes = clip.unrolledNotes
            guard let lo = notes.map(\.pitch).min(), let hi = notes.map(\.pitch).max() else { return }
            let span = max(12, Int(hi) - Int(lo) + 1)
            let rowH = size.height / CGFloat(span)
            for n in notes {
                let x = CGFloat(Double(n.tick.rawValue) / total) * size.width
                let w = max(2, CGFloat(Double(n.length.rawValue) / total) * size.width)
                let y = CGFloat(Int(hi) - Int(n.pitch)) * rowH
                ctx.fill(Path(CGRect(x: x, y: y, width: w, height: max(1.5, rowH - 0.5))), with: .color(Theme.text.opacity(0.75)))
            }
        }
    }
}

/// A clip gain envelope inside an arrangement clip, -60...+12 dB from bottom to top.
struct EnvelopeLine: View {
    let points: [AutomationPoint]
    let length: Tick
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let total = Double(max(1, length.rawValue))
            var path = Path()
            let steps = max(2, Int(size.width / 3))
            for i in 0...steps {
                let t = Double(i) / Double(steps)
                let v = AutomationMath.value(points, at: Tick(Int64(t * total))) ?? 0
                let y = size.height * (1 - CGFloat((min(max(v, -60), 12) + 60) / 72))
                let pt = CGPoint(x: CGFloat(t) * size.width, y: y)
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            ctx.stroke(path, with: .color(color), lineWidth: 1.2)
        }
    }
}

/// The automation curves of a clip, drawn small inside the clip, one dashed line per lane.
struct MiniCurves: View {
    @Environment(AppModel.self) private var model
    let clip: Clip
    let owner: Track

    var body: some View {
        Canvas { ctx, size in
            let length = Double(max(1, clip.length.rawValue))
            let cycle = clip.automationCycle.rawValue
            for lane in model.project.effectiveLanes(of: clip, owner: owner) {
                guard let target = model.project.automationTarget(lane.target) else { continue }
                var path = Path()
                let steps = max(2, Int(size.width / 3))
                for i in 0...steps {
                    let t = Double(i) / Double(steps)
                    let v = AutomationMath.value(lane.points, at: Tick(Int64(t * length) % cycle)) ?? target.def
                    let pt = CGPoint(x: CGFloat(t) * size.width, y: size.height * (1 - CGFloat(target.position(v))))
                    if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                ctx.stroke(path, with: .color(Theme.text.opacity(0.8)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 2]))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Over a track lane: the spans where a clip's own automation overrides the lane, with the clip's curve.
/// A double-click opens that curve in the clip inspector.
private struct ClipOverrideSpans: View {
    @Environment(AppModel.self) private var model
    let address: ParameterAddress
    let height: CGFloat

    var body: some View {
        let target = model.project.automationTarget(address)
        ZStack(alignment: .topLeading) {
            ForEach(model.clipOverrides(address), id: \.clip.id) { item in
                let tint = Theme.track(item.tint)
                let w = max(4, tickX(item.clip.length, model))
                Canvas { ctx, size in
                    guard let target else { return }
                    let length = Double(max(1, item.clip.length.rawValue))
                    var path = Path()
                    let steps = max(2, Int(size.width / 3))
                    for i in 0...steps {
                        let t = Double(i) / Double(steps)
                        let v = AutomationMath.value(item.lane, at: Tick(Int64(t * length) % item.clip.automationCycle.rawValue)) ?? target.def
                        let pt = CGPoint(x: CGFloat(t) * size.width, y: size.height * (1 - CGFloat(target.position(v))))
                        if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                    }
                    ctx.stroke(path, with: .color(tint), lineWidth: 1.5)
                }
                .frame(width: w, height: height)
                .background(Theme.background.opacity(0.75))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(tint.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .overlay(alignment: .topLeading) {
                    Text("Clip: " + model.clipName(item.clip)).font(.system(size: 9, weight: .medium)).foregroundStyle(tint)
                        .lineLimit(1).padding(.horizontal, 4).padding(.top, 2)
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { openInClip(item.clip) }
                .contextMenu {
                    Button("Edit in Clip") { openInClip(item.clip) }
                    Button("Move Clip Automation to Track") { model.moveClipAutomationToTrack(item.clip.id) }
                }
                .hint("The clip's own automation overrides this lane here. Double-click to edit it in the clip.")
                .offset(x: tickX(item.clip.start, model))
            }
        }
    }

    private func openInClip(_ clip: Clip) {
        guard let owner = model.project.findClip(clip.id).flatMap({ model.project.track($0.track) }) else { return }
        model.openClipAutomation(clip.id, address: model.clipAddress(address, in: clip, owner: owner))
    }
}

/// Header column of the automation lanes. Each lane has a dropdown that picks its parameter, a dot when that
/// parameter holds points, and a close button. The last lane has a button that adds one more lane.
/// The labels of a track's automation lanes below its header. The first lane lies in the track row and
/// has its chooser in the header (`MainLaneChooser`); these are the lanes after it.
private struct AutomationLabels: View {
    @Environment(AppModel.self) private var model
    let track: Track

    var body: some View {
        let lanes = model.shownLanes(track)
        VStack(spacing: 0) {
            ForEach(Array(lanes.enumerated()).dropFirst(), id: \.element) { i, address in
                LaneChooser(track: track, index: i, address: address, showsDevice: true)
                    .padding(.horizontal, 8).padding(.top, 4)
                    .frame(height: model.automationHeight(track), alignment: .top)
                    .overlay(alignment: .bottom) { LaneHeightHandle(track: track, index: i) }
                    .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
                    // The last lane has the same small button as the track label, with a plus: one more lane below.
                    .overlay(alignment: .bottomTrailing) {
                        if i == lanes.count - 1 { AddLaneButton(track: track).padding(.trailing, 4).padding(.bottom, 3) }
                    }
            }
        }
    }
}

/// The bottom edge of an automation lane label: drag it to make every lane of the track taller or shorter, for
/// fine automation work. A double-click gives the lanes their default height.
private struct LaneHeightHandle: View {
    @Environment(AppModel.self) private var model
    let track: Track
    /// The lane's place below the track row, from 1.
    let index: Int
    @State private var start: CGFloat?

    var body: some View {
        Rectangle().fill(Color.clear).frame(height: 6).contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    if start == nil { start = model.automationHeight(track) }
                    // All lanes take the height: the edge of lane n moves n times as far, so it stays under the pointer.
                    model.setAutomationHeight(track.id, (start ?? AppModel.automationRow) + g.translation.height / CGFloat(max(1, index)))
                }
                .onEnded { _ in start = nil })
            .onTapGesture(count: 2) { model.automationHeights[track.id] = nil }
            .hint("Drag to change the height of this track's automation lanes. Double-click resets it.")
    }
}

/// The chooser of the first lane, at the bottom of the track header: the parameter whose curve lies over
/// the clips. With no lane below yet, the plus opens one.
private struct MainLaneChooser: View {
    @Environment(AppModel.self) private var model
    let track: Track

    var body: some View {
        let lanes = model.shownLanes(track)
        if let first = lanes.first {
            HStack(spacing: 2) {
                LaneChooser(track: track, index: 0, address: first, showsDevice: false)
                if lanes.count == 1 { AddLaneButton(track: track) }
            }
        }
    }
}

private struct AddLaneButton: View {
    @Environment(AppModel.self) private var model
    let track: Track

    var body: some View {
        Button { model.addLane(track) } label: {
            Image(systemName: "plus").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.dim)
                .padding(.horizontal, 4).frame(height: 14)
                .background(Theme.panelRaised.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.radius))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.line, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).hint("One more lane under this track, for another parameter")
    }
}

/// One lane's parameter: a chooser in the look of the app's dropdowns, a dot when it holds automation, and
/// a button that closes the lane.
private struct LaneChooser: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let index: Int
    let address: ParameterAddress
    let showsDevice: Bool

    var body: some View {
        let target = model.project.automationTarget(address)
        let hasPoints = model.automatedTargets(track).contains(address)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                LaneParameterMenu(track: track, index: index) {
                    HStack(spacing: 5) {
                        Circle().fill(hasPoints ? Theme.automationDot : Theme.dim.opacity(0.35)).frame(width: 6, height: 6)
                        Text(target.map(LaneGroup.shortName) ?? "?")
                            .font(.system(size: 10, weight: hasPoints ? .semibold : .regular))
                            .foregroundStyle(hasPoints ? Theme.text : Theme.dim).lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 7, weight: .semibold)).foregroundStyle(Theme.dim)
                    }
                    .padding(.horizontal, 6).frame(minWidth: 84, maxWidth: 130).frame(height: 18)
                    .background(Theme.panelRaised.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.radius + 2))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius + 2).strokeBorder(Theme.line, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .fixedSize()
                .hint(index == 0 ? "\(target?.name ?? "This parameter") lies over the clips of this track. Click to show another parameter there. Turn on the automation mode to edit it over the clips."
                      : hasPoints ? "\(target?.name ?? "This lane") holds automation. Click to show another parameter in this lane."
                      : "\(target?.name ?? "This lane") has no automation yet: the dotted line is the default value. Click to show another parameter.")
                if showsDevice { Spacer(minLength: 0) }
                Button { model.setLane(track, address, shown: false) } label: {
                    Image(systemName: "xmark").font(.system(size: 8)).frame(width: 16, height: 16).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(Theme.dim).hint(index == 0 ? "Close this lane; the next one moves up into the track" : "Close this lane")
            }
            if showsDevice, let device = target.flatMap(deviceName) {
                Text(device).font(.system(size: 9)).foregroundStyle(Theme.dim.opacity(0.8)).lineLimit(1).padding(.leading, 5).padding(.top, 2)
            }
            if let target, target.choices.isEmpty {
                LaneLimits(target: target).padding(.leading, 5).padding(.top, 3)
            }
        }
    }

    /// The device part of a target name: "Reverb" from "Drums › Reverb › Size". The track name in front is
    /// not shown, the lane sits under its track; a mixer parameter ("Drums › Volume") has no device.
    private func deviceName(_ target: AutomationTarget) -> String? {
        let parts = target.name.components(separatedBy: " › ").dropFirst().dropLast()
        return parts.isEmpty ? nil : parts.joined(separator: " › ")
    }
}

/// The lower and upper limit of a lane: the lane shows only that range, and a drag or the pen stays inside it.
/// Type a value, or drag a field up or down (Shift is fine).
private struct LaneLimits: View {
    @Environment(AppModel.self) private var model
    /// The parameter with its whole range.
    let target: AutomationTarget

    var body: some View {
        let shown = model.laneTarget(target)
        HStack(spacing: 3) {
            LimitField(value: shown.min, unit: target.unit) { model.setLaneRange(target, low: $0, high: shown.max) }
            Text("to").font(.system(size: 9)).foregroundStyle(Theme.dim)
            LimitField(value: shown.max, unit: target.unit) { model.setLaneRange(target, low: shown.min, high: $0) }
            if !target.unit.isEmpty { Text(target.unit).font(.system(size: 9)).foregroundStyle(Theme.dim).lineLimit(1) }
        }
        .hint("The lane's lower and upper limit: the lane shows this range, and a drag or the pen stays inside it. Type a value or drag a field; Shift is fine. A drag in the lane with Shift held moves a tenth as far.")
    }
}

private struct LimitField: View {
    let value: Double
    let unit: String
    let commit: (Double) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain).font(.system(size: 9, design: .monospaced)).multilineTextAlignment(.trailing)
            .padding(.horizontal, 3).frame(width: 40, height: 14)
            .background(Theme.panelRaised.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.radius))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.line, lineWidth: 1))
            .focused($focused)
            .onSubmit { apply() }
            .onChange(of: focused) { _, now in if !now { apply() } }
            .onAppear { text = Self.format(value) }
            .onChange(of: value) { if !focused { text = Self.format(value) } }
            .dragsValue(focus: $focused) { n, fine in
                let step = fine ? 0.1 : unit == "BPM" || abs(value) >= 10 ? 1 : 0.01
                commit(((value + Double(n) * step) / step).rounded() * step)
            }
    }

    private static func format(_ v: Double) -> String {
        abs(v - v.rounded()) < 0.0005 ? String(Int(v.rounded())) : String(format: abs(v) >= 10 ? "%.1f" : "%.2f", v)
    }

    private func apply() {
        guard let v = Double(text.replacingOccurrences(of: ",", with: ".")), v.isFinite else { text = Self.format(value); return }
        if v != value { commit(v) }
        text = Self.format(v)
    }
}

/// Clicks in the arrangement lanes once stopped reaching the lanes after a recording, while the buttons
/// around them still worked; only a restart freed them. The cause is not found yet. The watchdog notices it:
/// a plain click in the lanes that no lane gesture answered builds the lanes again, so the next click works,
/// and `ui_state` counts it as `laneResets`.
@MainActor final class LaneWatchdog {
    private var token: Any?
    private var down: (time: TimeInterval, at: CGPoint)?

    func install(_ model: AppModel) {
        guard token == nil else { return }
        token = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self, weak model] event in
            MainActor.assumeIsolated { if let model { self?.handle(event, model) } }
            return event
        }
    }

    func remove() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
        down = nil
    }

    private func handle(_ event: NSEvent, _ model: AppModel) {
        guard let window = event.window, !(window is NSPanel), window.attachedSheet == nil, let content = window.contentView else {
            down = nil
            return
        }
        // SwiftUI measures from the top left of the window, AppKit from the bottom left.
        let p = CGPoint(x: event.locationInWindow.x, y: content.bounds.height - event.locationInWindow.y)
        if event.type == .leftMouseDown {
            let plain = event.modifierFlags.intersection([.control, .command, .option, .shift]).isEmpty
            down = plain && event.clickCount == 1 && model.viewMode == .arrangement && model.laneRect.contains(p) ? (event.timestamp, p) : nil
            return
        }
        guard let d = down else { return }
        down = nil
        // A drag that moved is a marquee or a clip drag below their start distance: it answers nothing.
        guard hypot(p.x - d.at.x, p.y - d.at.y) < 2 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak model] in
            // Not while the next press runs: a rebuild then took that click too (the playhead did not move).
            guard let model, model.viewMode == .arrangement, model.laneHeartbeat < d.time,
                  NSEvent.pressedMouseButtons == 0 else { return }
            model.resetLanes()
        }
    }
}

/// The take while it records into the arrangement: from the record start to where the take now ends, with the
/// input's peaks (audio) or the notes played (MIDI). The finished clip replaces it.
private struct LiveTakeClip: View {
    @Environment(AppModel.self) private var model
    let track: Track

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20)) { _ in
            // An arrangement take runs straight on with the timeline, so it ends at the playhead. The tempo map
            // places it: with tempo automation, a length from the current BPM ran ahead of the playhead.
            let start = model.recordStartTick
            let end = max(start, model.currentTick)
            let x = tickX(start, model)
            let w = max(2, tickX(end, model) - x)
            let h = model.laneHeight(track) - 6
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.background)
                RoundedRectangle(cornerRadius: Theme.radius).fill(Color.red.opacity(0.16))
                UnevenRoundedRectangle(topLeadingRadius: Theme.radius, topTrailingRadius: Theme.radius)
                    .fill(Color.red.opacity(0.75)).frame(height: ArrangementClip.headerHeight)
                picture(clipX: x, end: end)
                    .padding(.top, ArrangementClip.headerHeight + 2).padding(.bottom, 3)
                if w > 40 {
                    Text(model.engine.isCountingIn ? "Count-in" : "Recording").font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.onTint)
                        .padding(.horizontal, 6).padding(.top, 3).lineLimit(1)
                }
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Color.red.opacity(0.8), lineWidth: 1))
            .offset(x: x, y: 3)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder private func picture(clipX: CGFloat, end: Tick) -> some View {
        let map = model.project.tempoMap, sr = model.sampleRate
        let endFrame = map.frame(at: end, sampleRate: sr).rawValue
        // Where a frame of the timeline lies in the clip: through the tempo map, so a tempo change bends it.
        let xAt: (Int64) -> CGFloat = { frame in tickX(map.tick(atFrame: Frame(max(0, frame)), sampleRate: sr), model) - clipX }
        switch model.liveTake(of: track.id) {
        case .audio(let peaks, let secondsPerPeak):
            Canvas { ctx, size in
                // The newest peak sits at the end of the take; a count-in before it lies left of the clip.
                let framesPerPeak = Int64((secondsPerPeak * sr).rounded())
                guard !peaks.isEmpty, framesPerPeak > 0 else { return }
                let mid = size.height / 2
                var i = peaks.count - 1
                var frame = endFrame
                var right = xAt(frame)
                var path = Path()
                while i >= 0, right > 0 {
                    // Zoomed out, several peaks share one point column: group until the column is a point wide.
                    var lo = i, left = right
                    repeat {
                        frame -= framesPerPeak
                        left = xAt(frame)
                        lo -= 1
                    } while lo >= 0 && right - left < 1
                    lo += 1
                    let p = CGFloat(min(1, peaks[lo...i].max() ?? 0))
                    let amp = max(0.5, p * (size.height / 2 - 1))
                    let colW = right - left
                    path.addRect(CGRect(x: left, y: mid - amp, width: max(1, colW - (colW > 2 ? 0.5 : 0)), height: amp * 2))
                    right = left
                    i = lo - 1
                }
                ctx.fill(path, with: .color(.red.opacity(0.9)))
            }
        case .notes(let notes, _):
            Canvas { ctx, size in
                guard !notes.isEmpty else { return }
                let ppt = model.pixelsPerBar / Double(model.barTicks)
                let low = Int(notes.map(\.pitch).min()!) - 1, high = Int(notes.map(\.pitch).max()!) + 1
                let rowH = size.height / CGFloat(max(8, high - low + 1))
                for n in notes {
                    let y = size.height - CGFloat(Int(n.pitch) - low + 1) * rowH
                    let r = CGRect(x: CGFloat(Double(n.tick.rawValue) * ppt), y: y,
                                   width: max(2, CGFloat(Double(n.length.rawValue) * ppt)), height: max(1.5, rowH - 1))
                    ctx.fill(Path(r), with: .color(.red.opacity(0.5 + Double(n.velocity) / 254)))
                }
            }
        case .resampling:
            EmptyView()
        }
    }
}
