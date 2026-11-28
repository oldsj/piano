import SwiftUI

/// Frostspire: a twilight sky over mountains, an ice castle on the highest one, snowfall and
/// glints. Everything is drawn here; there are no image files.
struct FrostspireBackdrop: View {
    private static let snowFar = ParticleField(count: 70, seed: 5, speed: 0.025...0.05, size: 0.8...1.6, sway: 0.004...0.012)
    private static let snowNear = ParticleField(count: 36, seed: 17, speed: 0.07...0.13, size: 1.8...3.6, sway: 0.01...0.03)
    private static let glints = ParticleField(count: 18, seed: 41, speed: 0...0, size: 5...11)

    var body: some View {
        ZStack {
            Canvas { context, size in Self.drawScene(&context, size: size) }
            TimelineView(.animation) { timeline in
                Canvas { context, size in
                    Self.drawParticles(&context, size: size, t: timeline.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// A ridge line from deterministic noise. `base` is the mean height as a fraction of the
    /// scene, `amplitude` how far it wanders. With `peak`, one steep mountain rises to its apex.
    private static func ridge(
        width: CGFloat, height: CGFloat, base: Double, amplitude: Double, seed: UInt64,
        peak: (x: Double, apexY: Double)? = nil
    ) -> [CGPoint] {
        var rng = SplitMix64(seed: seed)
        let n = 40
        let a = Double.random(in: 0...6, using: &rng), b = Double.random(in: 0...6, using: &rng)
        return (0...n).map { i in
            let u = Double(i) / Double(n)
            let v = 0.5 + 0.28 * sin(u * 7 + a) + 0.2 * sin(u * 17 + b) + 0.1 * sin(u * 31 + a * b)
            var y = base - amplitude * v
            if let peak {
                // A steep cone with a slightly ragged flank.
                let cone = peak.apexY + abs(u - peak.x) * (1.25 + 0.15 * sin(u * 40))
                y = min(y, cone)
            }
            return CGPoint(x: u * Double(width), y: y * Double(height))
        }
    }

    /// A band of snow along the high parts of a ridge.
    private static func snowCap(_ pts: [CGPoint], below limit: CGFloat, thickness: CGFloat) -> Path {
        var path = Path()
        var run: [Int] = []
        func flush() {
            guard run.count > 1 else { run = []; return }
            path.move(to: pts[run[0]])
            for i in run.dropFirst() { path.addLine(to: pts[i]) }
            for (k, i) in run.enumerated().reversed() {
                // Thick in the middle of a run, thinning to nothing where it meets bare rock.
                let taper = sin(Double.pi * (Double(k) + 0.5) / Double(run.count))
                let wobble = 0.6 + 0.4 * abs(sin(Double(i) * 2.3))
                path.addLine(to: CGPoint(x: pts[i].x, y: pts[i].y + thickness * CGFloat(wobble * taper) * 2))
            }
            path.closeSubpath()
            run = []
        }
        for (i, pt) in pts.enumerated() {
            if pt.y < limit { run.append(i) } else { flush() }
        }
        flush()
        return path
    }

    static func drawScene(_ context: inout GraphicsContext, size: CGSize) {
        let w = size.width, h = size.height
        // Twilight: deep indigo overhead, pale ice at the horizon.
        context.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: Color(hex: 0x181B47), location: 0), .init(color: Color(hex: 0x3B4491), location: 0.32),
                    .init(color: Color(hex: 0x86A5E0), location: 0.62), .init(color: Color(hex: 0xDCEBFB), location: 0.92),
                ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
        // A violet and teal ribbon of light.
        var aurora = Path()
        aurora.move(to: CGPoint(x: -20, y: h * 0.22))
        aurora.addCurve(to: CGPoint(x: w * 0.55, y: h * 0.16), control1: CGPoint(x: w * 0.15, y: h * 0.06), control2: CGPoint(x: w * 0.35, y: h * 0.3))
        aurora.addCurve(to: CGPoint(x: w + 20, y: h * 0.12), control1: CGPoint(x: w * 0.75, y: h * 0.02), control2: CGPoint(x: w * 0.9, y: h * 0.2))
        aurora.addLine(to: CGPoint(x: w + 20, y: h * 0.3))
        aurora.addCurve(to: CGPoint(x: -20, y: h * 0.4), control1: CGPoint(x: w * 0.8, y: h * 0.22), control2: CGPoint(x: w * 0.3, y: h * 0.5))
        aurora.closeSubpath()
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: min(w, h) * 0.04))
            layer.fill(aurora, with: .linearGradient(
                Gradient(colors: [Color(hex: 0xB9A6FF, opacity: 0.0), Color(hex: 0xB9A6FF, opacity: 0.4), Color(hex: 0x7FE8E0, opacity: 0.28)]),
                startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: w, y: h * 0.4)))
        }

        // Mountains, far to near. The castle stands on the highest peak of the middle layer.
        struct Layer {
            var base, amplitude: Double
            var seed: UInt64
            var top, bottom: UInt32
            var peak: (x: Double, apexY: Double)?
            var snowLimit: Double
        }
        let layers = [
            Layer(base: 0.72, amplitude: 0.24, seed: 3, top: 0x7D93D2, bottom: 0xBDD3F0, peak: nil, snowLimit: 0.56),
            Layer(base: 0.82, amplitude: 0.26, seed: 8, top: 0x4E60AE, bottom: 0x97B4E6, peak: (0.66, 0.5), snowLimit: 0.66),
            Layer(base: 0.94, amplitude: 0.2, seed: 14, top: 0x2E3884, bottom: 0x6B88CE, peak: nil, snowLimit: 0.72),
        ]
        for l in layers {
            let pts = ridge(width: w, height: h, base: l.base, amplitude: l.amplitude, seed: l.seed, peak: l.peak)
            var path = Path()
            path.move(to: CGPoint(x: 0, y: h))
            for pt in pts { path.addLine(to: pt) }
            path.addLine(to: CGPoint(x: w, y: h))
            path.closeSubpath()
            context.fill(path, with: .linearGradient(
                Gradient(colors: [Color(hex: l.top), Color(hex: l.bottom)]), startPoint: CGPoint(x: 0, y: h * 0.3), endPoint: CGPoint(x: 0, y: h)))
            context.fill(snowCap(pts, below: h * l.snowLimit, thickness: h * 0.03),
                         with: .linearGradient(Gradient(colors: [.white.opacity(0.95), Color(hex: 0xDCE8FA, opacity: 0.8)]),
                                               startPoint: CGPoint(x: 0, y: h * 0.4), endPoint: CGPoint(x: 0, y: h * 0.8)))
            if let peak = l.peak {
                drawCastle(&context, base: CGPoint(x: peak.x * w, y: peak.apexY * h + h * 0.012), unit: min(w, h) * 0.042)
            }
        }
    }

    /// An ice castle: a keep, flanking towers, and spires, with lit arched windows.
    static func drawCastle(_ context: inout GraphicsContext, base: CGPoint, unit u: CGFloat) {
        let ice = Gradient(colors: [Color(hex: 0xF4FAFF), Color(hex: 0xA9C6EE)])
        let shade = Gradient(colors: [Color(hex: 0xC3D7F5), Color(hex: 0x6C86C4)])
        func tower(x: CGFloat, width: CGFloat, height: CGFloat, spire: CGFloat, gradient: Gradient) {
            let body = CGRect(x: base.x + x * u, y: base.y - height * u, width: width * u, height: height * u + u * 0.6)
            context.fill(Path(body), with: .linearGradient(gradient, startPoint: CGPoint(x: body.minX, y: body.minY), endPoint: CGPoint(x: body.maxX, y: body.maxY)))
            var roof = Path()
            roof.move(to: CGPoint(x: body.minX - u * 0.12, y: body.minY))
            roof.addLine(to: CGPoint(x: body.midX, y: body.minY - spire * u))
            roof.addLine(to: CGPoint(x: body.maxX + u * 0.12, y: body.minY))
            roof.closeSubpath()
            context.fill(roof, with: .linearGradient(Gradient(colors: [Color(hex: 0xFFFFFF), Color(hex: 0xB9A6FF)]),
                                                     startPoint: CGPoint(x: body.midX, y: body.minY - spire * u), endPoint: CGPoint(x: body.midX, y: body.minY)))
            let window = CGRect(x: body.midX - u * 0.16, y: body.minY + u * 0.5, width: u * 0.32, height: u * 0.75)
            context.fill(ArchShape().path(in: window), with: .color(Color(hex: 0xFFF1C2, opacity: 0.95)))
        }
        // Back to front.
        tower(x: -2.6, width: 1.1, height: 2.4, spire: 1.6, gradient: shade)
        tower(x: 1.6, width: 1.1, height: 2.8, spire: 1.9, gradient: shade)
        let keep = CGRect(x: base.x - 1.7 * u, y: base.y - 2.2 * u, width: 3.4 * u, height: 2.8 * u)
        context.fill(Path(keep), with: .linearGradient(ice, startPoint: CGPoint(x: keep.minX, y: keep.minY), endPoint: CGPoint(x: keep.maxX, y: keep.maxY)))
        var crenels = Path()
        var cx = keep.minX
        while cx < keep.maxX - u * 0.3 {
            crenels.addRect(CGRect(x: cx, y: keep.minY - u * 0.28, width: u * 0.3, height: u * 0.3))
            cx += u * 0.52
        }
        context.fill(crenels, with: .color(Color(hex: 0xE6F1FF)))
        tower(x: -0.55, width: 1.1, height: 4.3, spire: 2.6, gradient: ice)
        tower(x: -1.9, width: 0.8, height: 3.4, spire: 1.7, gradient: ice)
        tower(x: 1.1, width: 0.8, height: 3.7, spire: 1.9, gradient: ice)
        for i in 0..<3 {
            let win = CGRect(x: keep.minX + u * (0.5 + Double(i) * 1.05), y: keep.minY + u * 0.9, width: u * 0.5, height: u * 1.05)
            context.fill(ArchShape().path(in: win), with: .color(Color(hex: 0xFFEFB5, opacity: 0.92)))
        }
        let gate = CGRect(x: base.x - u * 0.38, y: keep.maxY - u * 1.05, width: u * 0.76, height: u * 1.05)
        context.fill(ArchShape().path(in: gate), with: .color(Color(hex: 0x2B3480)))
    }

    static func drawParticles(_ context: inout GraphicsContext, size: CGSize, t: Double) {
        // Glints on the ice: four-pointed, twinkling in place.
        for p in glints.particles {
            let tw = max(0, sin(t * (0.8 + p.tint) + p.twinkle))
            guard tw > 0.05 else { continue }
            let s = p.size * (0.6 + tw)
            let rect = CGRect(x: (0.12 + p.x * 0.8) * size.width - s / 2, y: (0.18 + p.phase * 0.5) * size.height - s / 2, width: s, height: s)
            context.fill(SparkleShape().path(in: rect), with: .color(.white.opacity(0.35 + 0.6 * tw)))
        }
        for (field, alpha) in [(snowFar, 0.55), (snowNear, 0.9)] {
            for p in field.particles {
                let (x, y) = ParticleField.position(p, at: t)
                let r = p.size
                let rect = CGRect(x: x * size.width - r, y: y * size.height - r, width: r * 2, height: r * 2)
                context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(alpha)))
            }
        }
    }
}
