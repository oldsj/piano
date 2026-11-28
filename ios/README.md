# ios/: the listening spike

Can an iPad hear a Yamaha Remie PSS-E30 (37 mini keys, F to F, small built-in speaker, no MIDI)
well enough to run a piano game? This folder holds what answers that, as in `docs/plan.md`
("The one big risk: listening"). Nothing here is the game.

```text
ios/PitchKit/    Swift package, no dependencies: the detector, the keyboard profile, the recording
                 guide, and `pitch-eval`, the Mac tool that scores recordings
ios/PitchLab/    The iPad test app: live view and a recording guide
ios/project.yml  XcodeGen project for PitchLab (Piano.xcodeproj is generated and gitignored)
ios/Config/      Piano.xcconfig (public-safe placeholders); Local.xcconfig (yours, gitignored)
```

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

## Run the tests

```bash
cd ios/PitchKit && swift test
```

## Run PitchLab on an iPad (a parent, with a cable)

Needs a Mac with Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. `cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig` and put in your own team ID and
   a bundle ID of your own. That file is gitignored; do not commit it.
2. `cd ios && xcodegen generate && open Piano.xcodeproj`.
3. Plug the iPad in, pick it as the run destination, run the `PitchLab` scheme (Xcode will ask to
   trust the developer on the iPad the first time: Settings > General > VPN & Device Management).
4. Allow the microphone.

The Simulator cannot run it (it has no microphone path); the app says so.

## Make the recordings (about 10 to 15 minutes)

1. Open the **Record** tab. Check the voice (default "Piano") against the keyboard, and the
   distance. Stand the iPad where a child would have it when playing; keep it there for every take.
2. Do the five takes under **Quiet room**: every key slowly (37 presses), a C scale, Happy
   Birthday, a few wrong notes (the app says which key to press instead of the one a game would be
   waiting for) and a few two-key accidents. Press **Start recording**, play what the screen
   says, **Stop and save**.
3. Do the same five under **Normal family-room noise**: with the TV or talking going as usual.
4. Under **Share**, **Share all takes** and AirDrop them to the Mac, into `recordings/` in the
   repository (gitignored; recordings never go in Git).

Each take is a 48 kHz WAV and a JSON sidecar with the script (which keys were meant to be
pressed) and the delays the iPad measured live. Nothing is uploaded; the only way off the iPad is
the share sheet you use.

Before the first take, also try the **Live** tab: tap a key on the screen keyboard to set the key
a game would be waiting for, play it and a different one, and see the detector's answer. And
check the lowest key against the screen: if the keyboard's lowest key is not F2 the profile
(`KeyboardProfile.yamahaPSSE30`) needs correcting first.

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
