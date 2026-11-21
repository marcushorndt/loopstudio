import AppKit
import LoopStudioCore
import SwiftUI

@main
struct LoopStudioApp: App {
    @State private var model: AppModel
    @State private var assistant: AssistantModel

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        _assistant = State(initialValue: AssistantModel(app: model))
        // Started from the shell or a bare bundle, the app needs this to get a menu bar and focus.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    var body: some Scene {
        WindowGroup("LoopStudio") {
            RootView()
                .modifier(ProjectRenameSheet())
                .environment(model)
                .environment(assistant)
                .id(model.themeName)
                .tint(Theme.accent)
                .preferredColorScheme(model.isLightTheme ? .light : .dark)
                .frame(minWidth: 1320, minHeight: 700)
        }
        .defaultSize(width: 1500, height: 940)
        .commands {
            CommandGroup(replacing: .newItem) {
                AppAction.newProject.button(model)
                AppAction.newDemo.button(model)
                AppAction.save.button(model)
                AppAction.saveAs.button(model)
                AppAction.renameProject.button(model)
                Divider()
                AppAction.exportAudio.button(model)
            }
            CommandGroup(replacing: .undoRedo) {
                AppAction.undo.button(model)
                AppAction.redo.button(model)
            }
            CommandGroup(replacing: .pasteboard) {
                AppAction.cut.button(model)
                AppAction.copy.button(model)
                AppAction.paste.button(model)
                AppAction.duplicate.button(model)
                AppAction.deleteSelection.button(model)
                AppAction.selectAll.button(model)
                AppAction.splitAtPlayhead.button(model)
            }
            CommandMenu("Transport") {
                AppAction.record.button(model)
                AppAction.toggleMetronome.button(model)
                AppAction.play.button(model)
                AppAction.pause.button(model)
                AppAction.stopRewind.button(model)
                AppAction.stopAllClips.button(model)
                AppAction.loopSelection.button(model)
                AppAction.loopToggle.button(model)
                AppAction.backToArrangement.button(model)
                AppAction.captureSession.button(model)
                Divider()
                AppAction.toggleKeyboardMIDI.button(model)
                AppAction.midiLearn.button(model)
            }
            CommandMenu("Track") {
                AppAction.insertAudioTrack.button(model)
                AppAction.insertMIDITrack.button(model)
                AppAction.insertReturnTrack.button(model)
                AppAction.insertGroupTrack.button(model)
                Divider()
                AppAction.groupTracks.button(model)
                AppAction.ungroup.button(model)
                AppAction.renameTrack.button(model)
                AppAction.duplicateTrack.button(model)
                Divider()
                AppAction.insertScene.button(model)
                AppAction.duplicateScene.button(model)
                AppAction.deleteScene.button(model)
            }
            CommandGroup(after: .toolbar) {
                AppAction.sessionView.button(model)
                AppAction.arrangementView.button(model)
                AppAction.switchView.button(model)
                AppAction.toggleDetail.button(model)
            }
            CommandGroup(after: .toolbar) {
                Picker("Theme", selection: Bindable(model).themeName) {
                    ForEach(ThemePalette.all, id: \.name) { Text($0.name).tag($0.name) }
                }
            }
            CommandGroup(replacing: .help) {
                AppAction.showShortcuts.button(model)
            }
        }

        Settings {
            TabView {
                AudioSettingsView().tabItem { Label("Audio", systemImage: "hifispeaker") }
                ProjectSettingsView().frame(width: 520, height: 420).tabItem { Label("Project", systemImage: "doc") }
                AssistantSettingsView().frame(width: 520, height: 420).tabItem { Label("Assistant", systemImage: "sparkles") }
            }
            .environment(model).environment(assistant).preferredColorScheme(model.isLightTheme ? .light : .dark)
        }
    }
}
