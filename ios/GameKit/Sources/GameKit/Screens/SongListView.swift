import SwiftUI

/// The songs a player can play, as missions or rooms, with stars and what is still locked.
public struct SongListView: View {
    let player: Player
    let world: WorldTheme
    let songs: [Song]
    let onSelect: (Song) -> Void

    public init(player: Player, world: WorldTheme, songs: [Song], onSelect: @escaping (Song) -> Void) {
        self.player = player
        self.world = world
        self.songs = songs
        self.onSelect = onSelect
    }

    private var order: [String] { songs.map(\.id) }
    private var totalStars: Int { songs.reduce(0) { $0 + player.stars(for: $1.id) } }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(world.name.uppercased())
                        .font(.caption.weight(.bold)).tracking(3).foregroundStyle(world.accent)
                    Text(world.songNounPluralCapitalized).font(.system(size: 44, weight: .bold, design: world.id == .frostspire ? .serif : .default).width(world.id == .starforge ? .expanded : .standard))
                        .foregroundStyle(world.text)
                    HStack(spacing: 8) {
                        Circle().fill(player.color.color).frame(width: 12, height: 12)
                        Text(player.name).foregroundStyle(world.text)
                        Text("·").foregroundStyle(world.secondaryText)
                        Text("\(totalStars) of \(songs.count * 3) stars").foregroundStyle(world.secondaryText)
                    }
                    .font(world.bodyFont)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 330), spacing: 16)], spacing: 16) {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                        let open = player.isUnlocked(songID: song.id, in: order)
                        Button { onSelect(song) } label: {
                            SongCard(song: song, number: index + 1, stars: player.stars(for: song.id), open: open, world: world)
                        }
                        .buttonStyle(.plain)
                        .disabled(!open)
                    }
                }
            }
            .padding(28)
        }
    }
}

private struct SongCard: View {
    let song: Song
    let number: Int
    let stars: Int
    let open: Bool
    let world: WorldTheme

    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                badgeShape.fill(open ? world.accent.opacity(0.22) : world.secondaryText.opacity(0.1))
                badgeShape.stroke(open ? world.accent : world.secondaryText.opacity(0.4), lineWidth: 1.5)
                if open {
                    Text("\(number)").font(.system(size: 24, weight: .bold, design: .rounded)).foregroundStyle(world.text)
                } else {
                    Image(systemName: "lock.fill").foregroundStyle(world.secondaryText)
                }
            }
            .frame(width: 54, height: 62)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(world.songNounCapitalized) \(number)").font(.caption.weight(.semibold)).tracking(1.5)
                    .foregroundStyle(world.accent.opacity(open ? 1 : 0.5))
                Text(song.title).font(world.titleFont.weight(.semibold)).foregroundStyle(world.text).lineLimit(1).minimumScaleFactor(0.7)
                Text(open ? "\(song.barCount) bars" : GameText.locked)
                    .font(.footnote).foregroundStyle(world.secondaryText)
            }
            Spacer(minLength: 0)
            if open { StarRow(earned: stars, theme: world, size: 20) }
        }
        .padding(18)
        .worldSurface(world, highlighted: open && stars == 0)
        .opacity(open ? 1 : 0.6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var badgeShape: AnyShape {
        world.id == .starforge ? AnyShape(ChamferedRectangle(cut: 10)) : AnyShape(ArchShape(rise: 0.4))
    }
}
