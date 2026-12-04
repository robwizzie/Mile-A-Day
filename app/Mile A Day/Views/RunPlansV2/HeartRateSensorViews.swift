import SwiftUI
import UIKit

/// The pre-run screen's row for a Bluetooth heart-rate sensor
/// (`HeartRateSensorLink`): says what's saved and opens the connect sheet.
/// Owns its sheet so hosts only place the row.
struct HeartRateSensorRow: View {
    private let link = HeartRateSensorLink.shared
    @State private var showingSheet = false

    var body: some View {
        Button {
            MADHaptics.tap()
            showingSheet = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "heart.fill").madFont(size: 16, maxScale: 1.15)
                    .foregroundStyle(RPV2Colors.red).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(String(localized: "Heart rate sensor")).madFont(size: 14, weight: .bold, design: .rounded)
                        .foregroundStyle(.white)
                    Text(subtitle)
                        .madFont(size: 11, design: .rounded).foregroundStyle(.white.opacity(0.5))
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right").madFont(size: 12, weight: .bold, maxScale: 1.15)
                    .foregroundStyle(.white.opacity(0.5)).accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showingSheet) {
            HeartRateSensorSheet()
                .presentationDragIndicator(.visible)
                .madTypeCap(.madCardCap)
        }
    }

    private var subtitle: String {
        if let saved = link.saved {
            return String(localized: "\(saved.name). Connects when the run starts")
        }
        return String(localized: "No Apple Watch? Use a strap or band over Bluetooth")
    }
}

/// Find, connect and remember a heart-rate sensor. Scans only while open.
struct HeartRateSensorSheet: View {
    private let link = HeartRateSensorLink.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    statusCard
                    if showsList { listCard }
                    howCard
                    if link.saved != nil {
                        Button(role: .destructive) {
                            MADHaptics.tap()
                            link.forget()
                            link.startScan()
                        } label: {
                            Text("Forget this sensor")
                                .madFont(size: 15, weight: .bold, design: .rounded, maxScale: 1.4)
                                .frame(maxWidth: .infinity, minHeight: 48)
                        }
                    }
                }
                .padding(16)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(Text("Heart rate sensor"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { link.startScan() }
        .onDisappear { link.stopScan() }
    }

    private var showsList: Bool {
        switch link.phase {
        case .unauthorized, .bluetoothOff, .connected: return false
        default: return true
        }
    }

    // MARK: Status

    @ViewBuilder
    private var statusCard: some View {
        RPV2Card {
            switch link.phase {
            case .connected(let name):
                VStack(alignment: .leading, spacing: 6) {
                    Label(name, systemImage: "checkmark.circle.fill")
                        .madFont(size: 15, weight: .bold, design: .rounded, maxScale: 1.4)
                        .foregroundStyle(RPV2Colors.green)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: link.bpm.map(String.init) ?? "--")
                            .madFont(size: 44, weight: .black, design: .rounded, maxScale: 1.3)
                            .monospacedDigit()
                            .foregroundStyle(.white)
                        Text("bpm")
                            .madFont(size: 15, weight: .bold, design: .rounded, maxScale: 1.4)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    Text(link.bpm == nil
                         ? String(localized: "Connected. Waiting for the first reading.")
                         : String(localized: "Saved. It reconnects by itself when you start a run."))
                        .madFont(size: 13, design: .rounded, maxScale: 1.4)
                        .foregroundStyle(.white.opacity(0.65))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            case .unauthorized:
                VStack(alignment: .leading, spacing: 10) {
                    message(String(localized: "Bluetooth is turned off for Mile A Day. Allow it in Settings to connect a sensor."),
                            icon: "exclamationmark.triangle.fill", tint: RPV2Colors.orange)
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: {
                        Text("Open Settings")
                            .madFont(size: 15, weight: .bold, design: .rounded, maxScale: 1.4)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
            case .bluetoothOff:
                message(String(localized: "Turn Bluetooth on to find your sensor."),
                        icon: "exclamationmark.triangle.fill", tint: RPV2Colors.orange)
            case .connecting(let name):
                progress(String(localized: "Connecting to \(name)"))
            case .failed(let text):
                message(text, icon: "exclamationmark.triangle.fill", tint: RPV2Colors.orange)
            case .idle, .scanning:
                progress(String(localized: "Looking for sensors sharing heart rate"))
            }
        }
    }

    private func message(_ text: String, icon: String, tint: Color) -> some View {
        Label(text, systemImage: icon)
            .madFont(size: 14, weight: .bold, design: .rounded, maxScale: 1.4)
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().tint(.white)
            Text(text)
                .madFont(size: 14, weight: .bold, design: .rounded, maxScale: 1.4)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Nearby

    private var listCard: some View {
        RPV2Card(padding: 6) {
            if link.nearby.isEmpty {
                Text("Nothing found yet. Sensors show up here once they're sharing.")
                    .madFont(size: 13, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
            } else {
                ForEach(link.nearby) { sensor in
                    Button {
                        MADHaptics.tap()
                        link.connect(sensor.id)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "heart.circle.fill")
                                .madFont(size: 22, maxScale: 1.15)
                                .foregroundStyle(RPV2Colors.red)
                                .accessibilityHidden(true)
                            Text(sensor.name)
                                .madFont(size: 15, weight: .bold, design: .rounded, maxScale: 1.4)
                                .foregroundStyle(.white)
                                .lineLimit(2)
                            Spacer(minLength: 6)
                            Text("Connect")
                                .madFont(size: 13, weight: .bold, design: .rounded, maxScale: 1.3)
                                .foregroundStyle(RPV2Colors.orange)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .padding(.horizontal, 8)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: How

    private var howCard: some View {
        RPV2Card {
            VStack(alignment: .leading, spacing: 8) {
                Text("How to connect")
                    .madFont(size: 14, weight: .black, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white)
                Text("Chest straps and arm bands: put it on and it shows up here.")
                    .madFont(size: 13, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Fitness bands and watches: turn on heart rate sharing first. On a Fitbit that's in the Google Health app: Connections, your device, Share heart rate. Do this before each run.")
                    .madFont(size: 13, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Mile A Day only reads your heart rate from the sensor, to coach the run on your phone.")
                    .madFont(size: 12, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
