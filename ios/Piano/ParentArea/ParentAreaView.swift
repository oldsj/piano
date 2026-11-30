import GameKit
import PianoKit
import PitchKit
import SwiftUI

enum ParentRoute: Hashable {
    case listening, recordings, players
    case take(String)
}

/// Behind a sum: the listening check, the recordings and the players. Nothing here is uploaded.
struct ParentAreaView: View {
    let app: AppModel
    let onClose: () -> Void

    init(app: AppModel, onClose: @escaping () -> Void, startUnlocked: Bool = false) {
        self.app = app
        self.onClose = onClose
        _unlocked = State(initialValue: startUnlocked)
    }

    @State private var unlocked: Bool
    @State private var path: [ParentRoute] = []

    var body: some View {
        if unlocked {
            NavigationStack(path: $path) {
                List {
                    Section("Keyboard") {
                        LabeledContent("Keyboard", value: app.profile.displayName)
                        LabeledContent("Keys", value: "\(Note.name(app.profile.lowestNote)) to \(Note.name(app.profile.highestNote)), \(app.profile.noteCount) keys (not yet confirmed)")
                        LabeledContent("Voice to pick", value: app.profile.recommendedVoice)
                    }
                    Section {
                        NavigationLink(value: ParentRoute.listening) {
                            row("Listening check", "What the iPad hears, how fast, and the keyboard's range", "waveform")
                        }
                        NavigationLink(value: ParentRoute.recordings) {
                            row("Recordings", "Take the recordings for tuning the listening", "record.circle")
                        }
                        NavigationLink(value: ParentRoute.players) {
                            row("Players", "Name, colour, world, start again", "person.2")
                        }
                    }
                    Section {
                        Text("Everything stays on this iPad. Recordings leave it only through the share sheet, when you choose to.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("For grown-ups")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: onClose) } }
                .navigationDestination(for: ParentRoute.self) { route in
                    switch route {
                    case .listening: ListeningCheckView(model: app.listen, app: app)
                    case .recordings: RecordingsView(model: app.listen)
                    case .players: PlayersAdminView(store: app.store)
                    case .take(let id):
                        if let script = app.listen.scripts.first(where: { $0.id == id }) {
                            TakeView(model: app.listen, script: script)
                        }
                    }
                }
            }
            .onChange(of: path) { _, path in
                // The microphone is on only on the screens that use it.
                let needsMic = path.contains { route in
                    switch route {
                    case .listening, .recordings, .take: true
                    case .players: false
                    }
                }
                if needsMic { Task { await app.listen.start() } } else { app.listen.stop() }
            }
            .onDisappear { app.listen.stop() }
        } else {
            GateView(onPass: { unlocked = true }, onCancel: onClose)
        }
    }

    private func row(_ title: String, _ detail: String, _ icon: String) -> some View {
        Label {
            VStack(alignment: .leading) {
                Text(title).font(.headline)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: icon)
        }
    }
}

/// A sum a young child will not do by accident. Not a password.
struct GateView: View {
    let onPass: () -> Void
    let onCancel: () -> Void

    @State private var gate = GrownUpGate.random()
    @State private var typed = ""
    @State private var missed = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("For grown-ups").font(.largeTitle.bold())
            Text("Settings, recordings and players are here. To open them, answer this:")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            Text(gate.question).font(.system(size: 34, weight: .semibold, design: .rounded))
            TextField("Answer", text: $typed)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .font(.title)
                .padding(10)
                .frame(width: 220)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                .focused($focused)
                .onSubmit(check)
            if missed { Text("Not quite. Here is a new one.").foregroundStyle(.orange) }
            HStack(spacing: 16) {
                Button("Back", action: onCancel).buttonStyle(.bordered)
                Button("Open", action: check).buttonStyle(.borderedProminent).disabled(typed.isEmpty)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .onAppear { focused = true }
    }

    private func check() {
        if gate.accepts(typed) {
            onPass()
        } else {
            gate = GrownUpGate.random()
            typed = ""
            missed = true
        }
    }
}
