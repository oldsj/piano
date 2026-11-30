import Foundation
import PitchKit

/// A recording and what it should contain.
public struct Recording: Sendable {
    public var name: String
    public var sidecar: TakeSidecar
    public var audio: WAV.Audio

    public init(name: String, sidecar: TakeSidecar, audio: WAV.Audio) {
        self.name = name
        self.sidecar = sidecar
        self.audio = audio
    }
}

/// A count of tries and of successes.
public struct Tally: Sendable, Equatable {
    public var tries = 0
    public var hits = 0
    public init() {}
    public mutating func add(_ hit: Bool) {
        tries += 1
        if hit { hits += 1 }
    }
    public var rate: Double? { tries == 0 ? nil : Double(hits) / Double(tries) }
}

/// How the keys were confused with the expected key in the derived wrong-note test.
public enum Confusion: String, Sendable, CaseIterable {
    case semitone = "a key next door"
    case tone = "two keys away"
    case fifth = "a fifth away"
    case octave = "an octave away"

    static func of(distance d: Int) -> Confusion? {
        switch abs(d) {
        case 1: return .semitone
        case 2: return .tone
        case 7: return .fifth
        case 12: return .octave
        default: return nil
        }
    }
}

public struct KeyResult: Sendable {
    public var tally = Tally()
    /// What was heard instead when it was wrong, most common first.
    public var heardInstead: [Int: Int] = [:]
    public var missed = 0
}

public struct RoomMetrics: Sendable {
    /// Wait mode: the right key was pressed; was it accepted?
    public var rightAccepted = Tally()
    /// Wait mode: a different key was pressed (scripted wrong notes); was it wrongly accepted?
    public var scriptedWrongAccepted = Tally()
    /// Wait mode: every single-key press checked against the keys a child could confuse it with.
    public var derivedWrongAccepted: [Confusion: Tally] = [:]
    /// Wait mode: the expected key plus a neighbour pressed together; was it accepted?
    public var accidentAccepted = Tally()
    /// Open set: the key pressed alone was named correctly.
    public var openSet = Tally()
    public var perKey: [Int: KeyResult] = [:]
    /// Wait mode: a different key was pressed (scripted wrong notes); did the game count a miss?
    /// Ignoring a real wrong key is allowed (see `WaitRule`); this says how often it does.
    public var scriptedWrongCaught = Tally()
    public var presses = 0
    public var missedOnsets = 0
    /// Key presses found that the script does not have. Each is a chance for the game to count a
    /// press twice (a note that rings and is heard again) or to hear a noise as a key.
    public var extraOnsets = 0

    public var extraOnsetsPerPress: Double? { presses == 0 ? nil : Double(extraOnsets) / Double(presses) }

    public var derivedWrongTotal: Tally {
        var t = Tally()
        for v in derivedWrongAccepted.values {
            t.tries += v.tries
            t.hits += v.hits
        }
        return t
    }
}

public struct Report: Sendable {
    public var profile: KeyboardProfile
    public var rooms: [Room: RoomMetrics] = [:]
    public var takes: [(name: String, kind: TakeKind, room: Room, scripted: Int, found: Int)] = []
    /// Audio-time delay between the key press and the first (provisional) answer, ms.
    public var provisionalLatenciesMs: [Double] = []
    /// Press-to-screen delays the iPad measured live, ms.
    public var liveLatenciesMs: [Double] = []
    public var warnings: [String] = []
}

/// Runs the detector over recordings and lines its answers up with the script.
public enum Evaluator {
    public static func load(folder: URL) throws -> (recordings: [Recording], warnings: [String]) {
        var recordings: [Recording] = []
        var warnings: [String] = []
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        let sidecars = (files?.allObjects ?? []).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "json" }
        for json in sidecars.sorted(by: { $0.path < $1.path }) {
            let wav = json.deletingPathExtension().appendingPathExtension("wav")
            do {
                let sidecar = try JSONDecoder().decode(TakeSidecar.self, from: Data(contentsOf: json))
                guard FileManager.default.fileExists(atPath: wav.path) else {
                    warnings.append("\(json.lastPathComponent): no recording next to it")
                    continue
                }
                let audio = try WAV.read(wav)
                recordings.append(
                    Recording(name: wav.deletingPathExtension().lastPathComponent, sidecar: sidecar, audio: audio))
            } catch {
                warnings.append("\(json.lastPathComponent): \(error)")
            }
        }
        return (recordings, warnings)
    }

    public static func evaluate(
        _ recordings: [Recording], profile: KeyboardProfile = .yamahaPSSE30,
        config: AnalysisConfig = AnalysisConfig(), rule: WaitRule = .standard
    ) -> Report {
        var report = Report(profile: recordings.first.map { Self.profile(for: $0.sidecar, base: profile) } ?? profile)
        for rec in recordings {
            var cfg = config
            if abs(rec.audio.sampleRate - Double(cfg.sampleRate)) > 1 {
                report.warnings.append(
                    "\(rec.name): recorded at \(Int(rec.audio.sampleRate)) Hz, not \(Int(cfg.sampleRate)) Hz: skipped")
                continue
            }
            cfg.sampleRate = Float(rec.audio.sampleRate)
            let recProfile = Self.profile(for: rec.sidecar, base: profile)
            if recProfile.lowestNote != report.profile.lowestNote {
                report.warnings.append(
                    "\(rec.name): made with keys \(Note.name(recProfile.lowestNote))-\(Note.name(recProfile.highestNote)), not \(Note.name(report.profile.lowestNote))-\(Note.name(report.profile.highestNote)): per-key numbers mix two octaves")
            }
            let events = StreamingListener.run(profile: recProfile, config: cfg, samples: rec.audio.samples)
            evaluate(rec, events: events, profile: recProfile, rule: rule, into: &report)
        }
        return report
    }

    private static func evaluate(
        _ rec: Recording, events: [ListenEvent], profile: KeyboardProfile, rule: WaitRule,
        into report: inout Report
    ) {
        let room = rec.sidecar.room
        var metrics = report.rooms[room] ?? RoomMetrics()
        let finals = events.filter { $0.stage == .final }.sorted { $0.onsetSample < $1.onsetSample }
        for e in events where e.stage == .provisional {
            report.provisionalLatenciesMs.append(
                Double(e.audioLatencySeconds(sampleRate: Float(rec.audio.sampleRate))) * 1000)
        }
        report.liveLatenciesMs += rec.sidecar.liveLatenciesMs

        let presses = rec.sidecar.presses
        let pairs = align(finals: finals, presses: presses)
        report.takes.append((rec.name, rec.sidecar.kind, room, presses.count, finals.count))
        if presses.count != finals.count {
            report.warnings.append(
                "\(rec.name): script has \(presses.count) key presses, \(finals.count) were found")
        }

        metrics.presses += presses.count
        for (pressIndex, eventIndex) in pairs {
            let press = presses[pressIndex]
            guard let eventIndex else {
                metrics.missedOnsets += 1
                // A missed onset: nothing heard. Right and accident presses count as not
                // accepted; a wrong press counts as correctly not accepted.
                if press.isRight {
                    metrics.rightAccepted.add(false)
                    metrics.openSet.add(false)
                    metrics.perKey[press.expected, default: KeyResult()].tally.add(false)
                    metrics.perKey[press.expected, default: KeyResult()].missed += 1
                } else if press.isWrong {
                    metrics.scriptedWrongAccepted.add(false)
                } else if press.isAccident {
                    metrics.accidentAccepted.add(false)
                }
                continue
            }
            let analysis = finals[eventIndex].analysis
            // What the game does with this answer: the same function the app calls.
            let decisions = rule.decide(analysis, expected: [press.expected])
            let accepted = Self.accepts(decisions, press.expected)
            if press.isWrong { metrics.scriptedWrongCaught.add(decisions.contains { if case .wrong = $0 { true } else { false } }) }
            if press.isRight {
                metrics.rightAccepted.add(accepted)
            } else if press.isWrong {
                metrics.scriptedWrongAccepted.add(accepted)
            } else if press.isAccident {
                metrics.accidentAccepted.add(accepted)
            }
            // A key pressed alone: open set, and the derived confusions.
            if press.played.count == 1 {
                let played = press.played[0]
                let heard = analysis.detection?.note
                metrics.openSet.add(heard == played)
                var key = metrics.perKey[played] ?? KeyResult()
                key.tally.add(heard == played)
                if let heard, heard != played { key.heardInstead[heard, default: 0] += 1 }
                if heard == nil { key.missed += 1 }
                metrics.perKey[played] = key
                for delta in [1, -1, 2, -2, 7, -7, 12, -12] {
                    let other = played + delta
                    guard profile.contains(other), let kind = Confusion.of(distance: delta) else { continue }
                    metrics.derivedWrongAccepted[kind, default: Tally()].add(
                        Self.accepts(rule.decide(analysis, expected: [other]), other))
                }
            }
        }
        metrics.extraOnsets += finals.count - pairs.filter { $0.1 != nil }.count
        report.rooms[room] = metrics
    }

    /// The keys a take was made with: the sidecar's, else the profile's.
    static func profile(for sidecar: TakeSidecar, base: KeyboardProfile) -> KeyboardProfile {
        guard let low = sidecar.lowestNote, let high = sidecar.highestNote, low < high else { return base }
        return KeyboardProfile(
            id: base.id, displayName: base.displayName, lowestNote: low, highestNote: high,
            recommendedVoice: base.recommendedVoice, stickerKeys: base.stickerKeys)
    }

    static func accepts(_ decisions: [WaitRule.Decision], _ note: Int) -> Bool {
        decisions.contains { if case .accepted(let n, _) = $0 { n == note } else { false } }
    }

    /// Lines the key presses found up with the script, allowing missed and extra presses: the
    /// cheapest edit script, where a heard key that matches the script costs nothing, a different
    /// one costs 1, and a miss or an extra press costs 1.1.
    /// Returns, per scripted press, the index of the event matched to it (nil: missed). Extra
    /// events are the ones never matched.
    static func align(finals: [ListenEvent], presses: [ScriptedPress]) -> [(Int, Int?)] {
        let n = presses.count, m = finals.count
        func matches(_ p: Int, _ e: Int) -> Bool {
            guard let d = finals[e].analysis.detection else { return false }
            let press = presses[p]
            return press.played.contains(d.note) || (d.alsoHeard.map(press.played.contains) ?? false)
        }
        let gap = 1.1
        var cost = [[Double]](repeating: [Double](repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { cost[i][0] = Double(i) * gap }
        for j in 0...m { cost[0][j] = Double(j) * gap }
        if n > 0, m > 0 {
            for i in 1...n {
                for j in 1...m {
                    let sub = cost[i - 1][j - 1] + (matches(i - 1, j - 1) ? 0 : 1)
                    cost[i][j] = min(sub, cost[i - 1][j] + gap, cost[i][j - 1] + gap)
                }
            }
        }
        var result = [(Int, Int?)]()
        var i = n, j = m
        while i > 0 || j > 0 {
            if i > 0, j > 0,
                cost[i][j] == cost[i - 1][j - 1] + (matches(i - 1, j - 1) ? 0 : 1)
            {
                result.append((i - 1, j - 1))
                i -= 1; j -= 1
            } else if i > 0, cost[i][j] == cost[i - 1][j] + gap {
                result.append((i - 1, nil))
                i -= 1
            } else {
                j -= 1
            }
        }
        return result.reversed()
    }
}
