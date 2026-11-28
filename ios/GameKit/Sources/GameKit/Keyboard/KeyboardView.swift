import SwiftUI

/// How a key is lit.
public enum KeyHighlight: Sendable, Equatable {
    /// The key to play next.
    case target
    /// Just played right.
    case correct
    /// Just played, and not the one: a soft warm glow, no red.
    case nudge
    /// The hint: the key pulses.
    case hint
}

/// A small mark stuck on a key, to match a sticker on the real keyboard.
public struct StickerMark: Sendable, Equatable {
    public var color: Color
    public var symbol: String?
    public init(color: Color, symbol: String? = nil) {
        self.color = color
        self.symbol = symbol
    }
}

/// The on-screen keyboard: keys in the layout's proportions, lit by `highlights`, with optional
/// note names and sticker marks. Each key reports its own touch, so chords work.
public struct KeyboardView: View {
    let layout: KeyboardLayout
    let highlights: [Int: KeyHighlight]
    let showNoteNames: Bool
    let stickers: [Int: StickerMark]
    let palette: KeyboardPalette
    let onPress: (Int) -> Void

    public init(
        layout: KeyboardLayout, highlights: [Int: KeyHighlight] = [:], showNoteNames: Bool = false,
        stickers: [Int: StickerMark] = [:], palette: KeyboardPalette, onPress: @escaping (Int) -> Void = { _ in }
    ) {
        self.layout = layout
        self.highlights = highlights
        self.showNoteNames = showNoteNames
        self.stickers = stickers
        self.palette = palette
        self.onPress = onPress
    }

    public var body: some View {
        GeometryReader { geo in
            let unit = geo.size.width / layout.width
            let whiteHeight = geo.size.height
            ZStack(alignment: .topLeading) {
                ForEach(layout.keys) { key in
                    KeyView(
                        key: key, highlight: highlights[key.note], showName: showNoteNames,
                        sticker: stickers[key.note], palette: palette, onPress: onPress
                    )
                    .frame(
                        width: key.width * unit - (key.isBlack ? 0 : 1.5),
                        height: key.isBlack ? whiteHeight * layout.proportions.blackHeight : whiteHeight
                    )
                    .offset(x: key.x * unit + (key.isBlack ? 0 : 0.75))
                }
            }
        }
        .aspectRatio(layout.width / layout.proportions.whiteAspect, contentMode: .fit)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Piano keyboard")
    }
}

private struct KeyView: View {
    let key: KeyboardLayout.Key
    let highlight: KeyHighlight?
    let showName: Bool
    let sticker: StickerMark?
    let palette: KeyboardPalette
    let onPress: (Int) -> Void

    @State private var down = false
    @State private var pulse = false

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(bottomLeadingRadius: key.isBlack ? 4 : 7, bottomTrailingRadius: key.isBlack ? 4 : 7)
    }

    private var tint: Color? {
        switch highlight {
        case .target: palette.target
        case .correct: palette.correct
        case .nudge: palette.nudge
        case .hint: palette.hint
        case nil: nil
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            shape.fill(
                LinearGradient(
                    colors: key.isBlack ? [palette.blackTop, palette.blackBottom] : [palette.whiteTop, palette.whiteBottom],
                    startPoint: .top, endPoint: .bottom))
            if let tint {
                shape.fill(tint.opacity(highlight == .hint ? (pulse ? 0.85 : 0.35) : 0.7))
                    .overlay(shape.stroke(tint, lineWidth: highlight == .target || highlight == .hint ? 2.5 : 0))
                    .shadow(color: tint.opacity(highlight == .hint && !pulse ? 0.2 : 0.7), radius: highlight == .hint ? 12 : 8)
            }
            if down { shape.fill(Color.black.opacity(0.18)) }
            shape.stroke(palette.edge.opacity(0.55), lineWidth: 0.75)
            VStack(spacing: 4) {
                if let sticker { StickerDot(mark: sticker, small: key.isBlack) }
                if showName {
                    Text(NoteName.letter(key.note))
                        .font(.system(size: key.isBlack ? 10 : 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(key.isBlack ? palette.blackLabel : palette.label)
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                }
            }
            .padding(.bottom, key.isBlack ? 6 : 10)
        }
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0, maximumDistance: 60, perform: {}, onPressingChanged: { pressing in
            down = pressing
            if pressing { onPress(key.note) }
        })
        .onChange(of: highlight == .hint, initial: true) { _, isHint in
            if isHint {
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { pulse = true }
            } else {
                withAnimation(nil) { pulse = false }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(NoteName.full(key.note))
        .accessibilityAddTraits(.isButton)
    }
}

private struct StickerDot: View {
    let mark: StickerMark
    let small: Bool

    var body: some View {
        Circle()
            .fill(mark.color)
            .frame(width: small ? 9 : 14, height: small ? 9 : 14)
            .overlay {
                if let symbol = mark.symbol, !small {
                    Text(symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(.black.opacity(0.7))
                }
            }
            .overlay(Circle().stroke(.black.opacity(0.25), lineWidth: 0.5))
    }
}
