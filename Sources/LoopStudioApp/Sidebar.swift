import AVFoundation
import AppKit
import LoopStudioCore
import LoopStudioEngine
import SwiftUI

private let audioExtensions: Set<String> = ["wav", "aif", "aiff", "mp3", "m4a", "caf", "flac"]

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var units: [AudioUnitInfo] = []
    @State private var unitsLoaded = false

    var body: some View {
        VStack(spacing: 0) {
            if model.midiLearn {
                // Live's mapping browser takes the browser's place while MIDI map mode is on.
                MIDIMappingList()
            } else {
                tabs
                if model.sidebarTab != .assistant {
                    TextField("Search", text: $search)
                        .textFieldStyle(.roundedBorder)
                        .padding(.horizontal, 10).padding(.bottom, 8)
                }
                Divider()
                switch model.sidebarTab {
                case .audio: AudioBrowser(search: search)
                case .effects: UnitList(title: "Audio Effects", match: "effect", units: units, loaded: unitsLoaded, search: search, builtIn: BuiltInEffects.all)
                case .instruments: UnitList(title: "Instruments", match: "instrument", units: units, loaded: unitsLoaded, search: search, builtIn: BuiltInInstruments.all)
                case .projects: ProjectList(search: search)
                case .assistant: AssistantPane()
                }
            }
        }
        .task {
            guard !unitsLoaded else { return }
            units = await Task.detached { AudioUnitCatalog.list() }.value
            unitsLoaded = true
        }
        // A plugin installed or removed while the app runs shows up without a restart.
        .onReceive(NotificationCenter.default.publisher(for: AVAudioUnitComponentManager.registrationsChangedNotification)) { _ in
            Task { units = await Task.detached { AudioUnitCatalog.list() }.value }
        }
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(SidebarTab.allCases, id: \.self) { tab in
                Button { model.sidebarTab = tab } label: {
                    VStack(spacing: 2) {
                        Image(systemName: icon(tab)).font(.system(size: 15))
                        Text(title(tab)).font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                    .foregroundStyle(model.sidebarTab == tab ? Theme.accent : Theme.dim)
                    .background(model.sidebarTab == tab ? Theme.panelRaised : .clear, in: RoundedRectangle(cornerRadius: Theme.radius))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
    }

    private func icon(_ t: SidebarTab) -> String {
        switch t {
        case .audio: "waveform"
        case .effects: "slider.horizontal.3"
        case .instruments: "pianokeys"
        case .projects: "folder"
        case .assistant: "sparkles"
        }
    }

    private func title(_ t: SidebarTab) -> String {
        switch t {
        case .audio: "Audio"
        case .effects: "Effects"
        case .instruments: "Instruments"
        case .projects: "Projects"
        case .assistant: "Assistant"
        }
    }
}

// MARK: Audio files

struct AudioBrowser: View {
    @Environment(AppModel.self) private var model
    let search: String
    @State private var library: [URL] = []

    var body: some View {
        List {
            Section("Project Audio") {
                let assets = model.project.assets.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
                if assets.isEmpty { Text("Nothing imported yet").foregroundStyle(Theme.dim) }
                ForEach(assets, id: \.id) { asset in
                    if let url = model.assetURL(asset) { FileRow(url: url, title: asset.name, detail: duration(asset)) }
                }
            }
            Section("Demo Samples") {
                ForEach(filtered(library), id: \.self) { FileRow(url: $0, title: $0.deletingPathExtension().lastPathComponent, detail: nil) }
            }
            Section {
                ForEach(model.audioFolders, id: \.self) { folder in
                    DisclosureGroup {
                        ForEach(filtered(folderFiles[folder] ?? []), id: \.self) {
                            FileRow(url: $0, title: $0.deletingPathExtension().lastPathComponent, detail: nil)
                        }
                    } label: {
                        Label(folder.lastPathComponent, systemImage: "folder")
                            .contextMenu { Button("Remove from list") { model.removeAudioFolder(folder) } }
                    }
                }
                Button { addFolder() } label: { Label("Add Folder…", systemImage: "plus") }.buttonStyle(.plain).foregroundStyle(Theme.accent)
            } header: { Text("Places") }
        }
        .listStyle(.sidebar)
        .onAppear { library = DemoSamples.ensure() }
        // The folders are read off the main thread, once per folder list, not on every keystroke in the search.
        .task(id: model.audioFolders) {
            for folder in model.audioFolders where folderFiles[folder] == nil {
                let files = await Task.detached(priority: .utility) { Self.files(in: folder) }.value
                folderFiles[folder] = files
            }
        }
    }

    @State private var folderFiles: [URL: [URL]] = [:]

    private func filtered(_ urls: [URL]) -> [URL] {
        search.isEmpty ? urls : urls.filter { $0.lastPathComponent.localizedCaseInsensitiveContains(search) }
    }

    private func duration(_ a: Asset) -> String {
        let s = Double(a.frames) / max(1, a.sampleRate)
        return s < 10 ? String(format: "%.1f s", s) : String(format: "%d:%02d", Int(s) / 60, Int(s) % 60)
    }

    nonisolated private static func files(in folder: URL) -> [URL] {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var result: [URL] = []
        for case let url as URL in e where audioExtensions.contains(url.pathExtension.lowercased()) {
            result.append(url)
            if result.count >= 1_500 { break }
        }
        return result.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { panel.urls.forEach { model.addAudioFolder($0) } }
    }
}

struct FileRow: View {
    @Environment(AppModel.self) private var model
    let url: URL
    let title: String
    let detail: String?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: model.previewing == url ? "stop.fill" : "play.fill")
                .font(.system(size: 9)).foregroundStyle(model.previewing == url ? Theme.accent : Theme.dim)
                .frame(width: 14)
            Text(title).lineLimit(1)
            Spacer()
            if let detail { Text(detail).font(.caption).foregroundStyle(Theme.dim) }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.togglePreview(url) }
        .draggable(url)
        .contextMenu {
            Button(model.previewing == url ? "Stop Preview" : "Preview") { model.togglePreview(url) }
            Button("Add to New Audio Track") { _ = model.dropOnNewTrack([url]) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Divider()
            SendToAssistant { model.attachment(file: url) }
        }
        .hint("Click to listen. Drag onto a clip slot or the timeline.")
    }
}

// MARK: Effects and instruments

struct UnitList: View {
    @Environment(AppModel.self) private var model
    let title: String
    let match: String
    let units: [AudioUnitInfo]
    let loaded: Bool
    let search: String
    let builtIn: [EffectSpec]

    var body: some View {
        List {
            if !builtIn.isEmpty {
                Section("LoopStudio") {
                    ForEach(builtIn.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }, id: \.id) { spec in
                        Label(spec.name, systemImage: spec.isInstrument ? "pianokeys" : "slider.horizontal.3")
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { model.addEffect(spec.id) }
                            .draggable("fx:\(spec.id)")
                            .contextMenu {
                                Button("Add to Selected Track") { model.addEffect(spec.id) }
                                Menu("Add to Track") {
                                    let tracks = spec.isInstrument ? model.project.tracks.filter { $0.kind == .midi } : model.project.allTracks
                                    ForEach(tracks, id: \.id) { t in Button(t.name) { model.addEffect(spec.id, to: t.id) } }
                                    if spec.isInstrument { Button("New MIDI Track") { model.addEffect(spec.id, to: nil); } }
                                }
                            }
                            .hint(spec.isInstrument ? "Double-click to put it on the selected MIDI track, or on a new one. Drag it onto a track."
                                  : "Double-click to add to the selected track, or drag it onto a track.")
                    }
                }
            }
            presetSection
            Section("Audio Units") {
                if !loaded { ProgressView().controlSize(.small) }
                // An instrument is a Music Device (aumu); everything else goes to the effects list.
                let wantInstruments = match == "instrument"
                // Sorted by maker, then name, so a maker's plugins stand together; the search finds the maker too.
                let shown = units.filter { $0.identifier.hasPrefix("aumu") == wantInstruments
                        && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.manufacturer.localizedCaseInsensitiveContains(search)) }
                    .sorted { ($0.manufacturer.lowercased(), $0.name.lowercased()) < ($1.manufacturer.lowercased(), $1.name.lowercased()) }
                ForEach(Array(shown.enumerated()), id: \.offset) { _, unit in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(unit.name).lineLimit(1)
                        Text(unit.manufacturer).font(.caption).foregroundStyle(Theme.dim)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { model.addAudioUnit(identifier: unit.identifier, name: unit.name) }
                    .draggable("au:\(unit.identifier)|\(unit.name)")
                    .contextMenu {
                        Button("Add to Selected Track") { model.addAudioUnit(identifier: unit.identifier, name: unit.name) }
                        if !unit.identifier.hasPrefix("aumu") {
                            Menu("Add to Track") { ForEach(model.project.allTracks, id: \.id) { t in Button(t.name) { model.addAudioUnit(identifier: unit.identifier, name: unit.name, to: t.id) } } }
                        }
                    }
                    .hint("Double-click to add. Drag onto a track.")
                }
                if loaded && shown.isEmpty { Text("None found").foregroundStyle(Theme.dim) }
            }
            Section {
                Text("Double-click a plugin to add it, or drag it onto a track. An instrument creates a MIDI track.").font(.caption).foregroundStyle(Theme.dim)
            }
        }
        .listStyle(.sidebar)
    }

    /// The saved presets of this kind (effects here, instruments there). A preset adds like an effect, and
    /// loads onto the marked device of its kind.
    private var presetSection: some View {
        let instruments = match == "instrument"
        let shown = model.presets.filter {
            model.presetIsInstrument($0) == instruments
                && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || model.presetDeviceName($0).localizedCaseInsensitiveContains(search))
        }
        let marked: (track: Track, device: DeviceSlot)? = {
            guard let t = model.selectedTrack.flatMap({ model.project.track($0) }), let d = model.selectedDevice.flatMap({ t.device($0) }) else { return nil }
            return (t, d)
        }()
        return Section("Presets") {
            if shown.isEmpty {
                Text(search.isEmpty ? "No presets yet. Right-click a device: Save Preset…" : "No preset matches").font(.caption).foregroundStyle(Theme.dim)
            }
            ForEach(shown) { entry in
                HStack(spacing: 6) {
                    Image(systemName: "doc.badge.gearshape").foregroundStyle(Theme.dim)
                    Text(entry.name).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(model.presetDeviceName(entry)).font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.insertPreset(at: entry.url, on: nil, chain: nil, at: nil) }
                .draggable("preset:\(entry.url.path)")
                .contextMenu {
                    Button("Add to Selected Track") { model.insertPreset(at: entry.url, on: nil, chain: nil, at: nil) }
                    if let marked, marked.device.identifier == entry.identifier {
                        Button("Load onto \(marked.device.name)") { model.loadPreset(entry, onto: marked.device.id, on: marked.track.id) }
                    }
                    Divider()
                    Button("Show in Finder") { model.revealPreset(entry) }
                    Button("Delete Preset", role: .destructive) { model.deletePreset(entry) }
                }
                .hint("\(entry.name), a \(model.presetDeviceName(entry)) preset. Double-click to add it to the selected track, or drag it onto a track or a device.")
            }
            Button { model.importPresets() } label: { Label("Import Presets…", systemImage: "square.and.arrow.down") }
                .buttonStyle(.plain).foregroundStyle(Theme.accent)
                // Files put into the folder from outside show up when the tab opens.
                .onAppear { model.reloadPresets() }
        }
    }
}

// MARK: Projects

/// A folder of the Projects tab: the projects in it and the subfolders that hold projects. A subfolder that holds
/// just one project (one folder per piece, with its renders beside it) shows as that project.
struct ProjectFolder: Hashable, Sendable {
    var url: URL
    var projects: [URL] = []
    var children: [ProjectFolder] = []

    var isEmpty: Bool { projects.isEmpty && children.isEmpty }
    var count: Int { projects.count + children.reduce(0) { $0 + $1.count } }

    /// Reads a folder and its subfolders (five levels). Hidden files and the inside of packages stay out.
    static func scan(_ url: URL, depth: Int = 0) -> ProjectFolder {
        var folder = ProjectFolder(url: url)
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        for item in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            guard (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            if item.pathExtension == "loopstudio" { folder.projects.append(item); continue }
            guard depth < 5 else { continue }
            let child = scan(item, depth: depth + 1)
            if child.isEmpty { continue }
            if child.children.isEmpty, child.projects.count == 1 { folder.projects.append(child.projects[0]) } else { folder.children.append(child) }
        }
        return folder
    }

    /// Only the projects whose name holds `text`, and the folders on the way to them.
    func filtered(_ text: String) -> ProjectFolder? {
        guard !text.isEmpty else { return self }
        var f = ProjectFolder(url: url)
        f.projects = projects.filter { $0.deletingPathExtension().lastPathComponent.localizedCaseInsensitiveContains(text) }
        f.children = children.compactMap { $0.filtered(text) }
        return f.isEmpty ? nil : f
    }
}

struct ProjectList: View {
    @Environment(AppModel.self) private var model
    let search: String
    @State private var trees: [URL: ProjectFolder] = [:]
    @State private var scans = 0

    var body: some View {
        List {
            Section {
                Button { model.newProject() } label: { Label("New Project", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(Theme.accent)
            }
            Section("Projects") {
                let home = model.projectPackages().filter { search.isEmpty || $0.deletingPathExtension().lastPathComponent.localizedCaseInsensitiveContains(search) }
                ForEach(home, id: \.self) { ProjectRow(url: $0) }
                Text(AppModel.projectsFolder.path).font(.caption).foregroundStyle(Theme.dim)
            }
            Section {
                ForEach(model.projectFolders, id: \.self) { place in
                    if let tree = (trees[place] ?? ProjectFolder(url: place)).filtered(search) {
                        ProjectFolderRow(folder: tree, place: true, searching: !search.isEmpty)
                    }
                }
                Button { addFolder() } label: { Label("Add Folder…", systemImage: "plus") }.buttonStyle(.plain).foregroundStyle(Theme.accent)
            } header: {
                HStack {
                    Text("Places")
                    Spacer()
                    Button { scans += 1 } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless).help("Read the folders again")
                }
            }
        }
        .listStyle(.sidebar)
        // The folders are read off the main thread: a cloud folder can be slow. Again when the open project changes
        // (a new piece may have come in) and on the refresh button.
        .task(id: "\(model.projectFolders.map(\.path))|\(model.packageURL.path)|\(scans)") {
            for place in model.projectFolders {
                let tree = await Task.detached(priority: .utility) { ProjectFolder.scan(place) }.value
                trees[place] = tree
            }
        }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        if panel.runModal() == .OK { panel.urls.forEach { model.addProjectFolder($0) } }
    }
}

/// A folder as a group that opens and closes; its state is kept. A place (a folder added by hand) can leave the list.
struct ProjectFolderRow: View {
    @Environment(AppModel.self) private var model
    let folder: ProjectFolder
    let place: Bool
    let searching: Bool

    var body: some View {
        DisclosureGroup(isExpanded: Binding(get: { searching || model.expandedProjectFolders.contains(folder.url.path) },
                                            set: { model.setProjectFolder(folder.url, expanded: $0) })) {
            ForEach(folder.children, id: \.url) { ProjectFolderRow(folder: $0, place: false, searching: searching) }
            ForEach(folder.projects, id: \.self) { ProjectRow(url: $0) }
        } label: {
            HStack {
                Label(folder.url.lastPathComponent, systemImage: place ? "folder.badge.gearshape" : "folder")
                Spacer()
                Text("\(folder.count)").font(.caption).foregroundStyle(Theme.dim)
            }
            .contextMenu {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
                if place { Button("Remove from list") { model.removeProjectFolder(folder.url) } }
            }
        }
    }
}

struct ProjectRow: View {
    @Environment(AppModel.self) private var model
    let url: URL

    var body: some View {
        let open = url.standardizedFileURL == model.packageURL.standardizedFileURL
        HStack {
            Image(systemName: open ? "music.note.house.fill" : "music.note.house")
                .foregroundStyle(open ? Theme.accent : Theme.dim)
            Text(url.deletingPathExtension().lastPathComponent).lineLimit(1)
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.open(url) }
        .hint("Double-click to open")
        .contextMenu {
            Button("Open") { model.open(url) }
            Button("Rename…") { model.projectToRename = url }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }
}

/// The sheet that asks for a project's new name. On the window, so File > Rename Project… works from every view.
struct ProjectRenameSheet: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var name = ""

    func body(content: Content) -> some View {
        content.alert("Rename Project", isPresented: Binding(get: { model.projectToRename != nil }, set: { if !$0 { model.projectToRename = nil } })) {
            TextField("Name", text: $name)
            Button("Rename") {
                if let url = model.projectToRename { model.renameProject(url, to: name) }
                model.projectToRename = nil
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) { model.projectToRename = nil }
        } message: {
            Text("The project folder gets the new name. A folder of the same name around it is renamed too.")
        }
        .onChange(of: model.projectToRename) { _, url in
            if let url { name = url.deletingPathExtension().lastPathComponent }
        }
    }
}
