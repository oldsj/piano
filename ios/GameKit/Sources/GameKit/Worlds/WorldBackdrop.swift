import SwiftUI

/// A world's scenery, filling whatever space it is given.
public struct WorldBackdrop: View {
    let world: WorldID

    public init(_ world: WorldID) { self.world = world }

    public var body: some View {
        switch world {
        case .starforge: StarforgeBackdrop()
        case .frostspire: FrostspireBackdrop()
        }
    }
}

extension View {
    /// A panel in the world's style: plating for Starforge, frosted glass for Frostspire.
    func worldSurface(_ theme: WorldTheme, highlighted: Bool = false) -> some View {
        modifier(WorldSurface(theme: theme, highlighted: highlighted))
    }
}

private struct WorldSurface: ViewModifier {
    let theme: WorldTheme
    let highlighted: Bool

    func body(content: Content) -> some View {
        switch theme.id {
        case .starforge:
            content
                .background(ChamferedRectangle(cut: 16).fill(theme.surface))
                .overlay(ChamferedRectangle(cut: 16).stroke(highlighted ? theme.accentGlow : theme.surfaceStroke, lineWidth: highlighted ? 2 : 1))
                .overlay(alignment: .topLeading) {
                    // An orange tick on the corner, like a status light.
                    Rectangle().fill(theme.accentGlow).frame(width: 26, height: 3).padding(.leading, 18)
                }
        case .frostspire:
            content
                .background(
                    RoundedRectangle(cornerRadius: 22, style: .continuous).fill(theme.surface)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous)))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(LinearGradient(colors: [.white.opacity(highlighted ? 0.95 : 0.65), .white.opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: highlighted ? 2 : 1))
        }
    }
}
