# Using loopstudio from an agent (MCP)

`loopstudio mcp` is a Model Context Protocol server. It speaks JSON-RPC 2.0 over stdin and stdout, one message per line. Logs go to stderr. Nothing else is written to stdout.

## Two modes: the running app, or project files

- **The app is running:** `loopstudio mcp` finds the app's socket and forwards every message to it. The agent then edits the project that is open on screen. Each change shows and sounds at once, lands in the app's undo history, and autosaves like a click. The app adds the tools `app_status`, `transport` and `launch`. `project_open` and `project_new` switch the app to another project.
- **No app:** `loopstudio mcp` works on project files on its own, with the same tools (minus the three app tools). Open such a project in the app afterwards.

`--files` forces the file mode even when the app runs. `--live` insists on the app and fails when it is not running. The socket is `~/Library/Application Support/LoopStudio/mcp.sock` (override with `LOOPSTUDIO_SOCKET`); it is owned by the user with mode 600. The app's status line reports when the socket could not be opened.

## Set up

Build once:

```
swift build -c release
```

Add the server to Claude Code:

```
claude mcp add loopstudio -- /path/to/loopstudio/.build/release/loopstudio mcp
```

Or in a client config file (Claude Desktop and others):

```json
{
  "mcpServers": {
    "loopstudio": {
      "command": "/path/to/loopstudio/.build/release/loopstudio",
      "args": ["mcp"]
    }
  }
}
```

To open a project at start, add `"--project", "/path/to/MyProject.loopstudio"` to the arguments.

## Tools

| Tool | Reads or changes | What it does |
|---|---|---|
| `list_skills` | reads | The skills for agents: name, description, last update. No project needed. |
| `get_skill` | reads | The full `SKILL.md` text of one skill. |
| `project_new` | creates | New project folder (`.loopstudio`). Never overwrites. |
| `project_open` | reads | Open a project. Restores unsaved changes from the crash journal. |
| `project_save` | writes | Write the project files, empty the journal. |
| `project_info` | reads | Summary: tempo, tracks, ports, revision, unsaved state, problems. |
| `track_list`, `track_get` | reads | Tracks, or all data of one track. |
| `command_apply` | changes | Apply one edit command (JSON). Any command; one undo step; `batch` for several. |
| `command_examples` | reads | A valid example for every command. |
| `undo`, `redo` | changes | Step through the history. |
| `audio_devices` | reads | Sound cards, channel names, rates, buffer sizes, latency. |
| `midi_endpoints` | reads | MIDI inputs and outputs with unique IDs. |
| `io_resolve` | reads | Preview how ports map to the connected sound cards. |
| `follow_simulate` | reads | Run the follow-action dice many times and count outcomes. |
| `tempo_convert` | reads | Ticks, seconds and frames, using the tempo map. |
| `app_status` | reads | App only: transport, position, tempo, open project, selection, session clips that play, Link peers, status line. |
| `transport` | changes | App only: `play`, `stop`, `pause`, `continue`, `seek` (with `tick`). |
| `launch` | changes | App only: start a slot (`track` + `slot`), a `scene`, or stop clips (`stopTrack`, `stopAll`). |
| `ui_state` | reads | App only: the screen in its own words: view, selected track with its devices (knobs, values; a playing Audio Unit with its values now), slots, the marked device, selected clips, the open panel. `laneResets` appears when the arrangement lanes missed a click and were built again. |
| `patch_read` | reads | The text of a Patch device (the programmable built-in device, `docs/scripting.md`), its knobs and op count, or its compile error. |
| `patch_check` | reads | Compiles a patch text without placing it: the knobs, or the error with its line. The tool description holds the language in short. |
| `patch_write` | changes | Compiles a text (or a graph document) and, when it is good, puts it on a Patch device and names the device after it. The sound keeps playing; delay lines carry over. |
| `patch_modules` | reads | The module kinds of the modular patch (`docs/patcher.md`): ports with types, ranges and units, settings. |
| `patch_edit` | changes | Steps on the graph of a Patch device, in order (add, remove, move, connect, disconnect, set, setting, source, label, expose, rename, group, ungroup; `"in":"sub1"` runs a step inside a Sub), compiled and put on the device as one undo step. A text becomes a graph with one Script module first. |
| `track_add`, `track_rename`, `track_set`, `track_remove` | changes | Named track edits. A track is an id, a name, `master` or its position from 1. |
| `device_add`, `device_remove`, `device_move`, `device_bypass`, `param_set` | changes | Named device edits. A device is an id, a name or its position; a parameter its key or name. `device_add` takes a built-in `device` or an Audio Unit `plugin` (identifier or name); an instrument takes the place of the track's instrument. |
| `plugin_catalog` | reads | The installed Audio Units a track can host: name, manufacturer, identifier (`type/subtype/manufacturer`), kind (instrument, effect, music effect). `filter`, `kind`. |
| `plugin_params` | reads | The parameters of an Audio Unit on a track: key (`au.<address>`), name, group, range, unit, choices, default, value now and the plugin's text. `filter`, `offset`, `limit` (default 64). |
| `plugin_preset` | changes | Lists the factory presets of an Audio Unit, or loads one by number or name. |
| `clip_create`, `clip_set`, `clip_remove`, `notes_set` | changes | Named clip edits. A clip is an id, a name or `<track>/slot N`. |
| `audio_notes` | reads | The notes in an audio clip's file (also the notes of a chord): key, name, pitch with cents, start and end in seconds, peak level, and the note's change. |
| `audio_notes_edit` | changes | Changes notes by key (pitch, shift, stretch, gainDb, muted), `tune` to the nearest semitone, `reset`. Renders a new file from the original and switches the clip in one undo step. |
| `compose_meditation` | changes | Writes a new project with a breath-paced meditation piece from a recipe (seed, tempi, beats per breath, key, mode, chord loop, bell sign and its level, `motion` for the Drone mod oscillators); a `path` that is a folder of pieces gives `<folder>/<name>/<name>.loopstudio`; saves the full recipe as `meditation.json` in the project, and opens it. |
| `send_set`, `tempo_set`, `loop_set` | changes | Sends, the tempo and the meter at the start, the loop region. |
| `render_bounce` | writes | The master mix to a 24-bit WAV file. Returns length, peak, RMS, an RMS curve per second, the loudness after EBU R128 (`lufs` integrated, `lra` loudness range, `truePeakDb`) and warnings. |
| `render_variants` | writes | The project at several tempi (default: `tempi` from `meditation.json` in the project folder, else 40, 45, 50, 55): one MP3 per tempo, `<name>-<bpm>_bpm.mp3` (default folder: `renders` beside the project), normalized to `targetLUFS` (-16) with a true-peak limiter at `ceilingDb` (-1 dBTP), and `<name>.manifest.json`. Works on a copy; the open project does not change. MP3 needs `lame`; `mp3: false` writes WAV only. `loop` (default: the `loop` of `meditation.json`) writes files that loop seamlessly: three cycles render, the middle one is kept, and the sound after its end crosses into its start over `tailSeconds` (default 12). |

Every named tool and patch tool returns a **receipt**: the command, the revision before and after, and the touched values read back from the project after the change ("Drums › Delay › Feedback: 0.40 to 0.55"). The receipt is the proof; the arguments are not. `command_apply` returns only `applied` and the new `revision`, so read the result back with `track_get` or `project_info`. A name that matches several things is an error that lists them, so ask instead of guessing.

**Audio Units.** In the app, `plugin_params`, `param_set` and `plugin_preset` work on the plugin that plays, as its knob and its window do: the value is in the plugin's state at once, the app saves the state with the project, and there is no undo step. A `setDeviceParam` with an `au.` key through `command_apply` goes the same way. Without the app, the server loads its own instance of the plugin, as an offline render does (out of process, the saved state, then the device's `au.` values), and checks every value against the plugin's real parameter tree. `param_set` then stores the value in the device (`au.<address>`, one undo step), and every later load of the plugin (a bounce, the app) sets it after the saved state. When the app captures the plugin states (save, export, `render_bounce`), it removes those stored values, because the state now carries them. `plugin_preset` without the app writes the new state into the project as one undo step. `render_bounce` in the app captures the states of the playing plugins first, so a bounce sounds as they do now. `ui_state` shows the values of a playing plugin.

`command_apply` takes every edit the app can do: tracks and routing (`setOutput` to a bus or into an audio track, `setSends`, `setInputTrack`, `setNoInput`, `setMonitor`, `setSendsOnly`), clips and session slots, follow actions, devices and their parameters, MIDI notes, automation on tracks and in dummy clips, warping (`setAssetTempo`, `setClipWarp`), tempo, loop and launches. `command_examples` shows a valid JSON for each.

Resources: `loopstudio://help/ui` (the words of the screen) and `loopstudio://help/patch` (the patch language on one page) always; `loopstudio://project/summary` and `loopstudio://project/full` when a project is open.

## Skills

The server serves skills for agents from `skills/<name>/SKILL.md`: `loopstudio-mcp` (the base: modes, order, names, traps), `loopstudio-make-music` (from an empty project to a checked bounce), `loopstudio-meditation` (breath-paced meditation music: the principles, the recipe, the render of every tempo) and `loopstudio-patch-device` (the programmable device). The build compiles them into the binary, so the installed app and the `loopstudio` tool serve them with nothing beside them. In live mode the app answers, so the skills match the app's build. The server instructions tell an agent to call `list_skills` first and to load the matching skill with `get_skill` before a task.

## Example

```
project_new   {"path": "/Users/me/Music/Demo.loopstudio"}
command_examples
command_apply {"command": {"insertTrack": {"index": 0, "track": { ... }}}}
command_apply {"command": {"setSlot": {"track": "<id>", "index": 0, "slot": { ... follow actions ... }}}}
follow_simulate {"track": "<id>", "slot": 0, "launches": 2000}
project_save
```

## Rules the server keeps

- A rejected command changes nothing and returns `isError: true` with the reason.
- Only absolute paths ending in `.loopstudio` are accepted.
- Positions are in ticks: 960 per quarter note, 3840 per 4/4 bar.
- The server handles one request at a time.

## Tempo variants and the manifest

`render_variants` (and `loopstudio render-variants <project> [--out <folder>]`) renders the piece once per
tempo. Every version has the same beats: only the tempo map changes, so MIDI and synths follow it and no
audio is stretched. The render ends at the last note-off; `tailSeconds` adds the same seconds to every
version. Each version gets one static gain to `targetLUFS`, then an offline look-ahead limiter (5 ms,
soft knee, slow release) keeps the true peak at or under `ceilingDb`. `normalize: false` keeps the
rendered level. lame encodes VBR with `-V mp3Quality` (default 1, about 200 kbps) and an ID3v2 tag
(title, artist, comment); the sample rate stays the project's rate.

`<name>.manifest.json` holds: `schemaVersion` (1), `name`, `created` (ISO 8601), `projectName`,
`sampleRate`, `beats`, `tempi`, `recipe` (the object from `meditation.json`, when it exists), `mastering`
(`normalize`, `targetLUFS`, `ceilingDb`, `tailSeconds`, `format`, `mp3Quality`, `encoder`), `warnings`, and
`files`: per tempo `file`, `format`, `bpm`, `seconds`, `frames`, `lufs`, `lra`, `truePeakDb` (measured on the
written file as it decodes), `gainDb`, `limiterMaxReductionDb`, `renderedLufs`, `renderedTruePeakDb`,
`bytes`, `sha256`, and `wav` (`file`, `bytes`, `sha256`) when `wav: true` keeps a WAV beside the MP3.
