import Foundation
import PitchEval
import PitchKit

// swift run pitch-eval <folder>
// Runs the detector over every recording (*.wav) in the folder that has a sidecar (*.json) and
// prints the plan's go/no-go numbers.
let args = Array(CommandLine.arguments.dropFirst())
guard let path = args.first(where: { !$0.hasPrefix("-") }), !args.contains("--help") else {
    print("usage: pitch-eval <folder with recordings and sidecars>")
    exit(args.contains("--help") ? 0 : 2)
}
do {
    let folder = URL(fileURLWithPath: path)
    let (recordings, warnings) = try Evaluator.load(folder: folder)
    guard !recordings.isEmpty else {
        print("No recordings with a sidecar found in \(path)")
        warnings.forEach { print("  \($0)") }
        exit(1)
    }
    let profileId = recordings[0].sidecar.profileId
    let profile = KeyboardProfile.all.first { $0.id == profileId } ?? .yamahaPSSE30
    var report = Evaluator.evaluate(recordings, profile: profile)
    report.warnings = warnings + report.warnings
    print(Printer.render(report))
} catch {
    print("pitch-eval: \(error)")
    exit(1)
}
