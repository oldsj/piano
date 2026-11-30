import SwiftUI

/// Making a new profile: a name, a colour, a world. Nothing is filled in beforehand.
public struct ProfileSetupView: View {
    let position: Int
    let canCancel: Bool
    let onDone: (_ name: String, _ color: PlayerColor, _ world: WorldID) -> Void
    let onCancel: () -> Void

    @State private var name = ""
    @State private var color: PlayerColor = .teal
    @State private var world: WorldID = .starforge

    /// - Parameter position: 1 for the first player, 2 for the second; used for the placeholder
    ///   name only.
    public init(
        position: Int, canCancel: Bool = false,
        onDone: @escaping (String, PlayerColor, WorldID) -> Void, onCancel: @escaping () -> Void = {}
    ) {
        self.position = position
        self.canCancel = canCancel
        self.onDone = onDone
        self.onCancel = onCancel
    }

    private var theme: WorldTheme { .theme(for: world) }

    @ViewBuilder private var worldChoices: some View {
        ForEach(WorldID.allCases) { w in
            WorldChoice(world: .theme(for: w), selected: world == w) { world = w }
        }
    }

    public var body: some View {
        ZStack {
            WorldBackdrop(world).ignoresSafeArea()
            ScrollView {
                VStack(spacing: 26) {
                    Text("Who's playing?").font(theme.titleFont).foregroundStyle(theme.text).padding(.top, 20)
                    VStack(alignment: .leading, spacing: 18) {
                        TextField(Player.placeholderName(position: position), text: $name)
                            .font(theme.bodyFont).foregroundStyle(theme.text)
                            .textFieldStyle(.plain)
                            .padding(14)
                            .worldSurface(theme)
                            .accessibilityLabel("Name")
                        Text("Colour").font(.footnote.weight(.semibold)).foregroundStyle(theme.secondaryText)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 48, maximum: 56), spacing: 10)], alignment: .leading, spacing: 10) {
                            ForEach(PlayerColor.allCases, id: \.self) { c in
                                Button { color = c } label: {
                                    Circle().fill(c.color).frame(width: 40, height: 40)
                                        .overlay(Circle().stroke(.white, lineWidth: color == c ? 3 : 0))
                                        .shadow(color: c.color.opacity(color == c ? 0.8 : 0), radius: 8)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(c.rawValue)
                                .accessibilityAddTraits(color == c ? .isSelected : [])
                            }
                        }
                        Text("World").font(.footnote.weight(.semibold)).foregroundStyle(theme.secondaryText)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 16) { worldChoices }.frame(minWidth: 460)
                            VStack(spacing: 16) { worldChoices }
                        }
                    }
                    .frame(maxWidth: 640)
                    HStack(spacing: 14) {
                        if canCancel { Button("Cancel", action: onCancel).buttonStyle(WorldButtonStyle(theme: theme, prominent: false)) }
                        Button("Let's go") { onDone(name, color, world) }.buttonStyle(WorldButtonStyle(theme: theme))
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct WorldChoice: View {
    let world: WorldTheme
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                WorldBackdrop(world.id).frame(height: 150).clipped().allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 2) {
                    Text(world.name).font(world.titleFont.weight(.bold)).foregroundStyle(world.text)
                    Text(world.tagline).font(.footnote).foregroundStyle(world.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(world.id == .frostspire ? Color(hex: 0x2B3480, opacity: 0.85) : Color(hex: 0x06101F, opacity: 0.9))
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(selected ? world.accent : .white.opacity(0.2), lineWidth: selected ? 3 : 1))
            .shadow(color: selected ? world.accent.opacity(0.5) : .clear, radius: 12)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
