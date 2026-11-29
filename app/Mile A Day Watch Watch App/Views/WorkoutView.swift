import SwiftUI
import HealthKit
import Combine

// MARK: - Workout View
// Apple Workout-style paginated tracker — swipe between three pages:
//   1. Now Playing (distance + progress ring)
//   2. Live Stats (time / pace / HR / calories)
//   3. Controls (pause / end)
// With a 3-2-1 countdown before tracking begins and a polished recap at the end.

struct WorkoutView: View {
    @ObservedObject var healthManager: HealthKitManager
    @ObservedObject var userManager: UserManager
    let goalDistance: Double
    let startingDistance: Double
    let activityType: HKWorkoutActivityType
    let locationType: HKWorkoutSessionLocationType
    /// A buddy walk this workout records (started from its card): progress
    /// goes to the crew every 5s and the finish closes it (WatchBuddyClient).
    var buddySessionId: String? = nil
    /// Run Plans v2: today's session from the iPhone, when the runner picked
    /// "Today's plan". nil = an ordinary run or walk.
    var plan: PlanRunDay? = nil
    @Environment(\.dismiss) var dismiss
    private let buddyTick = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    @StateObject private var workoutManager = WatchWorkoutManager()
    @State private var showRecap = false
    @State private var workoutStarted = false
    @State private var showEndConfirmation = false
    @State private var goalReached = false
    @State private var countdownNumber = 3
    @State private var showCountdown = true
    @State private var pageSelection: Int = 0
    @State private var celebrating = false

    private var currentDistance: Double { workoutManager.distance }

    private var totalDailyDistance: Double { startingDistance + workoutManager.distance }

    private var progress: Double { min(totalDailyDistance / goalDistance, 1.0) }

    private var isCompleted: Bool { totalDailyDistance >= goalDistance }

    private var activityName: String { activityType == .running ? "Run" : "Walk" }

    private var activityIcon: String { activityType == .running ? "figure.run" : "figure.walk" }

    var body: some View {
        ZStack {
            WatchTheme.appBackground
                .ignoresSafeArea()

            if showRecap {
                WorkoutRecapView(
                    distance: currentDistance,
                    duration: workoutManager.elapsedTime,
                    heartRate: workoutManager.averageHeartRate,
                    calories: workoutManager.calories,
                    activityName: activityName,
                    activityIcon: activityIcon,
                    goalReached: isCompleted,
                    saved: !workoutManager.saveFailed,
                    onDismiss: { dismiss() }
                )
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let failure = workoutManager.startupFailure {
                startupFailureView(failure)
                    .transition(.opacity)
            } else if showCountdown {
                countdownView
                    .transition(.opacity)
            } else {
                trackingPager
                    .transition(.opacity)
            }

            if celebrating && !showRecap {
                WatchMileCelebration(goal: goalDistance, streakBefore: healthManager.retroactiveStreak) {
                    celebrating = false
                }
                .transition(.opacity)
                .zIndex(1)
            }
        }
        .animation(.easeOut(duration: 0.25), value: celebrating)
        .animation(.easeInOut(duration: 0.35), value: showCountdown)
        .animation(.easeInOut(duration: 0.35), value: showRecap)
        .onAppear {
            if !workoutStarted {
                workoutStarted = true
                runCountdown()
            }
        }
        .onChange(of: isCompleted) { _, newValue in
            if newValue && !goalReached {
                goalReached = true
                // Its own haptics: a pattern the wrist can't mistake for a tap.
                celebrating = true
                // The mile is in, so the face shouldn't wait for the walk to end.
                WatchComplicationSync.update(streak: healthManager.retroactiveStreak,
                                             miles: totalDailyDistance, goal: goalDistance)
            }
        }
        .onReceive(buddyTick) { _ in reportBuddyProgress() }
        .onChange(of: workoutManager.endedWithoutRequest) { _, ended in
            // The session ended without Stop being tapped — the paired iPhone
            // ended it, or it failed. Follow it to the recap rather than
            // leaving a tracking screen whose numbers have quietly stopped.
            if ended && !showRecap {
                finishBuddyWalk()
                showRecap = true
                WKInterfaceDevice.current().play(.stop)
            }
        }
    }

    // MARK: - Startup Failure

    private func startupFailureView(_ message: String) -> some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 26, weight: .heavy))
                    .foregroundColor(WatchTheme.warning)
                    .accessibilityHidden(true)
                    .padding(.top, 8)

                Text("Can't track this \(activityName.lowercased())")
                    .font(.system(size: 15, weight: .heavy, design: .rounded))
                    .foregroundColor(WatchTheme.textPrimary)
                    .multilineTextAlignment(.center)

                Text(message)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundColor(WatchTheme.textSecondary)
                    .multilineTextAlignment(.center)

                Button(action: { dismiss() }) {
                    Text("Close")
                        .font(.system(size: 14, weight: .heavy, design: .rounded))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(WatchTheme.primaryButton)
                        )
                }
                .buttonStyle(WatchPressStyle())
                .padding(.top, 4)
                .padding(.bottom, 6)
            }
            .padding(.horizontal, 8)
        }
    }

    // MARK: - Countdown

    private var countdownView: some View {
        VStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: activityIcon)
                Text(activityName.uppercased())
            }
            .font(.system(size: 11, weight: .heavy, design: .rounded))
            .foregroundColor(WatchTheme.madRedBright)
            .tracking(1.2)

            ZStack {
                Circle()
                    .stroke(WatchTheme.madRed.opacity(0.18), lineWidth: 4)
                    .frame(width: 120, height: 120)

                Circle()
                    .fill(WatchTheme.madRed.opacity(0.15))
                    .frame(width: 120, height: 120)

                Text("\(countdownNumber)")
                    .font(.system(size: 78, weight: .heavy, design: .rounded))
                    .foregroundStyle(WatchTheme.primaryButton)
                    .id(countdownNumber) // re-render for transition
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }

            Text("Get ready")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundColor(WatchTheme.textTertiary)
        }
    }

    private func runCountdown() {
        WKInterfaceDevice.current().play(.start)
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { timer in
            if countdownNumber > 1 {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) {
                    countdownNumber -= 1
                }
                WKInterfaceDevice.current().play(.click)
            } else {
                timer.invalidate()
                WKInterfaceDevice.current().play(.success)
                withAnimation { showCountdown = false }
                if let plan { workoutManager.armPlan(plan) }
                workoutManager.startWorkout(activityType: activityType, locationType: locationType)
            }
        }
    }

    // MARK: - Paginated Tracker

    private var trackingPager: some View {
        TabView(selection: $pageSelection) {
            firstPage
                .tag(0)
            statsPage
                .tag(1)
            controlsPage
                .tag(2)
        }
        .tabViewStyle(.verticalPage)
        .confirmationDialog("End workout?", isPresented: $showEndConfirmation) {
            Button("End Workout", role: .destructive) { endWorkout() }
            Button("Cancel", role: .cancel) { }
        }
    }

    // MARK: - Page 1: Plan (plan runs) or Now Playing

    @ViewBuilder
    private var firstPage: some View {
        if let status = workoutManager.planStatus {
            WatchPlanPage(workoutManager: workoutManager, status: status, time: formattedTime)
        } else {
            nowPlayingPage
        }
    }

    // MARK: - Page 1: Now Playing

    private var nowPlayingPage: some View {
        VStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: activityIcon)
                Text(activityName.uppercased())
                if workoutManager.isPaused {
                    Text("· PAUSED")
                        .foregroundColor(WatchTheme.warning)
                }
            }
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .foregroundColor(workoutManager.isPaused ? WatchTheme.warning : WatchTheme.madRedBright)
            .tracking(1.0)

            progressRing
                .padding(.top, 2)

            goalLine
                .padding(.top, 4)

            pageDots
                .padding(.top, 4)
        }
        .padding(.horizontal, 8)
    }

    private var progressRing: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.08), lineWidth: 9)
                .frame(width: 128, height: 128)

            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    isCompleted ? WatchTheme.progressGradientComplete : WatchTheme.progressGradient,
                    style: StrokeStyle(lineWidth: 9, lineCap: .round)
                )
                .frame(width: 128, height: 128)
                .rotationEffect(.degrees(-90))
                .animation(.spring(response: 0.6, dampingFraction: 0.8), value: progress)
                .shadow(
                    color: (isCompleted ? WatchTheme.success : WatchTheme.madRedBright).opacity(0.35),
                    radius: 6, x: 0, y: 0
                )

            VStack(spacing: 0) {
                Text(String(format: "%.2f", currentDistance))
                    .font(.system(size: 36, weight: .heavy, design: .rounded))
                    .foregroundColor(WatchTheme.textPrimary)
                    .contentTransition(.numericText())
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text("MI")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .foregroundColor(WatchTheme.textTertiary)
                    .tracking(1.5)
            }
        }
    }

    @ViewBuilder
    private var goalLine: some View {
        if isCompleted {
            HStack(spacing: 4) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 11, weight: .bold))
                Text("Goal complete!")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
            }
            .foregroundStyle(WatchTheme.successGradient)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(Capsule().fill(WatchTheme.success.opacity(0.18)))
        } else {
            Text(String(format: "%.2f mi to goal · %.2f today", max(goalDistance - totalDailyDistance, 0), totalDailyDistance))
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundColor(WatchTheme.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    // MARK: - Page 2: Stats

    private var statsPage: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "chart.bar.fill")
                Text("STATS")
            }
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .foregroundColor(WatchTheme.textSecondary)
            .tracking(1.2)

            VStack(spacing: 6) {
                statRow(icon: "clock.fill", label: "Time", value: formattedTime, tint: WatchTheme.madRedBright)
                statRow(icon: "speedometer", label: "Pace", value: formattedPace, suffix: "/mi", tint: WatchTheme.warning)
                if workoutManager.currentHeartRate > 0 {
                    statRow(icon: "heart.fill", label: "Heart", value: "\(Int(workoutManager.currentHeartRate))", suffix: "bpm", tint: .red)
                }
                if workoutManager.calories > 0 {
                    statRow(icon: "flame.fill", label: "Cal", value: "\(Int(workoutManager.calories))", suffix: "kcal", tint: .orange)
                }
            }

            pageDots
                .padding(.top, 2)
        }
        .padding(.horizontal, 10)
    }

    private func statRow(icon: String, label: String, value: String, suffix: String? = nil, tint: Color) -> some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.18))
                    .frame(width: 22, height: 22)
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(tint)
            }
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundColor(WatchTheme.textSecondary)
            Spacer(minLength: 4)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 16, weight: .heavy, design: .rounded))
                    .foregroundColor(WatchTheme.textPrimary)
                    .contentTransition(.numericText())
                if let suffix {
                    Text(suffix)
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundColor(WatchTheme.textTertiary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(WatchTheme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(WatchTheme.hairline, lineWidth: 0.5)
                )
        )
    }

    // MARK: - Page 3: Controls

    private var controlsPage: some View {
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                Image(systemName: "slider.horizontal.3")
                Text("CONTROLS")
            }
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .foregroundColor(WatchTheme.textSecondary)
            .tracking(1.2)

            HStack(spacing: 14) {
                // Pause / Resume
                Button {
                    if workoutManager.isPaused {
                        workoutManager.resumeWorkout()
                    } else {
                        workoutManager.pauseWorkout()
                    }
                    WKInterfaceDevice.current().play(.click)
                } label: {
                    controlCircle(
                        icon: workoutManager.isPaused ? "play.fill" : "pause.fill",
                        background: WatchTheme.warning,
                        foreground: .black
                    )
                }
                .buttonStyle(WatchPressStyle())
                .disabled(workoutManager.isEnding)
                .accessibilityLabel(workoutManager.isPaused ? "Resume workout" : "Pause workout")

                // End workout. Saving takes a beat — the button says so, so a
                // slow save can never look like a tap that did nothing.
                Button {
                    showEndConfirmation = true
                } label: {
                    controlCircle(
                        icon: "stop.fill",
                        background: WatchTheme.madRed,
                        foreground: .white,
                        busy: workoutManager.isEnding
                    )
                }
                .buttonStyle(WatchPressStyle())
                .disabled(workoutManager.isEnding)
                .accessibilityLabel("End workout")
            }
            .padding(.top, 2)
            .opacity(workoutManager.isEnding ? 0.75 : 1)

            Text(controlsHint)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundColor(workoutManager.isEnding ? WatchTheme.madRedBright : WatchTheme.textTertiary)
                .multilineTextAlignment(.center)

            pageDots
                .padding(.top, 2)
        }
        .padding(.horizontal, 10)
    }

    private var controlsHint: String {
        if workoutManager.isEnding { return "Saving your workout…" }
        return workoutManager.isPaused ? "Tap play to resume" : "Tap pause anytime"
    }

    private func controlCircle(icon: String, background: Color, foreground: Color, busy: Bool = false) -> some View {
        ZStack {
            Circle()
                .fill(background.opacity(0.22))
                .frame(width: 60, height: 60)
            Circle()
                .fill(background)
                .frame(width: 50, height: 50)
            if busy {
                ProgressView()
                    .tint(foreground)
            } else {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .heavy))
                    .foregroundColor(foreground)
            }
        }
        .shadow(color: background.opacity(0.5), radius: 5, x: 0, y: 2)
    }

    // MARK: - Page Dots

    private var pageDots: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(pageSelection == i ? WatchTheme.madRedBright : Color.white.opacity(0.22))
                    .frame(width: 4, height: 4)
            }
        }
    }

    // MARK: - Helpers

    private var formattedTime: String {
        let h = Int(workoutManager.elapsedTime) / 3600
        let m = Int(workoutManager.elapsedTime) / 60 % 60
        let s = Int(workoutManager.elapsedTime) % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    private var formattedPace: String {
        guard currentDistance > 0.01 else { return "--:--" }
        let paceSeconds = workoutManager.elapsedTime / currentDistance
        let m = Int(paceSeconds) / 60
        let s = Int(paceSeconds) % 60
        return String(format: "%d:%02d", m, s)
    }

    private func endWorkout() {
        WKInterfaceDevice.current().play(.stop)
        // The recap is shown either way — the effort happened whether or not
        // HealthKit accepted it — but it is told which, so a failed save is
        // never presented as a banked mile. The completion is guaranteed to
        // run (WatchWorkoutManager holds a deadline), which is the whole reason
        // Stop can no longer end in a frozen screen.
        workoutManager.endWorkout { _ in
            showRecap = true
        }
        finishBuddyWalk()
    }

    // MARK: - Buddy walk

    private func reportBuddyProgress() {
        guard let buddySessionId, !showRecap, !showCountdown,
              workoutManager.sessionState == .running || workoutManager.sessionState == .paused
        else { return }
        let miles = workoutManager.distance
        let seconds = workoutManager.elapsedTime
        let paused = workoutManager.isPaused
        Task {
            await WatchBuddyClient.shared.reportProgress(
                sessionId: buddySessionId, miles: miles, seconds: seconds, paused: paused)
        }
    }

    private func finishBuddyWalk() {
        guard let buddySessionId else { return }
        let miles = workoutManager.distance
        let seconds = workoutManager.elapsedTime
        Task {
            await WatchBuddyClient.shared.finish(
                sessionId: buddySessionId, miles: miles, seconds: seconds)
        }
    }
}

// MARK: - Plan page

/// The plan run's first page (mockup screen 8 on the wrist): segment,
/// countdown, progress, pace vs target, heart rate vs the segment's ceiling,
/// and the coach's few words. Shared by a Watch-recorded plan run
/// (`WorkoutView`) and a run the iPhone records (`PhoneRunView`), where
/// the status, pace and cues come from the phone.
struct WatchPlanPage: View {
    @ObservedObject var workoutManager: WatchWorkoutManager
    let status: PlanRunStatus
    /// The run's clock, formatted.
    let time: String

    /// Segment, countdown, progress, pace vs target, heart rate vs the
    /// segment's ceiling, and the coach's few words (the wrist taps at every
    /// change; the phone speaks, the Watch doesn't).
    var body: some View {
        let tint = Self.planTint(status)
        let note = Self.planPaceNote(status, pace: workoutManager.planPace, adjusted: workoutManager.planAdjustedPace)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(Self.planLabel(status))
                    .foregroundColor(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 2)
                Text(time)
                    .foregroundColor(WatchTheme.textSecondary)
                    .monospacedDigit()
            }
            .font(.system(size: 11, weight: .heavy, design: .rounded))

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(Self.planBig(status))
                    .font(.system(size: 40, weight: .heavy, design: .rounded))
                    .foregroundColor(WatchTheme.textPrimary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if workoutManager.planCountingDown, !status.finished {
                    Text("to go")
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .foregroundColor(WatchTheme.warning)
                }
            }

            Capsule()
                .fill(Color.white.opacity(0.15))
                .frame(height: 4)
                .overlay(alignment: .leading) {
                    GeometryReader { geo in
                        Capsule()
                            .fill(tint)
                            .frame(width: geo.size.width * CGFloat(min(max(status.progress, 0), 1)))
                    }
                }
                .clipShape(Capsule())

            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(workoutManager.planPace.map(Self.clock) ?? "--:--")
                        .font(.system(size: 20, weight: .heavy, design: .rounded))
                        .foregroundColor(WatchTheme.textPrimary)
                        .monospacedDigit()
                    Text(note.text)
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .foregroundColor(note.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer(minLength: 4)
                if let bpm = workoutManager.planHeartRate ?? (workoutManager.currentHeartRate > 0 ? workoutManager.currentHeartRate : nil) {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("\(Int(bpm.rounded()))")
                            .font(.system(size: 20, weight: .heavy, design: .rounded))
                            .foregroundColor(Self.heartColor(bpm, segment: status.segment))
                            .monospacedDigit()
                        Text(status.segment.hrHigh.map { "bpm · <\(Int($0))" } ?? "bpm")
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .foregroundColor(WatchTheme.textTertiary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
            }
            .padding(.top, 2)

            Spacer(minLength: 2)

            Text(planLine(status))
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundColor(WatchTheme.textPrimary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(WatchTheme.surface))
        }
        .padding(.horizontal, 8)
    }

    /// The coach's cue for 8 seconds after it fired, else what to do now.
    private func planLine(_ status: PlanRunStatus) -> String {
        if let cue = workoutManager.planCue, Date().timeIntervalSince(workoutManager.planCueAt) < 8 { return cue }
        return Self.planStandingLine(status)
    }

    // MARK: Plan text (miles, like the rest of the Watch)

    private struct PlanNote {
        let text: String
        let color: Color
    }

    private static func planTint(_ status: PlanRunStatus) -> Color {
        if status.finished { return WatchTheme.success }
        if status.segment.isWork { return WatchTheme.madRedBright }
        if status.segment.isRecover || status.segment.isWalk { return WatchTheme.success }
        return WatchTheme.warning
    }

    private static func heartColor(_ bpm: Double, segment: PlanRunSegment) -> Color {
        guard let ceiling = segment.hrHigh else { return WatchTheme.madRedBright }
        return bpm > ceiling + 3 ? WatchTheme.warning : WatchTheme.success
    }

    /// "INTERVAL 3/6", "JOG 3/6", "WARM UP".
    private static func planLabel(_ status: PlanRunStatus) -> String {
        if status.finished { return "PLAN DONE" }
        let segment = status.segment
        let multi = status.workCount > 1
        if segment.isWork {
            if multi, let n = status.workNumber { return "INTERVAL \(n)/\(status.workCount)" }
            return "MAIN SET"
        }
        if segment.isRecover {
            if multi, let n = status.workNumber { return "JOG \(n)/\(status.workCount)" }
            return "JOG"
        }
        if segment.isWarmup { return "WARM UP" }
        if segment.isCooldown { return "COOL DOWN" }
        if segment.isWalk { return "WALK" }
        return segment.quotedPace == nil ? "EASY" : "STEADY"
    }

    /// Time left, distance left, or time in an open-ended segment.
    private static func planBig(_ status: PlanRunStatus) -> String {
        if status.finished { return "Done" }
        if let seconds = status.remainingSeconds { return clock(seconds) }
        if let miles = status.remainingMiles { return distanceLeft(miles, segment: status.segment) }
        return clock(status.segmentSeconds)
    }

    private static func distanceLeft(_ miles: Double, segment: PlanRunSegment) -> String {
        if (segment.distanceMiles ?? 0) < 0.95 {
            return "\(Int((miles * 1609.344 / 10).rounded()) * 10)m"
        }
        return String(format: "%.2fmi", miles)
    }

    private static func planPaceNote(_ status: PlanRunStatus, pace: Double?, adjusted: Double? = nil) -> PlanNote {
        let segment = status.segment
        if segment.isRecover { return PlanNote(text: "recovering", color: WatchTheme.success) }
        // The coach moved the target for heart rate: that's the number to hold.
        if let adjusted, adjusted > 0 { return PlanNote(text: "aim \(clock(adjusted))", color: WatchTheme.warning) }
        guard let target = segment.quotedPace else {
            return PlanNote(text: "easy effort", color: WatchTheme.textTertiary)
        }
        guard let call = PlanRunPaceCall.judge(pace: pace, segment: segment) else {
            return PlanNote(text: "target \(clock(target))", color: WatchTheme.textTertiary)
        }
        switch call {
        case .onTarget: return PlanNote(text: "on pace", color: WatchTheme.success)
        case .fast(let drift): return PlanNote(text: "\(Int(drift.rounded()))s fast", color: WatchTheme.warning)
        case .slow(let drift):
            // Scored on heart rate: easing off to stay in the zone is right.
            if segment.scoreBy == "hr" { return PlanNote(text: "HR leads", color: WatchTheme.textTertiary) }
            return PlanNote(text: "\(Int(drift.rounded()))s slow", color: WatchTheme.madRedBright)
        }
    }

    /// What to do now, or what's coming.
    private static func planStandingLine(_ status: PlanRunStatus) -> String {
        if status.finished { return "Plan done. Nice work" }
        let segment = status.segment
        if let next = status.next, next.isWork, !segment.isWork {
            let name = status.workCount > 1 ? "Interval \(status.upcomingWorkNumber)" : "Main set"
            if let seconds = status.remainingSeconds { return "\(name) in \(clock(seconds))" }
            if let miles = status.remainingMiles { return "\(name) in \(distanceLeft(miles, segment: segment))" }
            return "\(name) next"
        }
        return WatchWorkoutManager.intro(segment, status: status)
    }

    private static func clock(_ seconds: Double) -> String {
        PlanRunFormat.clock(seconds)
    }
}

// MARK: - Workout Recap View

struct WorkoutRecapView: View {
    let distance: Double
    let duration: TimeInterval
    let heartRate: Double
    let calories: Double
    let activityName: String
    let activityIcon: String
    let goalReached: Bool
    /// Did HealthKit actually accept the workout? A recap that looks identical
    /// whether or not the walk was saved is how a lost mile goes unnoticed
    /// until the streak breaks.
    let saved: Bool
    let onDismiss: () -> Void

    @State private var celebrate = false

    private var formattedTime: String {
        let h = Int(duration) / 3600
        let m = Int(duration) / 60 % 60
        let s = Int(duration) % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    private var formattedPace: String {
        guard distance > 0.01 else { return "--:--" }
        let paceSeconds = duration / distance
        let m = Int(paceSeconds) / 60
        let s = Int(paceSeconds) % 60
        return String(format: "%d:%02d", m, s)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                // Hero badge
                ZStack {
                    Circle()
                        .fill(goalReached ? WatchTheme.success.opacity(0.18) : WatchTheme.madRed.opacity(0.18))
                        .frame(width: 64, height: 64)
                    Circle()
                        .fill(goalReached ? WatchTheme.success.opacity(0.12) : WatchTheme.madRed.opacity(0.12))
                        .frame(width: 82, height: 82)
                        .blur(radius: 4)
                    Group {
                        if goalReached && saved {
                            WatchFlameyView(mood: .done, health: .blazing, size: 66)
                        } else {
                            Image(systemName: goalReached ? "checkmark.seal.fill" : activityIcon)
                                .font(.system(size: 26, weight: .heavy))
                                .foregroundStyle(goalReached ? WatchTheme.successGradient : WatchTheme.primaryButton)
                        }
                    }
                    .scaleEffect(celebrate ? 1.0 : 0.6)
                    .opacity(celebrate ? 1.0 : 0.0)
                    .animation(.spring(response: 0.55, dampingFraction: 0.6), value: celebrate)
                }
                .padding(.top, 6)

                Text(goalReached ? "Goal Complete!" : "Great \(activityName)!")
                    .font(.system(size: 16, weight: .heavy, design: .rounded))
                    .foregroundColor(WatchTheme.textPrimary)
                    .multilineTextAlignment(.center)

                // Primary stat
                VStack(spacing: 0) {
                    Text(String(format: "%.2f", distance))
                        .font(.system(size: 44, weight: .heavy, design: .rounded))
                        .foregroundColor(WatchTheme.textPrimary)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                    Text("miles")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(WatchTheme.textTertiary)
                        .tracking(1.0)
                }

                // Stats card
                VStack(spacing: 6) {
                    recapRow(icon: "clock.fill", label: "Duration", value: formattedTime, tint: WatchTheme.madRedBright)
                    recapRow(icon: "speedometer", label: "Avg Pace", value: "\(formattedPace) /mi", tint: WatchTheme.warning)
                    if heartRate > 0 {
                        recapRow(icon: "heart.fill", label: "Avg HR", value: "\(Int(heartRate)) bpm", tint: .red)
                    }
                    if calories > 0 {
                        recapRow(icon: "flame.fill", label: "Calories", value: "\(Int(calories)) kcal", tint: .orange)
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(WatchTheme.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(WatchTheme.hairline, lineWidth: 0.5)
                        )
                )

                if !saved {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10, weight: .bold))
                            .accessibilityHidden(true)
                        Text("Couldn't save to Health — this one may not count.")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundColor(WatchTheme.warning)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(WatchTheme.warning.opacity(0.15))
                    )
                }

                // Done button
                Button(action: onDismiss) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .heavy))
                        Text("Done")
                            .font(.system(size: 14, weight: .heavy, design: .rounded))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(WatchTheme.primaryButton)
                    )
                    .shadow(color: WatchTheme.madRedDeep.opacity(0.5), radius: 6, x: 0, y: 3)
                }
                .buttonStyle(WatchPressStyle())
                .padding(.top, 2)
                .padding(.bottom, 6)
            }
            .padding(.horizontal, 8)
        }
        .onAppear {
            celebrate = true
            if goalReached {
                WKInterfaceDevice.current().play(.success)
            } else {
                WKInterfaceDevice.current().play(.stop)
            }
        }
    }

    private func recapRow(icon: String, label: String, value: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.18))
                    .frame(width: 20, height: 20)
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(tint)
            }
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundColor(WatchTheme.textSecondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 13, weight: .heavy, design: .rounded))
                .foregroundColor(WatchTheme.textPrimary)
        }
    }
}
