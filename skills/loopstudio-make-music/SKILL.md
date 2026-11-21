---
name: loopstudio-make-music
description: Build a piece of music in loopstudio through the MCP, from an empty project to a checked bounce. Tracks, built-in instruments, plugin instruments and effects (Audio Units) with their parameters and presets, MIDI notes, samples, session clips with follow actions, effects and sends, the mix, a render_bounce check of peak, loudness, clipping and silence, and the export of tempo variants as MP3 files (render_variants). Use it when the person asks you to make, sketch or arrange a track, beat or loop.
metadata:
  updated: "2026-11-21"
---

# Make music in loopstudio

Read the skill `loopstudio-mcp` first. It explains the modes, the names and the counting rules.
This skill gives the order of the steps. Read the result of each step before the next step.

## 1. Set up the project

1. Call `project_new` with an absolute path that ends in `.loopstudio`. Give `sampleRate` only when the
   person asks for one (default 48000).
2. Set the tempo with `tempo_set` (20 to 999 BPM). The same tool sets the meter at the start: `numerator`
   (beats per bar) and `denominator` (4 for quarter notes, 8 for eighths). With `command_apply`,
   `setTimeSignatures` sets all meter changes; the first one sits at tick 0. Put each change on a bar line
   of the meter before it (a change inside a bar cuts that bar short). Tempo changes over time: `setAutomation` on the master
   track with the parameter `tempo` (20 to 300 BPM; a `hold` point jumps, any other curve ramps to the next
   point). It writes the tempo map, as `setTempoPoints` does.
3. Call `effect_catalog` once. Keep its device ids, parameter keys, the `pads` of `drum808` and the
   `grooves`. Do not guess an id or a key.

## 2. A MIDI part (bass, drums, keys)

1. Add a MIDI track: `track_add` with `kind` `midi` and a name.
2. Add an instrument: `device_add` with a built-in instrument id from `effect_catalog`, for example
   `acid` (a 303-style mono bass) or `drum808`. The instrument goes to the front of the chain.
3. Make a clip: `clip_create` with `kind` `midi`, `length` in ticks (4 bars = 15360) and `loop`.
   Without `slot` the clip goes into the arrangement at `start`. With `slot` (from 1) it goes into
   that session slot. A MIDI clip loops by default. In the arrangement its loop length starts as the
   clip length.
4. Write the notes: `notes_set` with the clip (its id, its name or `"Bass/slot 1"`). `tick` and
   `length` count from the clip start. Pitch 60 is C3.
5. Check the notes. The receipt gives only the number of notes in the clip. The project changes notes
   of one pitch that overlap: a note that runs into the next one ends there, and of two notes at the same
   tick only the later one in the list stays. To see the stored pitches, ticks and lengths, call
   `track_get` with the track id and read the clip.

Instrument facts that change the notes you write:

- `acid`: a note at velocity 100 or more is accented. Notes that overlap slide into each other.
  For a plain line, make each note end before the next one starts.
- `drum808`: each pad plays on the MIDI notes that `effect_catalog` lists under `pads`. Use those
  notes, not General MIDI numbers from memory.
- A groove swings a clip without moving its notes: `command_apply` with `setClipGroove`. Copy the
  example from `command_examples`.

`notes_set` adds notes by default. Give `replace: true` to write the whole clip again. A replace with an
empty list on a clip with notes is refused; remove the clip with `clip_remove` instead.

Loops in the arrangement, as in Live:

- A looped MIDI clip plays the notes in `[0, loopLength)` again and again over its whole length. To
  repeat one bar for 8 bars, write one bar of notes, then call `clip_set` with `length` 30720. The loop
  length stays one bar.
- `clip_set` takes `loopLength` (one cycle, in ticks) and `loopOffset` (where in the cycle the clip
  starts). With `command_apply` the same is `setMIDILoop`. A note at or after the loop length is kept
  but does not play.
- `loop` false plays the notes once from the clip start; start and length stay.

Clips on one arrangement track never overlap. `clip_create`, `clip_set` with `start` or `length`, and
`sample_drop` without `slot` place the clip, and the placed clip wins: the part of another clip that it
covers is cut away. A clip covered at its end gets shorter, one covered at its start starts later and
its notes keep their time, one covered in the middle splits in two, and one covered fully goes. With
`command_apply`, `placeClip` does the same; `insertClip`, `moveClip` and `setClipRange` do not cut, so
use them only on free space.

### A plugin instrument (an Audio Unit)

Use an installed plugin when the person asks for one, for example a synth they own.

1. Call `plugin_catalog` with `kind` `instrument` and a `filter` (a part of the name or the maker).
   Keep the `identifier`. Do not guess it.
2. Call `device_add` with the track and `plugin` (the identifier). The plugin takes the place of the
   track's instrument. Keep the device id from the result.
3. Call `plugin_params` with the device and a `filter` such as `cutoff` or `attack`. Each parameter has
   a `key`, a range, a `default` and its `value` now. Page with `offset` while `nextOffset` is there.
4. Set a value with `param_set`: the key (or the name) and a number inside the range. Report `value` and
   `shown` from the result: they are read back from the plugin.
5. For a sound from the plugin's own list, call `plugin_preset` without `preset` to see the factory
   presets, then with the number or the name. Load the preset first and set single values after it,
   because a preset replaces them. Many plugins have no factory presets.
6. Another way to choose a sound: a MIDI program change at the start of the clip, if the plugin takes
   one. Use `command_apply` with `setMIDIControls`: `status` 192 (program change, channel 1), `data1`
   the program number from 0, `data2` 0, `tick` 0. Copy the example from `command_examples`.

Effect plugins work the same way: `plugin_catalog` with `kind` `effect`, then `device_add` with
`plugin` and an `index`. Render a short bounce to check that the plugin sounds, and report every warning.

## 3. An audio part (a sample or a loop)

1. Add an audio track: `track_add` with `kind` `audio`.
2. Import the file: `asset_import` with an absolute path (wav, aiff, caf, mp3, m4a, flac). The file is
   copied into the project. The result gives the asset id, `wouldLoop` and `sourceTempo`.
3. Get the track id with `track_list`. `sample_drop` takes ids only.
4. Place it: `sample_drop` with `track` and `asset`. Give `startTick` for the arrangement, or `slot`
   (from 0) for a session slot. Without `lengthTicks` the clip is as long as the sample at the song tempo.
   Short samples loop and long ones play once; `loop` overrides that.
5. A file with a tempo in its name or a clear loop length follows the song tempo. The warp mode and the
   clip length are fixed when you drop the sample. So check `sourceTempo` before `sample_drop`. When it
   is null or wrong, set it first with `setAssetTempo` through `command_apply` (20 to 400 BPM).
   For a clip that is already placed, also send `setClipWarp` and set the length with `clip_set`.

## 4. Session clips and follow actions

- A session clip only plays when something launches it. In live mode, `launch` starts a slot
  (`track` id + `slot` from 0) or a whole `scene` row.
- Follow actions choose what plays next. Set them with `command_apply` and `setSlot`; copy the example
  "setSlot (dummy clip with follow actions)" from `command_examples`.
- Check the odds with `follow_simulate` (`track` id, `slot` from 0, `launches` 1000) before you tell
  the person how often a clip plays.
- A bounce plays the arrangement. Session clips sound in a bounce only through saved launches:
  `command_apply` with `setLaunches` (a track id, a slot from 0, a tick). `setLaunches` replaces the
  whole list, so send every launch in one call. A launch without a slot stops the track.

## 5. Effects, sends and the mix

1. Add an effect: `device_add` with an id from `effect_catalog`, such as `reverb` or `delay`.
   Set its knobs with `param_set` (a key or a name, a value inside the range).
2. For a shared reverb: `track_add` with `kind` `return`, put the reverb on it, and set the level per
   track with `send_set` (`db`; -96 or lower removes the send).
3. Balance with `track_set`: `volumeDb` (-96 to 12), `pan` (-1 to 1), `mute`, `solo`.
4. Keep the master below 0 dB. Turn tracks down before you add a limiter.

## 6. Check the result without listening

1. Call `render_bounce` with an absolute `path` that ends in `.wav`. Give `overwrite: true` to replace an
   older file; without it the tool refuses. Give `tailSeconds` (0 to 600) for a reverb tail.
2. Read the result:
   - `clipping` must be false. `peakDb` above -1 is too hot: turn tracks down and render again.
   - `lufs` is the integrated loudness after EBU R128, `lra` the loudness range in LU, and `truePeakDb`
     the peak between the samples (dBTP). Streaming and app audio sits near -16 LUFS. You do not have to
     reach it in the mix: `render_variants` normalizes at export. Keep `truePeakDb` under -1.
   - `rmsDbPerSecond` has one value per second. A value of -200 is digital silence, and a value
     below -90 is close to it. Silence where the person
     expects sound means a muted track, an empty clip, a session clip without a launch, or a track sent
     straight to a hardware port (those are not in the master mix).
   - `warnings` lists plugins that did not load, assets that failed, and warps that were not ready.
     Report every warning.
3. "nothing to render" means that the range is empty: no clip plays on an audible track. With an
   `endTick` or a tail, an empty range renders silence instead, so read `rmsDbPerSecond`.

A bounce of a long song takes time, and the server answers nothing else meanwhile. Render a few bars
with `startTick` and `endTick` while you work. Render the whole song once at the end.

## 7. Export tempo variants

Use this when the person needs one file per tempo, for example a meditation piece for an app that
plays it at 40, 45, 50 or 55 BPM.

1. Write the piece with MIDI and built-in instruments. Every version has the same beats: only the tempo
   changes. An audio clip follows the tempo only with warp on.
2. Call `render_variants`. Optional: `folder` (absolute; default: `renders` beside the project), `tempi` (default: the `tempi` array of
   `meditation.json` in the project folder, else 40, 45, 50, 55), `name` (default: the project name, made
   lowercase with underscores), `tailSeconds` for the reverb after the last note, `targetLUFS` (default
   -16), `ceilingDb` (default -1 dBTP), `mp3Quality` (lame -V, default 1), `wav: true` to keep a WAV
   beside each MP3, `overwrite: true` to replace files. `normalize: false` keeps the rendered level.
3. The tool works on a copy. The open project keeps its tempo.
4. Read the result: one entry per file with `bpm`, `seconds`, `lufs`, `lra`, `truePeakDb`, `gainDb` and
   `limiterMaxReductionDb`, measured on the written file. `lufs` must be near the target and
   `truePeakDb` at or under the ceiling. A large `limiterMaxReductionDb` (more than 3 dB) means sharp
   peaks: soften the attacks or turn the loudest part down, and export again. Report every warning.
5. The folder also holds `<name>.manifest.json` with the same data, the recipe from `meditation.json`
   and a checksum per file. The files are named `<name>-<bpm>_bpm.mp3`.
6. MP3 needs the lame encoder. When the tool says "brew install lame", tell the person. `mp3: false`
   writes WAV files only.

The CLI does the same: `loopstudio render-variants <project.loopstudio> [--out <folder>]`.

## 8. Finish

- File mode: call `project_save`. Then tell the person to open the project in the app.
- Live mode: the app autosaves. Call `transport` with `play` only when the person wants to hear it.
- Report what you built from the receipts and the bounce values, not from your plan.
