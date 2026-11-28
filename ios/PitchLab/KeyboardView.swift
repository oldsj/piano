import PitchKit
import SwiftUI

/// The keyboard drawn like the real one: the profile's keys, F to F on the Remie, with mini-key
/// proportions. White keys first, black keys on top.
struct KeyboardView: View {
    let profile: KeyboardProfile
    /// Keys to light, with how strongly (0...1).
    var lit: [Int: Double] = [:]
    /// Keys the player is asked to press (outlined).
    var expected: Set<Int> = []
    /// The key a wait-mode test waits for.
    var target: Int?
    var onTap: ((Int) -> Void)?

    private var whites: [Int] { profile.notes.filter { !Note.isBlackKey($0) } }

    var body: some View {
        GeometryReader { geo in
            let whiteWidth = geo.size.width / CGFloat(whites.count)
            let height = min(geo.size.height, whiteWidth * 4.6)
            let blackWidth = whiteWidth * 0.62
            ZStack(alignment: .topLeading) {
                ForEach(Array(whites.enumerated()), id: \.element) { index, note in
                    key(note, black: false)
                        .frame(width: whiteWidth - 1.5, height: height)
                        .offset(x: CGFloat(index) * whiteWidth + 0.75)
                }
                ForEach(profile.notes.filter(Note.isBlackKey), id: \.self) { note in
                    let below = whites.firstIndex(of: note - 1) ?? 0
                    key(note, black: true)
                        .frame(width: blackWidth, height: height * 0.62)
                        .offset(x: CGFloat(below + 1) * whiteWidth - blackWidth / 2)
                }
            }
            .frame(width: geo.size.width, height: height, alignment: .topLeading)
        }
        .aspectRatio(CGFloat(whites.count) / 4.6, contentMode: .fit)
    }

    @ViewBuilder
    private func key(_ note: Int, black: Bool) -> some View {
        let strength = lit[note] ?? 0
        let base: Color = black ? .black : .white
        let isExpected = expected.contains(note)
        let isTarget = target == note
        ZStack(alignment: .bottom) {
            UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4)
                .fill(base)
            UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4)
                .fill(Color.accentColor.opacity(0.25 + 0.75 * strength))
                .opacity(strength > 0 ? 1 : 0)
            UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4)
                .strokeBorder(
                    isExpected ? Color.orange : (isTarget ? Color.green : Color.gray.opacity(0.5)),
                    lineWidth: isExpected || isTarget ? 3 : 1)
            if !black, Note.name(note).hasPrefix("C") && !Note.name(note).hasPrefix("C#") || strength > 0 || isTarget {
                Text(Note.name(note))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(strength > 0.5 ? Color.white : Color.gray)
                    .padding(.bottom, 4)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onTap?(note) }
        .accessibilityLabel(Note.name(note))
    }
}
