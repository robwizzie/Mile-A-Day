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
    /// How a distance block's "left" reads: "m", "mi" or "time"; "" = auto
    /// (meters under a mile, else miles). A tap on the number changes it.
    @AppStorage("planRunLeftUnitV1") private var leftUnit = ""

    /// Block + clock, what's left, progress, then TARGET beside YOU for pace
    /// (belt speed on the phone's treadmill) and heart rate; the coach's few
    /// words for 8 s after a cue. In the last 10 s of a block the next block
    /// takes the page (the wrist taps at every change; the phone speaks).
    var body: some View {
        let tint = Self.planTint(status)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(Self.planLabel(status))
                    .foregroundColor(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 2)
                // Every plan timer redraws from a wall-clock date
                // (`PlanRunSteadyClock`), a steady second a second.
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    Text(runClock(at: context.date))
                        .foregroundColor(WatchTheme.textSecondary)
                        .monospacedDigit()
                }
            }
            .font(.system(size: 11, weight: .heavy, design: .rounded))

            if let soon = upNext {
                // Redrawn from the wall clock, so each number holds a whole
                // second (the 1 Hz tick skipped or held them).
                TimelineView(.periodic(from: .now, by: 0.1)) { context in
                    upNextPanel(soon.next, seconds: workoutManager.planCountdownEndsAt
                        .map { PlanRunCountdownClock.seconds(until: $0, now: context.date) } ?? soon.seconds)
                }
            } else {
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    Text(planBig(at: context.date))
                        .font(.system(size: 36, weight: .heavy, design: .rounded))
                        .foregroundColor(WatchTheme.textPrimary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { cycleLeftUnit() }
                    .accessibilityAddTraits(canChangeLeftUnit ? .isButton : [])
                    .accessibilityHint(canChangeLeftUnit ? Text("Shows meters, miles or time left") : Text(verbatim: ""))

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

                if !status.finished {
                    targetRow(effortRow)
                    if let heart = heartRow { targetRow(heart) }
                }

                if let cue = recentCue {
                    Text(cue)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundColor(WatchTheme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 8)
    }

    // MARK: Target | you

    /// One measure: the target beside what you're doing, the same size, so
    /// the number to hold reads as easily as your own mid-stride.
    private struct TargetRow {
        let title: String
        let target: String
        let you: String
        /// nil = no call (white on grey).
        let call: Color?
    }

    private func targetRow(_ row: TargetRow) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 0) {
                Text(row.title)
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .foregroundColor(WatchTheme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(row.target)
                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                    .foregroundColor(WatchTheme.textPrimary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Text("YOU")
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .foregroundColor(row.call == nil ? WatchTheme.textTertiary : .black.opacity(0.6))
                Text(row.you)
                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                    .foregroundColor(row.call == nil ? WatchTheme.textPrimary : .black)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(row.call ?? WatchTheme.surfaceHigh))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.title) \(row.target), you \(row.you)")
    }

    /// Belt speed on the phone's treadmill, else pace.
    private var effortRow: TargetRow {
        let segment = status.segment
        let adjusted = workoutManager.planAdjustedPace.flatMap { $0 > 0 ? $0 : nil }
        // The coach called a walk break: the target is walking.
        if workoutManager.planWalkResumeUnder != nil {
            let you = workoutManager.planOnTreadmill
                ? (workoutManager.planBeltMph.map { String(format: "%.1f", $0) } ?? "--")
                : (workoutManager.planPace.map(Self.clock) ?? "--:--")
            return TargetRow(title: "COACH SAYS", target: "Walk", you: you, call: nil)
        }
        if workoutManager.planOnTreadmill {
            let target = adjusted.map { (3600 / $0 * 10).rounded() / 10 } ?? Self.speed(of: segment)
            let you = workoutManager.planBeltMph.map { String(format: "%.1f", $0) } ?? "--"
            guard let target else { return TargetRow(title: "BELT MPH", target: "Easy", you: you, call: nil) }
            var call: Color?
            if let belt = workoutManager.planBeltMph {
                let diff = belt - target
                call = abs(diff) < 0.15 ? WatchTheme.success : (diff < 0 ? WatchTheme.madRedBright : WatchTheme.warning)
            }
            return TargetRow(title: "BELT MPH", target: String(format: "%.1f", target), you: you, call: call)
        }
        let you = workoutManager.planPace.map(Self.clock) ?? "--:--"
        guard let target = adjusted ?? segment.quotedPace else {
            return TargetRow(title: "PACE", target: "Easy", you: you, call: nil)
        }
        var call: Color?
        if let pace = workoutManager.planPace,
           let band = segment.effectiveBand(adjusted: adjusted) {
            if pace < band.lowerBound {
                call = WatchTheme.warning
            } else if pace > band.upperBound {
                // Scored on heart rate: easing off to stay in the zone is right.
                call = segment.scoreBy == "hr" ? nil : WatchTheme.madRedBright
            } else {
                call = WatchTheme.success
            }
        }
        return TargetRow(title: adjusted == nil ? "PACE TARGET" : "PACE · FOR HR", target: Self.clock(target), you: you, call: call)
    }

    private var heartRow: TargetRow? {
        let reading = workoutManager.planHeartRate ?? (workoutManager.currentHeartRate > 0 ? workoutManager.currentHeartRate : nil)
        guard let bpm = reading else { return nil }
        let segment = status.segment
        let you = "\(Int(bpm.rounded()))"
        let floor = segment.hrLow
        if let resume = workoutManager.planWalkResumeUnder {
            return TargetRow(title: "RUN AGAIN UNDER", target: "\(resume)", you: you,
                             call: bpm <= Double(resume) ? WatchTheme.success : nil)
        }
        guard let ceiling = segment.hrHigh else { return TargetRow(title: "HR", target: "Any", you: you, call: nil) }
        let call: Color
        if bpm > ceiling + 2 {
            call = WatchTheme.madRedBright
        } else if bpm >= ceiling - PlanRunCoachEngine.nearTop(segment) || (floor.map { bpm < $0 } ?? false) {
            call = WatchTheme.warning
        } else {
            call = WatchTheme.success
        }
        if let floor, ceiling > floor {
            return TargetRow(title: segment.zone == 1 ? "HR RECOVERY" : "HR ZONE", target: "\(Int(floor))–\(Int(ceiling))", you: you, call: call)
        }
        return TargetRow(title: "HR UNDER", target: "\(Int(ceiling))", you: you, call: call)
    }

    // MARK: Up next (last 10 s)

    /// Seconds until this block ends; distance blocks timed at the current pace.
    private var secondsToChange: Double? {
        if let seconds = status.remainingSeconds { return seconds }
        if let miles = status.remainingMiles, let pace = workoutManager.planPace ?? status.segment.quotedPace {
            return miles * pace
        }
        return nil
    }

    /// The next block in the last 10 s of this one: the coach's own
    /// countdown (never jumps or climbs), else, from a phone build that
    /// doesn't send one, the time left.
    private var upNext: (next: PlanRunSegment, seconds: Int)? {
        guard !status.finished, let next = status.next else { return nil }
        if let left = workoutManager.planCountdown {
            return (next, max(0, min(10, Int(left.rounded(.up)))))
        }
        guard let left = secondsToChange, workoutManager.planCountingDown || left <= 10 else { return nil }
        return (next, max(0, min(10, Int(left.rounded(.up)))))
    }

    private func upNextPanel(_ next: PlanRunSegment, seconds: Int) -> some View {
        let tint = Self.segmentTint(next)
        let goal = nextGoal(next)
        let length = Self.length(of: next)
        return VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text("NEXT IN")
                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                    .foregroundColor(tint)
                Spacer(minLength: 4)
                Text(seconds > 0 ? "\(seconds)" : "GO")
                    .font(.system(size: seconds > 0 ? 20 : 13, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.black)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(seconds <= 3 ? WatchTheme.warning : tint))
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(nextName(next))
                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                    .foregroundColor(WatchTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if !length.isEmpty {
                    Text(length)
                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                        .foregroundColor(WatchTheme.textSecondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            Text(goal.label)
                .font(.system(size: 9, weight: .heavy, design: .rounded))
                .foregroundColor(WatchTheme.textTertiary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(goal.value)
                    .font(.system(size: 38, weight: .heavy, design: .rounded))
                    .foregroundColor(WatchTheme.textPrimary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if !goal.unit.isEmpty {
                    Text(goal.unit)
                        .font(.system(size: 12, weight: .heavy, design: .rounded))
                        .foregroundColor(WatchTheme.textSecondary)
                        .fixedSize()
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tint.opacity(0.18)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tint, lineWidth: 2))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Next in \(seconds) seconds: \(nextName(next)) \(length), \(goal.label.lowercased()) \(goal.value) \(goal.unit)")
    }

    /// "Interval 3", "Jog", "Cool down".
    private func nextName(_ next: PlanRunSegment) -> String {
        switch next.kind {
        case "work": return status.workCount > 1 ? "Interval \(status.upcomingWorkNumber)" : "Main set"
        case "recover": return "Jog"
        case "warmup": return "Warm up"
        case "cooldown": return "Cool down"
        case "walk": return "Walk"
        default: return next.quotedPace == nil ? "Easy" : "Steady"
        }
    }

    /// What the next block asks you to hold: belt speed on the phone's
    /// treadmill, else pace, else its heart-rate ceiling, else the effort.
    private func nextGoal(_ next: PlanRunSegment) -> (label: String, value: String, unit: String) {
        if workoutManager.planOnTreadmill, let mph = Self.speed(of: next) {
            return ("BELT TO", String(format: "%.1f", mph), "mph")
        }
        if let pace = next.quotedPace { return ("PACE", Self.clock(pace), "/mi") }
        if let high = next.hrHigh { return ("HR UNDER", "\(Int(high))", "bpm") }
        return ("EFFORT", next.isWalk ? "Walk" : "Easy", "")
    }

    /// The coach's cue, for 8 seconds after it fired.
    private var recentCue: String? {
        guard let cue = workoutManager.planCue, Date().timeIntervalSince(workoutManager.planCueAt) < 8 else { return nil }
        return cue
    }

    /// The treadmill speed for a block, mph: the server's cue, else from the pace.
    private static func speed(of segment: PlanRunSegment) -> Double? {
        if let mph = segment.speedMph, mph > 0 { return mph }
        guard let pace = segment.quotedPace, pace > 0 else { return nil }
        return (3600 / pace * 10).rounded() / 10
    }

    /// "400m", "1.00mi", "4:00".
    private static func length(of segment: PlanRunSegment) -> String {
        if segment.isDistanceBased, let miles = segment.distanceMiles {
            if miles < 0.95 { return "\(Int((miles * 1609.344 / 50).rounded() * 50))m" }
            return String(format: "%.2fmi", miles)
        }
        if segment.isDurationBased, let seconds = segment.durationSeconds { return clock(seconds) }
        return ""
    }

    private static func segmentTint(_ segment: PlanRunSegment) -> Color {
        if segment.isWork { return WatchTheme.madRedBright }
        if segment.isRecover || segment.isWalk { return WatchTheme.success }
        return WatchTheme.warning
    }

    // MARK: Plan text (miles, like the rest of the Watch)

    private static func planTint(_ status: PlanRunStatus) -> Color {
        if status.finished { return WatchTheme.success }
        if status.segment.isWork { return WatchTheme.madRedBright }
        if status.segment.isRecover || status.segment.isWalk { return WatchTheme.success }
        return WatchTheme.warning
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
        if segment.zone == 1 { return "RECOVERY" }
        return segment.quotedPace == nil ? "EASY" : "STEADY"
    }

    /// Always counting down: time left, or distance left in meters, miles or
    /// time at the current pace (`leftUnit`). Only an open-ended block counts up.
    private func planBig(at now: Date) -> String {
        if status.finished { return "Done" }
        if !workoutManager.isPaused {
            if status.remainingSeconds != nil || (status.remainingMiles != nil && shownLeftUnit == "time"),
               let end = workoutManager.planBlockEndsAt {
                return Self.clock(PlanRunSteadyClock.seconds(from: now, to: end))
            }
            if status.remainingSeconds == nil, status.remainingMiles == nil, let start = workoutManager.planBlockStartedAt {
                return Self.clock(PlanRunSteadyClock.seconds(from: start, to: now))
            }
        }
        return planBigTicked
    }

    /// The run's clock from its wall-clock start (else the passed string).
    private func runClock(at now: Date) -> String {
        guard !workoutManager.isPaused, let start = workoutManager.planRunStartedAt else { return time }
        let total = Int(PlanRunSteadyClock.seconds(from: start, to: now))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }

    /// The tick's reading (paused, or no clock yet).
    private var planBigTicked: String {
        if status.finished { return "Done" }
        if let seconds = status.remainingSeconds { return Self.clock(seconds) }
        if let miles = status.remainingMiles {
            let left = max(0, miles)
            switch shownLeftUnit {
            case "m": return "\(Int((left * 1609.344 / 10).rounded()) * 10)m"
            case "time":
                guard let pace = workoutManager.planPace ?? status.segment.quotedPace, pace > 0 else { return "--:--" }
                return Self.clock(left * pace)
            default: return String(format: "%.2fmi", left)
            }
        }
        return Self.clock(status.segmentSeconds)
    }

    private var canChangeLeftUnit: Bool {
        !status.finished && status.remainingSeconds == nil && status.remainingMiles != nil
    }

    private var shownLeftUnit: String {
        if ["m", "mi", "time"].contains(leftUnit) { return leftUnit }
        return (status.segment.distanceMiles ?? 0) < 0.95 ? "m" : "mi"
    }

    /// meters → miles → time → meters.
    private func cycleLeftUnit() {
        guard canChangeLeftUnit else { return }
        WKInterfaceDevice.current().play(.click)
        switch shownLeftUnit {
        case "m": leftUnit = "mi"
        case "mi": leftUnit = "time"
        default: leftUnit = "m"
        }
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
