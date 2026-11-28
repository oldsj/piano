import Foundation

/// How tall and wide the keys are drawn. All measures are relative to one white key's width.
public struct KeyProportions: Equatable, Sendable {
    /// White key height divided by its width.
    public var whiteAspect: Double
    /// Black key width divided by a white key's width.
    public var blackWidth: Double
    /// Black key height divided by the white key's height.
    public var blackHeight: Double

    public init(whiteAspect: Double, blackWidth: Double, blackHeight: Double) {
        self.whiteAspect = whiteAspect
        self.blackWidth = blackWidth
        self.blackHeight = blackHeight
    }

    /// A mini keyboard: narrow, short keys, with black keys about as wide as a white key's
    /// half. (Measured from the product photos' proportions; adjust when a real one is to hand.)
    public static let mini = KeyProportions(whiteAspect: 3.6, blackWidth: 0.58, blackHeight: 0.62)
    /// A full-size piano.
    public static let standard = KeyProportions(whiteAspect: 6.2, blackWidth: 0.58, blackHeight: 0.64)
}

/// Where each key sits, in units of one white key's width. Pure geometry: no drawing.
public struct KeyboardLayout: Equatable, Sendable {
    public struct Key: Equatable, Sendable, Identifiable {
        public var note: Int
        public var isBlack: Bool
        /// Left edge, in white-key widths from the keyboard's left edge.
        public var x: Double
        public var width: Double
        public var id: Int { note }
        public var midX: Double { x + width / 2 }
    }

    public let range: KeyboardRange
    public let proportions: KeyProportions
    /// White keys first, then black keys: the order to draw them in.
    public let keys: [Key]
    /// Total width in white-key widths.
    public let width: Double
    public let whiteKeyCount: Int

    public init(range: KeyboardRange, proportions: KeyProportions = .mini) {
        self.range = range
        self.proportions = proportions
        var whites: [Key] = []
        var blacks: [Key] = []
        var whiteIndex = 0
        for note in range.lowest...range.highest {
            if NoteName.isBlack(note) {
                // Centred on the line between the white keys either side, which is where the
                // next white key starts.
                let w = proportions.blackWidth
                blacks.append(Key(note: note, isBlack: true, x: Double(whiteIndex) - w / 2, width: w))
            } else {
                whites.append(Key(note: note, isBlack: false, x: Double(whiteIndex), width: 1))
                whiteIndex += 1
            }
        }
        self.whiteKeyCount = whiteIndex
        // A range that starts or ends on a black key leaves half of it outside the white keys.
        let minX = min(0, blacks.map(\.x).min() ?? 0)
        let maxX = max(Double(whiteIndex), blacks.map { $0.x + $0.width }.max() ?? 0)
        let shift = -minX
        self.width = maxX - minX
        self.keys = (whites + blacks).map { var k = $0; k.x += shift; return k }
    }

    public func key(for note: Int) -> Key? {
        guard range.contains(note) else { return nil }
        return keys.first { $0.note == note }
    }

    /// The height of the keyboard for a given width in points.
    public func height(forWidth points: Double) -> Double {
        points / width * proportions.whiteAspect
    }
}
