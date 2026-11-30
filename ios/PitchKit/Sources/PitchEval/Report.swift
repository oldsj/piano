import Foundation
import PitchKit

/// The go/no-go bars from the plan. Tuned once the data has been heard.
public struct Bars: Sendable {
    public var rightAccepted = 0.98
    public var wrongAccepted = 0.02
    public var openSet = 0.95
    public var latencyMs = 80.0
    public init() {}
}

public enum Printer {
    public static func render(_ report: Report, bars: Bars = Bars()) -> String {
        var out: [String] = []
        let profile = report.profile
        out.append("PitchKit listening report: \(profile.displayName) (\(Note.name(profile.lowestNote))-\(Note.name(profile.highestNote)))")
        out.append("")
        out.append("Takes")
        for t in report.takes {
            out.append("  \(pad(t.name, 28)) \(pad(t.kind.rawValue, 14)) \(pad(t.room.rawValue, 6)) script \(t.scripted), found \(t.found)")
        }
        if report.takes.isEmpty { out.append("  none") }

        for room in Room.allCases {
            guard let m = report.rooms[room] else { continue }
            out.append("")
            out.append("== \(room.rawValue) room: \(m.presses) scripted presses, \(m.missedOnsets) missed, \(m.extraOnsets) extra (\(m.extraOnsetsPerPress.map { String(format: "%.2f", $0) } ?? "no data") per press)")
            out.append("Wait mode (is the expected key the one pressed?)")
            out.append("  right key accepted        \(pct(m.rightAccepted))   bar >= \(bars.rightAccepted * 100)%")
            out.append("  wrong key accepted (script) \(pct(m.scriptedWrongAccepted))   bar <= \(bars.wrongAccepted * 100)%")
            out.append("  wrong key counted as a miss \(pct(m.scriptedWrongCaught))   (the game ignores a wrong key that is unsure or has a soft attack; that is allowed)")
            out.append("  wrong key accepted (every press against its confusable keys) \(pct(m.derivedWrongTotal))")
            for kind in Confusion.allCases {
                if let t = m.derivedWrongAccepted[kind] { out.append("      \(pad(kind.rawValue, 16)) \(pct(t))") }
            }
            out.append("  right key + a neighbour   \(pct(m.accidentAccepted))   (accepted is the kinder answer)")
            out.append("Open set (which key was it?)")
            out.append("  single keys named right   \(pct(m.openSet))   bar >= \(bars.openSet * 100)%")
            let worst = m.perKey.filter { $0.value.tally.tries > 0 }
                .sorted {
                    ($0.value.tally.rate ?? 1, $0.key) < ($1.value.tally.rate ?? 1, $1.key)
                }
                .prefix(6)
            out.append("  worst keys:")
            for (note, r) in worst where (r.tally.rate ?? 1) < 1 {
                let instead = r.heardInstead.sorted { $0.value > $1.value }.prefix(2)
                    .map { "\(Note.name($0.key)) x\($0.value)" }.joined(separator: ", ")
                let hint = octaveHint(note: note, heard: r.heardInstead)
                out.append("    \(pad(Note.name(note), 4)) \(pct(r.tally))  heard instead: \(instead.isEmpty ? "nothing" : instead)\(r.missed > 0 ? ", \(r.missed) not heard" : "")\(hint)")
            }
            if worst.allSatisfy({ ($0.value.tally.rate ?? 1) >= 1 }) { out.append("    none: every key was right") }
        }

        out.append("")
        out.append("Latency")
        out.append("  detector (audio time, press to first answer): \(percentiles(report.provisionalLatenciesMs))")
        out.append("  live on the iPad (press to result on screen thread): \(percentiles(report.liveLatenciesMs))   bar < \(Int(bars.latencyMs)) ms")

        if !report.warnings.isEmpty {
            out.append("")
            out.append("Warnings")
            for w in report.warnings { out.append("  \(w)") }
        }

        out.append("")
        out.append("Go / no-go (the plan's bars; the family-room recording decides wait mode)")
        for line in verdicts(report, bars: bars) { out.append("  \(line)") }
        return out.joined(separator: "\n")
    }

    public static func verdicts(_ report: Report, bars: Bars = Bars()) -> [String] {
        var lines: [String] = []
        func check(_ label: String, _ t: Tally, passes: (Double) -> Bool) {
            guard let r = t.rate else { lines.append("NO DATA  \(label)"); return }
            lines.append("\(passes(r) ? "PASS   " : "FAIL   ")  \(label): \(pct(t))")
        }
        for room in Room.allCases {
            guard let m = report.rooms[room] else { lines.append("NO DATA  \(room.rawValue) room"); continue }
            check("\(room.rawValue): right keys accepted", m.rightAccepted) { $0 >= bars.rightAccepted }
            var wrong = m.scriptedWrongAccepted
            wrong.tries += m.derivedWrongTotal.tries
            wrong.hits += m.derivedWrongTotal.hits
            check("\(room.rawValue): wrong keys accepted", wrong) { $0 <= bars.wrongAccepted }
            check("\(room.rawValue): single keys named", m.openSet) { $0 >= bars.openSet }
        }
        if report.liveLatenciesMs.isEmpty {
            lines.append("NO DATA  live latency (no live latencies in the sidecars)")
        } else {
            let p95 = percentile(report.liveLatenciesMs, 0.95)
            lines.append("\(p95 < bars.latencyMs ? "PASS   " : "FAIL   ")  live latency p95 \(Int(p95)) ms")
        }
        return lines
    }

    /// An octave mistake is the failure the harmonic check is there to prevent: say so.
    private static func octaveHint(note: Int, heard: [Int: Int]) -> String {
        let octave = heard.filter { abs($0.key - note) == 12 }.values.reduce(0, +)
        return octave > 0 ? "  (\(octave) octave error\(octave == 1 ? "" : "s"))" : ""
    }

    static func pct(_ t: Tally) -> String {
        guard let r = t.rate else { return "no data" }
        return String(format: "%5.1f%% (%d/%d)", r * 100, t.hits, t.tries)
    }

    static func pad(_ s: String, _ n: Int) -> String {
        s.count >= n ? s : s + String(repeating: " ", count: n - s.count)
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        let s = values.sorted()
        guard !s.isEmpty else { return 0 }
        return s[min(s.count - 1, Int(Double(s.count - 1) * p))]
    }

    static func percentiles(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "no data" }
        return String(format: "median %.0f ms, p95 %.0f ms, worst %.0f ms (%d presses)",
            percentile(values, 0.5), percentile(values, 0.95), values.max() ?? 0, values.count)
    }
}
