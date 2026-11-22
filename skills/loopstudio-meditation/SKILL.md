---
name: loopstudio-meditation
description: Make meditation music for breath practice in loopstudio, one piece or a series, each delivered as one MP3 per tempo. The principles of breath-paced music (the breath is the clock, one sign per breath, two to four chords, development only in the sound), the recipe, compose_meditation, the check in the app, and render_variants with loudness normalization, MP3 files and a manifest. Use it when the person asks for meditation, yoga, breathing, relaxation or ambient music, or for a new piece in an existing series.
metadata:
  updated: "2026-11-22"
---

# Meditation music for breath practice

Read the skill `loopstudio-mcp` first. It explains the modes and the names. This skill has two parts: the
principles, which hold for every piece, and the blueprint, which makes one piece from a recipe.

## Part 1: the principles

A breath practice piece has one job: it keeps the listener's attention on the breath. Everything in the
piece either helps that job or stays out of the way. Each principle below follows from that job.

1. **The breath is the clock.** One breath cycle is two bars: one bar in, one bar out. The yogasphere app
   counts a 3/4 bar per half breath: 6 beats (3 in, 3 out) at 40, 45, 50 or 55 BPM, so one breath is 9 s at
   40 BPM and 6.5 s at 55 BPM. The composer writes the meter as 3/4.
   Nothing in the piece changes faster than a half breath. There are no rhythms, no drums, no arpeggios.
2. **One sign marks the breath.** A soft bell (a bowl, a gong, a chime or a soft tine) sounds on the first
   beat of the inhale, every breath or every second breath. It has the same pitch and nearly the same
   strength each time. With `exhale`, a second, lower and softer note (a fourth under the first) marks the
   exhale on the first beat of the second bar. The listener can predict it, so it guides and does not surprise.
3. **The harmony stays.** A drone holds the root for the whole piece. Over it, a loop of two chords (four at
   most) repeats. A chord changes only at the start of a breath and holds for several breaths. Chords share
   tones and move little. There is no dominant chord and no leading tone, so nothing pulls toward an end.
   In the development a second calm loop of the same key takes over, a little higher, and then home returns.
4. **The piece leaves home and comes back.** A form moves it from a home state into a development and back:
   the pad grows and opens, the high layer (and the flute) join, the drone brightens a little, then all of it
   settles again. Each piece of a series has its own form, chord length and development, so two pieces do not
   follow the same pattern. The drone moves slowly inside itself. The Drone's mod oscillators give each layer its own slow motion of
   colour, width and level, never of pitch. Each change takes many breaths. There is no melody that asks to be
   followed and no sudden event.
5. **Space before detail.** A low drone, a pad in the middle, the sign above, and a long, dark reverb around
   all of them. Little energy in the bright band (2 to 5 kHz) where the ear looks for warnings.
6. **Steady loudness, and a seamless loop.** A piece is about 10 minutes long and the app loops it. So a
   looping piece has no fades: it ends in the state it starts in, and the render folds the sound after the end
   into the start. The loudness range stays small (2 to 6 LU). The mix leaves headroom (peaks between -7 and -4 dBFS); the limiter at
   the end of the master and the export step set the final loudness (-16 LUFS, true peak at most -1 dBTP).
7. **The same piece in every tempo.** The piece is written in beats. Each tempo plays the same notes and the
   same number of breaths; only the length in minutes changes. A sound that depends on seconds (a release, a
   reverb tail, the bell's ring) is set for the slowest tempo.
8. **A series has a family sound.** Pieces of one series share the instruments and the mix. They differ in
   key, mode, chord loop and sign. The seed decides these, so a new piece needs only a new seed.

## Part 2: the blueprint

### 1. Write the recipe

A recipe is a small JSON object. Only `name` and `seed` matter; every other field has a default or comes
from the seed:

| Field | Default | Meaning |
|---|---|---|
| name | meditation-<seed> | The piece and its file names. |
| seed | today as yyyymmdd | Picks the key, the mode, the chord loop, the ninth and the sign. |
| tempi | [40, 45, 50, 55] | The delivery tempi. Add slower ones here when the app gets them. |
| beatsPerBreath | 6 | 3 in, 3 out. |
| breaths | 72 | 10.8 minutes at 40 BPM, 7.9 minutes at 55 BPM. The app loops the piece. |
| loop | true | No fades; the piece ends as it starts, and `render_variants` writes files that loop seamlessly. False: a fade-in and a fade-out, for a piece that plays once. |
| form | from the seed | The development: `arch` (one rise), `wave` (two swells), `drift` (thins out to drone and sign, then blooms), `rise` (a long climb, a quicker return). For a series, give each piece another form. |
| development | from the seed | The second chord loop of the development, as scale degrees. It starts on another chord than home. |
| key, mode | from the seed | A note name; ionian, dorian, lydian, mixolydian or aeolian. |
| progression, chords | from the seed, 2 chords | Scale degrees 1 to 7, two to four chords. |
| breathsPerChord | from the seed (3, 4 or 6) | How long each chord holds. |
| sign, signEvery | from the seed, 1 | bowl, gong, chime or tine; every 1 or 2 breaths. |
| motion | 0.6 | How much the mod oscillators move the Drone, Pad and Air: 0 none, 1 the most. The notes stay the same. |
| exhale | false | A second sign on the exhale, a fourth lower and softer. False: one sign per breath, on the inhale. |
| space | 0.7 | How big the room is, 0 to 1. 0: only the Space reverb. More: the layers also send to Hall (a long, dark reverb) and to Tape (a tape echo on a dotted half note, with its own reverb). |
| flute | 0 | Breaths between flute phrases, 4 to 64; 0 leaves the flute out. A phrase is two or three long notes from the chord, high, starting on the exhale. A flute preset of a plugin synth can play the same notes (section 3b). |
| piano | 0 | Breaths between piano phrases, 2 to 64; 0 leaves the piano out. A phrase is a slow broken chord of the chord of the moment, from the inhale, high and soft, with much Hall and Tape: two notes where the form is low, up to five where it is high. The built-in part plays a tine bell; a sampled piano plugin (for example Spitfire LABS or Decent Sampler with a piano library) on the Piano track plays the same notes (section 3b). |
| signLevel | 0 | The sign louder (+) or softer (-) in dB, -24 to 12. The default sits about 7 to 8 LU under the mix: clear, not in front. The bright signs start lower (chime 6 dB, tine 4 dB under the bowl and the gong), because they sound louder at the same level. |
| introBreaths, outroBreaths | 4, 6 | The fades, only when `loop` is false. |
| airBlock | 16 | 0 leaves the high layer out; any other value lets the form place it. |

Give a field only when the person asks for it ("in D", "with a gong every second breath", "three chords").
For a series, keep the fields and change only the seed.

### 2. Compose

Keep one folder per piece. Call `compose_meditation` with an absolute `path` to the folder that holds the
pieces (for example the person's music folder) and the recipe fields. The tool writes
`<folder>/<name>/<name>.loopstudio`; the renders go beside it later, into `<folder>/<name>/renders`. A
`path` that ends in `.loopstudio` writes exactly there. The tool
writes the project and `meditation.json` (the full recipe with every choice) and opens the project. In live
mode the app shows it. The answer names the key, the mode, the chords, the sign and the minutes per tempo.
Tell the person these facts. From a terminal, `loopstudio compose <folder> --seed N` does the same.
In the app, the person adds the folder of pieces once under Projects > Places > Add Folder. The
pieces then show there as a group that opens and closes.

The project has these tracks:

- **Drone**: the Drone instrument on the root (octave 2 and 3, or 2 and the fifth above 3), the whole piece.
  Its cutoff follows the form a little.
- **Pad**: the Drone instrument with a wider, brighter setting; the home loop, the development loop, home
  again. Its volume and cutoff lanes follow the form.
- **Air**: two soft, high tones of each chord where the form is strong. The seed picks the two tones.
- **Flute** (with `flute`): phrases only where the form is strong.
- **Piano** (with `piano`): broken chords through the whole piece, thinner where the form is low.
- **Breath**: the Bell instrument; the sign.
- **Space**: a return track with a long reverb. Every track sends to it.

The Drone instrument has two filters. Filter 1 is a low-pass (12 or 24 dB), band-pass, high-pass, notch or
vowel filter (three formants that glide from u to i as the cutoff rises). Filter 2 has the same types, sits
an interval in semitones above or below filter 1, and runs after it (Serial) or beside it (Parallel);
Balance mixes the two. The composer gives the Drone a 24 dB low-pass with a soft vowel beside it, the Pad
a low-pass with a band beside it, and the Air a vowel filter.

Drone, Pad and Air each get a patch of the three mod oscillators (Mod 1 to Mod 3 on the Drone card). Each
oscillator has a slow rate (about one cycle per 5 to 100 seconds), a shape (Sine, Triangle, Drift for a
smooth random glide, Step for soft random jumps) and two routes. A route has a destination and an amount
from -1 to 1. A destination is a sound target (Cutoff, Level, Pitch, Detune, Shape, Pan, Sub, Fifth, Octave,
Breath, Resonance, Cutoff 2, Balance) or another oscillator's rate or depth (M1 Rate to M3 Depth): one oscillator speeds up or
deepens another, as in a modular patch. Spread sets how far apart the voices of a chord move. The composer
never routes to Pitch, because the harmony must stay still. `effect_catalog` lists the keys (`m1Rate`,
`m1Shape`, `m1DestA`, `m1AmtA`, `m1DestB`, `m1AmtB`, the same for m2 and m3, and `modVoices`) and the
choices; Dest and Shape take the index of a choice.
- **Master**: a low cut at 32 Hz, a small cut at 3.2 kHz, and a limiter (ceiling -1 dB) last.

### 3. Check

Do not judge only by ear in a hurry. Check the facts first:

1. `track_list` and `track_get`: five tracks, each instrument first on its MIDI track.
2. `render_bounce` over a part (for example `startTick` 0 to `endTick` of 20 breaths, a breath is
   beatsPerBreath × 960 ticks) with `tailSeconds` 10: no clipping, no warnings, a loudness range under 5 LU,
   a steady loudness curve after the intro.
3. Then the person listens in the app. Ask for one change at a time: the sign louder or softer
   (compose again with `signLevel`, or `param_set` on the Breath track's bell `volume`), a darker pad (`cutoff`), less high
   layer (the Air track volume). More or less movement: compose again with `motion`, or `param_set` on one
   route amount (`m1AmtA` and the others) of one layer. Keep each change small and slow: no rate above
   about 0.3 Hz on a sound target, because a faster wobble draws attention away from the breath.

To change the musical choices (key, chords, sign), compose again with `overwrite: true`. A composed project
is replaced only when it holds `meditation.json`. Hand edits in that project are then lost, so ask first.

### 3b. A layer from a plugin synth (optional)

An Audio Unit instrument can play the Drone, Pad, Air, Flute or Piano part instead of the built-in
instrument, for example a synth with rich factory pads or a sampled piano. The notes and the fades stay; only
the instrument changes. A sampler plugin (Spitfire LABS, Decent Sampler) keeps its sound in its own state, not
in program changes: choose the patch in the plugin window once, and the project saves the plugin state. Skip
step 2 for such a plugin.

1. Replace the instrument with `command_apply`: `removeDevice` for the built-in Drone, then `insertDevice`
   with format `audiounit`, the identifier `type/subtype/manufacturer` and index 0. Remove the automation
   lanes that pointed at the old device (the Pad cutoff lane).
2. Pick the preset with MIDI controls in the clip (`setMIDIControls`): bank select (CC 0 or CC 32) at tick 0,
   the program change at tick 1. The command replaces all controls of the clip, so send them in one list.
3. Many synths drop notes while a program loads. Start the first note at least one beat after the program
   change; shorten that first note by the same amount.
4. Set the level of the layer at the end value of its volume fade lane, not only the track volume: the lane
   drives the volume. Measure each layer alone with `render_bounce`. Playback and a render that start inside
   the piece chase the MIDI before the start (the last bank select, program change and controller values,
   and the notes that still hold, half a second after a program change), so the plugin plays the right preset
   from any position. Keep the mix about
   5 LU above the sign track alone, as in a composed piece. The layers fade in over the intro breaths, so the
   sign alone sounds in the first seconds.
5. Measure on a copy of the project. A headless session saves its changes (a mute for a solo check, too)
   into the project and its journal.
6. Shape the sound over the piece with automation lanes on the plugin's parameters (`plugin_params`
   lists the keys, `au.<address>`; `setAutomation` with that key as `parameter`), with `param_set`, or
   with MIDI controls in the clip. Keep a long-range lane subtle: a few points, 10 to 20 breaths apart,
   inside a narrow range. Some plugins emulate hardware whose parameters are front-panel knobs: the
   knobs show their own position, not the preset's values, and a knob move sets the value at once. Put
   the first point of such a lane after the program change, near the preset's own value: find it by a
   short solo bounce per value and compare the sound with the bounce that has no lane.

### 4. Render every tempo

Call `render_variants` without `folder`: the files go to `renders` beside the project. It takes the tempi from `meditation.json`, renders the
piece once per tempo, normalizes each file to the target loudness (default -16 LUFS, true peak at most
-1 dBTP), writes `<name>-<bpm>_bpm.mp3` (the yogasphere app reads the BPM from this suffix), and writes
`<name>.manifest.json` with the recipe and, per file, the length, the loudness, the true peak and a checksum.
For a looping piece (`loop` in `meditation.json`, or `loop: true`) it renders the piece three times in a row,
keeps the middle cycle and crosses from the sound after its end into its start over `tailSeconds` (default 12).
The file is then exactly the piece long and loops without a seam: the reverb, the drone and the slow motion run
on across the loop point. The render takes about two and a half times as long. For a piece that plays once,
give `tailSeconds` (about one and a half breaths at the slowest tempo, for example 12) so the last bell and the
reverb ring out. From a terminal: `loopstudio render-variants <project>` (`--out <folder>` for another folder,
`--loop` or `--no-loop` to choose). An MP3 player adds a few milliseconds at each end unless it reads the LAME
gapless header; keep a WAV (`--wav`) where the app needs a sample-exact loop.

Read the manifest before you report: every file must exist, be within 0.5 LU of the target, and have its true
peak at or below the ceiling. The 40 BPM file is 55/40 times as long as the 55 BPM file.

### 5. Report

Tell the person: the name, the key and mode, the chords, the sign, the folder, the files with their minutes,
and the measured loudness. Say what you did not check by ear.
