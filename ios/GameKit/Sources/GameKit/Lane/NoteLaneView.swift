import SwiftUI

/// Notes falling onto the keyboard, Simply Piano style. In wait mode they stop when the next
/// note is on its key and wait there.
///
/// The lane draws in one `Canvas` driven by a `TimelineView(.animation)`, so it redraws once per
/// display frame (120 Hz on ProMotion) with nothing else in the view tree changing.
public struct NoteLaneView: View {
    let song: Song
    let layout: KeyboardLayout
    /// The beat of the notes wait mode is waiting for now.
    let currentBeat: Double
    let palette: LanePalette
    let showNoteNames: Bool
    /// How many beats are visible above the keys; nil follows the lane's height.
    let visibleBeats: Double?

    @State private var scroller = LaneScroller()

    public init(
        song: Song, layout: KeyboardLayout, currentBeat: Double, palette: LanePalette,
        showNoteNames: Bool = true, visibleBeats: Double? = nil
    ) {
        self.song = song
        self.layout = layout
        self.currentBeat = currentBeat
        self.palette = palette
        self.showNoteNames = showNoteNames
        self.visibleBeats = visibleBeats
    }

    public var body: some View {
        let names = Array(Set(song.notes.map(\.pitch))).sorted()
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let playhead = scroller.advance(
                    to: timeline.date.timeIntervalSinceReferenceDate, target: currentBeat,
                    beatsPerSecond: song.tempo / 60)
                draw(&context, size: size, playhead: playhead, time: timeline.date.timeIntervalSinceReferenceDate)
            } symbols: {
                ForEach(names, id: \.self) { pitch in
                    Text(NoteName.letter(pitch))
                        .font(.system(size: 14, weight: .heavy, design: .rounded))
                        .foregroundStyle(palette.label)
                        .tag(pitch)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize, playhead: Double, time: TimeInterval) {
        let unit = size.width / layout.width
        let visibleBeats = self.visibleBeats ?? LaneScale.visibleBeats(forHeight: size.height)
        let ppb = size.height / visibleBeats
        // The bottom edge of the lane is where a note is on its key.
        func y(_ beat: Double) -> CGFloat { size.height - CGFloat(beat - playhead) * ppb }

        // Key columns.
        for key in layout.keys where !key.isBlack {
            let r = CGRect(x: key.x * unit, y: 0, width: unit, height: size.height)
            context.stroke(Path { $0.move(to: CGPoint(x: r.minX, y: 0)); $0.addLine(to: CGPoint(x: r.minX, y: size.height)) },
                           with: .color(palette.guide.opacity(0.14)), lineWidth: 0.75)
        }
        for key in layout.keys where key.isBlack {
            let r = CGRect(x: key.x * unit, y: 0, width: key.width * unit, height: size.height)
            context.fill(Path(r), with: .color(.black.opacity(0.07)))
        }

        // Bar lines.
        let beatsPerBar = Double(song.timeSignature.beats)
        var bar = song.pickup
        while bar <= playhead + visibleBeats + 0.01 {
            let by = y(bar)
            if by > -2 && by < size.height + 2 {
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: by)); $0.addLine(to: CGPoint(x: size.width, y: by)) },
                               with: .color(palette.guide.opacity(0.22)), style: StrokeStyle(lineWidth: 1, dash: [6, 6]))
            }
            bar += beatsPerBar
        }

        // Notes.
        let pulse = 0.5 + 0.5 * sin(time * 4)
        for note in song.notes {
            let top = y(note.end), bottom = y(note.start)
            guard bottom > -10, top < size.height + 40, let key = layout.key(for: note.pitch) else { continue }
            let gap: CGFloat = 3
            let width = (key.isBlack ? key.width : 1) * unit - gap * 2
            let rect = CGRect(
                x: key.x * unit + (key.isBlack ? 0 : gap), y: top + 2, width: max(width, 4),
                height: max(bottom - top - 4, 14))
            let isCurrent = abs(note.start - currentBeat) < SongValidator.tolerance
            let isPlayed = note.start < currentBeat - SongValidator.tolerance
            let corner = min(10, rect.width / 3)
            let body = Path(roundedRect: rect, cornerRadius: corner)

            if isPlayed {
                let fade = max(0, min(1, 1 - Double(bottom - size.height) / 50))
                context.opacity = 0.55 * fade
                context.fill(body, with: .color(palette.played))
                context.opacity = 1
                continue
            }
            if isCurrent {
                let glow = Path(roundedRect: rect.insetBy(dx: -4, dy: -4), cornerRadius: corner + 4)
                context.fill(glow, with: .color(palette.target.opacity(0.18 + 0.2 * pulse)))
            }
            let fill = Gradient(colors: isCurrent ? [palette.target, palette.note] : [palette.note, palette.noteDeep])
            context.fill(body, with: .linearGradient(fill, startPoint: CGPoint(x: rect.midX, y: rect.minY), endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
            context.stroke(body, with: .color(.white.opacity(isCurrent ? 0.9 : 0.35)), lineWidth: isCurrent ? 2 : 1)
            if showNoteNames, rect.height >= 22, rect.width >= 14, let label = context.resolveSymbol(id: note.pitch) {
                context.draw(label, at: CGPoint(x: rect.midX, y: rect.maxY - 13), anchor: .center)
            }
        }

        // The line the notes land on.
        let landing = Path(CGRect(x: 0, y: size.height - 3, width: size.width, height: 3))
        context.fill(landing, with: .linearGradient(
            Gradient(colors: [palette.hitLine.opacity(0), palette.hitLine, palette.hitLine.opacity(0)]),
            startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
    }
}

/// Holds the eased playhead between frames. A reference type: the canvas moves it as it draws.
@MainActor
final class LaneScroller {
    private var playhead = LanePlayhead()

    func advance(to time: TimeInterval, target: Double, beatsPerSecond: Double) -> Double {
        playhead.advance(to: time, target: target, beatsPerSecond: beatsPerSecond)
    }
}

/// How much of the song the lane shows. A tall lane (an iPad held upright) shows more beats
/// instead of stretching the same few, so a note is about the same size in either orientation.
public enum LaneScale {
    /// Points of lane height per beat, about.
    public static let pointsPerBeat = 62.0

    public static func visibleBeats(forHeight height: Double) -> Double {
        min(10, max(4, (height / pointsPerBeat).rounded()))
    }
}
