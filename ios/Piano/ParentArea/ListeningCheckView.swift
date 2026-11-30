import GameKit
import PitchKit
import SwiftUI

/// The listening check: what the iPad hears, as it hears it, and a check of the keyboard's range.
struct ListeningCheckView: View {
    var model: ListenModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                KeyboardView(
                    layout: KeyboardLayout(range: model.profile.gameRange),
                    highlights: highlights, showNoteNames: true, palette: WorldTheme.frostspire.keyboard,
                    onPress: { model.target = $0; model.resetTargetResult() })
                switch model.status {
                case .failed(let message):
                    Text(message).foregroundStyle(.orange)
                    Button("Try again") { Task { await model.start() } }
                case .idle, .starting:
                    ProgressView("Starting the microphone")
                case .running:
                    readout
                    Text("Tap a key on the screen to set the note a game would be waiting for.")
                        .font(.footnote).foregroundStyle(.secondary)
                    waitMode
                    meters
                    rangeCheck
                    inputInfo
                }
            }
            .padding()
        }
        .navigationTitle("Listening check")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var highlights: [Int: KeyHighlight] {
        var out: [Int: KeyHighlight] = [:]
        if let t = model.target { out[t] = .target }
        if let l = model.lit {
            out[l.note] = .correct
            if let also = l.alsoHeard { out[also] = .nudge }
        }
        return out
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.profile.displayName).font(.title2.bold())
            Text("Keys \(Note.name(model.profile.lowestNote)) to \(Note.name(model.profile.highestNote)) (range not yet confirmed on the keyboard). Pick the voice \u{201C}\(model.voice)\u{201D}.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var readout: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(model.lit.map { Note.name($0.note) } ?? "\u{2013}")
                .font(.system(size: 72, weight: .bold, design: .rounded))
                .monospacedDigit()
                .frame(minWidth: 140, alignment: .leading)
            VStack(alignment: .leading) {
                if let l = model.lit {
                    Text("confidence \(Int(l.confidence * 100))%")
                    if let also = l.alsoHeard { Text("also heard \(Note.name(also))") }
                    Text(l.settled ? "settled" : "first guess")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Play a key").foregroundStyle(.secondary)
                }
            }
            .font(.title3)
        }
    }

    private var waitMode: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let target = model.target {
                HStack {
                    Text("Waiting for \(Note.name(target))").font(.headline)
                    Button("Clear") { model.clearTarget() }
                }
                switch model.targetResult?.verdict {
                case .accepted?: Text("Accepted").foregroundStyle(.green)
                case .wrongNote(let heard)?: Text("A different key: heard \(Note.name(heard))").foregroundStyle(.orange)
                case .nothingHeard?: Text("Nothing heard").foregroundStyle(.secondary)
                case nil: Text("Play it").foregroundStyle(.secondary)
                }
                if let r = model.targetResult { Text("confidence \(Int(r.confidence * 100))%").font(.footnote) }
            }
        }
    }

    private var meters: some View {
        VStack(alignment: .leading, spacing: 8) {
            LevelBar(db: model.levelDB)
            if let l = model.latencySummary {
                Text("Press to screen: median \(Int(l.median)) ms, 95% under \(Int(l.p95)) ms (\(l.count) presses). The plan's bar is under 80 ms.")
            } else {
                Text("Press to screen: play a key to measure.")
            }
            if let a = model.lastAudioLatencyMs {
                Text("The detector's first answer came \(Int(a)) ms after the attack.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// Press the lowest and the highest key: the app says what it heard, and whether that is what
    /// the profile says the key is. The lowest key's fundamental is faint on a small speaker, so
    /// this supports the manual and the keyboard's own labels; it does not replace them.
    private var rangeCheck: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Range check").font(.headline)
            Text("The profile says the keyboard runs from \(Note.name(model.profile.lowestNote)) to \(Note.name(model.profile.highestNote)) (\(model.profile.noteCount) keys). That is a best guess until it is confirmed. Press the very lowest key, then the very highest.")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(RangeEnd.allCases, id: \.self) { end in
                rangeRow(end)
            }
        }
        .padding().background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }

    private func rangeRow(_ end: RangeEnd) -> some View {
        let expected = end == .lowest ? model.profile.lowestNote : model.profile.highestNote
        let heard = model.rangeHeard[end]
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button(model.probe == end ? "Listening for the \(end.rawValue) key\u{2026}" : "Check the \(end.rawValue) key") {
                    model.probe = end
                }
                .buttonStyle(.bordered)
                if model.probe == end { Button("Done") { model.probe = nil }.buttonStyle(.borderless) }
            }
            if let heard {
                if heard.note == expected {
                    Label("Heard \(Note.name(heard.note)): matches the profile.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Label("Heard \(Note.name(heard.note)), the profile says \(Note.name(expected)). Check the manual or the keyboard; if the real key is \(Note.name(heard.note)), the range in KeyboardProfile.swift needs correcting.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if let hz = heard.hz {
                    Text("Pitch \(String(format: "%.1f", hz)) Hz (\(Note.name(expected)) is \(String(format: "%.1f", Note.frequency(expected))) Hz), confidence \(Int(heard.confidence * 100))%.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var inputInfo: some View {
        Group {
            if let i = model.info {
                Text("Input: \(i.route), \(Int(i.sampleRate)) Hz, buffer \(String(format: "%.1f", i.ioBufferMs)) ms, hardware input latency \(String(format: "%.1f", i.inputLatencyMs)) ms. Voice processing off, measurement mode.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

struct LevelBar: View {
    let db: Float

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            GeometryReader { geo in
                let fraction = CGFloat(max(0, min(1, (db + 80) / 80)))
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.gray.opacity(0.25))
                    Capsule().fill(db > -3 ? Color.orange : Color.accentColor)
                        .frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 10)
            Text("Input level \(Int(max(db, -99))) dBFS" + (db > -3 ? " (too loud: move the iPad back)" : db < -55 ? " (very quiet)" : ""))
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
