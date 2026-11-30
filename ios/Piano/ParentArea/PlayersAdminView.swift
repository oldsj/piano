import GameKit
import SwiftUI

/// Rename, recolour, change the world, or start again: for each player.
struct PlayersAdminView: View {
    @Bindable var store: PlayerStore
    @State private var resetting: Player?

    var body: some View {
        List {
            if store.players.isEmpty {
                Text("No players yet. They are made on the first screen of the game.").foregroundStyle(.secondary)
            }
            ForEach(store.players) { player in
                Section {
                    TextField("Name", text: Binding(
                        get: { player.name },
                        set: { new in store.update(player.id) { $0.name = String(new.prefix(24)) } }))
                    HStack(spacing: 12) {
                        Text("Colour")
                        Spacer()
                        ForEach(PlayerColor.allCases, id: \.self) { c in
                            Button { store.update(player.id) { $0.color = c } } label: {
                                Circle().fill(c.color).frame(width: 30, height: 30)
                                    .overlay(Circle().stroke(.primary, lineWidth: player.color == c ? 3 : 0))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(c.rawValue)
                            .accessibilityAddTraits(player.color == c ? .isSelected : [])
                        }
                    }
                    Picker("World", selection: Binding(
                        get: { player.world }, set: { w in store.update(player.id) { $0.world = w } })) {
                        ForEach(WorldID.allCases) { Text(WorldTheme.theme(for: $0).name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    LabeledContent("Progress", value: progress(player))
                    Button("Start \(player.name) again\u{2026}", role: .destructive) { resetting = player }
                } header: {
                    Label(player.name, systemImage: "circle.fill").foregroundStyle(player.color.color)
                }
            }
        }
        .navigationTitle("Players")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Clear \(resetting?.name ?? "this player")'s stars and unlocked songs?", isPresented: Binding(
                get: { resetting != nil }, set: { if !$0 { resetting = nil } }), titleVisibility: .visible
        ) {
            Button("Clear progress", role: .destructive) {
                if let p = resetting { store.update(p.id) { $0.progress = [:] } }
                resetting = nil
            }
            Button("Keep it", role: .cancel) { resetting = nil }
        } message: {
            Text("The name, colour and world stay.")
        }
    }

    private func progress(_ p: Player) -> String {
        let songs = p.progress.values.filter { $0.bestStars > 0 }.count
        let stars = p.progress.values.reduce(0) { $0 + $1.bestStars }
        return songs == 0 ? "Nothing played yet" : "\(songs) songs passed, \(stars) stars"
    }
}
