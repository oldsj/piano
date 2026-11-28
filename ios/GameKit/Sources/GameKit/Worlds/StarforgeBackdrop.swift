import SwiftUI

/// Starforge: a deep-blue sky over a ring-world, orange glow on the horizon, drifting embers.
/// Everything is drawn here; there are no image files.
struct StarforgeBackdrop: View {
    private static let stars = ParticleField(count: 150, seed: 11, speed: -0.002...(-0.0005), size: 0.5...1.9)
    private static let embers = ParticleField(count: 26, seed: 29, speed: -0.07 ... -0.025, size: 1.2...3.2, sway: 0.01...0.03)

    var body: some View {
        ZStack {
            // The still layer redraws only when the size changes.
            Canvas { context, size in Self.drawScene(&context, size: size) }
            TimelineView(.animation) { timeline in
                Canvas { context, size in
                    Self.drawParticles(&context, size: size, t: timeline.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .accessibilityHidden(true)
    }

    static func drawScene(_ context: inout GraphicsContext, size: CGSize) {
        let w = size.width, h = size.height
        let theme = WorldTheme.starforge
        context.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: theme.backgroundTop, location: 0), .init(color: Color(hex: 0x07183A), location: 0.5),
                    .init(color: theme.backgroundBottom, location: 1),
                ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))

        // A warm glow where the ring meets the horizon.
        context.fill(
            Path(ellipseIn: CGRect(x: w * 0.1, y: h * 0.45, width: w * 1.1, height: h * 0.9)),
            with: .radialGradient(
                Gradient(colors: [Color(hex: 0xFF8A2B, opacity: 0.38), Color(hex: 0xFF8A2B, opacity: 0)]),
                center: CGPoint(x: w * 0.66, y: h * 0.86), startRadius: 0, endRadius: w * 0.5))

        // The ring-world: a huge band curving across the lower sky, seen at a slant.
        let cx = w * 0.62, cy = h * 1.12
        let outer = CGRect(x: cx - w * 0.98, y: cy - h * 0.78, width: w * 1.96, height: h * 1.56)
        let inner = outer.insetBy(dx: w * 0.07, dy: h * 0.075)
        var band = Path()
        band.addEllipse(in: outer)
        band.addEllipse(in: inner)
        context.fill(
            band,
            with: .linearGradient(
                Gradient(colors: [Color(hex: 0x2FD0C0, opacity: 0.85), Color(hex: 0x1B7FA8, opacity: 0.9), Color(hex: 0xFF8A2B, opacity: 0.95)]),
                startPoint: CGPoint(x: 0, y: h * 0.55), endPoint: CGPoint(x: w, y: h * 0.9)),
            style: FillStyle(eoFill: true))
        // The ring's structure: ribs along it, and a bright inner edge.
        context.stroke(
            Path(ellipseIn: outer.insetBy(dx: w * 0.035, dy: h * 0.037)),
            with: .color(Color(hex: 0x031014, opacity: 0.55)), style: StrokeStyle(lineWidth: h * 0.02, dash: [3, 14]))
        context.stroke(Path(ellipseIn: inner), with: .color(Color(hex: 0xBFFFF4, opacity: 0.8)), lineWidth: 1.5)
        context.stroke(Path(ellipseIn: outer), with: .color(Color(hex: 0xBFFFF4, opacity: 0.5)), lineWidth: 1)
        // The shadow the ring's far side casts on its near side.
        context.fill(
            Path(CGRect(x: 0, y: h * 0.95, width: w, height: h * 0.05)),
            with: .color(theme.backgroundBottom.opacity(0.0)))

        // A dark world with a thin bright atmosphere, low on the left.
        let planet = CGRect(x: -w * 0.28, y: h * 0.86, width: w * 0.8, height: w * 0.8)
        context.fill(
            Path(ellipseIn: planet.insetBy(dx: -10, dy: -10)),
            with: .radialGradient(Gradient(colors: [Color(hex: 0x2FD0C0, opacity: 0.0), Color(hex: 0x2FD0C0, opacity: 0.55)]),
                                  center: CGPoint(x: planet.midX, y: planet.midY), startRadius: planet.width * 0.46, endRadius: planet.width * 0.53))
        context.fill(Path(ellipseIn: planet), with: .color(Color(hex: 0x030814)))

        // A faint armour-plate grid across the top, like a visor.
        var grid = Path()
        let step = max(60, w / 18)
        var x = -step
        while x < w + step {
            grid.move(to: CGPoint(x: x, y: 0))
            grid.addLine(to: CGPoint(x: x + step * 0.5, y: h * 0.16))
            grid.addLine(to: CGPoint(x: x + step, y: 0))
            x += step
        }
        context.stroke(grid, with: .color(Color(hex: 0x2FD0C0, opacity: 0.07)), lineWidth: 1)
    }

    static func drawParticles(_ context: inout GraphicsContext, size: CGSize, t: Double) {
        for p in stars.particles {
            let (x, y) = ParticleField.position(p, at: t)
            let twinkle = 0.55 + 0.45 * sin(t * (0.6 + p.tint) + p.twinkle)
            let r = p.size
            context.fill(
                Path(ellipseIn: CGRect(x: x.truncatingRemainder(dividingBy: 1) * size.width - r, y: y * size.height * 0.8 - r, width: r * 2, height: r * 2)),
                with: .color(Color.white.opacity(0.35 + 0.55 * twinkle * (p.size > 1.4 ? 1 : 0.7))))
        }
        for p in embers.particles {
            let (x, y) = ParticleField.position(p, at: t)
            let fade = sin(y * .pi)
            let r = p.size
            let rect = CGRect(x: x * size.width - r, y: y * size.height - r, width: r * 2, height: r * 2)
            context.fill(Path(ellipseIn: rect.insetBy(dx: -r, dy: -r)), with: .color(Color(hex: 0xFF8A2B, opacity: 0.12 * fade)))
            context.fill(Path(ellipseIn: rect), with: .color((p.tint > 0.6 ? Color(hex: 0xFFC27A) : Color(hex: 0xFF8A2B)).opacity(0.8 * fade)))
        }
    }
}
