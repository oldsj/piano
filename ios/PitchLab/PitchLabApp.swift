import SwiftUI

@main
struct PitchLabApp: App {
    @State private var model = ListenModel()

    var body: some Scene {
        WindowGroup {
            TabView {
                Tab("Live", systemImage: "waveform") { LiveView(model: model) }
                Tab("Record", systemImage: "record.circle") { RecordGuideView(model: model) }
            }
            .task { await model.start() }
        }
    }
}
