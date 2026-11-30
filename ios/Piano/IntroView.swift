import GameKit
import PitchKit
import SwiftUI

/// The first launch: which voice to pick on the keyboard, where to put the iPad, and the
/// microphone. Written for the one keyboard the app knows (the profile's).
struct IntroView: View {
    @Bindable var app: AppModel
    @State private var listeningNote: String?
    @State private var checking = false
    @State private var listeningOK = false

    private var theme: WorldTheme { .starforge }

    var body: some View {
        ZStack {
            WorldBackdrop(.starforge).ignoresSafeArea()
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 4) {
                        Text("Piano").font(.system(size: 48, weight: .heavy, design: .rounded)).foregroundStyle(theme.text)
                        Text("Set up in one minute, then play.").font(theme.bodyFont).foregroundStyle(theme.secondaryText)
                    }
                    .padding(.top, 18)

                    KeyboardView(
                        layout: KeyboardLayout(range: app.profile.gameRange), highlights: [:], showNoteNames: true,
                        palette: theme.keyboard)
                        .frame(maxWidth: 640)
                        .accessibilityLabel("The \(app.profile.noteCount) keys of the \(app.profile.displayName)")

                    // Side by side when there is room (a sideways iPad), one under another when not.
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 16) { steps }.frame(minWidth: 760)
                        VStack(spacing: 14) { steps }
                    }
                    .frame(maxWidth: 1000)

                    VStack(spacing: 10) {
                        if listeningOK {
                            Label("Listening works.", systemImage: "checkmark.circle.fill").foregroundStyle(theme.accent)
                        } else {
                            Button {
                                checking = true
                                Task {
                                    listeningNote = await app.checkListening()
                                    listeningOK = listeningNote == nil
                                    checking = false
                                }
                            } label: {
                                Label(checking ? "Asking\u{2026}" : "Turn on listening", systemImage: "mic.fill")
                            }
                            .buttonStyle(IntroButtonStyle(theme: theme, prominent: false))
                            .disabled(checking)
                        }
                        if let listeningNote {
                            Text(listeningNote).font(.footnote).foregroundStyle(theme.secondaryText)
                                .multilineTextAlignment(.center).frame(maxWidth: 560)
                        }
                        Button("Let's play") { app.introSeen = true }
                            .buttonStyle(IntroButtonStyle(theme: theme, prominent: true))
                    }
                    .padding(.bottom, 30)
                }
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity)
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var steps: some View {
        step(1, "Pick the voice \u{201C}\(app.profile.recommendedVoice)\u{201D}",
             "On the \(app.profile.displayName), choose the \(app.profile.recommendedVoice) sound and leave any rhythm or backing off. The app hears a plain piano sound best.")
        step(2, "Stand the iPad in front of the keys",
             "On the music stand or any stand, about 40 cm (a forearm) from the keyboard's speaker, tilted towards the player. Keep a hand or a case off the microphone holes on its edge.")
        step(3, "Let it listen",
             "Piano hears the keyboard through the iPad's microphone. The sound is worked out on this iPad and never leaves it. The screen keys always work too.")
    }

    private func step(_ n: Int, _ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(n)").font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(theme.lane.label)
                .frame(width: 36, height: 36).background(Circle().fill(theme.accent))
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(theme.text)
            Text(text).font(.callout).foregroundStyle(theme.secondaryText)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(theme.surfaceStroke.opacity(0.6)))
    }
}

private struct IntroButtonStyle: ButtonStyle {
    let theme: WorldTheme
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.semibold))
            .padding(.horizontal, 28).padding(.vertical, 14)
            .foregroundStyle(prominent ? theme.lane.label : theme.text)
            .background(Capsule().fill(prominent ? theme.accent : theme.surface))
            .overlay(Capsule().stroke(theme.surfaceStroke.opacity(prominent ? 0 : 1)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}
