import SwiftUI

/// The plan screen's one-time offer of the newer Health read types
/// (`RunFitnessAnalyzer.currentAccessVersion`), for a runner who answered an
/// older ask. Shown only until answered or dismissed; the system sheet
/// appears only on the tap, never on its own. Renders nothing otherwise.
struct RunPlanHealthAccessCard: View {
    @ObservedObject private var analyzer = RunFitnessAnalyzer.shared
    @State private var busy = false

    var body: some View {
        if analyzer.needsAccessUpdate {
            RPV2Card(radius: 20, padding: 16) {
                HStack(spacing: 10) {
                    Image(systemName: "heart.text.square")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(RPV2Colors.red)
                        .accessibilityHidden(true)
                    Text(String(localized: "Give your coach more to work with"))
                        .madFont(size: 16, weight: .black, design: .rounded)
                        .foregroundStyle(.white)
                        .madBodyLines(2)
                }
                Text(String(localized: "Cardio fitness, heart-rate recovery, running form, sleep, breathing rate and wrist temperature help the plan set your load and spot when you need an easier day. Your plan gets a short daily summary, never the raw readings."))
                    .madFont(size: 13, design: .rounded)
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                HStack(spacing: 8) {
                    RPV2Button(title: String(localized: "Allow in Health"), isBusy: busy) {
                        Task { await allow() }
                    }
                    RPV2SecondaryButton(title: String(localized: "Not now")) {
                        analyzer.dismissAccessUpdate()
                    }
                }
                .padding(.top, 12)
            }
        }
    }

    private func allow() async {
        busy = true
        defer { busy = false }
        await analyzer.requestAccess()
        analyzer.refreshIfStale()
    }
}
