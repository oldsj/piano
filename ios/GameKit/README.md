# GameKit

The game's parts that do not depend on listening: notes in, songs, wait mode, the keyboard and
the falling-note lane, players, and the two worlds. A Swift package with no dependencies and no
network. Swift 6 strict concurrency; the platform floors (iOS 17, macOS 14) are what the code
needs, and the app targets iPadOS 26.

```sh
swift test --package-path ios/GameKit          # about a second
swift run --package-path ios/GameKit gamekit-preview                  # the game in a Mac window
swift run --package-path ios/GameKit gamekit-preview --render shots/  # PNGs of the play screens
```

## What is where

| | |
|-|-|
| `Input/` | `NoteInput`: an async stream of `NoteEvent`s, plus `expect(_:)` so wait mode can say which note it is waiting for (a listening input answers "was it that one?", which is far easier than "which note?"). `TouchNoteInput` is the on-screen keyboard; `ScriptedNoteInput` drives tests. `LiveNoteInput` is one that must be started and stopped, and reports whether it is listening (the microphone); `ScreenWake` keeps the screen on while a song is open; `CombinedNoteInput` merges inputs. The microphone adapter over PitchKit is `PianoKit`'s `MicrophoneNoteInput`: GameKit never imports PitchKit. |
| `Keyboard/` | `KeyboardRange` (a lowest and highest key, passed to everything that needs one; in the app the **keyboard profile** in PitchKit is the source of it, `KeyboardProfile.gameRange`, and the parent can shift it by octaves, so nothing here says what the keyboard's range is; `firstKeyboard`, F2–F5, MIDI 41–77, is only a default for previews and tests), `KeyboardLayout` (geometry), `KeyboardView` (highlights, note names, sticker marks, multi-touch). |
| `Song/` | The versioned JSON format, `SongValidator`, and the bundled songs (`Resources/Songs/*.json`). `Song.fitted(to:)` moves a song by whole octaves to sit on the keyboard's range, so the songs follow the profile. |
| `Engine/` | `WaitModeEngine` (pure logic; a `NoteEvent` that is `vetted`, its source having applied its own threshold, is counted at any confidence), `WaitModeSession` (engine + input + what the screen shows), `GameText` (every sentence the game says). |
| `Lane/` | `NoteLaneView`: one `Canvas` in a `TimelineView(.animation)`, so it redraws once per display frame. `LanePlayhead` eases the notes to a stop on each one. |
| `Players/` | `Player` (id, name, colour, world, progress) and `PlayerStore` (one JSON file; works offline). Names and colours are typed in on the device. |
| `Worlds/`, `Screens/` | Starforge (sci-fi armour, a ring-world) and Frostspire (an ice castle), drawn in code; the song list, play screen, setup and the root view. |
| `Preview/` | Made-up players and fixed screens (`DemoScene`) for screenshots; the Piano app's debug builds open them with `-scene`. Not used by the game. |

## Song format (version 1)

```jsonc
{
  "version": 1, "id": "twinkle-twinkle", "title": "Twinkle, Twinkle, Little Star",
  "world": "starforge",            // optional: only that world has the song
  "tempo": 100, "timeSignature": {"beats": 4, "beatUnit": 4},
  "pickup": 1,                     // optional: beats before the first full bar
  "notes": [{"pitch": 60, "start": 0, "length": 1, "hand": "right", "finger": 1}],
  "phrases": [{"name": "Twinkle, twinkle", "start": 0, "end": 8}]
}
```

`pitch` is MIDI (60 = middle C). `start` and `length` are in beats of the time signature's beat
unit. `hand` and `finger` are optional. Notes that start on the same beat are a chord. A phrase
runs from `start` up to `end`, for "repeat the hard bars" later.
`SongValidator.validate(song, range:)` checks every note is on the keyboard, no two notes overlap
in one hand unless they are a chord, and the phrases are sound. A test runs it on every bundled
song.

## Songs

Happy Birthday, Hot Cross Buns, Mary Had a Little Lamb, Twinkle Twinkle, Ode to Joy (main theme)
and Jingle Bells (chorus) are public-domain melodies. *Space March* (Starforge) and *Ice Palace
Waltz* (Frostspire) are original. All are right-hand, beginner pieces of 8 to 16 bars.

## Rules for this package

- No borrowed themes, names, art, sounds or melodies. The worlds are original.
- Players are "Player 1/2" in code and named on the device. No family data in fixtures,
  screenshots or tests.
- No network, no analytics. `PlayerStore` is the only thing that writes to disk.
