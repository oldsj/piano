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
    /// Whether the microphone is hearing the player; nil when the game has no listening input.
    let listeningStatus: ListeningStatus?
    let onRetryListening: () -> Void
    let onKeyPress: (Int) -> Void
    let onPlayAgain: () -> Void
    let onClose: () -> Void

    public init(
        session: WaitModeSession, world: WorldTheme, layout: KeyboardLayout,
        stickers: [Int: StickerMark] = [:], showNoteNames: Bool = true, notice: String? = nil,
        listeningStatus: ListeningStatus? = nil, onRetryListening: @escaping () -> Void = {},
        onKeyPress: @escaping (Int) -> Void, onPlayAgain: @escaping () -> Void, onClose: @escaping () -> Void
    ) {
        self.session = session
        self.world = world
        self.layout = layout
        self.stickers = stickers
        self.showNoteNames = showNoteNames
        self.notice = notice
        self.listeningStatus = listeningStatus
        self.onRetryListening = onRetryListening
        self.onKeyPress = onKeyPress
        self.onPlayAgain = onPlayAgain
        self.onClose = onClose
    }

    /// Narrower than this, 22 keys are too small to press: the screen asks for a wider window.
    public static let minimumWidth: Double = 520

    public static func isTooNarrow(width: Double) -> Bool { width < minimumWidth }

    public var body: some View {
        GeometryReader { geo in
            playing
                .overlay {
                    if Self.isTooNarrow(width: geo.size.width) {
                        TurnSidewaysOverlay(world: world, onClose: onClose)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: Self.isTooNarrow(width: geo.size.width))
        }
    }

    private var playing: some View {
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
                Label(GameText.backToSongs, systemImage: "chevron.left").lineLimit(1).fixedSize()
            }
            .buttonStyle(WorldButtonStyle(theme: world, prominent: false))
            VStack(alignment: .leading, spacing: 2) {
                Text(session.song.title).font(world.titleFont).foregroundStyle(world.text).lineLimit(1).minimumScaleFactor(0.6)
                Text(notice ?? phraseLabel).font(.footnote).foregroundStyle(world.secondaryText)
            }
            Spacer()
            if let listeningStatus {
                ListeningIndicator(status: listeningStatus, world: world, onRetry: onRetryListening)
            }
            ProgressBar(fraction: Double(session.engine.stepIndex) / Double(max(session.engine.steps.count, 1)), world: world)
                .frame(minWidth: 60, maxWidth: 180).frame(height: 8)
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

/// Shown when the window is too narrow to play in: calm, and the way out is one button.
private struct TurnSidewaysOverlay: View {
    let world: WorldTheme
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.72)).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "ipad.landscape").font(.system(size: 54)).foregroundStyle(world.accent)
                Text(GameText.turnSideways).font(world.titleFont).foregroundStyle(world.text)
                    .multilineTextAlignment(.center)
                Text(GameText.turnSidewaysDetail).font(.callout).foregroundStyle(world.secondaryText)
                    .multilineTextAlignment(.center)
                Button(GameText.backToSongs, action: onClose).buttonStyle(WorldButtonStyle(theme: world, prominent: false))
            }
            .padding(28)
            .frame(maxWidth: 340)
            .worldSurface(world)
        }
        .accessibilityElement(children: .contain)
    }
}

/// A small pill: is the iPad hearing the keyboard? With one tap to try again when it is not.
struct ListeningIndicator: View {
    let status: ListeningStatus
    let world: WorldTheme
    let onRetry: () -> Void

    private var text: String {
        switch status {
        case .listening: "Listening"
        case .paused: "Paused"
        case .notListening: "Not listening"
        }
    }

    private var symbol: String {
        switch status {
        case .listening: "mic.fill"
        case .paused: "pause.circle"
        case .notListening: "mic.slash.fill"
        }
    }

    private var needsRetry: Bool {
        if case .listening = status { false } else { true }
    }

    var body: some View {
        HStack(spacing: 8) {
            Label(text, systemImage: symbol).lineLimit(1).font(.footnote.weight(.semibold))
                .foregroundStyle(status == .listening ? world.accent : world.secondaryText)
            if needsRetry {
                Button("Try again", action: onRetry)
                    .font(.footnote.weight(.semibold)).buttonStyle(.plain).foregroundStyle(world.text)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(world.accent.opacity(0.35)))
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(needsRetry ? "\(text). Double tap to try again." : text)
    }
}
