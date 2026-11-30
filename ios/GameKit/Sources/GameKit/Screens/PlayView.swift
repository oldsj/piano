import SwiftUI

/// Wait mode on screen: the falling notes over the keyboard, with the world behind them.
public struct PlayView: View {
    let session: WaitModeSession
    let world: WorldTheme
    let layout: KeyboardLayout
    let stickers: [Int: StickerMark]
    let showNoteNames: Bool
    /// A line about the input (for example, that listening is off), shown quietly under the title.
    let notice: String?
    let onKeyPress: (Int) -> Void
    let onPlayAgain: () -> Void
    let onClose: () -> Void

    public init(
        session: WaitModeSession, world: WorldTheme, layout: KeyboardLayout,
        stickers: [Int: StickerMark] = [:], showNoteNames: Bool = true, notice: String? = nil,
        onKeyPress: @escaping (Int) -> Void, onPlayAgain: @escaping () -> Void, onClose: @escaping () -> Void
    ) {
        self.session = session
        self.world = world
        self.layout = layout
        self.stickers = stickers
        self.showNoteNames = showNoteNames
        self.notice = notice
        self.onKeyPress = onKeyPress
        self.onPlayAgain = onPlayAgain
        self.onClose = onClose
    }

    public var body: some View {
        ZStack {
            WorldBackdrop(world.id).ignoresSafeArea()
            VStack(spacing: 14) {
                header
                // Its own row, so it never covers a falling note. The row keeps its height when
                // the message goes (at the end of a song) so nothing jumps.
                messageBanner.frame(minHeight: 48).opacity(session.phase == .playing ? 1 : 0)
                NoteLaneView(
                    song: session.song, layout: layout, currentBeat: session.currentBeat,
                    palette: world.lane, showNoteNames: showNoteNames)
                                    KeyboardView(
                    layout: layout, highlights: session.highlights, showNoteNames: showNoteNames,
                    stickers: stickers, palette: world.keyboard, onPress: onKeyPress)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            if case .finished(let summary) = session.phase {
                FinishedOverlay(summary: summary, world: world, onPlayAgain: onPlayAgain, onClose: onClose)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(.spring(duration: 0.45), value: session.phase)
    }

    private var header: some View {
        HStack(spacing: 16) {
            Button(action: onClose) {
                Label(GameText.backToSongs, systemImage: "chevron.left")
            }
            .buttonStyle(WorldButtonStyle(theme: world, prominent: false))
            VStack(alignment: .leading, spacing: 2) {
                Text(session.song.title).font(world.titleFont).foregroundStyle(world.text).lineLimit(1).minimumScaleFactor(0.6)
                Text(notice ?? phraseLabel).font(.footnote).foregroundStyle(world.secondaryText)
            }
            Spacer()
            ProgressBar(fraction: Double(session.engine.stepIndex) / Double(max(session.engine.steps.count, 1)), world: world)
                .frame(width: 180, height: 8)
        }
        .padding(.top, 10)
    }

    private var phraseLabel: String {
        let beat = session.currentBeat
        if let p = session.song.phrases.first(where: { beat >= $0.start - 1e-6 && beat < $0.end - 1e-6 }) {
            return p.name
        }
        return "\(world.songNounCapitalized)"
    }

    @ViewBuilder private var messageBanner: some View {
        Text(session.message)
            .font(world.bodyFont)
            .foregroundStyle(world.text)
            .padding(.horizontal, 22).padding(.vertical, 10)
            .worldSurface(world)
            .animation(.easeOut(duration: 0.2), value: session.message)
            .accessibilityAddTraits(.updatesFrequently)
    }
}

private struct FinishedOverlay: View {
    let summary: PlaySummary
    let world: WorldTheme
    let onPlayAgain: () -> Void
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 18) {
                Text(world.finishedTitle).font(world.titleFont).foregroundStyle(world.text)
                StarRow(earned: summary.stars, theme: world, size: 54)
                Text(GameText.finished(stars: summary.stars)).font(world.bodyFont).foregroundStyle(world.secondaryText)
                HStack(spacing: 14) {
                    Button(GameText.again, action: onPlayAgain).buttonStyle(WorldButtonStyle(theme: world, prominent: false))
                    Button(GameText.backToSongs, action: onClose).buttonStyle(WorldButtonStyle(theme: world))
                }
                .padding(.top, 6)
            }
            .padding(36)
            .background(Color(hex: world.id == .frostspire ? 0x1D2252 : 0x030814, opacity: 0.8))
            .worldSurface(world, highlighted: true)
        }
    }
}

/// How far through the song, as a slim bar in the world's colours.
private struct ProgressBar: View {
    let fraction: Double
    let world: WorldTheme

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(world.text.opacity(0.18))
                Capsule().fill(LinearGradient(colors: [world.accent, world.accentGlow], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(8, geo.size.width * fraction))
                    .animation(.easeOut(duration: 0.3), value: fraction)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(fraction * 100)) percent")
    }
}
