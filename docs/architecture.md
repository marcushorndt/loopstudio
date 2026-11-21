# loopstudio architecture

Status: 2026-10-28. Milestones 0 and 1 are done, and the app covers most of milestones 3 to 10 (see section 16a). 242 tests pass.
Decisions made: name `loopstudio`, minimum macOS 26, distribution left open (nothing in the design blocks a later release).
This document sets the rules for everything after it.
Edge cases, their rules, and creative ideas are in [edge-cases-and-ideas.md](edge-cases-and-ideas.md). Its section J lists the changes it made to this plan:
clip fades in the model, a command journal for crash recovery, one file per track for git merges, a per-node CPU watchdog, a single `silenceAll` path for stuck notes, a dummy clock without a device, and a project revision on every background job.

## 1. Goals, in priority order

1. **Reliable.** The audio callback never glitches because of our code. A bad plugin or a bad file never takes the app down. A project file never loses data.
2. **Deterministic.** An offline bounce is bit-identical to what the same engine code renders in realtime.
3. **Flexible.** New track types, effects, plugin formats and views need no change to the core.
4. **Native.** Apple frameworks only for audio, MIDI, UI and file access. Third-party code is allowed only behind a protocol, and only for VST3.

## 2. The key decision: we own the audio graph

`AVAudioEngine` is a good start (milestone 0), but it blocks four features we need:

| Need | Problem with `AVAudioEngine` |
|---|---|
| Plugin delay compensation (PDC) | No latency reporting across the graph |
| Pre-fader and post-fader sends, sidechain | Graph is a strict tree of mixer inputs; sends need workarounds |
| Sample-accurate clips, MIDI and automation | Scheduling is per node, not per project timeline |
| Same code offline and live | Offline needs manual rendering mode, which has other limits |

**Decision.** One `Renderer` owns the whole mix graph and runs inside a single realtime callback.
`AVAudioEngine` or a plain Core Audio output unit only moves the final buffer to the device.
Audio Units run inside our graph by calling their `AUAudioUnit.renderBlock`. Offline bounce calls the same `Renderer.render(frames:)` in a loop.

```
 UI (SwiftUI, main actor)
   |  commands
 Project store (actor)  --- undo/redo, persistence, analysis jobs
   |  immutable Snapshot (compiled render plan)
   |  lock-free handoff
 Renderer (realtime thread)  ---> device output (Core Audio)
   |-- Transport + TempoMap
   |-- Track processors: clip player, MIDI player, automation
   |-- Mix graph: tracks -> sends -> buses -> master, PDC
   |-- Plugin hosts: AUAudioUnit.renderBlock
```

## 3. Layers and package targets

Dependencies point down only. The compiler enforces it, because each layer is a separate SwiftPM target.

| Target | Contains | May import |
|---|---|---|
| `LoopStudioCore` | Time types, `TempoMap`, project model, IDs, commands, undo. No audio frameworks. | Foundation |
| `LoopStudioDSP` | Pure DSP: stretcher, filters, envelopes, meters, ramps. No allocation after `init`. | Core, Accelerate |
| `LoopStudioEngine` | `Renderer`, graph compiler, transport, device I/O, disk streaming | Core, DSP, AVFoundation, AudioToolbox |
| `LoopStudioMIDI` | CoreMIDI input and output, MIDI clip playback, clock | Core, CoreMIDI |
| `LoopStudioPlugins` | Plugin scanning, AU host, state save, VST3 bridge (later) | Core, Engine |
| `LoopStudioProject` | Package format, migrations, asset store, analysis cache | Core |
| `LoopStudioUI` | SwiftUI views, waveform drawing (Metal or `Canvas`) | all above |
| `loopstudio` (CLI) | Headless tool: play, render, scan, validate | Engine |
| `LoopStudioApp` | macOS app shell | UI |

`LoopStudioCore` has no Apple audio imports, so its tests run fast and anywhere. Most logic lives there.

## 4. Time model

Floating-point beats drift. We use integers.

- **Musical position:** `Tick` = `Int64`, 960 ticks per quarter note (PPQ). All clip edges, notes, automation points and markers are in ticks.
- **Audio position:** `Frame` = `Int64` sample count at the engine sample rate.
- **`TempoMap`:** a sorted list of tempo and time-signature changes (constant or linear ramps). It converts tick <-> frame in both directions. It is a value type, built once per edit, and passed to the renderer inside the snapshot.
- **Rule:** conversions round once, at the edge of the audio block, with one documented rounding rule. Tests check round trips over millions of ticks.

## 5. Project model

Pure value types (`struct`, `Codable`, `Sendable`). Every object has a stable `UUID`.

```
Project
 |- tempoMap, timeSignatures, markers
 |- tracks: [Track]      kind = audio | midi | group | return | master
 |    |- clips: [Clip]   arrangement: audio (asset, warp, loop flag, fades), MIDI (notes), or dummy
 |    |- slots: [SessionSlot?]   session: a clip, launch quantize, follow actions A/B (see 11a)
 |    |- devices: [DeviceSlot]   plugin or built-in effect, bypass, state blob
 |    |- sends: [Send]   target bus, level, pre/post fader
 |    |- output: OutputRoute     master | track id
 |    |- automation: [Lane]      target parameter, points, curve shapes
 |- assets: [Asset]      content hash, original name, analysis (tempo, transients)
```

**Why this is flexible:** a track is data plus a list of processors. A new track kind is a new case plus a new processor type. The graph compiler and the UI read the model, not each other.

**Edits** go through `Command` values (`apply` and `inverse`). The undo stack stores commands, not snapshots. Every command is pure, so tests can replay a command list and compare the project.

## 6. From model to sound: the render plan

1. The project store applies a command.
2. The **graph compiler** (a pure function) turns `Project` into a `RenderPlan`:
   - topologically sorted processor list,
   - all buffers pre-allocated and assigned (buffer pool),
   - latency per node and the PDC delay for every path,
   - automation and clip events sorted by frame.
3. The compiler rejects cycles with a precise error (which track routes to which). A route that would create a cycle is blocked in the UI.
4. The plan is immutable. The store publishes it through an atomic pointer swap (triple buffer). The renderer takes the newest plan at the start of the next block.
5. The old plan goes back to a **reclaim queue**. A background thread frees it. The audio thread never frees memory.

Small edits (a fader move, a mute) skip the recompile. They go as parameter messages through an SPSC ring buffer.

## 7. Realtime rules (non-negotiable)

The render callback must not: allocate, free, take a lock, call Objective-C or Swift runtime features that allocate (closures that capture, existentials, array growth, string work), do file or network I/O, or use Swift concurrency.

How we enforce it:
- Renderer code uses only pre-allocated `UnsafeMutablePointer` buffers and `Atomic` values from the `Synchronization` module.
- A `RealtimeSafe` code-review checklist for every renderer file, and a malloc hook in the tests (`SoakTests.swift`): libmalloc's `malloc_logger` counts every allocation on the audio thread while the live engine renders a busy project, and samples the call stacks of the first ones.
- Soak test: 20 seconds of a busy project (eight tracks, every built-in effect, a synced LFO, sends, a group, automation, a session clip, the click, the loop) on every test run; `LOOPSTUDIO_SOAK=1` renders 10 minutes. Zero allocations, measured.
- Debug builds: unoptimized Swift runs `for` loops over ranges and arrays through generic code that allocates (about 30,000 times per block of 512 frames in the busy project). So `Package.swift` compiles `LoopStudioCore` and `LoopStudioEngine` with `-O` in debug builds too. The app that `scripts/run-app.sh` opens therefore has a clean audio thread.
- The installed app: `scripts/install-app.sh [-j N]` builds the release product and replaces `/Applications/LoopStudio.app` (bundle id `app.loopstudio`; the dev bundle from `run-app.sh` is `app.loopstudio.dev`, so both can sit side by side). Every work round ends with this install, so the app in the Applications folder is always the latest code. The script does not start the app.
- Thread sanitizer runs in CI on the offline renderer.

## 8. Audio clips, loops and warping

- **Short clips** (under about 30 s) load fully into memory. **Long clips** stream from disk through a ring buffer filled by a reader thread. The reader runs ahead by a fixed time; an underrun plays silence and logs once, never blocks.
- **Warp** is a pluggable `Warper` protocol with two backends:
  1. *Realtime*, via `AVAudioUnitTimePitch` logic, for constant-rate loops (milestone 0 approach, kept for quick auditioning).
  2. *Rendered*, our own transient-aware stretcher in `LoopStudioDSP`. A background job renders the warped audio for a clip and stores it in the **warp cache**, keyed by `(asset hash, warp markers, mode, sample rate)`. The audio thread plays plain buffers. This is deterministic and cheap in CPU.
- **Analysis** (tempo guess, transients, waveform peaks) runs once per asset in a background task and is cached. Warp markers are user data in the project; analysis results are cache data and can be rebuilt.
- **Modes** like Ableton's Beats, Tones, Texture, Complex map to different stretcher settings. Start with two: *Beats* (transient-preserving) and *Tones* (phase vocoder).

## 9. MIDI

- Input: CoreMIDI with the UMP protocol (`MIDIEventList`), so MIDI 2.0 messages and per-note data work from day one. Events get a host timestamp. The renderer maps it to a frame offset inside the next block.
- MIDI clips: notes as `(tick, length, pitch, velocity, channel)` plus CC and pitch-bend lanes. MPE is a channel convention; the model allows it.
- Output to instruments: `AUAudioUnit.scheduleMIDIEventListBlock` with sample offsets. The player sends note-offs for all sounding notes when playback stops or a clip ends (no stuck notes; this has a test).
- External MIDI out ("MIDI To" per track), MIDI clock out, MIDI clock in and Ableton Link are done; see 11b. The how-to, including Network MIDI to another Mac and the audio-over-network options, is `docs/midi.md`.

## 10. Plugins

- **One abstraction:** `PluginInstance` wraps an `AUAudioUnit`. The engine never sees a format name.
- **Audio Units (v2 and v3):** found with `AVAudioUnitComponentManager`. Instantiated asynchronously (`AUAudioUnit.instantiate`). AUv3 plugins run out of process, so a crash does not take the app down. The `units` CLI command already lists them.
- **Scanning:** a separate helper process validates each plugin (load, open, render a few blocks). Results go to a cache. A plugin that crashes is on a block list and shown in the UI.
- **State:** `fullState` of the AU is stored as a blob in the project, plus a name and version for a clear error when the plugin is missing. A missing plugin keeps its slot, its state and its automation; the track plays with the device bypassed.
- **VST3:** Apple has no VST host. VST3 comes through a bridge that wraps a VST3 module as an `AUAudioUnit` subclass, so the rest of the engine stays unchanged. The VST3 SDK moved to the MIT license in 2025; I will confirm the current terms before we add it. VST2 is out: its SDK license no longer allows new hosts. CLAP can use the same bridge later.
- **Crash isolation:** plugins load with `.loadOutOfProcess` by default (Settings > Audio > Plugins). macOS then runs the plugin in its own hosting process, for AUv3 and for AUv2 alike, and a crash there cannot take the app down. A plugin that refuses to load that way is loaded in the app process. The cost is a little latency and CPU per plugin. Our own helper process with shared-memory buffers is therefore not needed.
- **Latency:** each plugin reports `latency`. The graph compiler uses it for PDC.
- **Knobs:** the device card of a hosted plugin shows its parameters as the same `Knob` the built-in devices use (`AudioUnitKnobs`), grouped as the plugin's parameter tree groups them (foldable rows) or in pages of 16 when the tree is flat, with the plugin's own value strings. A parameter without a display name, a read-only one and a meter get no knob (`AudioUnitEffect.knob(for:)`). A knob writes `AUParameter.value` with the host's observer token as the originator; the plugin's window, a preset and a MIDI mapping (`setDeviceParam` with an `au.` key) move the same parameter, and the host's observer refreshes the panel. A plugin knob has no undo: the plugin state carries it.
- **Transport state:** the plugin's `transportStateBlock` carries the song frame, the arrangement loop as `cycleStart` and `cycleEnd` in beats with the `cycling` flag, and `changed` for a start, a stop, a locate (also while stopped), a loop wrap and a tempo change. The renderer gets the loop per block (`Renderer.process(loop:)`).
- **MIDI into effects:** a music effect (`aumf`) on a MIDI track gets the track's MIDI (clips, live input, controls) next to the instrument, through a `MIDIFanout` per node, racks included; a stop, a loop wrap and a plan swap release its notes. It counts as a note target, so it needs no instrument in front.

### 10a. Built-in instruments

- **One table for everything.** A built-in instrument is an `EffectSpec` with `isInstrument` (`BuiltInInstruments.all` in Core). `BuiltInEffects.spec(id)` finds effects and instruments alike, so the automation targets, `setDeviceParam` (clamping, undo), MIDI Learn and the MCP `effect_catalog` need no second code path. The device slot is `format: "builtin"` like an effect's.
- **Engine.** `DSPInstrument` (a `DSPEffect`) takes MIDI messages with a sample offset into a sorted queue and renders between them, so a note lands on its frame whatever the block size. `render` adds to the node's buffers. The render plan carries a `SynthPlan` per MIDI track (the first instrument that is not bypassed, hosted or built in); the renderer keeps the instance across plan swaps like an effect's (`instances`), so a knob turned while a note plays does not cut the note. Its knobs and automation run on the 32-frame grid like a built-in effect's (`runSynth`). Notes from clips, from the session, live notes and the note-off bookkeeping (`takeOverNotes`, `releaseNotes`) go through one `MIDIReceiver` protocol that `AudioUnitEffect` also conforms to.
- **Telemetry.** An instrument writes a few floats at the end of each block (`telemetry`): the Acid Bass its sounding cutoff, envelope, gate and accent; the drum kit the level of each pad. The device panel reads them at 30 Hz through `LiveEngine.builtInInstrument(device)` without a lock, like the meters.
- **Acid Bass** (`acid`): mono, last-note priority with a note stack, PolyBLEP saw or square plus a square sub, a 4-pole ladder with saturating stages at 2x oversampling (Huovilainen's model), a decay-only filter envelope whose decay the knob sets (an accented note uses the fixed 200 ms decay), a VCA envelope with a 3 ms attack and a 12 ms release, accent (velocity 100 or more: louder, more filter, and a sweep smoothed by the resonance), slide on overlapping notes (no retrigger; the release of the top note glides back to the held one), drive, pitch bend of two semitones.
- **808 Drums** (`drum808`): twelve synthesized pads on the General MIDI drum notes (kick 36, snare 38, clap 39, rimshot 37, toms 41/45/48, cowbell 56, closed hat 42, open hat 46, cymbal 49/51, clave 75), each with its own knobs (tune, decay, tone, snappy, level) plus kit knobs (velocity amount, stereo spread, volume). The clap is a burst of 1 to 12 claps at a set spacing, then a tail that starts with the last clap; its random knobs give each clap its own timing and level, tune, filter and place in the stereo picture. The hats and the cymbal share six square oscillators at the 808's frequencies. A closed hat chokes the open hat. Retriggers keep the oscillator phase, so they do not click. The piano roll shows the pad names on the keys of such a track.
- **UI.** `InstrumentView` picks a panel per instrument; `ParamKnob` is the one wired knob for every built-in device. Dropping an instrument on a MIDI track that has one replaces it in place (Live's behaviour); on another track or nowhere it makes a MIDI track named after the instrument.

## 11. Automation ("settings animation")

- A lane targets a `ParameterAddress` (node id plus parameter id). It holds points `(tick, value, curve)`. Curves: linear, hold, ease in/out, bezier.
- The compiler converts a lane to frame-sorted segments. The renderer sets each parameter at the start of a block and, if the value changes inside the block, uses a sub-block ramp. For plugins it calls `scheduleParameterBlock` with a ramp duration, so changes are click-free.
- Built-in parameters (volume, pan, send level, device parameters) use the same path as plugin parameters.
- Hosted Audio Unit parameters: when a plugin loads, the app stores its writable parameters in the device slot (`pluginParams`, keys `au.<address>`). They become automation targets like any knob. The renderer sends them as scheduled parameter events on the 32-frame grid. A ramp is used only for parameters that report `flag_CanRamp`; others ignore an event with a ramp.
- Clip gain envelopes: an audio clip can hold `gainEnvelope` points (dB, ticks from the clip start). The clip mixer reads it on the same 32-frame grid.
- Later: LFO and envelope modulation sources that write to the same addresses.

### The session clock

The arrangement loop jumps the timeline back. Session clips must not follow that jump, or a stopped clip would play again after the loop end and a launched clip would vanish. So the engine runs two clocks: the timeline position (it loops) and the session position (it only runs forward while the transport plays). Session launches count on the session clock. Session audio clips, session MIDI notes and dummy-clip automation are planned in session frames and rendered against the session clock. Offline bounce passes the same frame for both. A seek while playing moves only the timeline.

## 11a. Session view, follow actions, fades, loop or one-shot

Model and decision logic are done (milestone 1, `Session.swift`, `Follow.swift`). The engine part comes in milestone 12.

**Slots and blocks.** Each track has a column of session slots. A *block* is a run of occupied slots with no empty slot between them. Dummy clips count as occupied slots, so they can sit inside a block as decision points.

**Follow actions.** Each slot has two actions, A and B, each with a weight. The chance of A is `wA / (wA + wB)`. If both weights are 0, nothing happens and the clip goes on. Actions:

| Action | Plays |
|---|---|
| `stop` | nothing; the track stops |
| `replay` | this slot again |
| `next`, `previous` | the neighbour in the block; at the edge it wraps or stops (setting `edge`) |
| `topOfBlock`, `endOfBlock` | the first or last slot of the block |
| `any` | a random slot of the block, this one included |
| `other` | a random slot of the block except this one (a one-slot block replays) |
| `jump` | a fixed slot index |

**When.** `FollowTime` is either a number of ticks after the clip starts, or a number of full passes (`loops`). A follow action starts the next clip on the exact frame, never quantized. Quantize applies only to manual launches.

**Dummy clips.** A dummy clip has no sound. It has a length, follow actions, and optional automation lanes. It is the conductor of a block: for example four bars of nothing, then a 70/30 choice between two fills.

**Reproducible randomness.** Choices come from a counter-based generator: `f(project seed, clip ID, launch count, draw number)`. It has no stored state. Results:
- A bounce makes the same choices as live playback.
- The engine can decide the next slot *when a clip starts*, which gives it the whole clip length to prepare the audio (see the head cache below).
- Skipping or replaying a section cannot shift later choices.
- The clip ID is hashed with FNV-1a, because Swift's `Hasher` changes on every launch.
A later "new variation each play" mode changes the seed on each play; the fixed seed stays the default.

**Engine rules (milestone 12).**
- A manual launch cancels the pending decision of that track.
- The renderer follows at most 8 transitions per block. More means a zero-length loop: the track stops and the slot is flagged.
- *Head cache:* the first 200 ms of every slot in a block stay in memory, so a jump to any slot starts without a disk wait.
- If the chosen target no longer exists when it is time to run (the user deleted it), the track stops and the track shows a note.

**Fades (nothing clicks).**
- Every audio clip has `fadeInMs` and `fadeOutMs`, 2 ms by default (`Project.defaultFadeMs`). `Project.makeAudioClip` is the one way UI code creates a dropped clip, so a timeline drop and a slot drop get the same fades. 0 means the user chose "no fade".
- *Declick guard:* the renderer also ramps any node start, stop, seek, mute and bypass over at least 64 frames, whatever the clip fades say.
- *Joins inside a block:* when clip A ends where clip B starts, plain fade-out then fade-in would dip. The renderer instead overlaps an equal-power crossfade of the fade length across the join, using source audio past the clip edge when it exists, and the plain fades when it does not.
- *Loop seam:* a looping clip crossfades its end into its start over the fade length.

**Loop or one-shot.** Each clip has a `loop` flag. At drop time the project's `AutoLoopRule` sets it from the sample's length: a sample between `minSeconds` and `maxSeconds` loops (default 0 to 20 s), anything else plays once. With the rule off, every drop plays once. The flag can be changed on any clip afterwards. A one-shot plays through once and then ends, or hands over to its follow action; for a one-shot, `loops(n)` counts as one pass.

## 11b. Sound cards, channels and MIDI devices

Model and logic are done (milestone 1b). The live device switching comes with the renderer.

**Two layers.**
- The **project** has logical ports: `Main` (stereo out), `Cue` (stereo out), `Input 1-2`. You can add more (for example a mono `Out 5` for a hardware synth). Tracks point at ports: `hardwareOutput` (send straight to a port, for stems or a cue mix), `audioInput` (record from a port). The master track's `hardwareOutput` is the main speaker output.
- The **machine** has a profile (`AudioIOProfile`): output device, input device, sample rate, buffer size, and for each port the physical channels it uses. It is stored per Mac in `~/Library/Application Support/loopstudio/`, not in the project, and remembered per device UID.

A project made on a studio interface therefore opens on a laptop: the ports stay, only the profile differs.

**How a profile is applied (`IOResolver`, pure logic, tested without hardware).**
- A device is found by its **UID**, never by its numeric ID. A missing device falls back to the system default and reports `deviceMissing`.
- A saved mapping is used when valid. If a channel is out of range or the width is wrong, the port gets free channels in order and the resolver reports it. Ports without a saved mapping get free channels in order (Main on 1-2, Cue on 3-4, and so on).
- A port that a track uses but that has no channels left is reported as `unmapped` and stays silent. Unused ports are never reported.
- A stereo port on a one-channel device plays on that channel (`foldedToMono`). Two ports on the same channel add up, with a warning (`sharedChannel`).
- Sample rate and buffer size are limited to what the device supports; any change is reported.
- If input and output are different devices at different rates, the resolver reports `inputRateMismatch`. The engine then builds an **aggregate device** (`AudioHardwareCreateAggregateDevice`) with drift correction on the secondary device.

**Reading hardware (`AudioDeviceCatalog`).** For each device: UID, name, manufacturer, transport (built-in, USB, Bluetooth, AirPlay, aggregate, virtual, and so on), the **channel names** the driver reports, supported sample rates, buffer range, and input and output latency. The `loopstudio devices` command and the `audio_devices` MCP tool show it. A `DeviceChangeMonitor` fires when a device appears, disappears, or the default changes. The engine then runs the resolver again and rebuilds its plan; the transport keeps its position.

**Latency.** The reported latency of the input and output device is used for record compensation and shown in the UI. A Bluetooth or Continuity device can report thousands of frames (this Mac's iPhone microphone reports 6100); the UI warns, and the timeline is never shifted for it.

**Recording and monitoring the sound card (`AudioInputRecorder`, `InputMonitor`).** One input engine, separate from playback. It runs while a take records or a track monitors "Ext. In", and stops otherwise. Its sink node gets the sound card blocks as they come and only copies: into one `CaptureRing` per lane (a writer queue empties it into its file), into a fixed peak buffer per lane (the waveform of the take while it records), and into the `InputMonitor`, a ring of every channel that the output callback reads. The reader keeps about one input block of lead; it jumps forward when the output stalled and leaves a block silent (counted) when the input is not there yet. An input at another rate is read with linear interpolation. Monitor In plays the input in place of the track's clips, Monitor Auto plays it while the track is armed, Off never. The input goes into the track before its effects and fader, so the meters show it. A take can start and end while monitoring runs, with no gap in the monitored sound. The arm state is saved with the project (`Track.armed`), not as an edit, so it has no undo.

**MIDI.**
- Sources and destinations come from CoreMIDI with their **unique ID**, which stays the same across restarts. `MIDIEndpointCatalog` lists them; the `DeviceChangeMonitor` reports hot-plug.
- A MIDI track has a `MIDIInputSelection`: one source (by unique ID, with its name kept for display) or all online sources, and one channel or all.
- A chosen source that is gone gives **no input and a visible issue**. It never falls back to "all sources", because that would let the wrong keyboard play the wrong instrument. When the device returns, the selection works again.
- **MIDI Learn** (`MIDILearn.swift`): the MIDI button in the transport bar (⌘⇧M) covers every mappable control with a tint: faders, pan, sends, device knobs, mute, solo, arm, the transport buttons, the metronome and the scene buttons. A click picks one; the next controller change or note on any device binds it (one control per target, one target per control). A mapping is a channel and a controller or note number, not a device ID, so a controller that comes back with another unique ID still works. Knobs take the value over the control's range; buttons act on a press (a value of 64 or more, or a note-on). The mappings live in `midi-map.json` inside the project package: they belong to the project, like in Live, but they are not an edit and have no undo. A mapped control never reaches the instruments. The MIDI thread looks the control up under a lock and hands the outcome to the main actor.
- **MIDI clock out** (`MIDIClockSender`): Settings > Audio names one destination. Play sends Start (or the song position and Continue), the transport sends 24 pulses per quarter note stamped from the session clock (a timer puts the next 200 ms on the wire every 50 ms, each pulse at the host time the engine plays that frame), Stop sends Stop. The count-in delays the start by its length.
- **MIDI note out** (`MIDIOutQueue`, `Track.midiOutput`): a MIDI track names a destination under "MIDI To" in the mixer, with a channel (or the channel of each note) and a time shift in ms. The render plan gives the node a `MIDIOutTarget`; the renderer pushes every note of the arrangement, the session and the live input into a fixed ring with its session frame, next to the instrument path, and counts what is held (arrangement, session and live notes apart). A sender thread, woken once per callback with a semaphore, stamps each message with the host time of its frame and hands it to CoreMIDI, which delivers on time. Stop, a loop wrap and a plan swap send explicit note-offs for what is still held, so no hardware note hangs; a plan swap keeps a note whose note-off is still ahead. A destination that is offline gives a warning and no notes, never a wrong device. An export has no hardware: offline the queue is `nil`.
- **MIDI clock in** (`MIDIClockReceiver`, `TempoFollower`): Settings > Audio names one source. Start plays from the top, Continue plays on, Stop pauses, the song position jumps. Every quarter note (24 pulses) the receiver reports the position the clock reached and the tempo measured over the last two quarters; the app puts that tempo into the project without an undo entry, bent by up to two percent so a drift against the clock is made up over the next quarter. A drift of more than one beat jumps to the clock's position (wrapped into the loop when the loop is on). A clock without a Start only sets the tempo. The EXT light in the transport bar shows the beats coming in.
- **Ableton Link** (`LinkBridge` target, `LinkSession`, `AppModel+Link.swift`): the Link button in the transport bar shows the peer count; Settings > Audio has start/stop sync. The Link repository is a git submodule under `Sources/LinkBridge/link`, built as a C++ target from its C API (`abl_link`). Only the app thread talks to Link, under a lock; the audio thread plays frames and the engine's frame-to-host-time map does the rest. Tempo goes both ways (a change from a peer goes into the project without an undo entry). Play asks Link for the song position on the shared grid and the engine starts at the host time Link gives (`LiveEngine.play(atHost:)`: a silent wait to the frame, like a count-in without click). A peer's play starts the song from the bar it stands in at Link's phase. While playing, a poll ten times a second compares Link's beat with the song's: a drift (the sound card's clock against the Mac's) is made up with a tempo nudge of at most half a percent, a jump of more than half a beat (the song was moved) jumps back onto the grid. A loop that is not whole bars is left alone. Link resets the start/stop state when a peer joins a session, so a peer that joins while others play reads "stopped" until the next start or stop; the app therefore sets its playing state again one and two seconds after a peer appears (`announcePlaying`). A unified log (`/usr/bin/log stream --predicate 'subsystem == "app.loopstudio"'`) shows peers, tempo and start/stop traffic. Link needs the macOS Local Network permission (`NSLocalNetworkUsageDescription` in the Info.plist); an app without it still sees peers on the same Mac over loopback but none on the LAN. On a Mac where the prompt never appears, `scripts/run-app.sh` starts the binary from the shell, which runs under the terminal's grant. Link is GPL v2 or later: that license applies to the app when it is distributed (see `Sources/LinkBridge/README.md`).

## 11c. Control layer and MCP

Every important action is a **tool**: a name, a description, a JSON schema for its input, annotations (read-only, destructive, idempotent), and a handler. One registry (`StandardTools`) serves all front ends, so they cannot drift apart:

| Front end | Status |
|---|---|
| MCP server over stdio (`loopstudio mcp`) | Done: 15 tools, resources, tested over real pipes |
| In-app UI | Will call the same tools |
| Live attach: the running app listens on a local socket, `loopstudio mcp` bridges to it | Planned with the renderer |

Why the design is safe and flexible:
- **One generic edit tool.** `command_apply` takes any `Command` as JSON. A new command added to the model is available to agents at once, with no new tool. `command_examples` returns one valid example per command, and a test decodes every example, so the examples stay correct.
- **Same code path as the UI.** Tools go through `ProjectSession` and `ProjectStore`: validation, undo, the crash journal. An agent cannot create a state the UI could not.
- **Errors are results.** A rejected command returns `isError: true` with the reason, and changes nothing, so the agent can fix it and try again. Only an unknown tool or a broken message is a protocol error.
- **Paths are guarded.** Tools open or create only absolute paths that end in `.loopstudio`, and never overwrite an existing project.
- **The audio thread is out of reach.** Tools talk to the project store. Anything that must reach the audio thread (transport, parameter changes) goes through the same lock-free queue as the UI.
- **Preview before commit.** `io_resolve` shows what a device choice would do, and `follow_simulate` runs the follow-action dice 1000 times, both without changing anything.

Tools to add as features land: `asset_import` (hash and copy a file into the project), `transport` (play, stop, seek, loop), `render` (offline bounce, stems), `io_apply` (store a machine profile and switch devices), `warp_*`, `automation_*`, `plugin_*` (scan, insert, set parameter). Each one is a registry entry; none needs a protocol change.

## 11d. Racks and macros

A rack is a `DeviceSlot` with `format "builtin"` and the identifier `audiorack` or `midirack`, carrying a `Rack`: its chains, macro names, macro mappings and two view flags. The rack's own parameters are `macro1`…`macro8` and `selector` (0…127), ordinary spec parameters, so every path that sets a device parameter (knob, automation, MIDI mapping, MCP, undo) drives a macro. Commands: `insertDeviceInChain`, `setDevices` (the whole list of a track or a chain, for grouping and moving), `addChain`, `removeChain`, `moveChain`, `setChain`, `setMacroMapping`, `removeMacroMapping`, `setMacroName`. Device lookups (`Track.device`, `removeDevice`, `moveDevice`, `setDeviceParam`…) search every depth.

Macro resolution lives in Core (`Project.macroDriving`): the mapping's min and max are positions (0…1) of the target parameter, max below min inverts, and the curve bends the ramp. The engine mirrors it as `MacroLink`s resolved once per plan (`RackRuntime.resolveLinks`) and applied per block, so the audio thread never looks a parameter up. A driven parameter's own knob shows the driven value and takes no input.

Grouping in the UI: device cards have a marking (`AppModel.selectedDevices`: a click marks one, ⌘-click adds or takes out, ⇧-click marks a range in the same list; `selectedDevice` is the anchor that Copy and Duplicate take). ⌘G (`groupSelectedDevices`) puts the marked cards of the anchor's list into one new rack at the place of the first, in their order and with their IDs; ⌘⇧G (`ungroupSelectedRack`) opens the marked rack, or the rack around the marked device. Delete removes every marked card in one undo step. With no device marked, ⌘G groups tracks.

Audio racks sum their chains after each chain's volume, pan and selector-zone gain (fades inside the zone; every chain runs even at zero gain, so a fade-in has a tail to fade into). Chains with different latencies are aligned to the slowest. MIDI racks route each note to the chains whose key and velocity zones hold it, scale velocity by the zone fades, and remember held keys per chain so a zone change mid-note ends the note in the chain that started it.

## 12. Devices and failure handling

- Handle sample-rate change, buffer-size change, and device removal. The renderer rebuilds its plan for the new format; the transport position is kept.
- A dropped plugin, a missing file or a failed decode becomes a visible state on the track (never a crash, never a silent skip).
- The project loader never trusts input: bounds checks, version check, a clear error on unknown fields it cannot migrate.

## 13. Project files

- A project is a **package folder**: `project.json`, `audio/` (files named by SHA-256, so copies never duplicate), `cache/` (waveforms, warps, scan results; git-ignored; safe to delete).
- JSON is written with sorted keys and stable formatting, so git diffs are small and reviewable.
- `schemaVersion` in the file, with one migration function per version step and a test for each. Old files always open.
- Saves are atomic as a whole. A save stages `tracks.new/` and `project.json.new` (unchanged track files are hard links), writes the `save.commit` marker, then swaps them in. A crash before the marker keeps the old save; a crash after it is finished on the next read or write (`ProjectPackage.recover`).
- `journal.jsonl` holds every command since the last save, from the app and from the control tools. A save clears it in one step with the write (`ProjectStore.checkpoint`), so an edit during a save is either in the file or still in the journal. Opening a project replays what is left and marks it unsaved.

## 14. Concurrency

- Swift 6 language mode, strict concurrency on, in every target.
- Main actor: UI. `ProjectStore` actor: model, undo, jobs. Realtime thread: plain code, no actors, no async.
- Data crosses to the realtime thread only as immutable plans (pointer swap) or small fixed-size messages. Every other thread holds the engine lock for a few plain writes only; the callback takes it and waits (os_unfair_lock lends its priority), so it never drops a block or stops a clock.
- A renderer swap keeps running effects, delay lines and held notes. Only the audio thread changes a running effect (`needsConfigure`), and on the first block it takes over the held notes of the old renderer; a note whose note-off is gone gets one at once.
- Live MIDI names a track, not a node index. Audio capture goes through a preallocated SPSC ring (`CaptureRing`) to a writer queue (`CaptureWriter`); lost frames and write errors come back in the take. The ring records each drop as a gap, and the writer puts silence there, so later audio keeps its time.
- Slow work stays off the main thread: warps are made by a worker while the clip keeps its last warped audio (`AudioBank.live()`), and opening a project decodes all samples in parallel. A clip without a warp yet stays silent; raw audio would play off tempo. The warp cache keeps the most recently used warps, and an export says when a warp was not ready.

## 15. Testing strategy

| Kind | What it proves |
|---|---|
| Unit (Core) | Tempo map round trips, command + inverse = identity, graph cycles, PDC math |
| Property tests | Random edit sequences never break project invariants |
| Golden render | Offline render of fixture projects matches stored reference within a set tolerance |
| Null test | Offline render equals realtime-path render, bit for bit |
| Realtime audit | No allocation or lock in the callback (malloc hook, TSan) |
| Soak | 10-minute busy session, no growth in memory, no underruns |
| Fuzz | Random and truncated project files: loader returns an error, never crashes |
| Plugin | Apple's built-in AUs for repeatable host tests; one bad-plugin fixture for crash handling |

## 16. Milestones and exit criteria

| # | Milestone | Done when |
|---|---|---|
| 0 | Single loop player | Done: 4 tests pass |
| 1 | **Core**: time types, `TempoMap`, project model, commands, undo, JSON package with migrations, command journal, follow-action resolver | Done: 70 tests pass, including random edit sequences that undo back to the start |
| 1b | **Hardware I/O model and control layer**: logical ports, track inputs and outputs, `IOResolver`, device and MIDI catalogs, tool registry, MCP server | Done: 112 tests pass, MCP checked over real pipes |
| 2 | **Renderer spike** (see section 17) | Done: `AudioUnitEffect` hosts Apple's AUDelay through `renderBlock`; output is the same for 64 and 1024 frame blocks. The 10-minute soak renders with zero allocations on the audio thread (malloc hook). Still open: one third-party AUv3 |
| 3 | Renderer v1: tracks, clips, transport, loop region, offline bounce = realtime | Null test passes |
| 4 | Mixer: sends, buses, groups, PDC, meters | Routing and latency tests pass |
| 5 | Timeline UI: tracks, clips, waveform, drag, trim, loop brace | Usable by hand on a real loop set |
| 6 | Warping v1: rendered *Beats* and *Tones*, warp markers | Stretched loops stay on grid in a golden test |
| 7 | MIDI: input, MIDI clips, piano roll, instrument AU | No stuck notes; timing within one block |
| 8 | Plugin host: scan, validate, state, PDC, editor windows | A crashing fixture does not crash the app |
| 9 | Automation lanes and drawing | Click-free ramps in a golden test |
| 10 | Built-in effects (EQ, comp, delay, reverb, filter) | Each has a golden render |
| 11 | VST3 bridge | One third-party VST3 plays inside a project |
| 12 | Session engine: launch, follow actions, dummy clips, head cache, block crossfades | A block with weighted follow actions renders identically offline and live |

## 16a. Status of the app (updated)

| Area | State |
|---|---|
| Renderer | Own mix graph, one realtime callback. Output depends only on the absolute frame, so it is bit-identical across block sizes, with automation too. |
| App | SwiftUI, Session and Arrangement views, collapsible sidebar, mixer, clip and device panel, piano roll, plugin windows. |
| Effects | Utility, filter, EQ3, delay, reverb, compressor, limiter. Hosted Audio Units as effects and instruments. |
| Instruments | Built in: Acid Bass (303-style mono synth with accent and slide) and 808 Drums (twelve synthesized pads, hat choke), section 10a. Their knobs automate, learn MIDI and show in the MCP catalog like an effect's. Live display: filter curve and pad lights. |
| Routing | Group tracks, return tracks (busses), per-track output menu (Audio To: the master, a bus, an audio track, a sound card port, Sends Only), sends, Audio From (Ext. In, another track, Resampling, No Input). A track sent into an audio track enters its input after the sender's fader, before the receiver's devices; the receiver's Monitor Off closes that input; with No Input and armed, the receiver records that sum (`CapturePoint.input`). Busses and the master have session slots for silent dummy clips that carry automation; the master takes effects like any track and sits last. In the Session view its column holds the scene buttons beside its own slots. |
| Automation | Several lanes per track in the arrangement, each with a dropdown for its parameter (grouped by mixer and device), a close button and a "+ Lane" button on the last lane. The track's A pill collapses and expands the lanes and keeps them; the A key does that for every track. A red dot marks a parameter that holds points, on the pill, on the lane and in the menus. The open lanes are view state saved with each track (`Track.automationLanes`, `automationFolded`, like `armed`: no undo), so a project opens as it was closed; a new project opens with no lanes. Dummy-clip lanes, clip gain envelopes, hosted plugin parameters. Right-click a knob or fader to show its curve. |
| Recording | R arms. Space starts. Optional count-in of 0, 1, 2 or 4 bars. Metronome. MIDI notes become a clip when the transport stops. Audio from a sound card input, aligned with latency compensation. |
| Keys | One table, `AppAction` in `Shortcuts.swift`. The menu bar, the right-click menus, the key monitor and the shortcut sheet (⌘/) all read it. Plain keys (Space, Tab, R, Delete) go through an `NSEvent` monitor, so a focused control cannot swallow them. |
| Right-click menus | Clip, lane, ruler, track header, mixer strip, session slot, scene, device, sidebar items. Items show their key. |
| Warping | Beats and Tones modes, stretched offline with WSOLA (`TimeStretch.swift`) and cached per clip. Source tempo comes from the file name or the clip panel; warp markers and tempo ramps bend time. Deterministic, so a golden test can pin it. |
| Delay compensation | Each node knows the latency of its plugins. A plan pass (`DelayCompensation.swift`) adds delay lines on the connections that skip a latent plugin, so all paths into a node line up. Sample accurate, same output for every block size. |
| Done since | Audio recording with latency compensation, clip colours, clip names, several automation lanes per track in the arrangement, dummy-clip curves in clips, a multi-lane clip editor, keyboard navigation (arrows, Return), key 0, computer keyboard as MIDI keys (M), session slot copy and paste. |
| Done since (2) | Warp marker editor, clip gain envelopes, plugin parameter automation, session clock, zinc themes (dark and light), resizable inspector, equal mixer strips. |
| Done since (4) | Monitoring of the sound card input (In / Auto / Off), input channels per track, arms saved with the project, Session takes that start and end on the bar, takes from several sources at once (sound card lanes, other tracks, the master), MIDI Learn, stereo meters with peak hold and a clip light, the master's output pair in the mixer, a sample editor with loop bar, start marker and zoom, plugin windows that keep their size, plugins out of process, a malloc-hook soak test (zero allocations on the audio thread, Core and Engine optimized in debug builds), MIDI clock out. |
| Done since (5) | MIDI note out to hardware per track (MIDI To, channel, time shift, explicit note-offs on stop, loop wrap and plan swap), MIDI clock in (Start, Continue, Stop, song position, tempo follow with drift correction, EXT light), Ableton Link (tempo both ways, play on the shared grid, start/stop sync, phase keeping). |
| Done since (3) | Clip automation with slopes, unlinked and irregular loop lengths (bars:beats:sixteenths) and a move to track automation; playheads in the clip editors; atomic package save; the Codex audit (48 items): solo feeders, session take-over timing, instrument automation, fair follow-action budget, warped loops that follow tempo changes pass by pass, a beat grid click from the tempo and meter maps, Save As, Export Audio with hosted plugins and Session launches (offline plugin instances, latency removed), recording from Audio From (resampling), record into a Session slot, Capture Session into Arrangement, MIDI time stamps, crash recovery from the journal. |
| Done since (6) | Loop brace that moves and toggles, piano roll loop bar, Network MIDI section and doc, live notes with a due time and a fixed input delay for network sessions, Link log, Link verified with Live (tempo, start/stop, both ways). |
| Done since (7) | Export sheet (⇧⌘R): whole arrangement, loop brace or time selection; master mix or stems (every track after its fader, the returns, the master, aligned to the timeline, `Bounce.renderStems`); tail. Returns and master pinned to the bottom of the arrangement, scrolling sideways with the tracks. The two performance spikes of section 17 measured. App icon (`scripts/make-icon.swift`, `Resources/AppIcon.icns`). Waveform peaks with vDSP. Every toggle button takes the click on its whole frame. Automation lanes with a parameter dropdown, add and close per lane, collapse and expand per track, and a dot for automated parameters. |
| Done since (8) | Built-in instruments: the `DSPInstrument` foundation (sample-accurate MIDI queue, kept instances, grid automation, telemetry), Acid Bass and 808 Drums with their own panels (filter scope, pads that light), drum names on the piano roll keys, instruments in the sidebar, the track menu and `effect_catalog`. |
| Done since (9) | Piano roll: adaptive grid with a snap toggle (⌘4), drop ghost, snapped edge drags, band marking, velocity lane, Control drag for velocity, Option drag to copy, arrow keys on marked notes (an off-grid note lands on the grid first; ⌘ with an arrow walks the other grid: the grid with snap off, a 1/128 with snap on), key taps mark a pitch, ⌘A, the 0 key deactivates notes. Instrument panels are a grid of titled groups of varying width, two rows deep. Grooves (`Groove`, `GrooveSetting`, `commitGroove`): a clip plays swung or with a feel without its notes moving until committed. Devices drop onto slots and lanes. The clap of the 808 became a burst with random knobs. |
| Done since (10) | Live MCP: the app opens a Unix socket (`~/Library/Application Support/LoopStudio/mcp.sock`, `LiveControl`); `loopstudio mcp` forwards to it when the app runs, so an agent edits the open project, drives the transport and launches slots and scenes. Link takes the project tempo on open. Session notes to instruments are tracked, so a note moved while it sounds ends. Pads and piano roll keys light with the held keys. New built-in devices: EQ One to EQ Eight (`peq1`…`peq8`, one biquad per band, six switchable band types, a curve with draggable handles, Option drag for Q), Tape Echo (free or synced time, varispeed glide, wow and flutter, tape saturation), Compressor (soft knee, sidechain low cut, mix), Limiter (look-ahead with latency in the plan), Multiband (LR4 crossovers, three bands). Compressor and Multiband take a sidechain source (`DeviceSlot.sidechain`, `setDeviceSidechain`); the plan orders the source before the listener and falls back when a send closes a loop. Devices with `groups` draw titled knob sections; dynamics show a gain reduction meter. |
| Done since (11) | Racks (`Rack.swift`): an Audio Effect Rack and a MIDI Rack are devices (`DeviceSlot.rack`) that hold chains of devices behind eight macro knobs and a chain selector. A chain has a zone on the selector strip with fades, a volume, a pan, mute and solo; MIDI rack chains also have key and velocity zones. Macro mappings (`MacroMapping`: target, min, max, curve) reach any parameter inside the rack, chain volume and pan, and a nested rack's selector; one macro per parameter. Racks nest; Group and Ungroup keep device IDs. The plan compiles `RackPlan` and `ChainPlan`; the renderer runs every chain, aligns chain latencies with a delay line, routes notes by zone, and keeps held notes across a plan swap. Macros and the selector are ordinary device parameters, so automation, MIDI mapping, MCP and undo cover them. MIDI map mode (⇧⌘M) covers the whole UI in blue, learns key ranges (two keys), has Min and Max per mapping, a mapping browser in the sidebar, and device on/off as a target. Reverb Low Cut, High Cut and Freeze; stronger tape wow and flutter; Multiband band solo. Session rubber band, Command-click, Shift-click, Shift and arrows, slot drag to move; a launch after a stop resumes the kept clips. Velocity line tool, Quantize amount, Humanize. |
| Done since (12) | Second Codex audit (25 findings, 14 fixed): plugins inside racks are hosted, saved and listed for automation (`PluginHost.sync` and `captureStates` walk `allDevices`); a tempo change keeps the beat, not the second (the engine remaps both clocks through the fractional tick at the plan swap, so Link nudges no longer move the song); a save's commit removes the journal (`ProjectPackage.finishCommit`) and `Journal.reset` starts a new file, so a crash between save and reset cannot replay saved edits; imported assets are journaled; a quit finishes a running take; headers without `ports`, `launches` or other later fields decode with defaults; `project_save` over MCP reports a failed save; `render_bounce` refuses a tail outside 0 to 600 s; `RenderPlan.dB` caps at +60 dB; the MIDI input parser reads only the declared packet bytes; SIGPIPE is ignored for the socket; undo coalescing groups one command kind per key; a sidechain inside a rack orders its source first; a keyboard note ends on key-up with any modifier and on app deactivation; the Multiband display, hit regions and drag use the DSP's effective upper crossover. |
| Done since (13) | The ten architecture items of the second audit. The audio callback never waits for the control lock: it tries the lock at its start and its end, renders with the state of the last block when a control thread holds it, and writes its clocks back at the next chance (`LiveEngine.Taken`, `writeBackPending`, `missedLocks`). Key lights read a mask snapshot the renderer makes once per block and the engine copies under its lock (`Renderer.updateMasks`, `copyMasks`); the spectrum tap guards its ring with a sequence counter (`SpectrumTap`). The note takeover at a plan swap asks a per-key index of on and off frames (`NoteIndex`, two binary searches) in place of a scan of the event list. A sidechain source is an input edge in the delay compensation: the listener's other inputs wait for it, and the detector gets its own line for the latency in front of the effect (`EffectPlan.sidechainDelay`, `Slot.sidechainLine`). A limiter's look-ahead is a `fixed` parameter: no automation curve, no macro; a knob turn rebuilds the plan with the new latency. MIDI clips hold `controls` (sustain, mod wheel, pitch bend, pressure, program) next to the notes, played at their ticks and looping with the clip, a bend before its note-on, released and centred on a stop (`controlChannels`); the recorder keeps each message for the track whose input accepted it (`MIDIRecorder.Event.track`), so two keyboards on two armed tracks make two takes; the piano roll's lane switches between velocity and a control lane with a draw gesture (`ControlLane`). Audio import runs its hash, copy and decode on a worker (`AppModel.importAudio` is async; `importAudioNow` for a take just recorded). The input recorder reports a configuration change of its device; a running take ends and keeps what it got, monitoring opens the input again (`inputConfigurationChanged`). Knobs are one accessibility element each, with a value and an adjustable action. |
| Done since (14) | The three gaps of the row above. Delay compensation shifts a node's own clips and notes: a node whose inputs arrive late reads its clips, MIDI and instrument as many frames late (`NodePlan.inputShift`), each effect reads its automation late by the shift plus the latency in front of it (`EffectPlan.shift`, rack chains relative to the rack input), and the sends and fader read theirs at the node's arrival (`outputShift`), so a bus that plays a click and takes a limited kick puts both on the same frame and the whole mix is late by `latencyFrames` once. A finished audio take is cut and imported on a worker: `finishAudioRecording` reads the placement (slot, launch, stop bar) into a `TakePlacement` before the fields reset, the file work is a pure static `processTake` (trim, hash, copy, decode), and the clips are placed on the main actor when it returns; `finishRecording(now: true)` does it in place for a quit, a project switch and Save As, since the take belongs to the package it was recorded in. Control lanes are a breakpoint editor: `MIDIControlEvent.ramp` (tolerant decode, absent = step) makes the value run in a line to the next event of its kind, the plan sends one message per 1/128 note where the value changes (14 bits for a bend), and the piano roll lane adds a ramp point on a click, moves a point by drag, removes it on a second click, draws steps on a drag over empty space, and turns the lane into ramps or steps from its menu. |
| Done since (15) | Two performance effects. **Live Cut** (`livecut`, `BuiltInCutter.swift`) is a port of Livecut (Rémy Muller, GPL v2+) with the BBCut procedures of Nick Collins kept as they are: CutProc11 (odd-length cuts, repeats, a stutter at the end of a phrase), WarpCut (regular rolls, rolls that speed up or slow down) and SQPusher (busy semiquavers by activity, thirteen fill templates on the last bar). The player records the first cut of a block and replays it for the repeats, each at its own level, pan and pitch. Changed for the engine: a seeded random source reseeded at every phrase from the seed and the bar (an export sounds like the playback, a looped bar repeats its cuts), the sound passes dry before the first downbeat, pitch is read on the fly, and a unit boundary inside a 32-frame grid step starts its block on its frame. The clock now carries the bar (`barStart`, `barBeats`) to tempo-following effects, and a knob group can belong to one setting of a knob (`EffectGroup.when`): only the chosen procedure's knobs show. **Granulator** (`granulator`, `BuiltInGranulator.swift`, `GranulatorView`): an eight-second ring, grains read from a position behind the record head with a size, a window (Hann, triangle, box, Gauss, decay, attack), a density, a pitch and random spread of position, pitch and pan, forwards or reversed, with feedback; Freeze stops the recording and the position reads through the still buffer. The level is scaled by the overlap; the grain clock carries a few percent of jitter so an exact hop does not comb a tone. A `DSPEffect` can expose `waveform` (256 peaks of its buffer) and `marks` (64 voice positions) for its display; the panel scrolls the buffer with the record head at the right, the read position is a line to drag, the spray and grain size shade it, and each grain is a dot. |
| Done since (16) | **Devices move by drag.** A device card's title is its handle (`DeviceCard.dragItem`, "device:<id>"): drop it left or right of another card, on a rack's chain strip or on the chain's empty end, and the device lands there (`AppModel.moveDevice(_:on:toChain:at:)`: a reorder inside its list is `Command.moveDevice`, a move between the track and a chain is a batch of two `setDevices`). An effect, plugin or preset from the sidebar dropped on a card lands beside it (`dropDevices(_:on:chain:beside:after:)`, `addEffect(... at:)`). The card shows an insertion line on the side the pointer is in (`DeviceCardDrop`, a `DropDelegate` with the pointer's position). **Device presets** (`Presets.swift` in Core, `AppModel+Presets.swift`): a `DevicePreset` is a `DeviceSlot` with its name in a JSON file `.lspreset`; a built-in keeps its parameters, a plugin its state (pulled from the running instance on save), a rack its chains, macros and mappings. The project's parts go on save (sidechain source, fold, bypass); on load the IDs are renewed (`makeSlot`) or, onto an existing device of the same kind, the ID stays so automation, macro and MIDI mappings keep (`applied(to:)`, `loadPreset`). The library is `~/Library/Application Support/LoopStudio/Presets/<kind>/<name>.lspreset` (`PresetLibrary`: save, list, import, delete; a plugin's identifier's slashes become dashes). The device menu has Save Preset… (a name prompt), Load Preset, Import Preset… and Export Preset…; the sidebar's Effects and Instruments tabs list the presets of their kind, with double-click, drag ("preset:<path>", onto a track, a chain or beside a card), Load onto the marked device, Show in Finder and Delete. The Granulator's gain now matches the input level (power sum over the overlap and the window's mean power, capped at one grain's peak) with a knee in the feedback path; "Level" is the make-up on top. |
| Done since (17) | **The assistant, stages 1 and 2** (`docs/assistant.md`). Control: `Receipt` with a read-back from the project after the apply (`ReadBack`), `EditSession.applied(_:)`, named tools with name and position resolution (`NamedTools.swift`, `Resolve`), `Command.isDestructive`, `ui_state` and the glossary resource; `AssistantEngine` (the turn loop over a `ModelTransport`, append-only transcript, a `ToolGate` for plan mode and removals, the claim check) and `ClaudeAPI.swift` (Messages API over URLSession, SSE); `OpenAIAPI.swift` (`ModelProvider`, `OpenAITransport`: the Messages-shaped request and the chat stream translated both ways, so the engine has one transcript shape). App: `AssistantModel` (rows, one undo group per turn via `AppModel.beginUndoGroup`/`endUndoGroup`, pending cards with Apply and Skip, the key in the Keychain), `AssistantPane` as the fifth browser tab, `AssistantSettingsView`. Tests: `ReceiptTests`, `AssistantEngineTests` with a scripted transport. |
| Done since (18) | **Devices between tracks** (`AppModel+DeviceClipboard.swift`): ⌘C/⌘X on a marked device card copies or cuts it with its parameters and the plugin's current state (`snapshot`); ⌘V puts a copy on the selected track, after the marked device there or at the chain's end, an instrument in the instrument's place of a MIDI track; ⌘D copies next to it. A card dragged to another track moves there (`transferDevice`, also in the session and arrangement views); Option at the drop makes it a copy (`copyDevice(_:to:)`, "devicecopy:" drag strings). The device context menu has Copy, Cut and Paste After. |
| Done since (19) | **The Patch device, stage 1** (`docs/scripting.md` §7): an own small realtime language compiled in the app (`PatchCompiler`, Core) to an op list that `PatchDSP` (Engine) runs per frame without allocation; `param` lines become knobs through `DeviceSlot.spec`, so automation, macros, MIDI learn and the MCP tools serve a patch like any built-in device. Hot reload: a changed text gets a new instance that takes the delay lines of the old by name. Editor window per device (`PatchEditor.swift`), `Command.setDeviceSource`, MCP `patch_read`/`patch_check`/`patch_write` and the resource `loopstudio://help/patch`. |
| Done since (20) | **Audio To an audio track, Audio From: No Input** (2026-11-06). `Routing.takesOutput` lets `setOutput` target an audio track (not a MIDI track; sends still need a bus). The renderer needed no new path: the output sums into the target node before its clips and devices, in Kahn order, with delay compensation; `RenderPlan` sets the output to nil when the target's monitor is Off. `Track.audioSource` (`external`, `track`, `noInput`) is the one reading of `inputTrack` and the new `noInput`; `Command.setNoInput`. Recording: `CapturePoint` (`master`, `output`, `input`); a take at `.input` reads the node buffer at the top of its iteration, placed with `arrivalAtInput`. The I/O section lists audio tracks under Audio To and "No Input" under Audio From. The master column of the session is titled "Master". The Patch card's editor button is the pen in the title row. |
| Done since (21) | **The modular patch, stage 2** (`docs/patcher.md` §9, 2026-11-06). `PatchDocument` (modules with typed ports, cables, the panel) is the device's source from now on; a stage 1 text loads as a document with one Script module and keeps its knob keys. `PatchModules` holds the kinds (I/O, Panel, Generate, Filter, Shape, Delay, Math, Script); `PatchGraphCompiler` inlines a graph into the one op list `PatchDSP` runs, with a Script module compiled by the text compiler in embedded mode and feedback cables as one-frame latches. `PatchEdit` is the step set shared by the editor window (canvas, inspector) and the MCP `patch_edit`; `patch_modules` lists the kinds. A module on the panel shows its free inputs as knobs of the device, so automation, macros, MIDI learn and MCP work on a patch as on any device. |
| Done since (22) | **Hosted plugins, three Lemus handover items** (2026-11-17, `docs/lemus-handover.md`): knobs for Audio Unit parameters on the device card (groups or pages, the plugin's value strings, MIDI map, macros, automation); MIDI into music effects (`aumf`) in the live engine and the bounce; the arrangement loop as the plugin's cycle and a `changed` flag for every jump and tempo change in the transport state block. |
| Done since (23) | **Resonator** (`resonator`, `ResonatorDSP.swift`, 2026-11-21), after Live's Resonators: five delay loops one period long (linear interpolation, a one-pole low-pass in the feedback for Color, feedback from the decay time to −60 dB, input scaled by √(1−g²) so an impulse has the same energy at every decay, a tanh on the wet sound). Harmonic feeds back with a plus sign, Hollow with a minus sign: odd partials, half the loop for the same note. I sits on the root, II to V on intervals of −24 to +24 semitones, each with a level and a pan that Width spreads. A built-in effect that is a `MIDIReceiver` now joins the `MIDIFanout` of its node, so the notes of a MIDI track (after its instrument, and live input) reach it: the last held note sets the Resonator's root, the Note knob otherwise. The loop lengths glide over 5 ms. |
| Done since (24) | **Notes in audio** (`NoteAnalysis.swift`, `NoteEdit.swift`, `AppModel+Notes.swift`, `NoteEditor.swift`, `NoteTools.swift`, 2026-11-21), after Melodyne's polyphonic mode. Analysis: a short-time spectrum (4096 frames at 48 kHz, hop 512) with a window twice as long below 700 Hz, peaks that stand 12 dB over their neighbourhood, then per frame up to six harmonic series by iterative estimation and cancellation (Klapuri's weights; a shared partial loses only the found note's part) and notes of one strong partial. Frames link into notes by pitch; a note splits on a new attack (its own partials, read in the window where no other note's partial beats with them) or where its pitch leaves its line. Render: per edited note, a soft spectral mask cuts its partials out (long window below 700 Hz, short above; a partial shared with another note loses only the share its neighbour partials predict). A note that keeps its pitch and time is scaled in place; any other note is built again by additive synthesis with the new pitch, time, length and level, its partials on the spectral envelope of the old pitch when formants are kept. `AudioClip.noteEdit` holds the original asset and the changes; every edit renders from the original into a new asset and swaps the clip with one `setClip`, so undo works and the engine needs no change. MCP: `audio_notes` and `audio_notes_edit`. |
| Done since (25) | **Resonator MIDI From** (2026-11-21), after Live's MIDI sidechain: `DeviceSlot.midiFrom` names a MIDI track for an effect with `EffectSpec.notesIn` (the Resonator); command `setDeviceMIDIFrom`, cleared when the source track goes. `RenderPlan` resolves it to `EffectPlan.midiFrom` (a node index), orders the source before the listener as for a sidechain, and lets the source play its notes without an instrument and while muted or not soloed. The renderer puts the effect into the source node's `MIDIFanout` instead of its own. The Resonator root now stays on the last note after a note-off and over a stop; a new Note knob value takes it back. **Arrangement meters**: each arrangement track header shows a stereo `StereoMeter` (post fader, peak hold); `meterLevels` gives a second read within 12 ms the same values, so the mixer and the arrangement do not split the peaks. The audio clip menu has "Edit Notes (Pitch)…", which opens the Notes page. The Notes page zooms like the piano roll: a pinch or Command and scroll in time around the pointer, Option and scroll the rows, a plain scroll moves a zoomed view, and buttons zoom in, out and back to the whole file. It shows the playhead (the clip's play position mapped through its start marker, loop and warp to the file's time). A box drag over empty space marks the notes it touches (Shift adds), Shift-click marks one more; a drag moves every marked note, Delete mutes them, and the strip mutes, tunes or resets them together. The arrow keys move the marked notes as in the piano roll (`nudgeAudioNotes`). The notes found in a file are kept in the package as `analysis/<hash>.notes` (`NoteAnalysisFile.swift`, a versioned binary file; Save As copies it), so a project that opens again shows its notes at once. A click in the piano roll or on the Notes page sets `noteEditorFocus`: then 0 mutes the marked notes there and never the clip, and ⌘D does not copy the clip. Shift with the arrows (octave, length) works for audio notes too. A deactivated audio clip is drawn grey in the arrangement and in the Session. **Side files and copies**: what the app learns about a file sits beside it in `audio/` (`<hash>.notes`, `<hash>.warp`, after Live's `.asd`); `AssetStore.fileURL` never takes a side file for the audio. The `.warp` file holds the warp of the clip warped last (`rememberWarp`), and `newAudioClip` gives a new clip of that file the same warp. A note render carries `Asset.renderOf`; `pruneNoteRenders` removes a render no clip plays and no undo or redo step names, on save and on open. `NoteEdit.copies` holds copies of found notes (⌘D on the Notes page, `copy` in `audio_notes_edit`): a copy sounds its source's partials again at its own place; Reset puts it back where it was made, Reset All removes every change and every copy, Delete removes a copy. **Notes page menu**: Command-click marks like Shift-click (also with a box drag). A right click (or Control-click) runs `NoteWheel.installRightClick` before the menu opens: it marks the note under the pointer (`NoteGeometry.noteAt`) unless it is marked already. `NoteMenu` then mutes, tunes, resets, duplicates or deletes copies of the marked notes, through `tuneAudioNotes`, `resetAudioNotes` and `resetAllAudioNotes` in `AppModel+Notes.swift`; the strip uses the same functions. **Meditation music** (2026-11-21): two instruments in `BuiltInAmbient.swift`: `DroneDSP` (16 voices, up to 7 unison oscillators that morph sine, triangle, saw; sub, fifth, octave, noise; a TPT state-variable low-pass per side; a per-voice LFO on filter and level; a seeded random pitch drift) and `BellDSP` (modal synthesis: decaying complex rotations per partial for bowl, gong, chime and tine, Beat splits a mode into a close pair, a note off does nothing). `Meditation.swift` in the core turns a `MeditationRecipe` into a `Project` with no randomness outside its seed (`SeededRandom`, SplitMix64; even the IDs come from it): a 6/4 bar per breath, Drone, Pad (cutoff automation), Air, Breath (the bell) and a Space return, a master with a low cut, a 3.2 kHz dip and a limiter. `MeditationWriter` (LoopStudioControl) writes the package and `meditation.json`; `compose_meditation` and `loopstudio compose` call it. **Tempo variants and mastering at export**: `Loudness.swift` measures BS.1770-4 integrated loudness (K-weighting for any sample rate, gates), EBU LRA and 4x true peak; `Mastering.swift` applies one gain to a target LUFS, then a look-ahead limiter to a true-peak ceiling; `MP3Encoder` runs `lame` (VBR) with ID3 tags. `TempoVariants` (LoopStudioControl) renders a copy of the project once per tempo, ends a composed piece at its breaths (so every tempo has the same beats), normalizes, writes `<name>-<bpm>_bpm.mp3` and `<name>.manifest.json`; `render_variants` and `loopstudio render-variants` call it, and `render_bounce` reports `lufs`, `lra` and `truePeakDb`. **One folder per piece**: `compose` with a folder writes `<folder>/<name>/<name>.loopstudio`, and the renders default to `renders` beside it. **Projects tab places**: `ProjectFolder.scan` (Sidebar.swift) reads added folders off the main thread into nested groups whose open state is kept in UserDefaults; `AppModel.renameProject` renames a package and a same-named folder around it, and the open project goes on under the new name. **Drone mod oscillators**: three free-running oscillators (Sine, Triangle, Drift, Step) in `DroneDSP`, updated once per 32 samples, two routes each to a sound target or to another oscillator's rate or depth (read from the block before, so loops stay stable); `DroneView` draws them with a live patch view from telemetry 2 to 4; the composer patches Drone, Pad and Air from a second seeded source, scaled by the recipe's `motion`. Two filters per voice (`Setup`/`Stage`: SVF low 12/24, band, high, notch, a three-formant vowel filter), Serial or Parallel with Balance. **Document package**: `app.loopstudio.project` conforms to `com.apple.package`; `AppDelegate.application(_:open:)` opens a file from Finder in the one window. |
| Done since (26) | **Looped MIDI clips in the arrangement** (2026-11-21), after Live. `MIDIClip.loopLength` is one cycle (`nil`: the clip length, as in a slot and in old files) and `loopOffset` is where in the cycle the clip's first tick plays (`nil`: 0); both decode when absent and are not written when `nil`. `MIDIClip.Placement` (origin, period, cut window) is the one reading of the loop: `arrangementPlacement` repeats the cycle from `start - loopPhase`, `sessionPlacement` repeats `loopLength ?? length`, and `sounding` gives the notes on the timeline for the plan, the clip drawing and the tests. A pass that began before the clip start drops its notes there and sends the last control of each kind at the start. A new arrangement clip is `MIDIClip.arrangement` (loop on, cycle as long as the clip); a session clip pasted, inserted or captured into the arrangement keeps its cycle. The right edge (`Clip.endingAt`) changes the length only, the left edge (`trimmingStart`) moves the start and turns `loopOffset`, and a split (`tail(from:)`) gives the right piece the offset of its cut, so the events stay the same. The piano roll shows and edits one cycle (`editSpan`); its loop bar and the panel's Loop Length set it with `setMIDILoop`. **No overlapping clips**: `Track.room(at:)` lets a new clip fill only free space, `Track.edgeLimits(of:)` stops an edge at its neighbour, and `Command.placeClip` places a clip and cuts away what it covers of the track's other clips (`Project.clearing(from:to:on:except:)`: shorter, later with its content in place, split, or removed); `Project.placing` moves a group so that it does not cut itself. Moves, Option copies, paste, ⌘D, drops, edge drags, `clip_create`, `clip_set` and `sample_drop` place; `insertClip`, `moveClip` and `setClipRange` stay plain, so undo and old projects with overlaps are unchanged. **Modifier keys**: Option at a drop copies (arrangement clips, notes in the piano roll, notes on the Notes page), Command skips the grid (arrangement drags and clicks, note moves and edges, the loop bars); Control drags velocity in the piano roll. ⌘D after a box drag in the piano roll copies the box's time on the grid (`NoteRangeDuplicate`). |
| Done since (27) | **MIDI chase** (2026-11-21), as in Live: the first playing block after a stop, a seek or a loop jump sends, per MIDI track, the last bank select, program change, controller, channel pressure and pitch bend before the start, in time order, and strikes the notes that hold across the start (`Renderer.chase`, `Renderer.chaseEvents`). A plan swap while playing carries the state over and does not chase. A synth that picks its preset by program change now plays the right sound from any position, also in a bounce from the middle. |
| Open | Disk streaming for long recordings (the bank holds files in RAM), a third-party AUv3 soak, a fuzz test of the project loader, a distributable build (notarization, GPL notice: Live Cut and Link are GPL), VST3 bridge (held), stems in the MCP `render_bounce` tool. Control lane points snap to the grid when moved; a recorded event off the grid lands on it. Live Cut has no cut-synchronous crusher and comb yet (Livecut's later additions). The Patch device has stage 1 (`docs/scripting.md` §7); the modular device has stage 2 (`docs/patcher.md` §9: the graph, the editor, the panel); stages 3 to 5 (events, clock, voices, displays, control scripts, OSC) are open. The assistant's stage 3 (recorded conversations as replay tests, a live smoke test) is open; see `docs/assistant.md`. |

## 17. Risks and the spikes that answer them

| Risk | Spike |
|---|---|
| Hosting AUs by calling `renderBlock` from our own callback may behave differently for AUv3 (XPC) plugins | Milestone 2: run Apple's AUs and one third-party AUv3 for 10 min; measure glitches and latency. **Result so far (Apple v2 AU): works.** Gotcha found: effect buses start disabled; set `isEnabled = true` on the input and output bus before `allocateRenderResources`, or every render fails with -10876 |
| Our stretcher may sound worse than Live's Complex mode | Milestone 6 starts with a listening test against `AVAudioUnitTimePitch` on 5 reference loops |
| Waveform drawing for long clips may be slow | Build a peak cache (min/max per N frames, several zoom levels) and draw with Metal; test on a 1 h file. **Measured 2026-10-29** (`PerformanceSpikeTests.swift`, `LOOPSTUDIO_PERF=1`): a one-hour stereo file decodes in 1.1 s; the 1000-bin overview takes 0.08 s with vDSP (2 s with the plain loop it replaced); 180,000 bins take 0.03 s. **The real cost is memory**: the bank holds every file as float in RAM, 1.4 GB per hour of stereo at 48 kHz. Fine for loops and songs; a long recording wants disk streaming, which is not built. |
| SwiftUI may be too slow for a dense timeline | Draw the timeline in a custom `NSView`/Metal layer, with SwiftUI for the chrome; decide after a 1000-clip test. **Measured 2026-10-29**: the engine side is no risk: 50 tracks with 1000 clips compile in 1 ms and render at 160 times realtime in 512-frame blocks. The project is saved as "Perf 1000 Clips" in the projects folder for the view side, which has to be judged by eye: the arrangement draws every clip as a SwiftUI view, so it is the scroll and zoom on that project that decides whether the timeline moves to a Canvas or Metal layer. |
| VST3 license or hosting limits | Read the current SDK license and a sample host before milestone 11 |

## 18. Decisions

1. **Name:** `loopstudio`. The bundle id is still open.
2. **Minimum macOS:** 26 (Swift tools 6.2 in `Package.swift`).
3. **Distribution:** may open up later. Until then: no sandbox-hostile choices (user-chosen folders only through bookmarks, no private APIs). **License (2026-10-29):** Ableton Link is used under the GPL v2 or later, so the app is GPL when it is distributed; Ableton's proprietary license stays an option for a closed build. The VST3 SDK (GPL v3 or Steinberg's agreement) is not used; AU hosting covers nearly every plugin on macOS.
