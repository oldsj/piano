import GameKit
import PitchKit
import SwiftUI

/// The recording guide: ten short takes (five in a quiet room, the same five with normal
/// family-room noise), then share the files off the iPad. Nothing is uploaded.
struct RecordingsView: View {
    @Bindable var model: ListenModel

    var body: some View {
        List {
                Section("Before you start") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Set the keyboard to the voice below. 2. Stand the iPad where a child would have it when playing, and keep it there for every take. 3. Play with one hand; the guide shows each key to press. 4. Nothing leaves the iPad until you share it.")
                            .font(.footnote)
                        TextField("Keyboard voice", text: $model.voice)
                        Stepper("iPad about \(model.distanceCm) cm from the keys", value: $model.distanceCm, in: 10...150, step: 5)
                    }
                }
                ForEach(Room.allCases, id: \.self) { room in
                    Section(room == .quiet ? "Quiet room" : "Normal family-room noise") {
                        ForEach(model.scripts.filter { $0.room == room }) { script in
                            NavigationLink(value: ParentRoute.take(script.id)) {
                                row(script)
                            }
                        }
                    }
                }
                Section("Share") {
                    if model.allTakeFiles.isEmpty {
                        Text("Record a take first.").foregroundStyle(.secondary)
                    } else {
                        ShareLink(items: model.allTakeFiles) {
                            Label("Share all takes (AirDrop to the Mac)", systemImage: "square.and.arrow.up")
                        }
                        Text("On the Mac, put the files in the repository's recordings/ folder (it is not in Git) and run: swift run pitch-eval recordings (from ios/PitchKit).")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        .navigationTitle("Recordings")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ script: TakeScript) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(script.title).font(.headline)
                Text("\(script.presses.count) key presses").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if model.saved[script.id] != nil {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        }
    }
}

/// One take: the instruction, the key to press now, a recorder and the share sheet.
struct TakeView: View {
    var model: ListenModel
    let script: TakeScript

    private var isActive: Bool { model.active?.script.id == script.id }
    private var step: Int { isActive ? (model.active?.step ?? 0) : 0 }
    private var current: ScriptedPress? {
        step < script.presses.count ? script.presses[step] : nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(script.instruction)
                if isActive || model.active == nil {
                    prompt
                }
                KeyboardView(
                    layout: KeyboardLayout(range: model.profile.gameRange), highlights: highlights,
                    showNoteNames: true, palette: WorldTheme.frostspire.keyboard)
                controls
                if let error = model.recordError { Text(error).foregroundStyle(.orange) }
                LevelBar(db: model.levelDB)
                if let saved = model.saved[script.id], !isActive {
                    ShareLink(items: [saved.wav, saved.json]) {
                        Label("Share this take", systemImage: "square.and.arrow.up")
                    }
                }
            }
            .padding()
        }
        .navigationTitle(script.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var highlights: [Int: KeyHighlight] {
        var out: [Int: KeyHighlight] = [:]
        if isActive { for n in current?.played ?? [] { out[n] = .target } }
        if let l = model.lit { out[l.note] = .correct }
        return out
    }

    @ViewBuilder
    private var prompt: some View {
        if isActive, let press = current {
            VStack(alignment: .leading, spacing: 4) {
                Text("Press \(press.played.map(Note.name).joined(separator: " and "))")
                    .font(.system(size: 44, weight: .bold, design: .rounded))
                if press.isWrong {
                    Text("The game would be waiting for \(Note.name(press.expected)); press this other key instead.")
                } else if press.isAccident {
                    Text("Both keys together, as if a finger slipped.")
                }
                Text("Press \(step + 1) of \(script.presses.count). The iPad has heard \(model.active?.heard ?? 0).")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } else if isActive {
            Text("That was the last press. Tap Stop and save.")
                .font(.title3.bold())
        } else {
            Text("\(script.presses.count) presses: \(preview)")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var preview: String {
        let names = script.presses.prefix(10).map { Note.name($0.played[0]) }.joined(separator: ", ")
        return script.presses.count > 10 ? names + ", \u{2026}" : names
    }

    @ViewBuilder
    private var controls: some View {
        if isActive {
            HStack {
                Button("Back one") { model.stepTake(by: -1) }
                Button("Skip one") { model.stepTake(by: 1) }
                Spacer()
            }
            .buttonStyle(.bordered)
            HStack {
                Button("Stop and save") { model.finishTake(save: true) }
                    .buttonStyle(.borderedProminent)
                Button("Throw away", role: .destructive) { model.finishTake(save: false) }
                    .buttonStyle(.bordered)
            }
            Text("The guide moves on by itself each time the iPad hears a key. If it gets out of step, use Back one or Skip one; the recording does not depend on it.")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            Button(model.saved[script.id] == nil ? "Start recording" : "Record again") {
                model.startTake(script)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.status != .running || model.active != nil)
        }
    }
}
