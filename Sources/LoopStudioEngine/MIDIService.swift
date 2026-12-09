import CoreMIDI
import Foundation

/// Whether the macOS MIDI service answers. A MIDI device unplugged at the wrong moment can leave the
/// service (MIDIServer) stuck in its driver, and then every CoreMIDI call waits forever, in this process too:
/// the app froze at launch and the MIDI tests hung. The first use asks the service once on a thread of its
/// own and waits at most two seconds. Without an answer the app runs without MIDI; a call that would wait is
/// never made, because the stuck call holds a lock inside CoreMIDI that every later call needs.
public enum MIDIService {
    /// True when the service answered. Asked once per process; later calls return at once.
    public static var ready: Bool { probe }

    private static let probe: Bool = {
        let answered = DispatchSemaphore(value: 0)
        let thread = Thread {
            var client = MIDIClientRef()
            if MIDIClientCreateWithBlock("LoopStudio Probe" as CFString, &client, nil) == noErr { MIDIClientDispose(client) }
            answered.signal()
        }
        thread.name = "app.loopstudio.midi-probe"
        thread.start()
        return answered.wait(timeout: .now() + 2) == .success
    }()
}

/// Whether the macOS audio service (coreaudiod) answers. A sound card unplugged at the wrong moment can leave
/// it stuck in its driver; then the first Core Audio call of the app waited forever and the app froze at
/// launch without a word. `answers` asks on a thread of its own and waits at most `timeout` seconds.
public enum AudioService {
    public static func answers(timeout: Double = 3) -> Bool {
        let answered = DispatchSemaphore(value: 0)
        let thread = Thread {
            _ = AudioDeviceCatalog.defaultOutputUID()
            answered.signal()
        }
        thread.name = "app.loopstudio.audio-probe"
        thread.start()
        return answered.wait(timeout: .now() + timeout) == .success
    }
}
