# ios/: the Piano app

One iPad app, **Piano**, tailored for now to the Yamaha Remie PSS-E30 (37 mini keys, F to F, small
built-in speaker, no MIDI). It listens to the keyboard through the iPad's microphone and runs a
piano game: songs in two worlds, wait mode, stars. Plans and phases are in `docs/plan.md`.

```text
ios/project.yml  XcodeGen project: one target, Piano (iPad, iPadOS 26). Piano.xcodeproj is generated
                 and gitignored.
ios/Config/      Piano.xcconfig (public-safe placeholders); Local.xcconfig (yours, gitignored)
ios/Piano/       The app: first-launch screen, the parent area (listening check, recordings,
                 players), and the glue. App code only; the logic lives in the packages
ios/GameKit/     Swift package: the game (songs, wait mode, keyboard, note lane, players, worlds).
                 Never imports PitchKit. See its README
ios/PitchKit/    Swift package, no dependencies: the detector, the keyboard profile, the recording
                 guide, and `pitch-eval`, the Mac tool that scores recordings
ios/PianoKit/    Swift package that joins the two: the microphone (AVAudioEngine) and the adapter
                 from the detector's answers to the game's notes
```

## What the app does

- **First launch**: says which voice to pick on the keyboard, where to stand the iPad (about 40 cm
  from the speaker, tilted to the player), and asks for the microphone. Then the players are made
  (names and colours typed in on the iPad; nothing personal is in the code).
- **Playing**: wait mode. The song stops on each note until the right key is heard. The game tells
  the detector which key it expects, so it only has to answer "was that one it?", which is far
  easier than "which key was that?". The on-screen keyboard works as well, in the Simulator and
  as a fallback; both can be used at once.
- **The keyboard**: the screen keyboard is drawn from the one keyboard profile
  (`KeyboardProfile.yamahaPSSE30` in PitchKit): its 37 keys, mini proportions. The profile is
  data, so more keyboards can follow; there is no picker yet. **Its range is not yet confirmed**
  on the real keyboard, and octave names are ambiguous: we number middle C as C4 (MIDI 60), so the
  default F2 to F5 is MIDI 41 to 77, but Yamaha calls middle C "C3", so a manual's "F1" may be our
  F2, and the real keyboard may be F3 to F6 (MIDI 53 to 89). The parent area settles it by ear (the
  range check below). The profile's octave can be shifted there; the shift is stored on the iPad,
  over the bundled profile, and the songs are moved by whole octaves to fit.
- **For grown-ups** (the lock on the song screen; a sum has to be answered, it is not a password):
  - **Listening check**: the detected key, its confidence, the input level, latency, the iPad's
    audio route, the size of the blocks the microphone really delivers, and a check of the lowest
    and highest key: the pitch heard over a wide search (the true octave, not folded onto the
    profile's keys), with "set as the lowest key" to move the profile by whole octaves.
  - **Recordings**: the recording guide and share sheet, for tuning the listening later with
    `pitch-eval`. Nothing is uploaded.
  - **Players**: rename, colour, world, clear progress.
- **Privacy**: no network calls and no analytics. Audio is analysed on the iPad and kept only when a
  grown-up records a take; the share sheet is the only way a recording leaves it.

## How the detector works

All of it is pure Swift over `[Float]` buffers at 48 kHz, so the iPad app and the Mac tool run the
same code (`StreamingListener`).

1. **Onset detection**: log-compressed spectral flux against each bin's median over the last
   ~60 ms, with a threshold that follows the room. The attack is then placed within the frame.
2. **Pitch**: McLeod's method (NSDF) over the 10 to 150 ms after the attack. Only a hint.
3. **Harmonic templates** over the profile's 37 keys: how much of the sound's energy sits on a
   key's harmonics, times how many of its harmonics are really there. This is what fixes octave
   errors when a small speaker leaves out the fundamental.
4. **Two answers from the same numbers**: `expected(note:)` (wait mode: accepted, wrong key, or
   nothing heard, with a confidence) and `detect()` (free play: key, confidence, a second key if
   two were pressed).

Each press is answered twice: a first guess about 60 ms after the attack, and a settled answer
about 150 ms after it.

## Install it on an iPad (a parent, with a cable)

Needs a Mac with Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. `cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig` and put in your own team ID and
   a bundle ID of your own (`PIANO_BUNDLE_ID`). That file is gitignored; do not commit it.
2. `cd ios && xcodegen generate && open Piano.xcodeproj`.
3. Plug the iPad in, pick it as the run destination, and run the `Piano` scheme (Xcode will ask to
   trust the developer on the iPad the first time: Settings > General > VPN & Device Management).
4. Allow the microphone when the app asks.

The Simulator runs everything except listening (it has no microphone path; the app says so). Use
the on-screen keys there. A debug build opens one fixed screen from a launch argument, for
screenshots: `-scene starforge-wait-mode-hint` (see `DemoScene` in GameKit) or
`-screen intro|gate|parent|listening|players|recordings`, with `-orientation portrait` to turn it.
Piano declares all four orientations and every screen works upright and in a resized window.

## Run the tests

```bash
cd ios/GameKit && swift test    # songs, wait mode, keyboard, players
cd ios/PitchKit && swift test   # the detector, on synthetic keyboard sounds
cd ios/PianoKit && swift test   # the microphone bridge and the gate
```

CI (`.github/workflows/ios.yml`, GitHub-hosted macOS) runs all three and builds `Piano` for the
simulator without signing.

## Make the recordings (about 10 to 15 minutes)

They are in the app, in the parent area: the lock on the song screen, answer the sum, **Recordings**.

1. Check the voice (default "Piano") against the keyboard, and the distance. Stand the iPad where a
   child would have it when playing; keep it there for every take.
2. Do the five takes under **Quiet room**: every key slowly (37 presses), a C scale, Happy
   Birthday, a few wrong notes (the app says which key to press instead of the one a game would be
   waiting for) and a few two-key accidents. Press **Start recording**, play what the screen
   says, **Stop and save**.
3. Do the same five under **Normal family-room noise**: with the TV or talking going as usual.
4. Under **Share**, **Share all takes** and AirDrop them to the Mac, into `recordings/` in the
   repository (gitignored; recordings never go in Git).

Each take is a 48 kHz WAV and a JSON sidecar with the script (which keys were meant to be
pressed) and the delays the iPad measured live. Nothing is uploaded; the only way off the iPad is
the share sheet you use. They can also be copied off over a cable from the Files app or Finder.

### Listening robustness

- The screen stays on while a song is open (the idle timer is held and given back when the song
  ends or is left).
- Listening survives interruptions: a call or Siri, the route changing (a headset plugged in), a
  media-services reset, the engine's configuration changing, and the app going to the background
  all stop the engine, and it is started again when the interruption ends. The play screen shows
  a small pill: *Listening*, *Paused*, or *Not listening* with one tap to try again.
- A key counts as a miss only when the detector heard a different key confidently and the sound
  began like a key being struck (a sharp attack); noise and voices are ignored rather than blamed.
  A key the detector accepts counts whatever its confidence. One press never satisfies two notes
  in a row on the same key. All of that is `WaitRule` and `RepeatGate`; `pitch-eval` scores the
  same `WaitRule`, and reports extra onsets per press.
- Latency: measure it with a **Release** build (the **Piano (latency)** scheme runs one; PitchKit
  is already optimised in Debug, the rest of the app is not). The listening check shows the block
  size the audio hardware really delivers. If the input tap delivers blocks over 1 024 frames
  (they are only a request), the app switches to an `AVAudioSinkNode`, which is called at the
  hardware's own buffer size.

Before the first take, try the **Listening check**: tap a key on the screen keyboard to set the key
a game would be waiting for, play it and a different one, and see the detector's answer. Then use
its **Range check**: press the lowest key and the highest key. If the app hears the same key an
octave off, tap **Set ... as the lowest key**; the screen keyboard, the songs and the recording
guide follow (each take's sidecar records the keys it was made with, and `pitch-eval` uses them).
If it hears a different key altogether, check the keyboard's manual and the keyboard itself; the
bundled profile is `KeyboardProfile.yamahaPSSE30`.

## Score the recordings (on the Mac)

```bash
cd ios/PitchKit
swift run -c release pitch-eval ../../recordings
```

It prints, per room: wait-mode acceptance of right keys and of wrong keys (the scripted ones and
every press checked against the keys a child could confuse it with: next door, two away, a fifth,
an octave), the two-key accidents, open-set accuracy per key and the worst keys (with octave
errors called out), the detector's latency, the iPad's own press-to-screen latencies, and a
PASS/FAIL line against the plan's bars: at least 98% of right keys accepted and at most 2% of
wrong ones in family-room noise; at least 95% of single keys named, every key, both rooms; under
80 ms from press to screen.

If the numbers fall short, the plan's next steps are another recommended voice, a calibration
step, or a small on-device classifier. `docs/verification.md` lists what is tested and what is
known to be weak.
