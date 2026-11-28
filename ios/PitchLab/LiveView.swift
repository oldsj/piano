import PitchKit
import SwiftUI

/// The live screen: what the iPad hears, as it hears it.
struct LiveView: View {
    var model: ListenModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                KeyboardView(
                    profile: model.profile,
                    lit: lit,
                    target: model.target,
                    onTap: { model.target = $0; model.resetTargetResult() })
                switch model.status {
                case .failed(let message):
                    Text(message).foregroundStyle(.red)
                    Button("Try again") { Task { await model.start() } }
                case .idle, .starting:
                    ProgressView("Starting the microphone")
                case .running:
                    readout
                    Text("Tap a key to set the note a game would be waiting for.")
                        .font(.footnote).foregroundStyle(.secondary)
                    waitMode
                    meters
                    inputInfo
                }
            }
            .padding()
        }
    }

    private var lit: [Int: Double] {
        guard let l = model.lit else { return [:] }
        var out = [l.note: Double(l.confidence)]
        if let also = l.alsoHeard { out[also] = Double(l.confidence) * 0.6 }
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
                case .wrongNote(let heard)?: Text("Wrong key: heard \(Note.name(heard))").foregroundStyle(.orange)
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
                    Capsule().fill(db > -3 ? Color.red : Color.accentColor)
                        .frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 10)
            Text("Input level \(Int(max(db, -99))) dBFS" + (db > -3 ? " (too loud: move the iPad back)" : db < -55 ? " (very quiet)" : ""))
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
