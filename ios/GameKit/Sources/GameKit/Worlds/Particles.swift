import Foundation

/// A tiny deterministic random generator, so the same scene draws the same every time and no
/// frame allocates.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Particles whose position is a pure function of time: no state to keep between frames.
struct ParticleField {
    struct Particle {
        /// 0...1 across the scene.
        var x: Double
        /// Where in the fall it starts, 0...1.
        var phase: Double
        /// Scene heights per second (negative rises).
        var speed: Double
        var size: Double
        var sway: Double
        var swayRate: Double
        var twinkle: Double
        var tint: Double
    }

    let particles: [Particle]

    init(count: Int, seed: UInt64, speed: ClosedRange<Double>, size: ClosedRange<Double>, sway: ClosedRange<Double> = 0...0) {
        var rng = SplitMix64(seed: seed)
        particles = (0..<count).map { _ in
            Particle(
                x: .random(in: 0...1, using: &rng), phase: .random(in: 0...1, using: &rng),
                speed: .random(in: speed, using: &rng), size: .random(in: size, using: &rng),
                sway: .random(in: sway, using: &rng), swayRate: .random(in: 0.3...1.1, using: &rng),
                twinkle: .random(in: 0...(2 * .pi), using: &rng), tint: .random(in: 0...1, using: &rng))
        }
    }

    /// Position as fractions of the scene, wrapped so it loops forever.
    static func position(_ p: Particle, at t: Double) -> (x: Double, y: Double) {
        var y = (p.phase + t * p.speed).truncatingRemainder(dividingBy: 1)
        if y < 0 { y += 1 }
        let x = p.x + sin(t * p.swayRate + p.twinkle) * p.sway
        return (x, y)
    }
}
