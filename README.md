# LoopStudio

A native macOS DAW in the spirit of Live, written in Swift. It has a Session view with clips and
scenes, an Arrangement, a mixer with groups, returns and sends, device chains of built-in effects,
built-in instruments and hosted Audio Units, racks with macros, a modular patch device, automation
in tracks and in clips, MIDI in and out, Ableton Link, and a control surface for agents over a local
socket.

The app owns its audio graph: one realtime callback renders the whole project from a compiled plan.
An offline export renders the same plan, so a bounce is bit-identical to what you hear. Output
depends only on the absolute frame, so the result is the same for every block size.

LoopStudio is early software. It runs on the author's Macs every day, but it has no installer
signed by Apple yet, and the project format can still change.

## Requirements

- macOS 26 on Apple Silicon
- Xcode 26 (Swift 6) for a build from source

## Build, run, test

```
git clone --recurse-submodules https://github.com/marcushorndt/loopstudio.git
cd loopstudio
scripts/run-app.sh            # debug build, starts the app
scripts/install-app.sh -j 2   # release build into /Applications/LoopStudio.app
swift test                    # the tests
```

`scripts/run-app.sh` signs the app with an Apple Development certificate when one exists, so the
microphone permission survives a rebuild. It starts the binary from the shell, because an app opened
with `open` gets no Local Network prompt on macOS 26 and then cannot see Link peers.

Some tests need hardware or installed plugins and stay off by default:

| Variable | Runs |
|---|---|
| `LOOPSTUDIO_LEMUS=1` | Tests that load the Lemus machines from `~/Library/Audio/Plug-Ins/Components` |
| `LOOPSTUDIO_PERF=1` | The performance spikes (a thousand clips, a one-hour file) |
| `R303_STATE=<file>` | The plugin automation test with a saved 303 state |

The app runs without any plugin. Audio Units in `~/Library/Audio/Plug-Ins/Components` show up in
the device browser and load out of process, so a plugin crash does not take the app down.

## What it does

**Session and Arrangement.** Clips in slots, scenes, follow actions (stop, replay, next, previous,
any, other, jump), launch quantize, legato takeover, one-shot or loop. A launch while stopped resumes
the kept clips; a session clip always starts from its beginning. Capture puts a jam into the
arrangement. The arrangement has a loop brace with start and end fields in the footer (bar, beat,
sixteenth: step them with the arrow keys, type, or drag); the loop jumps back only when the playhead
reaches its end from inside, so play started after the loop runs on. A time range shows its length while you mark it
in the footer, as bars.beats.sixteenths and in time at the song's tempo. Every track, the returns and the
master too, takes a new height from a drag on the bottom edge of its header, and its automation lanes
from a drag on the bottom edge of a lane label. The project keeps the heights; the app keeps the zoom and
the scroll position and the playhead of each project. A take into the arrangement records
straight on from where it starts, with the loop off, and its armed tracks play none of their own clips
while the other tracks play on. It also has time selection, split at the playhead, clip fades,
clip gain envelopes, and automation lanes per track. In a lane the pen (B) draws one step per cell of
the grid shown, with a pencil pointer and the value beside it. Each lane has a lower and an upper limit
in its header: the lane shows only that range, and a drag or the pen stays inside it (the tempo lane
starts at 60 to 200 BPM, as in Live). Shift during a drag moves a tenth as far; the tempo lands on whole
BPM, with Shift on a tenth. Returns and the master sit at the bottom of the
arrangement and scroll with the tracks.

A new MIDI clip in the arrangement loops, as in Live. Drag its right edge and the clip repeats its
loop; drag its left edge and the loop runs on to the left, with every note at its old place. The Loop
Length field in the clip panel and the loop bar of the piano roll set one cycle. With Loop off, the
clip plays its notes once and keeps its start and length. A split, a copy or a Capture keeps the sound.

Clips on one track never overlap. A new clip fills only free space: it ends at two bars or at the next
clip. A clip that you move, copy, paste or drop wins: the part of another clip that it covers is cut
away, and what is left of that clip still sounds at the same time. An edge dragged over the next clip wins the same way: at the release it cuts that clip away.
Option at the drop copies a clip. As in Live, Command held before a header drag copies too, and
Command pressed during a drag skips the grid. With a time range marked, a drag on the header of a
clip in the range moves the marked part of every marked track, with its automation, and leaves a
gap; ⌘D copies the range right after itself. With nothing marked, a header drag moves the clip.

**Audio clips.** Warping with warp markers in six modes: Beats (cut at the transients or on a note
grid, with loop and envelope settings), Tones (aligned grains), Texture (loose grains with Flux),
Re-Pitch (speed and pitch together), Complex and Complex Pro (Rubber Band R2 and R3, with
formants). Transpose and Detune in every mode but Re-Pitch. Each clip renders offline on a worker
and is cached; the last render plays while a new one is made. A dropped file finds its tempo from
its name, its loop length or its beats, and then follows the project tempo: a loop in Beats, a
song in Complex. `docs/warp.md` describes the design. Tempo ramps bend time. A sample editor with a loop bar, a start marker and
zoom. Recording from a sound card input with latency compensation, from another track, or the
master (resampling); takes that start and end on the bar; a count-in; a metronome with its own volume and, like
Live's Cue out, its own output pair for the headphones (Settings, Metronome). A take that
records into the arrangement shows at once as a red clip that grows with the playhead and draws
the incoming sound or notes.

**Notes in audio.** The Notes page of an audio clip works like Melodyne's polyphonic mode: the
analysis finds the notes in the file, also the notes of a chord, and shows each one as a blob at its
pitch, as long as it sounds and as thick as it is loud. Drag a note up or down (semitones, Command for
cents), sideways in time, or by its right end to stretch it. Option at the drop copies the notes. A double click or Tune puts a note on
the nearest semitone; Delete silences it. A note that only changes its level keeps every detail of
the recording; a moved note is built again from its partials, with its formants kept. Each edit
renders a new file from the original, and the clip switches to it in one undo step. A box drag,
Shift-click or Command-click marks several notes, the arrow keys move them, and ⌘D copies them. A right
click opens a menu for the marked notes: mute, tune, reset, duplicate; a copy sounds its note once more, and its
Reset puts it back where it was made. The notes found in a file, and the warp of its last warped clip,
are kept beside the file in the project, as Live keeps its `.asd` files. A rendered file that no clip
plays any more leaves the project when it is saved.

**Meditation music.** `loopstudio compose` (and the MCP tool `compose_meditation`) writes a complete piece
for breath practice from a short recipe: two 3/4 bars are one breath (in, out), a bell marks the inhale
(optionally a lower one the exhale), a drone holds the root, and a pad loops two to four chords. A form (arch,
wave, drift or rise) takes the piece from home into a development with a second chord loop, a high layer
and an optional flute, and back home. A Hall reverb and a Tape echo bus make the room, and a master chain ends
in a limiter. A piece is about 10 minutes long and loops seamlessly: `render-variants` renders it three times
and folds the sound after the end into the start. The
seed picks the key, the mode, the chords and the bell, so a new piece needs only a new seed. The skill
`loopstudio-meditation` holds the principles and the steps up to one MP3 per tempo.

**MIDI clips.** A piano roll with an adaptive grid and snap, a velocity lane, control lanes
(sustain, mod wheel, pitch bend, pressure, program) with ramps or steps, a draw mode (B) that draws
notes and automation steps, band marking, arrow keys that move notes on the grid, grooves that
swing a clip without moving its notes, quantize with an amount, humanize. The computer keyboard
plays notes (M). Option and a drag copies notes. As in Live, the order of Command and the drag
counts: Command first, then a drag up or down, changes the velocity; a drag first, then Command,
moves the note off the grid. Control and a drag changes the velocity too. After a box drag, ⌘D copies the whole time of the box, on the grid: mark
about one bar around one note on 1, and each ⌘D adds one bar with one note on 1.

**Built-in devices.** Effects: Utility, Auto Filter, Tone EQ, EQ One to EQ Eight, Delay, Tape Echo, Overdrive,
Reverb, Compressor, Limiter, Multiband Compressor, Live Cut (a port of Livecut with the BBCut
procedures), Granulator and Resonator (five tuned resonators on a root note and four intervals, which
the notes of its own track or, through MIDI From, of any MIDI track can play). Instruments: Acid Bass (a 303-style mono synth with accent and slide),
808 Drums (twelve synthesized pads) and a DX7 (six-operator FM with the 32 algorithms, which reads the
original 32-voice SysEx banks), Drone (a pad and drone synth: up to seven detuned oscillators from sine to
saw, a sub, a fifth, an octave and breath noise, two filters (low-pass 12 or 24 dB, band, high, notch or a vowel filter, in series or side by side), long
envelopes, and slow motion in the filter, the level and
the pitch, plus three free mod oscillators that drive the sound and each other's rate and depth, shown in a
live patch view) and Bell (a singing bowl, a gong, a chime or a soft tine, built from decaying partials). An Audio Effect Rack and a MIDI Rack hold chains behind
eight macro knobs and a chain selector, with key and velocity zones. Compressors take a sidechain
source. Every knob automates, learns MIDI, maps to a macro and shows in the agent tools. Each track header in the arrangement shows the track's level, as in the mixer.

**The Patch device.** A modular device of its own: modules with typed ports, cables and a panel,
compiled in the app to an op list that runs per frame without allocation. A Script module takes a
small realtime text language. Panel inputs become knobs of the device. Hot reload keeps the delay
lines. See `docs/patcher.md` and `docs/scripting.md`.

**Hosted plugins.** Audio Units as effects, instruments and music effects (`aumf`). Parameters get
knobs on the device card, grouped or paged, with the plugin's own value strings. Plugin windows keep
their size. State goes into the project. A plugin's parameters automate from a track lane or from a
clip; the renderer schedules every step as an immediate event, which version 2 plugins built with
JUCE need. Device presets save a built-in's parameters, a plugin's state or a whole rack, and load
onto a device of the same kind without losing its automation.

**Automation.** Several lanes per track in the arrangement, each with a parameter menu grouped by
mixer and device. Clip automation in audio, MIDI and dummy clips, with an own loop length, moved to
the track with one command. Curves have slopes and shapes (hold, ease in, ease out, ease in and
out). The editor adds a point on a click, moves a segment on a drag, marks points with a band and
moves the group. A knob shows the automated value as a red arc beside its setting.

**Routing.** Group tracks, return tracks, sends, per-track output (the master, a bus, an audio
track, a sound card port, sends only), per-track input (a sound card lane, another track,
resampling, no input), monitoring In, Auto and Off. Busses and the master take devices and dummy
clips with automation. Delay compensation lines every path up, including a node's own clips and the
automation of each effect, so the whole mix is late by one latency and nothing inside it.

**Mixer.** Faders, pan, mute, solo (solo overrides mute), arm, stereo meters with peak hold and a
clip light, a gain reduction meter on dynamics.

**MIDI.** Notes in from hardware and Network MIDI, notes out per track with channel and time shift,
MIDI clock in (start, continue, stop, song position, tempo follow) and out, MIDI map mode (⇧⌘M) for
the whole UI with key ranges, min and max, and device on and off as a target. See `docs/midi.md`.

**Meter.** The toolbar shows the time signature at the song start in two fields: type a number, or drag
up and down. The MCP sets it with `tempo_set` (`numerator`, `denominator`). The master track has a Tempo lane:
its points are the tempo changes, a straight segment ramps, a hold jumps. Meter changes sit in the ruler as small
badges beside their bar numbers (ruler menu: Insert Meter Change at Playhead): drag one to another bar, click
it to type the meter, delete it from its menu. The bar lines, the bar numbers, the position and the bar snap
follow the changes. In the Arrangement, Left and Right move the start of the next play one grid step;
while the song plays they move the insert marker and the playhead runs on. Shift with Left or Right marks a
range from there, one grid step a press. The status bar shows the start (bar, beat, sixteenth and time) and, while the song
plays, the playhead. The triangle beside a track name folds the track to a slim row with its name and a small level
meter; the returns and the master start folded. The fold is saved with the project.

**Ableton Link.** Tempo both ways, play on the shared grid, start and stop sync, phase keeping.
Verified with Live on another Mac.

**Export.** The whole arrangement, the loop brace or a time selection (a marked range, or the span of the
selected clips); the master mix or stems
(every track after its fader, the returns, the master, aligned); a tail. Hosted plugins render in
their own offline instances. A bounce reports the loudness after EBU R128: integrated LUFS, loudness
range and true peak. `loopstudio render-variants` (and the MCP tool `render_variants`) renders one
piece at several tempi, one MP3 per tempo (`<name>-<bpm>_bpm.mp3`), each normalized to -16 LUFS
with a true-peak limiter at -1 dBTP, and writes a manifest beside them. MP3 needs the `lame`
encoder (`brew install lame`).

**Agents.** `loopstudio mcp` is a Model Context Protocol server. While the app runs it forwards to
the app's socket, so an agent edits the open project, drives the transport and launches scenes, with
undo and autosave like a click. Without the app it works on project files. An assistant pane in the
sidebar talks to Claude or an OpenAI model with the same tools. An agent also works with Audio Units:
it lists the installed ones (`plugin_catalog`), adds one (`device_add` with `plugin`), reads its
parameters (`plugin_params`), sets them (`param_set`) and loads a factory preset (`plugin_preset`).
In the app the playing plugin takes each value; without the app the server loads its own instance, as
a bounce does. See `docs/mcp.md` and `docs/assistant.md`. The server also serves skills for agents
(`list_skills`, `get_skill`) from `skills/`, compiled into the binary.

## Keys

Every key has one place, `AppAction` in `Sources/LoopStudioApp/Shortcuts.swift`. The menu bar, the
right-click menus and the shortcut sheet (⌘/) read it. The most used:

| Key | Action |
|---|---|
| Space, ⇧Space | Play, pause (arrangement) |
| ⌘. , ⇧⌘. | Stop and rewind, stop all clips |
| R, K | Arm the selected track, metronome |
| ⌘1, ⌘2, Tab | Session, Arrangement, switch |
| ⌘T, ⇧⌘T, ⌥⌘T | Audio track, MIDI track, return track |
| ⌘G, ⇧⌘G | Group, ungroup (tracks or devices) |
| ⌘E, ⌘D, ⌘L | Split at the playhead, duplicate, loop the selection |
| ⇧⌘C | Capture the Session into the Arrangement |
| B, M, A | Draw mode, keyboard MIDI, automation lanes |
| ⌘4, ⌘←/→ | Snap notes, move a note on the other grid |
| ⇧⌘M | MIDI map mode |
| ⇧⌘R | Export audio |
| ⌥⌘D | Detail panel |

## Project files

A project is a package folder `Name.loopstudio`: `project.json`, one JSON file per track in
`tracks/`, `audio/` with files named by their SHA-256, `cache/` that is safe to delete, and
`journal.jsonl` with every command since the last save. JSON is written with sorted keys, so git
diffs stay small. A save is atomic as a whole, and a crash is recovered from the journal on the
next open. `relative.loopstudio` in this repository is the sample project the control tests use.

The Projects tab lists the projects in the Documents folder. Under Places, Add Folder adds any folder (a
cloud folder too): it shows as a group that opens and closes, with a subgroup for each subfolder that holds
projects. A subfolder with just one project (one folder per piece, its renders beside it) shows as that
project. File > Rename Project… (or Rename… in a project's right-click menu) renames the package, and a
folder of the same name around it.
A project is a document package: Finder shows it as one file with the app icon, and a double-click (or a
drop on the Dock icon) opens it in the one LoopStudio window.

## Repository layout

| Path | Contains |
|---|---|
| `Sources/LoopStudioCore` | Time types, tempo map, project model, commands, undo, automation, racks, the patch compiler. No audio frameworks. |
| `Sources/LoopStudioProject` | The package format, migrations, the journal, the asset store. |
| `Sources/LoopStudioEngine` | The renderer, the plan compiler, delay compensation, built-in DSP, plugin hosting, transport, device I/O, MIDI, Link, offline render. |
| `Sources/LoopStudioControl` | The tool registry, receipts, named tools, the MCP server, the assistant engine. |
| `Sources/LoopStudioApp` | The SwiftUI app. |
| `Sources/loopstudio` | The command line tool: `mcp`, render, checks. |
| `Sources/LinkBridge` | Ableton Link as a C++ target (git submodule). |
| `Sources/RubberBandBridge` | Rubber Band Library as a C++ target (git submodule), for the Complex warp modes. |
| `Tests/` | One test target per library. The engine tests include a malloc-hook soak test: zero allocations on the audio thread. |
| `skills/` | The skills for agents, one `SKILL.md` per folder. The MCP server serves them; `Plugins/EmbedSkills` compiles them into the binary. |
| `docs/` | `architecture.md` is the map of the code and the rules for the realtime path. `warp.md`, `midi.md`, `patcher.md`, `scripting.md`, `mcp.md`, `assistant.md` and `lemus-handover.md` cover one area each. `edge-cases-and-ideas.md` holds the rules for the edge cases. |
| `scripts/` | `run-app.sh`, `install-app.sh`, `pack-release.sh` (a disk image with the app and the installed plugins), `make-icon.swift`. |
| `Resources/` | The app icon. |

`Package.swift` compiles Core and Engine with `-O` in debug builds too: unoptimized Swift allocates
in generic loops on the audio thread.

## Plugins that live elsewhere

LoopStudio hosts Audio Units and runs without any of them. These are the ones the author uses:

| Plugin | Source | Note |
|---|---|---|
| Lemus machines: ro-mono-303, ro-drums-808, ro-drums-909, ro-mono-101, ac-digital-vc (Virus C), al-fx-quadgt | https://github.com/lemus-dev/lemus (AGPL v3) | Emulations at circuit and firmware level. They need ROM dumps that you supply yourself; neither Lemus nor LoopStudio ships one. |
| Gaze | private | A shoegaze room: guitars, amps, pedals, tapes, drums. Not released. |
| Remote MIDI | https://git.marcushorndt.de/marcushorndt/remote-midi | MIDI over the network. |

`scripts/pack-release.sh` builds a disk image with the app, these plugins as installed on the
build Mac, an installer that removes the download mark, and the licences. `--no-gaze` and
`--no-lemus` leave a plugin out.

## Rules of the realtime path

The audio callback never allocates, never locks and never waits. It tries the control lock at its
start and its end, and renders with the state of the last block when a control thread holds it.
Plugins and files that fail are reported, never fatal. A project file never loses data: every edit
is journaled until the save that holds it. `docs/architecture.md` section 7 has the full list.

## Contributing

Issues and pull requests are welcome. Keep the realtime rules, add a test for a change in Core or
Engine, and run `swift test` before a pull request. Commits made with an AI agent carry an
`Assisted-by:` trailer that names the agent and model.

## Licence

GNU GPL v3, see `LICENSE`. The licence follows from Ableton Link, Rubber Band and Live Cut, which are GPL.
`THIRD-PARTY.md` lists what the app links and which plugins live in their own repositories.
