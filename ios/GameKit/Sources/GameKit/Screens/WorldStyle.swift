import SwiftUI

/// A button in a world's style.
struct WorldButtonStyle: ButtonStyle {
    let theme: WorldTheme
    var prominent = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(theme.bodyFont.weight(.semibold))
            .padding(.horizontal, 22).padding(.vertical, 12)
            .foregroundStyle(prominent ? theme.lane.label : theme.text)
            .background {
                if prominent {
                    Capsule().fill(LinearGradient(colors: [theme.accent, theme.accent.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                        .shadow(color: theme.accentGlow.opacity(0.55), radius: 10)
                } else {
                    Capsule().fill(theme.surface)
                }
            }
            .overlay(Capsule().stroke(theme.surfaceStroke.opacity(prominent ? 0 : 1), lineWidth: 1))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Up to three stars, filled for those earned.
struct StarRow: View {
    let earned: Int
    let theme: WorldTheme
    var size: CGFloat = 22

    var body: some View {
        HStack(spacing: size * 0.18) {
            ForEach(1...3, id: \.self) { i in
                StarShape()
                    .fill(i <= earned ? AnyShapeStyle(theme.star) : AnyShapeStyle(theme.secondaryText.opacity(0.22)))
                    .overlay(StarShape().stroke(theme.star.opacity(i <= earned ? 0 : 0.35), lineWidth: 1))
                    .shadow(color: i <= earned ? theme.accentGlow.opacity(0.6) : .clear, radius: 5)
                    .frame(width: size, height: size)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(GameText.stars(earned))
    }
}
