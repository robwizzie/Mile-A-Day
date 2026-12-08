import SwiftUI
import HealthKit
import UIKit
import CoreLocation
import CoreMotion
import ActivityKit

// MARK: - Workout Tracking View

struct WorkoutTrackingView: View {
    @ObservedObject var healthManager: HealthKitManager
    @ObservedObject var userManager: UserManager
    let goalDistance: Double
    let startingDistance: Double
    /// Non-nil when this workout is part of a Buddy Walk.
    ///
    /// A buddy session DECORATES this tracker — it does not replace it. There is
    /// no second tracker, no second workout lock, and no second HealthKit save
    /// path, which is exactly why streaks, competitions and badges keep working
    /// untouched. When set, three things change: the activity/location pickers
    /// and the local 3-2-1 are skipped (the lobby already ran a server-synced
    /// countdown), the roster strip appears above the metrics, and the existing
    /// 1 Hz tick also reports progress to the backend.
    var buddySessionId: String? = nil
    /// Tells the presenter this cover adopted a buddy session mid-flight — the
    /// wizard's buddy card path, where setup and lobby are further STEPS of
    /// this cover's own wizard (see `BuddyWalkFlowView`) instead of the user
    /// being bounced out to the dashboard. The dashboard mirrors the id into
    /// `activeBuddySessionId`, which is what its dismiss handler reads to
    /// offer the group recap — and on the next render `buddySessionId` above
    /// arrives non-nil, making the adopted and handed-in paths
    /// indistinguishable from then on.
    var onBuddySessionAdopted: ((String) -> Void)? = nil
    /// Walk/run already answered by a Start My Mile request (Siri, Shortcuts,
    /// the Action Button, Control Center). Skips ONLY the activity step of a
    /// fresh wizard — never touches a recovered workout or a buddy hand-off,
    /// and indoor/outdoor is still asked (it picks the instrument).
    var preselectedActivity: HKWorkoutActivityType? = nil
    @Environment(\.dismiss) var dismiss

    // Shared singleton — tracking keeps running when this view is dismissed
    // (e.g. user navigates back to the dashboard mid-workout).
    @ObservedObject private var locationManager = WorkoutLocationManager.shared
    @Environment(\.duoSpread) private var duoSpread
    /// Stats or Route, on a phone's tracker during an outdoor buddy walk.
    @State private var phoneRouteSelected = false
    // Pre-start wizard, in order: activity → location → race mode → ghost
    // options (only when the race is chosen) → presence consent (once ever) →
    // countdown. Each step owns exactly one question, and every one of these
    // flags must be cleared by anything that jumps straight to tracking (the
    // buddy hand-off and workout recovery both do).
    @State private var showActivitySelection = true
    @State private var showLocationTypeSelection = false
    @State private var showRaceModeSelection = false
    @State private var showGhostOptions = false
    /// Indoor's follow-up: connect to the treadmill, or track with the phone.
    @State private var showIndoorMethod = false
    /// The treadmill connect sub-step (`TreadmillWizardPanel`).
    @State private var showTreadmillConnect = false
    /// Which way the next step transition should slide. Set immediately before
    /// the `withAnimation` that changes the step.
    @State private var wizardGoingBack = false
    @State private var selectedActivityType: HKWorkoutActivityType?
    @State private var selectedLocationType: HKWorkoutSessionLocationType = .outdoor
    @State private var countdownNumber = 3
    @State private var showCountdown = false
    /// Retained so Cancel can invalidate it — see `startCountdown`.
    @State private var countdownTimer: Timer?
    @State private var isTracking = false
    @State private var elapsedTime: TimeInterval = 0
    @State private var timer: Timer?
    @State private var workoutStartDate: Date?
    @State private var showCompletion = false
    @State private var hasShownCompletion = false // Track if we've already shown completion
    @State private var showPreviousProgress = false // Show notification when reaching previous progress
    @State private var hasReachedPreviousProgress = false // Track if we've reached starting distance
    @State private var showRecap = false
    // Recap snapshots, frozen at the moment the workout ends. The recap can't
    // read live values: after the save, the dashboard re-feeds this view fresh
    // goal/startingDistance (which now INCLUDE the finished workout), so live
    // reads would double-count the daily total while the recap is on screen.
    @State private var recapDistance: Double = 0
    @State private var recapDuration: TimeInterval = 0
    @State private var recapStartingDistance: Double = 0
    @State private var recapGoalDistance: Double = 0
    @State private var recapWorkoutId: String?
    @State private var recapWasIndoor = false
    /// The finished workout's distance came (at least partly) from a
    /// connected treadmill — the recap words its distance card for that.
    @State private var recapUsedTreadmill = false
    /// Quarter splits vs the ghost, snapshotted before tracking tears down.
    @State private var recapRaceSplits: [BestEffortStore.RaceSplit] = []
    @State private var recapGhostName: String = "your ghost"
    /// Pause-excluded elapsed time frozen at Finish. `endLiveActivity()` runs
    /// from `finishCleanup`, i.e. AFTER `stopTracking()` has cleared the pause
    /// timeline — recomputing there would hand the ended Live Activity a
    /// wall-clock duration the recap and Health both disagree with.
    @State private var finalActiveElapsed: TimeInterval?
    @State private var showStopConfirmation = false // Confirmation before ending workout
    @State private var isStopping = false // Prevents double-stop and shows "Ending..." UI
    /// Whether the Live Activity goal-completed alert was already sent (or the
    /// goal was already met before this workout started, so no alert is due).
    @State private var hasSentGoalAlert = false
    /// Live Activity push throttling — the elapsed clock ticks natively via
    /// Text(timerInterval:), so pushes are only needed when distance moves.
    /// Pushing every second exhausted ActivityKit's update budget and the
    /// system started deferring updates (frozen activity on the lock screen).
    @State private var lastActivityPushDate: Date = .distantPast
    /// The HIIT block the lock-screen card last showed.
    @State private var lastHIITCard: HIITLockCard?
    @State private var lastPushedDistance: Double = -1
    /// When the 1 Hz tick last wrote the recovery snapshot. Every write
    /// re-encodes the whole route (up to ~1 MB), so it is throttled — see
    /// `updateLiveActivity`.
    @State private var lastStatePersistDate: Date = .distantPast
    /// Live buddy roster, when this workout is part of a Buddy Walk.
    @ObservedObject private var buddyService = BuddySessionService.shared
    /// One-shot guard so the buddy auto-start can't fire twice if the view's
    /// onAppear runs again (it does when a sheet over it dismisses).
    @State private var hasAutoStartedBuddyWorkout = false
    @State private var showEndWorkoutError = false // Show error alert when starting fails (workout lock)
    @State private var endWorkoutErrorMessage = "" // Error message for the start-failure alert
    /// Health WRITE access is off — the save fails every time until re-enabled,
    /// so we offer an actionable path to Settings instead of a dead-end error.
    @State private var showHealthAccessAlert = false
    /// Quiet, non-blocking confirmation for a transient save failure where the
    /// mile still counts (Health access is fine) — no scary blocking alert.
    @State private var showSaveFallbackToast = false
    @State private var endWorkoutTimeoutTask: DispatchWorkItem? // Timeout for end workout flow
    /// Keeps the process alive through the async HealthKit save. Ending the
    /// workout stops location updates — the only thing that kept the app
    /// running in the background — so a user who taps End and pockets the
    /// phone was suspended mid-chain: no save, no cleanup, and the 10s
    /// timeout couldn't fire either.
    @State private var finishBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    @State private var trackingMetricsHeight: CGFloat = 0 // Measured height of the scrollable metrics area
    @State private var workoutSession: HKWorkoutSession?
    @State private var workoutBuilder: HKWorkoutBuilder?
    @State private var workoutActivity: Activity<WorkoutActivityAttributes>?
    // Mid-run photo capture: snap now, decide at the end of the run whether
    // it becomes the post. Shots are stashed in MidRunPhotoStash and offered
    // by the post-run photo prompt.
    @State private var showMidRunCamera = false
    @State private var midRunImage: UIImage?
    @State private var midRunSnapCount = 0
    /// Mid-run snap review tray (view + delete without touching tracking).
    @State private var showSnapTray = false
    /// Cheap downsampled thumb of the newest snap for the tray chip.
    @State private var lastSnapThumb: UIImage?
    @State private var showSnapSavedToast = false
    /// Whether the snap the toast is about was a FRONT & BACK press, so the
    /// toast can say so. Set on the way in, read only while it's on screen.
    @State private var lastSnapWasDual = false
    /// Import a photo taken on THIS walk from the library (time-windowed).
    @State private var showLibraryImport = false
    /// Transient result banner for a library import (message, success?).
    @State private var importToast: ImportToast?

    private struct ImportToast: Equatable {
        let text: String
        let ok: Bool
    }

    // Live presence: which friends are out right now + hypes that land
    // mid-walk. The consent interstitial runs ONCE (first tracked workout on
    // this build), between picking a location and the countdown.
    @ObservedObject private var livePresence = LivePresenceService.shared
    /// Published coach lines, echoed on screen under the delta chip.
    @ObservedObject private var coach = GhostCoach.shared
    /// The coach's own on/off, mirrored so the in-workout speaker button and
    /// the Settings row are the same switch rather than two that drift.
    @AppStorage(GhostCoach.enabledKey) private var coachEnabled = true
    @State private var hypeToast: String?
    @AppStorage("hasAnsweredLivePresenceConsent") private var hasAnsweredLivePresenceConsent = false
    @State private var showPresenceConsent = false

    // Ghost race: opt-in per session from the pre-start card (never a
    // default). `raceGhost` is resolved once at startWorkout; nil = not
    // racing. The verdict freezes at the 1.0-mile crossing. Session-local by
    // design: recovery relaunches skip the pre-start flow, so a recovered
    // workout never races (its effort curve starts mid-distance anyway).
    //
    // WHAT is raced is the user's choice — recorded best, PR pace, or a time
    // they typed — held in `raceTarget` and picked on the ghost-options step.
    // It persists across sessions per activity, so a walker who races 12:00
    // gets 12:00 offered again next time rather than re-deciding every walk.
    @State private var raceArmed = false
    @State private var raceGhost: BestEffortStore.BestMileEffort?
    /// How to name the ghost in copy ("your best mile", "your target").
    @State private var raceGhostName = "your best mile"
    @State private var raceFinalDelta: TimeInterval?
    /// One completed race, held from the moment it's decided until the
    /// HealthKit metadata stamp carries it onto the saved workout (and from
    /// there to the server). Signed: positive won, negative lost.
    struct RaceStamp {
        let marginSeconds: Double
        let ghostSeconds: Double
        let friendUserId: String?
    }
    @State private var pendingRaceStamp: RaceStamp?
    /// Chosen target, per activity, remembered between sessions.
    @AppStorage("ghostTargetV1.running") private var runTargetStorage = ""
    @AppStorage("ghostTargetV1.walking") private var walkTargetStorage = ""
    /// Drops the NEW pill on the arming card until the race is first set up.
    @AppStorage("hasArmedGhostRaceOnce") private var hasArmedGhostRaceOnce = false
    /// Set in the buddy flow's ghost step — a buddy session skips the whole
    /// pre-start wizard, where the solo race steps live. Read once on the
    /// buddy hand-off, and only counts for the session it was armed for.
    @AppStorage(BuddyGhostArming.armedSessionKey) private var armedGhostSessionId = ""
    /// Drops the buddy card's NEW pill once it's been opened once.
    @AppStorage("hasOpenedBuddyStartOnce") private var hasOpenedBuddyStartOnce = false
    /// The buddy flow, as further STEPS of this wizard rather than as modals
    /// over it — setup, lobby and countdown all render in place, on the same
    /// gradient under the same top bar, and the hand-off starts tracking in
    /// the cover that was already hosting them. Nil = not in it.
    @State private var buddyFlowEntry: BuddyWalkFlowEntry?
    /// Session adopted by the in-cover lobby hand-off. `buddySessionId` is the
    /// presenter's copy and only arrives non-nil a render after
    /// `onBuddySessionAdopted` fires — this one is set synchronously, so the
    /// hand-off can start tracking without waiting on that round trip.
    @State private var adoptedBuddySessionId: String?

    /// Non-nil while this workout is a buddy walk, whichever door it came in
    /// through: handed in by the presenter (the lobby ran over the dashboard)
    /// or adopted mid-cover (the lobby ran in here, over the wizard). Every
    /// buddy check in this file reads THIS, never `buddySessionId` raw.
    private var effectiveBuddySessionId: String? {
        buddySessionId ?? adoptedBuddySessionId
    }

    /// The running workout's own answers to the buddy lobby's questions, for
    /// a mid-walk join (see `BuddyMidWalkJoinStrip.Answers`).
    private var midWalkJoinAnswers: BuddyMidWalkJoinStrip.Answers {
        BuddyMidWalkJoinStrip.Answers(
            isRunning: selectedActivityType == .running,
            locationType: selectedLocationType == .indoor ? .indoor : .outdoor
        )
    }

    private var raceActivityKey: String {
        selectedActivityType == .running ? "running" : "walking"
    }

    /// Seed pace for a run ghost — the backend fastest-mile PR (minutes/mile
    /// on the user model → seconds/mile).
    private var raceSeedPaceSeconds: Double? {
        let pace = userManager.currentUser.fastestMilePace
        guard pace > 0 else { return nil }
        return pace * 60
    }

    /// The stored target for the CURRENT activity, or the best default. Never
    /// nil: a custom time is always available, so every session can race.
    private var raceTarget: BestEffortStore.GhostTarget {
        let stored = raceActivityKey == "running" ? runTargetStorage : walkTargetStorage
        if let target = BestEffortStore.GhostTarget(storage: stored),
            BestEffortStore.resolve(
                target, activityKey: raceActivityKey,
                seedPaceSecondsPerMile: raceSeedPaceSeconds) != nil
        {
            return target
        }
        return BestEffortStore.defaultTarget(
            for: raceActivityKey, seedPaceSecondsPerMile: raceSeedPaceSeconds)
    }

    private func storeRaceTarget(_ target: BestEffortStore.GhostTarget) {
        if raceActivityKey == "running" {
            runTargetStorage = target.storage
        } else {
            walkTargetStorage = target.storage
        }
    }

    /// The armed target, resolved into something raceable.
    private var resolvedGhost: BestEffortStore.ResolvedGhost? {
        BestEffortStore.resolve(
            raceTarget, activityKey: raceActivityKey,
            seedPaceSecondsPerMile: raceSeedPaceSeconds)
    }

    /// Live ahead(+)/behind(−) seconds vs the ghost at the current distance,
    /// or the frozen verdict once the mile completes. Nil while not racing or
    /// in the first steps (no meaningful delta yet).
    /// The finish line, in miles. A mile for every ghost that IS a mile effort
    /// (recorded best, PR, a friend's); whatever the user set for a custom
    /// pace target. Never read a literal 1.0 against a ghost again — a 5K
    /// target would freeze its verdict a third of the way in.
    private var raceTargetDistance: Double {
        max(raceGhost?.distanceMiles ?? 1.0, 0.1)
    }

    /// What the COACH measures against when no ghost is armed: the day's goal.
    /// It only drives the halfway turnaround cue in that case, which still
    /// wants a distance to be half OF.
    private var coachTargetDistance: Double {
        raceGhost != nil ? raceTargetDistance : max(goalDistance, 0.1)
    }

    private var raceDeltaSeconds: TimeInterval? {
        guard let ghost = raceGhost else { return nil }
        if let frozen = raceFinalDelta { return frozen }
        // Raced against the DISPLAYED distance (`liveDistance`), the same
        // figure the effort curve samples and Finish saves — reading raw GPS
        // accrual here would put the chip and the ring on different miles.
        let d = min(locationManager.liveDistance, raceTargetDistance)
        guard d > 0.02 else { return nil }
        return BestEffortStore.timeAtDistance(d, in: ghost) - locationManager.raceClockSeconds
    }

    /// Freeze the verdict the moment the live mile completes, using the
    /// interpolated crossing time from the effort curve — accurate no matter
    /// when the tick that notices runs.
    private func updateRaceFreezeIfNeeded() {
        let finishLine = raceTargetDistance
        guard let ghost = raceGhost, raceFinalDelta == nil,
            locationManager.liveDistance >= finishLine
        else { return }
        let curve = locationManager.effortCurve
        guard let crossing = curve.firstIndex(where: { $0.d >= finishLine }) else { return }
        let b = curve[crossing]
        var myMileSeconds = b.t
        if crossing > 0 {
            let a = curve[crossing - 1]
            let span = b.d - a.d
            if span > 0 {
                myMileSeconds = a.t + (b.t - a.t) * ((finishLine - a.d) / span)
            }
        }
        let finalDelta = ghost.seconds - myMileSeconds
        withAnimation(.spring(response: 0.4)) {
            raceFinalDelta = finalDelta
        }
        MADHaptics.action()
        GhostCoach.shared.finish(won: finalDelta > 0, marginSeconds: finalDelta)
    }

    // Workout distance only (starts at 0). `liveDistance` is THE number:
    // monotonic (never ticks down) and saved verbatim at Finish, so the
    // ring, the celebration, the recap, and HealthKit all agree by
    // construction. Showing raw GPS accrual here is how a jitter-inflated
    // walk read "100%" live and then dropped to 80% the moment Finish
    // reconciled it against the pedometer.
    private var currentDistance: Double {
        locationManager.liveDistance
    }

    // Total daily distance (starting + workout)
    private var totalDailyDistance: Double {
        startingDistance + currentDistance
    }

    private var progress: Double {
        min(totalDailyDistance / goalDistance, 1.0)
    }

    private var formattedTime: String {
        let minutes = Int(elapsedTime) / 60
        let seconds = Int(elapsedTime) % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    /// Wall time since the workout started, minus every manual pause.
    ///
    /// THE duration figure: the on-screen clock, the Live Activity, the buddy
    /// heartbeat and the recap all read it, and HealthKit independently
    /// derives the same number from the pause/resume events written at finish
    /// — so the card, the lock screen and Apple Health agree.
    ///
    /// Derived from `workoutStartDate` rather than accumulated on the tick, so
    /// it stays correct across a backgrounded (suspended) timer and across a
    /// relaunch, where `pausedSeconds` is rehydrated from the persisted
    /// pause intervals.
    private var activeElapsedTime: TimeInterval {
        guard let start = workoutStartDate else { return elapsedTime }
        return max(0, Date().timeIntervalSince(start) - locationManager.pausedSeconds)
    }

    // MARK: - Pre-start wizard chrome

    /// Back chevron + progress. Every pre-start step uses this so the three
    /// screens read as one flow rather than three views that happen to share a
    /// gradient. `step` is 1-based; the ghost-options screen passes 3 as well,
    /// because it's a sub-step of the race choice, not a fourth question.
    private func wizardTopBar(step: Int, onBack: @escaping () -> Void) -> some View {
        WizardTopBar(step: step, onBack: onBack)
    }

    /// Glyph + question, identical on every step.
    private func wizardHeader(glyph: WizardGlyph, title: String, subtitle: String) -> some View {
        WizardHeader(glyph: glyph, title: title, subtitle: subtitle)
    }

    /// Which pre-start step is on screen, derived from the flags so the
    /// wizard can be rendered as ONE scaffold instead of four screens.
    enum PreStartStep {
        case activity, location, indoorMethod, treadmill, mode, ghostOptions

        /// Which progress segment to fill. Ghost options is a SUB-step of the
        /// mode choice, not a fourth question, so it shares segment 3; the
        /// indoor follow-up and the treadmill connect are sub-steps of Where,
        /// so they share 2.
        var indicator: Int {
            switch self {
            case .activity: return 1
            case .location, .indoorMethod, .treadmill: return 2
            case .mode, .ghostOptions: return 3
            }
        }
    }

    private var currentPreStartStep: PreStartStep? {
        if showActivitySelection { return .activity }
        if showLocationTypeSelection { return .location }
        if showIndoorMethod { return .indoorMethod }
        if showTreadmillConnect { return .treadmill }
        if showRaceModeSelection { return .mode }
        if showGhostOptions { return .ghostOptions }
        return nil
    }

    /// The whole pre-start wizard, as one screen whose CONTENTS change.
    ///
    /// The gradient behind this never re-rendered, but the step content used to
    /// slide as a single block — back bar, progress dots, glyph and title
    /// included — so every answer looked like the entire screen being replaced.
    /// Now the chrome is rendered once and holds still: only the question
    /// crossfades and only the options slide, which is the part that actually
    /// changed.
    private func preStartWizard(_ step: PreStartStep) -> some View {
        VStack(spacing: 0) {
            // Persistent. The dots and the back action change, the bar doesn't.
            wizardTopBar(step: step.indicator) { goBack(from: step) }

            if step == .ghostOptions {
                ghostOptionsBody
                    .transition(wizardTransition)
            } else {
                // Centred when it fits, scrollable when it doesn't.
                //
                // The steps used to be Spacer-padded into a fixed frame, which
                // was fine at two option cards and is not at three: on a 375pt
                // phone the activity step's content is taller than the screen,
                // and a plain VStack answers that by silently clipping the
                // bottom card. `minHeight: geo.size.height` keeps the Spacers
                // doing the centring on every phone that has the room, and
                // hands the overflow to the ScrollView on the ones that don't.
                GeometryReader { geo in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 28) {
                            Spacer(minLength: 8)

                            // Both animated regions sit in a ZStack so the
                            // outgoing and incoming copies OVERLAP. In a VStack
                            // they'd each be allocated their own row
                            // mid-transition and everything below would jump —
                            // the exact thing this restructure is meant to stop.
                            ZStack {
                                // Crossfades in place rather than sliding: the
                                // question is part of the frame, so moving it is
                                // what made the whole screen feel like it
                                // swapped.
                                wizardHeader(
                                    glyph: glyph(for: step),
                                    title: title(for: step),
                                    subtitle: subtitle(for: step)
                                )
                                .id(step)
                                .transition(.opacity)
                            }

                            ZStack {
                                VStack(spacing: 16) { options(for: step) }
                                    .id(step)
                                    .transition(wizardTransition)
                            }
                            // 20, not 32. The option cards are the widest thing
                            // on this screen and the titles inside them are the
                            // tightest fit, so the gutter is the cheapest 24pt
                            // to give back.
                            .padding(.horizontal, 20)

                            Spacer(minLength: 8)
                        }
                        .frame(minHeight: geo.size.height)
                    }
                }
            }
        }
    }

    /// Forward slides in from the trailing edge, Back from the leading edge —
    /// so the wizard reads as depth rather than as unrelated crossfades.
    private var wizardTransition: AnyTransition {
        WizardMotion.transition(goingBack: wizardGoingBack)
    }

    // MARK: - Per-step content

    private func glyph(for step: PreStartStep) -> WizardGlyph {
        let activity = selectedActivityType == .running ? "figure.run" : "figure.walk"
        switch step {
        case .activity: return .symbol("figure.walk")
        case .location: return .symbol(activity)
        case .indoorMethod, .treadmill: return .symbol(indoorLocationIcon)
        // NOT the ghost: racing is one of the two answers here, and putting its
        // mascot above the question pre-announces the winner.
        case .mode: return .symbol("stopwatch")
        case .ghostOptions: return .ghost
        }
    }

    private func title(for step: PreStartStep) -> String {
        switch step {
        case .activity: return "Choose Activity Type"
        case .location: return "Choose Location"
        case .indoorMethod: return "How should we track it?"
        case .treadmill:
            return TreadmillWizardCopy.title(TreadmillLink.shared, activityNoun: activityNoun)
        case .mode: return "Choose Your Mode"
        case .ghostOptions: return "Ghost Race"
        }
    }

    private func subtitle(for step: PreStartStep) -> String {
        switch step {
        case .activity: return "Select how you'll complete your mile"
        case .location: return "Where will you be working out?"
        case .indoorMethod: return "On a gym treadmill? Connecting gives you its exact distance."
        case .treadmill:
            return TreadmillWizardCopy.subtitle(TreadmillLink.shared, activityNoun: activityNoun)
        case .mode: return "Race a time, or just log the miles."
        case .ghostOptions: return "Pick a time to chase."
        }
    }

    private func goBack(from step: PreStartStep) {
        switch step {
        case .activity:
            // Leaving the wizard: let go of a treadmill connected on Where.
            if !isTracking { TreadmillLink.shared.disconnect() }
            dismiss()
        case .indoorMethod:
            goBack(to: { showLocationTypeSelection = true },
                   from: { showIndoorMethod = false })
        case .treadmill:
            TreadmillLink.shared.disconnect()
            goBack(to: { showIndoorMethod = true },
                   from: { showTreadmillConnect = false })
        case .location:
            goBack(to: { showActivitySelection = true },
                   from: { showLocationTypeSelection = false })
        case .mode:
            goBack(to: { showLocationTypeSelection = true },
                   from: { showRaceModeSelection = false })
        case .ghostOptions:
            goBack(to: { showRaceModeSelection = true },
                   from: { showGhostOptions = false })
        }
    }

    @ViewBuilder
    private func options(for step: PreStartStep) -> some View {
        switch step {
        case .activity:
            workoutOptionButton(icon: "figure.run", title: "Run", subtitle: "Track as a running workout") {
                selectActivity(.running)
            }
            workoutOptionButton(icon: "figure.walk", title: "Walk", subtitle: "Track as a walking workout") {
                selectActivity(.walking)
            }
            buddyOptionButton

        case .location:
            workoutOptionButton(icon: "location.fill", title: "Outdoor", subtitle: "Uses GPS for accurate tracking") {
                selectLocationType(.outdoor)
            }
            workoutOptionButton(icon: indoorLocationIcon, title: "Indoor", subtitle: "Treadmill, track or anywhere inside") {
                chooseIndoor()
            }

        // Two plain answers, nothing else to read. Connecting is offered, never
        // required: "Track with my phone" is the indoor walk the app always had.
        case .indoorMethod:
            workoutOptionButton(icon: TreadmillFormat.glyph, title: "Connect to the treadmill", subtitle: "Most accurate. Works with many gym treadmills.") {
                chooseTreadmill()
            }
            workoutOptionButton(icon: "iphone", title: "Track with my phone", subtitle: "Uses motion sensors. You can fix the distance at the end.") {
                selectLocationType(.indoor, from: .indoorMethod)
            }

        case .treadmill:
            TreadmillWizardPanel(
                activityNoun: activityNoun,
                onConfirmed: { selectLocationType(.indoor, from: .treadmill) },
                onSkip: {
                    TreadmillLink.shared.disconnect()
                    selectLocationType(.indoor, from: .treadmill)
                }
            )

        case .mode:
            // Run Plans v2 (Mile A Day+): today's planned run, when there is
            // one. Renders nothing otherwise, so the two cards below are untouched.
            PlanRunModeOption(isRunning: selectedActivityType == .running) { choosePlanRun() }

            workoutOptionButton(
                icon: selectedActivityType == .running ? "figure.run" : "figure.walk",
                title: "Just Track It",
                subtitle: "No clock to chase — every mile still counts."
            ) {
                chooseRaceMode(ghost: false)
            }
            // Always on this step, unlike the plan option (which renders
            // nothing until a plan is cached), so the plan read is kicked here.
            .task { await PlanRunModeOption.refreshIfPlus() }

            // HIIT: a guided interval session, with or without a run plan.
            // Renders nothing for a walk.
            HIITModeOption(isRunning: selectedActivityType == .running) { chooseHIIT() }

            workoutOptionButton(
                leading: {
                    GhostSprite(size: 34, glancesBack: true)
                        .frame(width: 50)
                },
                title: "Ghost Race",
                subtitle: ghostRaceSubtitle,
                // NOT featured — same surface and stroke as "Just Track It".
                // The buddy card on the step before learned this already: a
                // brighter card among plain ones reads as the one you are
                // supposed to pick, and neither of these two is. The "NEW"
                // badge is what introduces the feature, and it retires itself
                // after the first race.
                badge: hasArmedGhostRaceOnce ? nil : "NEW",
                // No time here on purpose. The next screen is where the target
                // is chosen, and printing one before that reads as a decision
                // already made — for a first-time racer it's a number they've
                // never seen, attached to a choice they haven't made yet.
                accessory: { optionChevron }
            ) {
                chooseRaceMode(ghost: true)
            }

        case .ghostOptions:
            EmptyView()
        }
    }

    // MARK: - Step 4: Ghost options

    /// The picker, inline. Same content the buddy lobby shows as a sheet — it
    /// just gets the wizard's background instead of modal chrome.
    ///
    /// No top bar of its own: `preStartWizard` renders that once for every
    /// step, which is what keeps the frame still while the contents change.
    private var ghostOptionsBody: some View {
        GhostRaceOptionsContent(
            activityKey: raceActivityKey,
            seedPaceSeconds: raceSeedPaceSeconds,
            current: raceArmed ? raceTarget : nil,
            // White, not the workout color: this renders on the tracker's
            // red gradient, where a red CTA would vanish. Matches the
            // presence-consent step's primary button on the same screen.
            accent: .white,
            accentForeground: Color(red: 0.5, green: 0.15, blue: 0.2),
            declineTitle: "Skip the race",
            onRace: { armGhost($0) },
            onDecline: { chooseRaceMode(ghost: false) }
        )
    }

    /// What to say about the finished mile.
    ///
    /// The win condition is BEATING THE GHOST YOU CHOSE, which is deliberately
    /// not the same thing as setting a record: someone chasing a 12:00 target
    /// who runs 11:20 has won their race even though their all-time best is
    /// 9:40. Keying the celebration off `.newBest` alone (as this did) left
    /// exactly that person with silence. A new record on top is extra credit,
    /// mentioned in the same breath.
    private func celebrateRaceOutcome(_ outcome: BestEffortStore.FinishOutcome) {
        let recordSeconds: Double? = {
            switch outcome {
            case .newBest(let seconds, _): return seconds
            case .baselineSet(let seconds): return seconds
            case .slower, .notAMile: return nil
            }
        }()

        // Every COMPLETED race is recorded, win or loss. `raceFinalDelta` is the
        // frozen verdict at the 1.0-mile crossing — the same number the chip
        // showed — and its sign is the result: positive won, negative lost.
        //
        // Losses used to vanish entirely, which meant the feature could only
        // ever show you your victories: no history, no "two seconds away", no
        // reason to come back. The stamp is separate from the celebration for
        // exactly that reason — one records, the other congratulates.
        //
        // MILE races only. The stamp travels to the server as
        // `ghostTargetSeconds`, which `ghostRaceParams` (workoutService)
        // validates against MIN/MAX_PLAUSIBLE_MILE_SECONDS — a 10K target
        // total blows past the ceiling and the server nulls the margin, the
        // target AND the friend id together. Sending a number that gets
        // silently discarded is worse than sending none, and re-pointing the
        // field at a per-mile pace would change what a shipped server thinks
        // it is holding. Carrying longer races needs a distance on the wire
        // and a backend deploy ahead of the app; until then a 5K ghost is a
        // local result.
        if let ghost = raceGhost, let delta = raceFinalDelta,
            abs(ghost.distanceMiles - 1.0) < 0.005
        {
            pendingRaceStamp = RaceStamp(
                marginSeconds: delta,
                ghostSeconds: ghost.seconds,
                // Whose ghost it was, when it was a friend's. Read from the
                // armed target rather than the resolved one — `ResolvedGhost`
                // deliberately keeps only a display name.
                friendUserId: raceTarget.friendUserId
            )
        }

        // Won: the popup. A LOSS stays silent here on purpose — the frozen chip
        // already told that story mid-workout and the ghost lives another day.
        if let ghost = raceGhost, let delta = raceFinalDelta, delta > 0 {
            CelebrationManager.shared.addCelebration(
                .ghostBeaten(
                    win: GhostRaceWin(
                        marginSeconds: delta,
                        mileSeconds: max(0, ghost.seconds - delta),
                        ghostSeconds: ghost.seconds,
                        ghostName: raceGhostName,
                        activityKey: raceActivityKey,
                        newRecordSeconds: recordSeconds,
                        friendUserId: raceTarget.friendUserId,
                        workoutId: nil,
                        distanceMiles: ghost.distanceMiles
                    )
                )
            )
            return
        }

        // Didn't race, or lost. A LOSS stays silent — the frozen chip already
        // told that story mid-workout and the ghost lives another day — but a
        // first-ever recorded mile is still worth naming, because it's what
        // makes the race available next time.
        guard raceGhost == nil, case .baselineSet = outcome, let seconds = recordSeconds else {
            return
        }
        CelebrationManager.shared.addCelebration(
            .milestone(
                title: "Baseline Mile Set",
                description:
                    "\(BestEffortStore.formatSeconds(seconds)) is your mile to beat. Race it from your next session.",
                icon: "stopwatch"
            ))
    }

    /// Copy for the Ghost Race option.
    ///
    /// Deliberately names no specific ghost. This card used to print the exact
    /// time it would race, and a variant of it named the target ("Chase your
    /// best…") — both presume a choice that is made on the NEXT screen, where
    /// you can pick your best, your PR, a friend's mile, or any time you type.
    /// For a first-time racer the old version was a number they'd never seen
    /// attached to a decision they hadn't made.
    private var ghostRaceSubtitle: String {
        "Chase your best, a friend's, or any time you pick — live ahead/behind on screen."
    }

    // MARK: - Countdown

    private var countdownContent: some View {
        VStack(spacing: 0) {
            Spacer()

            Text("\(countdownNumber)")
                .font(.system(size: 120, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .scaleEffect(countdownNumber > 0 ? 1.0 : 0.5)
                .opacity(countdownNumber > 0 ? 1.0 : 0.0)
                .animation(.spring(response: 0.5, dampingFraction: 0.6), value: countdownNumber)

            Spacer()

            // The last exit before a workout exists. Tapping Run when you meant
            // Walk, or opening this by accident, otherwise costs a junk workout
            // that has to be deleted afterwards — and a deleted workout still
            // churns the day's feed roles and streak recompute. Nothing has
            // been created yet at this point, so cancelling here is clean.
            //
            // Deliberately large and low: it's on screen for three seconds and
            // the user is often already moving.
            Button {
                cancelCountdown()
            } label: {
                Text("Cancel")
                    // A 52pt capsule: grows, but stays inside it.
                    .madFont(size: 17, weight: .semibold, design: .rounded, maxScale: 1.5)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(
                        Capsule()
                            .fill(Color.white.opacity(0.15))
                            .overlay(
                                Capsule().strokeBorder(
                                    Color.white.opacity(0.4), lineWidth: 1.5)
                            )
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 48)
            .padding(.bottom, 64)
        }
        .onAppear {
            startCountdown()
        }
    }

    // MARK: - Active Tracking

    private var activeTrackingContent: some View {
        // The two controls a user can never lose access to — the back button and,
        // critically, the Stop Workout button — are PINNED outside the scroll area
        // so they're always on screen regardless of device size or Dynamic Type.
        // Only the metrics in the middle scroll if they can't all fit, so nobody
        // ever has to scroll to find how to end their workout.
        GeometryReader { screen in
            VStack(spacing: 0) {
                HStack {
                    Button(action: { dismiss() }) {
                        HStack(spacing: 8) {
                            Image(systemName: "chevron.left")
                                .font(.title3)
                                .fontWeight(.semibold)
                            Text("Dashboard")
                                .font(.body)
                                .fontWeight(.medium)
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                    }
                    Spacer()
                    // Mid-run snap: see something worth keeping, capture it in
                    // one tap, keep moving — the end-of-run prompt asks whether
                    // it becomes the post. Pinned in the top bar so it never
                    // crowds the metrics or the Stop button. Once snaps exist,
                    // a camera-app-style thumbnail chip opens the review tray.
                    if MADCameraView.isAvailable && !isStopping {
                        HStack(spacing: 10) {
                            if midRunSnapCount > 0 {
                                midRunTrayButton
                            }
                            midRunLibraryButton
                            midRunCameraButton
                        }
                        .padding(.trailing, 20)
                    }
                }
                .padding(.top, 16)

                // Scrollable metrics. The inner stack is pinned to at least the
                // viewport height (measured below) so the metrics stay vertically
                // centered when they fit, but collapse the Spacers and scroll when
                // they don't — without ever pushing the Stop button off-screen.
                // Spacing and ring size adapt to the screen height so compact
                // devices fit without scrolling while large ones keep the airy look.
                if offersPhoneRoute {
                    phoneRouteTabs
                }
                HStack(spacing: 0) {
                if showsPlanRunPager {
                    planRunPagerContent
                } else if showsHIITPage {
                    hiitPageContent
                } else {
                ScrollView {
                    VStack(spacing: metricSpacing(for: screen.size.height)) {
                        Spacer(minLength: 0)

                        // Health banner outranks the roster: "your tracking is
                        // broken" has to be the first thing read, or the user
                        // watches a crew scroll by while their own mile counts
                        // nothing.
                        trackingHealthBanner

                        // Buddy Walk roster sits ABOVE your own metrics: the
                        // crew is context, your distance is still the subject.
                        buddyTopStrip

                        // Indoor only: read a gym treadmill's own belt distance
                        // over Bluetooth. Renders nothing outdoors, or when the
                        // indoor session fell back to GPS.
                        if isTracking, !isStopping, locationManager.acceptsTreadmill {
                            TreadmillTrackerRow()
                        }

                        // A plan run here only when the two-page plan screen
                        // can't have the middle (Duo buddy command center):
                        // its glance page at a fixed height.
                        if PlanRunCoachV2.shared.isActive {
                            PlanRunGlancePage(miles: currentDistance, time: formattedTime,
                                              paused: locationManager.isPaused || locationManager.isAutoPaused)
                                .frame(height: 480)
                        }

                        distanceDisplay

                        progressRing(diameter: ringDiameter(for: screen.size.height))

                        timeDisplay

                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: trackingMetricsHeight)
                    // Keep scrolled content from butting up against the pinned button.
                    .padding(.bottom, 8)
                }
                .scrollBounceBehavior(.basedOnSize)
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { trackingMetricsHeight = geo.size.height }
                            .onChange(of: geo.size.height) { _, newValue in
                                trackingMetricsHeight = newValue
                            }
                    }
                )
                .frame(maxWidth: .infinity)
                // Hidden, not removed: the metrics keep their measured height
                // and scroll position for the moment you tap back.
                .opacity(showingPhoneRoute ? 0 : 1)
                .accessibilityHidden(showingPhoneRoute)
                .overlay { phoneRoutePage }
                }

                if showsBuddyCommandCenter, let session = buddyService.session {
                    DuoBuddyPanel(session: session) {
                        BuddyRosterStrip(
                            session: session,
                            currentUserId: buddyService.currentUserId,
                            myPause: locationManager.isPausedForCrew
                        )
                    }
                    .frame(maxWidth: .infinity)
                }
                }

                workoutControls
            }
        }
        // The keyboard must never resize this screen. `GeometryReader` above
        // reports whatever height it is GIVEN, and SwiftUI hands a view the
        // screen minus the keyboard's safe-area inset — so a keyboard raised
        // anywhere before this cover opened (the Friends search, a caption
        // field) takes ~340pt off `screen.size.height`. Everything here is
        // derived from that number: the metrics column shrinks, the ring
        // collapses to its 150pt floor, and `workoutControls` — pinned to the
        // BOTTOM of a container that now ends halfway up the display — floats
        // into the middle of the screen on top of the ring, with dead space
        // beneath it. That is the user-reported shape exactly.
        //
        // Nothing on this screen takes text input, so there is no keyboard
        // avoidance to preserve: the inset is pure loss here.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .opacity(showCompletion || showPreviousProgress ? 0 : 1)
        .overlay(previousProgressOverlay)
        .overlay(goalCompletionOverlay)
        .overlay(alignment: .top) { snapSavedToast }
        .overlay(alignment: .top) { importToastView }
        .overlay(alignment: .top) { saveFallbackToast }
        // Rendered HERE, not by the global banner: this view is a
        // fullScreenCover, which sits on top of MainTabView's InAppBanner
        // overlay — a hype toast anywhere else is invisible mid-workout.
        .overlay(alignment: .top) { hypeReceivedToast }
        // Dynamic Type: the labels, banners, chips and toasts here grow; the
        // live numbers (distance, ring %, time) stay fixed on purpose — they
        // are already the largest text on the phone and the metric column is
        // sized from the screen height. The column scrolls and the controls
        // are pinned, so the labels can take the card cap.
        .madTypeCap(.madCardCap)
        .onChange(of: livePresence.sessionHypes.count) { oldCount, newCount in
            guard newCount > oldCount, let latest = livePresence.sessionHypes.last else { return }
            MADHaptics.action()
            withAnimation(.spring(response: 0.35)) {
                hypeToast = "\(latest.senderName) hyped you mid-\(selectedActivityType == .running ? "run" : "walk")!"
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                withAnimation { hypeToast = nil }
            }
            // Carry the hype onto the Live Activity right away — the 30s
            // cadence would otherwise sit on the moment. Only mid-workout:
            // `updateLiveActivity` creates an activity when it holds none, so
            // a hype landing on the recap would raise a new one for a walk
            // that is over — and it would read TRACKING INTERRUPTED 3 min later.
            guard isTracking, !isStopping else { return }
            lastActivityPushDate = .distantPast
            updateLiveActivity()
        }
    }

    /// "🔥 Davey hyped you mid-walk!" — same quiet pattern as the snap toast.
    @ViewBuilder
    private var hypeReceivedToast: some View {
        if let text = hypeToast {
            HStack(spacing: 8) {
                Image(systemName: "flame.fill")
                    .madFont(size: 15, weight: .bold)
                    .foregroundColor(.orange)
                Text(text)
                    .madFont(size: 14, weight: .bold, design: .rounded)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                Capsule()
                    .fill(Color.black.opacity(0.75))
                    .overlay(Capsule().strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
            )
            .padding(.top, 72)
            .transition(.move(edge: .top).combined(with: .opacity))
            .allowsHitTesting(false)
        }
    }

    // MARK: - Mid-Run Photo Capture

    /// Camera-app pattern: the newest snap as a thumbnail chip beside the
    /// shutter. Tapping it opens the review tray — a sheet OVER the tracking
    /// screen, so distance/time keep counting underneath — where shots can be
    /// checked full-size, saved, or deleted on the spot instead of waiting
    /// for the end-of-run prompt.
    private var midRunTrayButton: some View {
        Button {
            MADHaptics.tap()
            showSnapTray = true
        } label: {
            Group {
                if let thumb = lastSnapThumb {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .accessibilityLabel("Photos from this workout")
                } else {
                    Image(systemName: "photo.on.rectangle")
                        .accessibilityLabel("Photos from this workout")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.white.opacity(0.18))
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
            )
            .overlay(alignment: .topTrailing) {
                // Capped for WIDTH, not for truth — the tray holds as many
                // as were taken. An 18pt disc fits two digits.
                Text(midRunSnapCount > 99 ? "99+" : "\(midRunSnapCount)")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .foregroundColor(.white)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Color.orange))
                    .offset(x: 5, y: -5)
            }
        }
        .buttonStyle(PlainButtonStyle())
        .sheet(isPresented: $showSnapTray) {
            SnapGalleryView(title: "Your snaps", onStashChanged: refreshSnapState)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        // Stop flow takes over the screen — the tray must not sit on top.
        .onChange(of: isStopping) { _, stopping in
            if stopping { showSnapTray = false }
        }
    }

    private func refreshSnapState() {
        midRunSnapCount = MidRunPhotoStash.count
        lastSnapThumb = MidRunPhotoStash.latestThumbnail()
    }

    /// Import a photo taken DURING this walk/run from the library. Camera-only
    /// authenticity is preserved by the time-window check in the picker — you
    /// can use a system-camera shot from this walk, but not an old photo.
    /// Shared look for the mid-run photo buttons so the camera and library
    /// controls are the exact same size and weight (they used to differ — 40 vs
    /// 44, icon 15 vs 17). Both read as one matched pair sitting in the top bar.
    private func midRunCircleIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 17, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 44, height: 44)
            .background(
                Circle()
                    .fill(Color.white.opacity(0.18))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 1))
            )
    }

    private var midRunLibraryButton: some View {
        Button {
            MADHaptics.tap()
            showLibraryImport = true
        } label: {
            midRunCircleIcon("photo.badge.plus")
                .accessibilityLabel("Add a photo from your library")
        }
        .buttonStyle(PlainButtonStyle())
        .fullScreenCover(isPresented: $showLibraryImport) {
            WorkoutPhotoImportPicker(
                window: importWindow,
                activityNoun: activityNoun
            ) { result in
                showLibraryImport = false
                handleImportResult(result)
            }
        }
        .onChange(of: isStopping) { _, stopping in
            if stopping { showLibraryImport = false }
        }
    }

    /// Accepted capture-time window: from just before the workout started
    /// (a photo snapped at the trailhead counts) through now, with a small
    /// forward buffer so a shot taken while browsing the picker still passes.
    private var importWindow: ClosedRange<Date> {
        let start = (workoutStartDate ?? Date()).addingTimeInterval(-5 * 60)
        let end = Date().addingTimeInterval(2 * 60)
        return start...max(start, end)
    }

    private func handleImportResult(_ result: WorkoutPhotoImportResult) {
        switch result {
        case .accepted(let image):
            stashImported(image)
        case .acceptedPair(let primary, let secondary, let primaryWasFront):
            // Kept as a pair, exactly like a FRONT & BACK taken here.
            stashImported(primary, secondary: secondary, primaryWasFront: primaryWasFront)
        case .failed:
            showImportToast("Couldn't load that photo", ok: false)
        case .cancelled:
            break
        }
    }

    private func stashImported(
        _ image: UIImage, secondary: UIImage? = nil, primaryWasFront: Bool = false
    ) {
        Task.detached(priority: .utility) {
            guard let entry = MidRunPhotoStash.add(
                image, secondary: secondary, primaryWasFront: primaryWasFront
            ) else { return }
            let count = MidRunPhotoStash.count
            let thumb = MidRunPhotoStash.latestThumbnail()
            await MainActor.run {
                // Imported straight from the photo library — it already
                // lives there, so mark it saved and never offer to re-save.
                SavedPhotoLibraryLedger.shared.markSaved(entry.id)
                midRunSnapCount = count
                lastSnapThumb = thumb
                showImportToast("Added to your \(activityNoun)", ok: true)
            }
        }
    }

    /// "run"/"walk" for user-facing copy, matching the active workout type.
    private var activityNoun: String {
        selectedActivityType == .running ? "run" : "walk"
    }

    /// "RUN · OUTDOOR" — the same two choices the wizard took, stated where
    /// the workout is happening. Reads the same `selectedActivityType` every
    /// other surface does (Live Activity, Watch, friends' presence), so it
    /// can't disagree with them.
    ///
    /// It sits in the DISTANCE caption slot and carries no chrome. It used to
    /// be a filled capsule centred in the top bar, which is a whole row's
    /// width of the screen's most contested space for a fact that cannot
    /// change mid-workout — and it collided with the back button, since the
    /// overlay was centred on the SCREEN and knew nothing about what either
    /// side of that row was holding. The caption slot is free: it was reading
    /// "DISTANCE" over a number with "miles" written underneath it.
    private var activityCaption: some View {
        HStack(spacing: 5) {
            Image(systemName: selectedActivityType == .running ? "figure.run" : "figure.walk")
                .madFont(size: 11, weight: .bold)
                .accessibilityHidden(true)
            Text(selectedActivityType == .running ? "RUN" : "WALK")
                .madFont(size: 11, weight: .heavy, design: .rounded)
                .tracking(1.5)
            Text("·")
                .madFont(size: 11, weight: .heavy, design: .rounded)
                .opacity(0.5)
            // TREADMILL once a treadmill is proven and counting, so the
            // caption says where the number is coming from.
            Text(selectedLocationType == .indoor
                 ? (TreadmillLink.shared.isConnected ? "TREADMILL" : "INDOOR")
                 : "OUTDOOR")
                .madFont(size: 11, weight: .heavy, design: .rounded)
                .tracking(1.5)
                .opacity(0.75)
        }
        .foregroundColor(.white.opacity(0.7))
        .accessibilityElement(children: .combine)
    }

    private func showImportToast(_ text: String, ok: Bool) {
        if ok { MADHaptics.success() }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            importToast = ImportToast(text: text, ok: ok)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            withAnimation(.easeOut(duration: 0.25)) { importToast = nil }
        }
    }

    private var midRunCameraButton: some View {
        Button {
            MADHaptics.tap()
            showMidRunCamera = true
        } label: {
            midRunCircleIcon("camera.fill")
                .accessibilityLabel("Take a photo")
        }
        .buttonStyle(PlainButtonStyle())
        .fullScreenCover(isPresented: $showMidRunCamera) {
            // Camera-roll save is handled below, keyed to the stash id, so the
            // review gallery can show "Saved" and never duplicate the shot.
            //
            // FRONT & BACK is offered HERE too now. It was withheld on the
            // grounds that this camera exists to catch a moment in one tap
            // while you're still moving — which is exactly right about the
            // DEFAULT and wrong about the choice: the mode rail opens on
            // PHOTO, the shutter behaves as it always did, and the second
            // frame only happens for someone who asked for it. Mid-walk is
            // also where the shot most worth having both halves of is (the
            // view, and your face looking at it), and the composer's camera
            // is usually reached once the walk is already over.
            MADCameraView(
                image: $midRunImage,
                autoSaveToPhotos: false,
                allowsDual: true,
                onDualCapture: { capture in
                    stashSnap(
                        capture.primary,
                        secondary: capture.secondary,
                        primaryWasFront: capture.primaryWasFront
                    )
                }
            )
        }
        .onChange(of: midRunImage) { _, newImage in
            guard let image = newImage else { return }
            midRunImage = nil
            stashSnap(image)
        }
    }

    /// Put a mid-walk shot in the stash, save the user's own copy, and say so.
    ///
    /// ONE path for both shapes of capture. A FRONT & BACK press arrives with
    /// its second frame and is stored as a pair — one snap, counted once,
    /// deleted once — so the composer can restore the arrangement later and
    /// publish the flip. An ordinary press passes nil and nothing about it
    /// changes.
    private func stashSnap(
        _ image: UIImage,
        secondary: UIImage? = nil,
        primaryWasFront: Bool = false
    ) {
        lastSnapWasDual = secondary != nil
        // Downscale + JPEG-encode off the main thread — doing it inline
        // stutters the camera dismissal animation on big sensor images.
        Task.detached(priority: .utility) {
            let entry = MidRunPhotoStash.add(
                image, secondary: secondary, primaryWasFront: primaryWasFront)
            let count = MidRunPhotoStash.count
            let thumb = MidRunPhotoStash.latestThumbnail()
            await MainActor.run {
                // The camera roll gets ONE picture for one press: the pair
                // flattened the way the feed will draw it. Saving only the
                // frame they aimed would quietly drop the other half out of
                // their own library, and saving both would put two photos in
                // the roll for a single shutter tap.
                //
                // Composed HERE rather than before the detached work, even
                // though it costs a main-thread render either way:
                // `ImageRenderer` is main-actor only, and by this point the
                // camera cover is already on its way out, so the frame it
                // takes lands in the dismissal rather than in front of it.
                // Keep the user's own full-res copy in the camera roll no
                // matter what (the camera no longer auto-saves this path).
                // When it made it into the stash, key the save to that snap
                // so the gallery shows "Saved" instead of a duplicate. A pair
                // is also remembered under the saved photo (`DualPairStore`),
                // so it posts as front-and-back even after the stash is gone.
                if let secondary {
                    DualPairStore.saveToCameraRoll(
                        primary: image, secondary: secondary,
                        primaryWasFront: primaryWasFront, ledgerKey: entry?.id)
                } else if let entry {
                    PhotoRollSaver.save(image, ledgerKey: entry.id)
                } else {
                    PhotoRollSaver.save(image)
                }
                guard entry != nil else { return }
                midRunSnapCount = count
                lastSnapThumb = thumb
                MADHaptics.success()
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    showSnapSavedToast = true
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                    withAnimation(.easeOut(duration: 0.25)) { showSnapSavedToast = false }
                }
            }
        }
    }

    @ViewBuilder
    private var snapSavedToast: some View {
        if showSnapSavedToast {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .madFont(size: 15, weight: .bold)
                    .foregroundColor(.green)
                // Names the pair once, at the moment it happens. A second
                // frame the user asked for should still be ACKNOWLEDGED —
                // the shutter fired twice and the tray count went up by one,
                // and those two facts need reconciling on the spot rather
                // than in the composer.
                //
                // There is no "that's the max" any more: nothing is dropped,
                // so nothing has to be warned about.
                Text(lastSnapWasDual
                     ? "Both sides saved as one photo"
                     : "Saved for your post")
                    .madFont(size: 14, weight: .bold, design: .rounded)
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                Capsule()
                    .fill(Color.black.opacity(0.75))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
            )
            .padding(.top, 72)
            .transition(.move(edge: .top).combined(with: .opacity))
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var importToastView: some View {
        if let toast = importToast {
            HStack(spacing: 8) {
                Image(systemName: toast.ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .madFont(size: 15, weight: .bold)
                    .foregroundColor(toast.ok ? .green : .orange)
                Text(toast.text)
                    .madFont(size: 14, weight: .bold, design: .rounded)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                Capsule()
                    .fill(Color.black.opacity(0.78))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
            )
            .padding(.top, 72)
            .padding(.horizontal, MADTheme.Spacing.lg)
            .transition(.move(edge: .top).combined(with: .opacity))
            .allowsHitTesting(false)
        }
    }

    /// Shown when the workout couldn't be written to Apple Health (yet) for a
    /// reason OTHER than denied access. The walk was staged by `stopWorkout`
    /// and PendingWorkoutSaver re-saves it, so this is a calm reassurance
    /// rather than a blocking error.
    @ViewBuilder
    private var saveFallbackToast: some View {
        if showSaveFallbackToast {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .madFont(size: 15, weight: .bold)
                    .foregroundColor(.green)
                // "next update" read as an APP update — people on an older
                // build took it to mean their walk was held until they
                // upgraded. What it means is: the walk is staged on this
                // phone and re-saved on the next open (PendingWorkoutSaver).
                Text("Your walk is saved on this phone — it'll count as soon as Apple Health takes it.")
                    .madFont(size: 14, weight: .bold, design: .rounded)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                Capsule()
                    .fill(Color.black.opacity(0.78))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
            )
            .padding(.top, 72)
            .padding(.horizontal, MADTheme.Spacing.lg)
            .transition(.move(edge: .top).combined(with: .opacity))
            .allowsHitTesting(false)
        }
    }

    /// Deep-link to this app's Settings page, where the user can reach the
    /// Health access toggles for Mile A Day.
    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    /// The crew above your own numbers in a buddy walk, or the way into one
    /// mid-workout. Nothing on the Duo command center (the crew has its own
    /// page) or when there's nobody to join.
    @ViewBuilder
    private var buddyTopStrip: some View {
        if showsBuddyCommandCenter {
            // The crew has its own page beside the map.
            EmptyView()
        } else if effectiveBuddySessionId != nil, let session = buddyService.session {
            BuddyRosterStrip(
                session: session,
                currentUserId: buddyService.currentUserId,
                // My own tile draws from the device, not from a
                // round trip: I am the authority on whether I
                // am paused, and waiting to be told costs a
                // request, a response, and everything that can
                // go wrong with either.
                myPause: locationManager.isPausedForCrew
            )
            .padding(.horizontal, 20)
        } else if isTracking {
            // Not in a walk right now — offer the way IN, from
            // the one screen someone is actually looking at
            // mid-workout. Renders nothing when there's nobody
            // to join and nothing to rejoin, so an ordinary
            // solo run is untouched.
            BuddyMidWalkJoinStrip(answers: midWalkJoinAnswers) { sessionId in
                adoptedBuddySessionId = sessionId
                onBuddySessionAdopted?(sessionId)
                // The workout is already persisted without a
                // room; stamp it so a relaunch rejoins.
                InProgressWorkoutStore.setBuddySession(sessionId)
            }
            .padding(.horizontal, 20)
        }
    }

    /// A live plan run takes the middle with its two-page screen
    /// (`PlanRunLivePager`): it carries distance and time itself, so the
    /// tracker's own distance, ring and time step aside. Not under the route
    /// page, nor on the Duo command center.
    private var showsPlanRunPager: Bool {
        PlanRunCoachV2.shared.isActive && !showingPhoneRoute && !showsBuddyCommandCenter
    }

    /// A live HIIT session takes the middle the same way (`HIITLivePage`).
    private var showsHIITPage: Bool {
        HIITCoach.shared.isActive && !showingPhoneRoute && !showsBuddyCommandCenter
    }

    private var hiitPageContent: some View {
        VStack(spacing: 8) {
            trackingHealthBanner
            if isTracking, !isStopping, locationManager.acceptsTreadmill {
                TreadmillTrackerRow()
            }
            HIITLivePage(miles: currentDistance, time: formattedTime,
                         paused: locationManager.isPaused || locationManager.isAutoPaused)
        }
        .padding(.top, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var planRunPagerContent: some View {
        VStack(spacing: 8) {
            trackingHealthBanner
            buddyTopStrip
            if isTracking, !isStopping, locationManager.acceptsTreadmill {
                TreadmillTrackerRow()
            }
            PlanRunLivePager(miles: currentDistance, time: formattedTime,
                             paused: locationManager.isPaused || locationManager.isAutoPaused)
        }
        .padding(.top, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// iPhone Duo's inner display, mid-buddy-walk, outdoors: your route and
    /// the crew on their own page. Indoors there is no route to draw.
    private var showsBuddyCommandCenter: Bool {
        duoSpread && effectiveBuddySessionId != nil && buddyService.session != nil
            && !locationManager.acceptsTreadmill
    }

    /// Every other iPhone, same walk: no room for the map beside the numbers,
    /// so it's a second view of this screen, one tap from the stats.
    private var offersPhoneRoute: Bool {
        !duoSpread && effectiveBuddySessionId != nil && buddyService.session != nil
            && !locationManager.acceptsTreadmill
    }

    private var showingPhoneRoute: Bool { offersPhoneRoute && phoneRouteSelected }

    private func phoneRouteTab(_ title: LocalizedStringKey, icon: String, route: Bool) -> some View {
        let selected = phoneRouteSelected == route
        return Button {
            MADHaptics.tap()
            withAnimation(.easeOut(duration: 0.2)) { phoneRouteSelected = route }
        } label: {
            Label(title, systemImage: icon)
                .madFont(size: 14, weight: .bold, design: .rounded, maxScale: 1.3)
                .lineLimit(1)
                .foregroundColor(selected ? .black : .white.opacity(0.8))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(Capsule().fill(selected ? Color.white : Color.clear))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var phoneRouteTabs: some View {
        HStack(spacing: 4) {
            phoneRouteTab("Stats", icon: "gauge.with.needle", route: false)
            phoneRouteTab("Route", icon: "map", route: true)
        }
        .padding(4)
        .background(Capsule().fill(Color.white.opacity(0.1)))
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private func phoneRouteStat(_ value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white)
                .contentTransition(.numericText())
            Text(label)
                .madFont(size: 12, weight: .semibold, design: .rounded, maxScale: 1.3)
                .foregroundColor(.white.opacity(0.65))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    /// The map, with the crew above and the two numbers you still need below.
    @ViewBuilder
    private var phoneRoutePage: some View {
        if showingPhoneRoute, let session = buddyService.session {
            VStack(spacing: 12) {
                BuddyRosterStrip(
                    session: session,
                    currentUserId: buddyService.currentUserId,
                    myPause: locationManager.isPausedForCrew
                )
                LiveRouteMap(session: session)
                HStack(spacing: 0) {
                    phoneRouteStat(currentDistance.distanceText, label: DistanceUnits.current.plural)
                    phoneRouteStat(formattedTime, label: "Time")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .transition(.opacity)
        }
    }

    /// Vertical spacing between the metric blocks, tightened on shorter screens.
    private func metricSpacing(for screenHeight: CGFloat) -> CGFloat {
        guard screenHeight > 0 else { return 40 }
        return screenHeight < 700 ? 24 : 40
    }

    /// Progress-ring diameter, scaled to the screen so it shrinks on small devices
    /// (down to 150pt) and caps at the original 200pt on larger ones. Under 700pt
    /// (SE, iPhone Duo's outer display) it takes the minimum, so the timer keeps
    /// clear of the pinned Stop button.
    private func ringDiameter(for screenHeight: CGFloat) -> CGFloat {
        guard screenHeight > 0 else { return 200 }
        if screenHeight < 700 { return 150 }
        return min(200, max(150, screenHeight * 0.26))
    }

    // MARK: - Tracking Sub-Views

    private var distanceDisplay: some View {
        VStack(spacing: 12) {
            activityCaption

            // Floored, never rounded up: a "1.00" here before the ring hits
            // 100% and the celebration fires reads as the app refusing to
            // count a finished mile (0.995 used to render exactly that).
            Text(currentDistance.distanceText)
                .font(.system(size: 80, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .contentTransition(.numericText())

            // Capped: the tracker is read mid-run, where nobody can scroll,
            // so this label must not push the timer below the fold.
            Text(DistanceUnits.current.plural)
                .madFont(size: 22, maxScale: 1.3)
                .foregroundColor(.white.opacity(0.8))

            if startingDistance > 0 {
                VStack(spacing: 4) {
                    Text("Daily Total: \(totalDailyDistance.distanceFormatted)")
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundColor(.white.opacity(0.6))
                }
                .padding(.top, 4)
            }
        }
    }

    private func progressRing(diameter: CGFloat) -> some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.2), lineWidth: 12)
                .frame(width: diameter, height: diameter)

            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    LinearGradient(
                        colors: progress >= 1.0 ? [.green, .green] : [.orange, .red],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    style: StrokeStyle(lineWidth: 12, lineCap: .round)
                )
                .frame(width: diameter, height: diameter)
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.5), value: progress)

            VStack(spacing: 4) {
                Text(ProgressCalculator.formatProgress(progress))
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                Text("of goal")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.7))
            }
        }
        // Fun: Flamey stands off the ring's lower-right edge. An OVERLAY,
        // offset past the ring's frame, so the metric column's height-derived
        // layout never moves; draws nothing on Modern.
        .overlay(alignment: .bottomTrailing) {
            TrackerFlameyBuddy(progress: progress, size: min(66, diameter * 0.34))
                .offset(x: diameter * 0.26, y: 2)
        }
    }

    /// The reason GPS tracking is NOT working right now, when there is one.
    /// Nil = healthy (or indoor mode, where the pedometer needs none of it).
    /// Re-evaluated every second by the elapsed-time tick. The worst feeling
    /// in this app is finishing a mile and discovering nothing was tracked —
    /// each of these states used to be completely silent.
    private var trackingIssue: (icon: String, title: String, detail: String, showsSettings: Bool)? {
        guard isTracking, !locationManager.isUsingPedometer else { return nil }
        // Nothing here is actionable during a deliberate pause, and one of
        // them is actively wrong: pausing to step inside is exactly when fixes
        // dry up, so "No GPS signal — head for open sky" would shout at
        // someone who paused BECAUSE they went indoors. It all returns on
        // resume, when it matters again.
        guard !locationManager.isPaused else { return nil }
        let auth = locationManager.authorizationStatus
        if auth == .denied || auth == .restricted {
            return (
                icon: "location.slash.fill",
                title: "Location access is off",
                detail: "Distance can't track without it. Tap to open Settings.",
                showsSettings: true
            )
        }
        // Approximate location (~5 km fixes) fails the accuracy gate on every
        // fix — the workout would sit at 0.00 forever while looking alive.
        if auth != .notDetermined, locationManager.accuracyAuthorization == .reducedAccuracy {
            return (
                icon: "location.circle",
                title: "Precise Location is off",
                detail: "Approximate location can't measure distance. Tap to open Settings.",
                showsSettings: true
            )
        }
        // Fixes stopped arriving (or never arrived): garage, tunnel, deep
        // indoors. Give GPS 30s to lock at start before declaring silence.
        let sinceStart = workoutStartDate.map { Date().timeIntervalSince($0) } ?? 0
        if let lastFix = locationManager.lastFixAt {
            if Date().timeIntervalSince(lastFix) > 60 {
                return (
                    icon: "antenna.radiowaves.left.and.right.slash",
                    title: "No GPS signal",
                    detail: "Nothing is being received right now — head for open sky.",
                    showsSettings: false
                )
            }
        } else if sinceStart > 30 {
            return (
                icon: "antenna.radiowaves.left.and.right.slash",
                title: "Waiting for GPS",
                detail: "No signal yet — distance starts counting once GPS locks.",
                showsSettings: false
            )
        }
        return nil
    }

    @ViewBuilder
    private var trackingHealthBanner: some View {
        if let issue = trackingIssue {
            Button {
                guard issue.showsSettings,
                      let url = URL(string: UIApplication.openSettingsURLString) else { return }
                UIApplication.shared.open(url)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: issue.icon)
                        .madFont(size: 18, weight: .bold)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(issue.title)
                            .madFont(size: 14, weight: .heavy, design: .rounded)
                        Text(issue.detail)
                            .madFont(size: 12, weight: .medium, design: .rounded)
                            .opacity(0.85)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    if issue.showsSettings {
                        Image(systemName: "chevron.right")
                            .madFont(size: 12, weight: .bold)
                            .opacity(0.7)
                    }
                }
                .foregroundColor(.white)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.orange.opacity(0.28))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.orange.opacity(0.6), lineWidth: 1)
                        )
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    private var timeDisplay: some View {
        VStack(spacing: 8) {
            Text("TIME")
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundColor(.white.opacity(0.7))
                .tracking(1.5)

            Text(formattedTime)
                .font(.system(size: 48, weight: .semibold, design: .rounded))
                .foregroundColor(locationManager.isPaused ? .orange : .white)
                .monospacedDigit()

            // Manual pause outranks the movement guess — showing both at once
            // would be nonsense, and this one is a fact rather than an
            // inference, so it gets the definite word.
            if locationManager.isPaused {
                HStack(spacing: 5) {
                    Image(systemName: "pause.fill")
                        .madFont(size: 9, weight: .bold)
                    Text("PAUSED")
                        .madFont(size: 11, weight: .heavy, design: .rounded)
                        .tracking(1.0)
                }
                .foregroundColor(.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.orange.opacity(0.15)))
                .transition(.opacity.combined(with: .scale))
            }

            // The movement gate freezing distance is CORRECT behavior — this
            // chip is what keeps it from reading as "tracking broke" while
            // the user stands at a light or sits down mid-walk.
            if locationManager.isAutoPaused, !locationManager.isPaused {
                HStack(spacing: 5) {
                    Image(systemName: "pause.fill")
                        .madFont(size: 9, weight: .bold)
                    Text("AUTO-PAUSED")
                        .madFont(size: 11, weight: .heavy, design: .rounded)
                        .tracking(1.0)
                }
                .foregroundColor(.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.orange.opacity(0.15)))
                .transition(.opacity.combined(with: .scale))
            }

            if raceGhost != nil, let delta = raceDeltaSeconds {
                raceDeltaChip(delta: delta, frozen: raceFinalDelta != nil)
                    .transition(.opacity.combined(with: .scale))
            }

            // Every coach line as text too. This is what makes the feature work
            // with the volume down, with the coach switched off, or before the
            // `audio` background mode lets it speak through a locked screen.
            // NOT gated on a ghost: the coach now speaks on every workout
            // (splits, interval, halfway), and this echo is the whole
            // accessibility story for it — volume down, speech unavailable, or
            // a locked screen before the `audio` background mode kicks in.
            // Always here, line or not: the voice switch is the one control a
            // runner reaches for mid-workout, so it never waits for the coach
            // to speak first.
            coachLine(coach.lastLine)
        }
        .animation(.spring(response: 0.3), value: locationManager.isAutoPaused)
        .animation(.spring(response: 0.3), value: locationManager.isPaused)
        .animation(.spring(response: 0.3), value: raceFinalDelta != nil)
        .animation(.easeInOut(duration: 0.25), value: coach.lastLine)
    }

    /// Muted reads as muted; on a call reads as a call, because the coach is
    /// silent for two different reasons and only one of them is the user's.
    private var coachIconName: String {
        guard coachEnabled else { return "speaker.slash.fill" }
        return coach.isOnCall ? "phone.fill" : "speaker.wave.2.fill"
    }

    /// The coach's last line, and the only way to shut it up mid-walk.
    ///
    /// The coach speaks on EVERY workout — splits, the interval call, halfway,
    /// and the goal — but its only switch used to live inside the Ghost Race
    /// options sheet, a screen you never open on an ordinary walk. So the one
    /// thing a person wants at the moment it talks at them ("stop") was the
    /// one thing not on screen. It is now: the speaker sits beside the line it
    /// just said, which is exactly where you look when it speaks.
    ///
    /// Muting keeps the TEXT — `GhostCoach.say` publishes the line either way
    /// — so the button never disappears out from under someone who wants it
    /// back, and the coach stays readable with the volume down.
    private func coachLine(_ line: String?) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Button {
                MADHaptics.tap()
                coachEnabled.toggle()
                // Don't make them listen to the rest of the sentence they
                // just muted.
                if !coachEnabled { GhostCoach.shared.silenceCurrentLine() }
            } label: {
                // Labelled, and big enough to hit mid-stride: "Voice on" /
                // "Voice off" says what it is AND what state it's in.
                HStack(spacing: 5) {
                    Image(systemName: coachIconName)
                        .madFont(size: 12, weight: .bold, maxScale: 1.15)
                    Text(coachEnabled ? "Voice on" : "Voice off")
                        .madFont(size: 12, weight: .heavy, design: .rounded, maxScale: 1.3)
                        .lineLimit(1)
                        .fixedSize()
                }
                .foregroundColor(coachEnabled ? .white.opacity(0.85) : .orange)
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(
                    Capsule().fill(
                        coachEnabled
                            ? Color.white.opacity(0.12)
                            : Color.orange.opacity(0.18)
                    )
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(coachEnabled ? "Voice coach on" : "Voice coach off")
            .accessibilityHint(coachEnabled ? "Mutes the spoken coach. Its lines still show here." : "Turns the spoken coach back on.")

            VStack(alignment: .leading, spacing: 3) {
                Text(line ?? (coachEnabled ? "The coach calls your splits and pace out loud." : "Lines show here while the voice is off."))
                    .madFont(size: 12, weight: .semibold, design: .rounded)
                    .foregroundColor(.white.opacity(line == nil ? 0.5 : (coachEnabled ? 0.75 : 0.55)))
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .id(line ?? "")
                // A coach that has gone silent mid-walk reads as broken, so
                // the one time it deliberately does, it says why. (What used
                // to sit here was "your voice is basic, go download a better
                // one" — an errand nobody can run mid-stride, for a voice that
                // is no longer the robotic one.)
                if coachEnabled, coach.isOnCall {
                    Text("On a call — buzzing instead of speaking.")
                        .madFont(size: 10, weight: .medium, design: .rounded)
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 24)
    }

    /// Ghost race readout: live ahead/behind while the mile is in progress,
    /// frozen verdict once it completes. Moving-time based, so auto-pauses
    /// can't cheat it.
    private func raceDeltaChip(delta: TimeInterval, frozen: Bool) -> some View {
        let ahead = delta >= 0
        let magnitude = Int(abs(delta).rounded())
        // Names the ghost the user actually chose. Hardcoding "your best" here
        // was a lie the moment a PR or a custom time could be raced.
        let name = raceGhostName
        let text: String
        if frozen {
            text = ahead ? "Beat \(name) by \(magnitude)s" : "\(magnitude)s off \(name)"
        } else if magnitude < 2 {
            text = "Even with \(name)"
        } else {
            text = ahead ? "\(magnitude)s ahead of \(name)" : "\(magnitude)s behind \(name)"
        }
        return HStack(spacing: 5) {
            // The ghost itself while the race is live — it glances back when
            // you're gaining on it, which is the whole feeling of the feature
            // in one glyph. The verdict swaps to a trophy/flag, because by
            // then the ghost is beside the point.
            if frozen {
                Image(systemName: ahead ? "trophy.fill" : "flag.checkered")
                    .madFont(size: 9, weight: .bold)
            } else {
                GhostSprite(
                    size: 11,
                    color: ahead ? .green : .orange,
                    floats: false,
                    glancesBack: ahead
                )
            }
            Text(text)
                .madFont(size: 11, weight: .heavy, design: .rounded)
                .tracking(0.4)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundColor(ahead ? .green : .orange)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill((ahead ? Color.green : Color.orange).opacity(0.15)))
    }

    /// Pause/resume beside Stop, mirroring the Watch's control row
    /// (`WorkoutView`), which has paired them since day one — the phone was
    /// the odd one out. Pinned outside the scroll area with Stop, so neither
    /// control can ever be scrolled off screen.
    private var workoutControls: some View {
        HStack(spacing: 14) {
            if !isStopping {
                pauseResumeButton
            }
            stopButton
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 40)
        .animation(.spring(response: 0.3), value: locationManager.isPaused)
    }

    private var pauseResumeButton: some View {
        let paused = locationManager.isPaused
        return Button {
            if paused { resumeWorkout() } else { pauseWorkout() }
        } label: {
            Image(systemName: paused ? "play.fill" : "pause.fill")
                .font(.title2)
                .foregroundColor(.white)
                .frame(width: 64, height: 64)
                .background(
                    Circle()
                        .fill((paused ? Color.green : Color.orange).opacity(0.3))
                        .overlay(
                            Circle().stroke(paused ? Color.green : Color.orange, lineWidth: 2)
                        )
                )
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel(paused ? "Resume workout" : "Pause workout")
    }

    private var stopButton: some View {
        Button(action: { showStopConfirmation = true }) {
            HStack(spacing: 12) {
                if isStopping {
                    ProgressView()
                        .tint(.white)
                    Text("Ending...")
                        .font(.title3)
                        .fontWeight(.semibold)
                } else {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 20))
                        .accessibilityHidden(true)
                    // Shrinks rather than truncates: the pause button now
                    // takes 64pt + spacing out of this row, and "Stop
                    // Workout" at large Dynamic Type on a small screen would
                    // otherwise clip to "Stop Work…". Never `.fixedSize` here
                    // — that publishes a minimum width no ancestor can shrink
                    // and pushes the overflow out to the screen gutter.
                    Text("Stop Workout")
                        .font(.title3)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
            }
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.red.opacity(isStopping ? 0.15 : 0.3))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(Color.red.opacity(isStopping ? 0.5 : 1.0), lineWidth: 2)
                    )
            )
        }
        .disabled(isStopping)
        .buttonStyle(PlainButtonStyle())
    }

    /// Freeze the workout. The manager owns every consequence (accrual, route,
    /// pedometer span, moving clock, watchdog, GPS power tier) and writes the
    /// pause through to disk itself — all this has to do is tell the Live
    /// Activity immediately rather than letting it sit on a stale ticking
    /// clock until the 30s cadence comes round.
    private func pauseWorkout() {
        guard isTracking, !isStopping else { return }
        locationManager.pause()
        MADHaptics.action()
        lastActivityPushDate = .distantPast
        updateLiveActivity()
    }

    private func resumeWorkout() {
        guard isTracking, !isStopping else { return }
        locationManager.resume()
        MADHaptics.action()
        lastActivityPushDate = .distantPast
        updateLiveActivity()
    }

    @ViewBuilder
    private var previousProgressOverlay: some View {
        if showPreviousProgress {
            VStack(spacing: 20) {
                Image(systemName: "flag.fill")
                    .font(.system(size: 60))
                    .foregroundColor(.blue)
                    .scaleEffect(showPreviousProgress ? 1.0 : 0.5)
                    .animation(.spring(response: 0.6, dampingFraction: 0.6), value: showPreviousProgress)

                Text("Back to where you were!")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)

                Text("\(startingDistance.distanceText) \(DistanceUnits.current.plural) reached")
                    .font(.title3)
                    .foregroundColor(.white.opacity(0.9))
            }
            .transition(.scale.combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var goalCompletionOverlay: some View {
        if showCompletion {
            VStack(spacing: 24) {
                // Fun: Flamey cheers IN this overlay (same one-shot, same 3s)
                // rather than in a second one competing with it.
                if TrackerFlameyCheer.isAvailable {
                    TrackerFlameyCheer()
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 100))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [.green, .green.opacity(0.7)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .scaleEffect(showCompletion ? 1.0 : 0.5)
                        .animation(.spring(response: 0.6, dampingFraction: 0.6), value: showCompletion)
                }

                Text("Goal Complete!")
                    .font(.system(size: 48, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                Text("You did it! Keep going or finish your workout.")
                    .font(.title3)
                    .foregroundColor(.white.opacity(0.9))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }
            .transition(.scale.combined(with: .opacity))
        }
    }

    // MARK: - Reusable Option Button

    /// Icon for the Indoor (treadmill) option. Prefers the treadmill glyph
    /// (`figure.run.treadmill` / `figure.walk.treadmill`, SF Symbols 6 / iOS 18+)
    /// so the option reads clearly as "treadmill," and falls back to a plain
    /// run/walk figure on iOS 17 — where that symbol doesn't exist and would
    /// otherwise render as a blank box. `UIImage(systemName:)` returns nil for a
    /// name the running OS doesn't ship, so this checks availability at runtime
    /// rather than guessing the version. Matches the chosen activity.
    private var indoorLocationIcon: String {
        let isWalk = selectedActivityType == .walking
        let treadmill = isWalk ? "figure.walk.treadmill" : "figure.run.treadmill"
        if UIImage(systemName: treadmill) != nil { return treadmill }
        return isWalk ? "figure.walk" : "figure.run"
    }

    private func workoutOptionButton(icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        workoutOptionButton(
            leading: { optionGlyph(icon) },
            title: title, subtitle: subtitle,
            accessory: { optionChevron }, action: action)
    }

    /// Fixed so every card's title starts on the same x — including the buddy
    /// card, whose leading slot is a pile of faces rather than a symbol.
    ///
    /// 46, not the original 50: the text column on a 375pt phone is the tight
    /// dimension on this screen, and every point spent here is a point the
    /// titles don't get.
    static let optionGlyphWidth: CGFloat = 46

    private func optionGlyph(_ icon: String) -> some View {
        WizardOptionGlyph(icon: icon, width: Self.optionGlyphWidth)
    }

    /// The wizard's option card.
    ///
    /// `featured` brightens the surface so one option can read as the special
    /// one, `badge` is the small pill beside the title (the ghost race's NEW
    /// flag), `leading` is the glyph slot (a drawn ghost, not just a symbol),
    /// and `accessory` replaces the trailing chevron with a readout. The plain
    /// overload above renders exactly what the Run/Walk and Indoor/Outdoor
    /// steps have always shown.
    ///
    /// Featuring is deliberately a BRIGHTNESS shift, not a hue one: this whole
    /// screen sits on the red gradient, and `MADTheme.workoutColor("running")`
    /// is that gradient's own top stop — a red-tinted border and glyph would
    /// go muddy on exactly the workout type most people pick.
    private func workoutOptionButton<Leading: View, Accessory: View>(
        @ViewBuilder leading: () -> Leading,
        title: String,
        subtitle: String,
        featured: Bool = false,
        badge: String? = nil,
        @ViewBuilder accessory: () -> Accessory,
        action: @escaping () -> Void
    ) -> some View {
        // The drawing lives in WorkoutWizardChrome.swift now, shared with the
        // buddy setup; this stays so none of the call sites in this
        // type-check-fragile file have to move.
        WizardOptionCard(
            leading: leading, title: title, subtitle: subtitle,
            featured: featured, badge: badge,
            accessory: accessory, action: action)
    }

    private var optionChevron: some View {
        WizardOptionChevron()
    }

    /// The third card on the activity step: do this mile WITH someone.
    ///
    /// Drawn exactly like the other two. It used to be "featured" (brighter
    /// fill, stronger stroke) on the grounds that it's the one option that
    /// isn't a HealthKit activity type — but a highlighted third card read as
    /// the one you were supposed to pick. Live "friends out right now" belongs
    /// on the Friends tab, so the Dashboard keeps this as a generic buddy
    /// entry point plus invite count only.
    ///
    /// The whole flow stays INSIDE this cover, as more steps of this same
    /// wizard (`BuddyWalkFlowView`): setup, the lobby and the shared countdown
    /// slide in exactly the way Outdoor/Indoor does, so Cancel and Leave land
    /// back on this step and the hand-off starts tracking in place — no modal
    /// stack, and no bouncing out to the dashboard and back.
    @ViewBuilder
    private var buddyOptionButton: some View {
        // Hidden mid-buddy-walk — this tracker is already in one.
        if effectiveBuddySessionId == nil {
            workoutOptionButton(
                leading: { optionGlyph("figure.2") },
                title: "With a Buddy",
                subtitle: BuddyStartPrompt.subtitle(invites: buddyService.invites),
                featured: false,
                badge: BuddyStartPrompt.badge(
                    invites: buddyService.invites,
                    hasStartedOnce: hasOpenedBuddyStartOnce
                ),
                accessory: { optionChevron }
            ) {
                hasOpenedBuddyStartOnce = true
                // Mirrors BuddyFlowModifier's notification handler: a room
                // already waiting (an accepted invite, a live session) goes
                // straight to the lobby — there is nothing left to configure.
                // Re-enterable only: a session THIS user already finished must
                // never route back toward the lobby's instant hand-off.
                let entry: BuddyWalkFlowEntry =
                    buddyService.canReenterLiveSession ? .lobby : .setup
                // `advance` carries the haptic and the forward slide, so
                // stepping into the buddy flow reads as the same motion as
                // stepping from Activity to Location.
                advance { buddyFlowEntry = entry }
            }
        }
    }

    /// The buddy flow, rendered in place as the steps that follow this one.
    ///
    /// Back off its first question turns it off again, which lands on the
    /// activity step it came from — the flags for that were never cleared, so
    /// there is nothing to restore. The shared countdown hands the session to
    /// the tracker that has been underneath the whole time.
    private func buddyFlow(_ entry: BuddyWalkFlowEntry) -> some View {
        BuddyWalkFlowView(
            entry: entry,
            onExit: {
                goBack(to: {}, from: { buddyFlowEntry = nil })
            },
            onStart: { session in
                adoptedBuddySessionId = session.id
                onBuddySessionAdopted?(session.id)
                // A declined hand-off still has to leave this wizard. Every
                // guard in `startBuddyWorkoutIfReady` means "a workout is
                // already running", and the lobby has latched `hasHandedOff`
                // either way, so the questions behind it are answered no
                // matter which way it went — leaving them mounted dropped the
                // walker back on "What are you doing?" the moment the lobby
                // came down, which reads as the app having forgotten the walk
                // it just started. The success path clears them itself.
                if !startBuddyWorkoutIfReady() { clearPreStartSteps() }
            }
        )
    }

    /// The finished-workout screen, lifted out of `body`.
    ///
    /// Fifteen arguments and two closures is the single most expensive
    /// expression in that ZStack, and the body is at the type-checker's limit
    /// (its ~40-modifier chain is the rest of the cost). Named here it is
    /// solved once, on its own, instead of inside the branch chain.
    private var recapContent: some View {
        WorkoutRecapView(
            distance: recapDistance,
            duration: recapDuration,
            activityName: selectedActivityType == .running ? "Run" : "Walk",
            activityIcon: selectedActivityType == .running ? "figure.run" : "figure.walk",
            startingDistance: recapStartingDistance,
            goalDistance: recapGoalDistance,
            streak: userManager.currentUser.streak,
            healthManager: healthManager,
            workoutId: recapWorkoutId,
            isIndoor: recapWasIndoor,
            distanceFromTreadmill: recapUsedTreadmill,
            raceSplits: recapRaceSplits,
            raceGhostName: recapGhostName,
            onDistanceAdjusted: { newDistance in
                recapDistance = newDistance
            },
            isBuddyWalk: effectiveBuddySessionId != nil,
            onDismiss: { dismiss() }
        )
    }

    var body: some View {
        ZStack {
            // Red gradient background
            LinearGradient(
                colors: [
                    Color(red: 0.85, green: 0.25, blue: 0.35),
                    Color(red: 0.7, green: 0.2, blue: 0.3),
                    Color(red: 0.5, green: 0.15, blue: 0.2),
                    Color(red: 0.3, green: 0.1, blue: 0.15)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            if let entry = buddyFlowEntry {
                // Not a sheet and not a cover: the buddy questions and the
                // lobby are further steps of THIS wizard, on the gradient
                // already behind them, sliding in from the same edge as every
                // other answer.
                buddyFlow(entry)
                    .transition(wizardTransition)
            } else if let step = currentPreStartStep {
                // ONE branch for all four steps: the scaffold stays mounted
                // across them, so only what changed animates.
                preStartWizard(step)
                    .transition(wizardTransition)
            } else if showPresenceConsent {
                presenceConsentContent
            } else if showCountdown {
                countdownContent
            } else if showRecap {
                recapContent
            } else {
                activeTrackingContent
            }
        }
        .onChange(of: currentDistance) { oldValue, newValue in
            // Check if we've reached the previous progress point
            if !hasReachedPreviousProgress && startingDistance > 0 && newValue >= startingDistance {
                hasReachedPreviousProgress = true
                // Stamp the workout, not just this presentation — the @State
                // flag dies with the cover and re-entry would buzz again.
                InProgressWorkoutStore.markCelebrated(catchUp: true)

                // Show notification that they've reached where they were
                withAnimation {
                    showPreviousProgress = true
                }

                // Haptic feedback
                MADHaptics.success()

                // Hide notification after 2 seconds
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    withAnimation {
                        showPreviousProgress = false
                    }
                }
            }

            // Check if we've reached the goal (using total daily distance).
            // `currentDistance` is monotonic and IS the saved number, so a
            // celebration fired here can never be taken back by the finish.
            //
            // At the FULL goal, deliberately — a raw compare, not the 0.95
            // scoring tolerance (product rule). The tolerance exists so a
            // near-miss never BREAKS a streak; it is a safety net, not the
            // finish line, and celebrating at 0.95 would teach users to stop
            // short of the goal they set. Displays are floored to 2 decimals
            // (`milesText`), so the screen can never contradict this by
            // showing a rounded-up "1.00" before the celebration fires.
            // Only show completion if:
            // 1. We haven't shown it yet
            // 2. The goal wasn't already completed when we started (startingDistance < goalDistance)
            // 3. We've now reached the goal with total daily distance
            if !hasShownCompletion && startingDistance < goalDistance && totalDailyDistance >= goalDistance {
                hasShownCompletion = true // Mark as shown so it doesn't loop
                // Stamp the workout, not just this presentation — see above.
                InProgressWorkoutStore.markCelebrated(completion: true)

                // Not mid plan run: the runner is reading the plan card, and
                // the day's mile is beside the point of the session. Marked
                // shown all the same, so it never fires late.
                if !PlanRunCoachV2.shared.isActive, !HIITCoach.shared.isActive {
                    withAnimation {
                        showCompletion = true
                    }
                    MADHaptics.success()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        withAnimation {
                            showCompletion = false
                        }
                    }
                }
            }
        }
        .onDisappear {
            // When the view disappears (e.g., user dismisses to dashboard),
            // do a final Live Activity update and state save so the Dynamic Island
            // shows current data while the view is gone.
            if isTracking && !isStopping {
                // The one save that must not wait behind the 5s throttle.
                lastStatePersistDate = .distantPast
                updateLiveActivity()
            }

            // Stop the timer to save battery. The workout state remains persisted
            // so we can restore it when the user comes back.
            timer?.invalidate()
            timer = nil
        }
        .alert("End Workout?", isPresented: $showStopConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("End Workout", role: .destructive) {
                stopWorkout()
            }
        } message: {
            Text("Are you sure you want to end this workout? Your progress will be saved to HealthKit.")
        }
        .alert("Couldn't Start Workout", isPresented: $showEndWorkoutError) {
            Button("OK") {
                // Dismiss back to dashboard since the workout state is already cleared
                dismiss()
            }
        } message: {
            Text(endWorkoutErrorMessage)
        }
        .alert("Save Workouts to Apple Health?", isPresented: $showHealthAccessAlert) {
            Button("Open Settings") {
                openAppSettings()
                dismiss()
            }
            Button("Not Now", role: .cancel) {
                dismiss()
            }
        } message: {
            Text("Your mile still counts toward your streak. To also save your workouts to Apple Health, turn on Workouts access for Mile A Day in Settings.")
        }
        .onAppear {
            // Workout recovery: if there's a persisted in-progress workout, restore it.
            // Guard: skip if we're currently ending a workout or already tracking.
            guard !isStopping, !isTracking else { return }

            // Buddy Walk hand-off — see startBuddyWorkoutIfReady().
            //
            // Deliberately checked BEFORE the recovery branch's early return but
            // AFTER its guards: a recoverable workout on disk always wins, since
            // that's a workout already in progress and starting a second one
            // would fail the lock anyway.
            if startBuddyWorkoutIfReady() { return }

            guard let saved = InProgressWorkoutStore.load(), saved.isActive else {
                // Opening on the start wizard. If a tracking session is still
                // running underneath with no workout on disk, nothing on this
                // screen can stop it — retire it (and its Live Activity and
                // watchdog) rather than leave a walk only a force-quit ends.
                WorkoutLocationManager.retireOrphanedSession()
                applyPreselectedActivity()
                return
            }

            // A run whose save already landed in Health is over, whatever
            // the store says (the app froze or was killed between the save
            // and the cleanup). Resuming it kept a finished plan run "live"
            // on every launch, with the Watch held recording under it. The
            // check is async, so the restore below goes ahead and this ends
            // it a moment later without saving anything again.
            let restoredSession = saved.workoutUUID
            Task { @MainActor in
                guard await PendingWorkoutSaver.healthHasWorkout(sessionId: restoredSession),
                      InProgressWorkoutStore.load()?.workoutUUID == restoredSession else { return }
                print("[WorkoutTracking] Restored run \(restoredSession) was already saved; ending it")
                forceEndWorkout()
            }

            // Buddy walk: the room rides the persisted workout. Re-adopt it
            // before anything below starts reporting, and ask the server for
            // the session — `BuddySessionService.session` is in-memory only,
            // so after a relaunch every progress report was a no-op and the
            // finish never reached the server (the walk stayed `active` for
            // the whole crew until the sweep).
            if effectiveBuddySessionId == nil, let restoredSession = saved.buddySessionId {
                adoptedBuddySessionId = restoredSession
                onBuddySessionAdopted?(restoredSession)
                Task { @MainActor in
                    await BuddySessionService.shared.refreshMySessions()
                }
            } else if let session = effectiveBuddySessionId,
                      saved.buddySessionId == nil {
                // ...and the other direction. Arriving here with a session the
                // persisted workout doesn't carry is the tracker being REOPENED
                // onto a walk already recording — a buddy push or the pill
                // tapped mid-walk, which now routes here instead of to a lobby
                // that could not act on it. The workout was persisted SOLO, so
                // stamp it, exactly as the mid-walk join strip does: without
                // this the crew survives only until the next relaunch, which is
                // the failure the persisted room exists to prevent. Only when
                // it carries no room — a workout already in one keeps it rather
                // than being moved by whatever was tapped.
                InProgressWorkoutStore.setBuddySession(session)
                Task { @MainActor in
                    await BuddySessionService.shared.refreshMySessions()
                }
            }

            // Restore core state. The clock is settled AFTER tracking restarts
            // below, once `pausedSeconds` has been rehydrated — computing it
            // here would count every past pause as active time.
            workoutStartDate = saved.startTime

            // Restore activity + location type
            if saved.activityType == "Running" {
                selectedActivityType = .running
            } else if saved.activityType == "Walking" {
                selectedActivityType = .walking
            }
            if let locationType = HKWorkoutSessionLocationType(rawValue: saved.locationTypeRawValue) {
                selectedLocationType = locationType
            }

            // Celebrations are one-shot per WORKOUT, but their flags are
            // @State — one-shot per PRESENTATION. This view is destroyed
            // whenever the cover dismisses, so returning to a workout that had
            // already crossed the goal re-armed both, and the first distance
            // tick replayed the success haptic + overlay: a buzz on EVERY
            // return after 100%. Two restore sources, both required:
            //  1. The persisted stamps — written the instant each celebration
            //     fired, so they survive any lifecycle (this is the layer that
            //     actually guarantees once-per-workout).
            //  2. A derived fallback for pre-stamp blobs, compared against the
            //     LIVE manager distance, not just the store's: the manager
            //     keeps tracking while the cover is down and the store's
            //     throttled copy can lag it — seeding below the live value
            //     re-armed a milestone the next distance tick then "re-earned"
            //     (the buzz on every return the stamps exist to kill).
            let restoredDistance = max(saved.currentDistance, locationManager.liveDistance)
            hasReachedPreviousProgress = saved.celebratedCatchUp == true
                || (startingDistance > 0 && restoredDistance >= startingDistance)
            hasShownCompletion = saved.celebratedCompletion == true
                || startingDistance + restoredDistance >= goalDistance

            // The Live Activity's goal push is the THIRD one-shot and it was
            // missed by the two above: it buzzes the phone via
            // AlertConfiguration rather than MADHaptics, and `startLiveActivity`
            // pre-arms `hasSentGoalAlert` only on the branch that CREATES an
            // activity — a re-entry adopts the existing one and returns early,
            // so the flag stayed false and the next 1 Hz tick re-fired "Mile
            // complete!" with sound + vibration, on every return past the goal.
            // Stamp-first, like the others; the derived arm covers a goal
            // already met before this workout started (nothing left to cross,
            // so nothing is due) and blobs written by pre-stamp builds.
            hasSentGoalAlert = saved.alertedGoalComplete == true
                || (goalDistance > 0 && startingDistance >= goalDistance)

            // Jump directly into the tracking UI
            clearPreStartSteps()
            isTracking = true

            // Restore the snap chip (count + thumbnail) — mid-run photos
            // survive an app relaunch alongside the workout itself.
            refreshSnapState()

            // Resume tracking with the saved distance as the starting point.
            // For pedometer: new pedometer readings will ADD to saved.currentDistance.
            // For GPS: new GPS deltas will add to saved.currentDistance.
            //
            // The pause timeline rides along: an interval left OPEN means the
            // workout was paused when the app died, so it comes back paused.
            // Resuming it silently would start counting ground the user never
            // asked for, on a screen they haven't looked at yet.
            locationManager.startTracking(
                locationType: selectedLocationType,
                initialDistance: saved.currentDistance,
                pauseIntervals: saved.pauseIntervals ?? []
            )

            // Now that `pausedSeconds` is rehydrated, settle the clock.
            elapsedTime = activeElapsedTime

            // Restart HKWorkoutBuilder (non-blocking, best-effort)
            healthManager.requestAuthorization { authorized in
                guard authorized else { return }

                let configuration = HKWorkoutConfiguration()
                configuration.activityType = self.selectedActivityType ?? .walking
                configuration.locationType = self.selectedLocationType

                // The app's ONE long-lived store (HealthKitManager holds it for the
                // process). A freshly-made `HKHealthStore()` here is owned by nothing
                // but this scope, and HealthKit requires the store to outlive every
                // operation started on it — see the route builder in `endWorkout`,
                // where the same shape costs the walk its map, silently.
                let healthStore = self.healthManager.healthStore
                let builder = HKWorkoutBuilder(healthStore: healthStore, configuration: configuration, device: .local())
                self.workoutBuilder = builder

                builder.beginCollection(withStart: saved.startTime) { _, _ in }
            }

            // Restart timer and Live Activity
            startWorkoutTimer()
            startLiveActivity()

            // And the friends' presence. `LivePresenceService` keeps its
            // session id in memory only, and `tick()` returns early without
            // one — so after a relaunch the heartbeats stopped, the server
            // aged the session out, and the person was still walking while
            // the Friends tab said nobody was out. Start a fresh session with
            // the restored type; the server upserts per user.
            livePresence.startSession(
                workoutType: selectedActivityType == .running ? "running" : "walking"
            )

            // And the coach. `GhostCoach` is a singleton whose `isActive` is a
            // process-lifetime flag, so a relaunch mid-workout came back with
            // it false and `update()` returned on every tick for the rest of
            // the run — no splits, no interval, no halfway, and a permanently
            // blank on-screen echo. Ghostless by necessity: the armed race
            // isn't part of the persisted workout state, so there is nothing
            // to resume it from, and claiming a race we can't score would be
            // worse than coaching the run we can still see.
            GhostCoach.shared.start(
                ghostName: "your best mile",
                isRun: selectedActivityType == .running,
                ghostSeconds: nil,
                targetDistance: max(goalDistance, 0.1)
            )
            // And the plan coach (Run Plans v2), from its persisted snapshot
            // when it was coaching THIS workout: same segment, same stats.
            PlanRunCoachV2.shared.resume(workoutKey: saved.workoutUUID)
            // A saved Bluetooth heart-rate sensor again, for a plan run.
            if PlanRunCoachV2.shared.day != nil { HeartRateSensorLink.shared.runStarted() }
            // The Watch's heart rate again (it may already be reconnecting).
            if WatchWorkoutLink.wantsWatch(planRun: PlanRunCoachV2.shared.day != nil, locationType: selectedLocationType),
               effectiveBuddySessionId == nil {
                WatchWorkoutLink.shared.runStarted(
                    activityType: selectedActivityType ?? .running, locationType: selectedLocationType)
            }
        }
        // Keeps the mid-walk join offer fresh without adding another node to
        // this already type-check-fragile chain.
        .modifier(BuddyJoinOfferModifier(activeSessionId: effectiveBuddySessionId))
    }

    /// The buddy hand-off: the lobby already ran the server-synced countdown,
    /// so there is nothing left to pick and nothing left to count down — start
    /// moving immediately.
    ///
    /// Reached from two places: `.onAppear`, for a session handed in by the
    /// presenter (the lobby ran over the dashboard), and the in-cover lobby's
    /// `onStarted`, for one adopted over the wizard. Both can fire for the
    /// same session — a dismissing cover re-runs `.onAppear` — which is what
    /// the one-shot flag is for.
    ///
    /// Ghost race: this hand-off skips the whole pre-start wizard, which is
    /// the only place the solo race steps live — so without reading the
    /// lobby's armed flag a buddy walk could never race, even though it
    /// already feeds BestEffortStore on finish. Everything downstream
    /// (resolvedGhost, the delta chip, the 1-mile freeze, the celebration)
    /// only ever needed raceArmed.
    @discardableResult
    private func startBuddyWorkoutIfReady() -> Bool {
        guard effectiveBuddySessionId != nil, !hasAutoStartedBuddyWorkout,
              !isStopping, !isTracking,
              // Defense in depth behind the lobby/entry-point guards: never
              // auto-start a mile for a session THIS user already finished.
              buddyService.session?.me(buddyService.currentUserId)?.status != .finished,
              // Recording on their Apple Watch already (WatchBuddyClient).
              buddyService.session?.me(buddyService.currentUserId)?.isRecordingOnWatch != true,
              InProgressWorkoutStore.load()?.isActive != true else { return false }
        hasAutoStartedBuddyWorkout = true
        // This person's OWN answer from the lobby (a friend can run beside
        // a walker), falling back to the host's plan when they gave none.
        selectedActivityType = buddyService.myIsRunning ? .running : .walking
        // NOT hardcoded outdoor any more. This line picks the INSTRUMENT —
        // outdoor measures with GPS, which indoors never returns a fix that
        // clears the 50m accuracy gate — so a buddy walker on a treadmill
        // watched their distance sit at 0.00 for the whole session while
        // everyone else's climbed. The lobby asks each participant for
        // themselves (`BuddyLocationType`); this is where their answer lands.
        selectedLocationType =
            buddyService.myLocationType == .indoor ? .indoor : .outdoor
        clearPreStartSteps()
        raceArmed = BuddyGhostArming.isArmed(armedGhostSessionId, for: effectiveBuddySessionId)
        // One-shot: consumed by this walk, never carried into the next.
        armedGhostSessionId = ""
        UserDefaults.standard.removeObject(forKey: BuddyGhostArming.legacyArmedKey)
        // A buddy walk skips the mode step, so a plan armed earlier is stale.
        PlanRunCoachV2.shared.disarm()
        HIITCoach.shared.disarm()
        isTracking = true
        // Handed off LATE — the phone was locked through the countdown and
        // this is the walker opening the app a few minutes in: credit the
        // steps the pedometer already counted since the shared start rather
        // than starting from 0.00 (`BuddyLateStart`). Synchronous, and nil,
        // for an on-time start.
        let sessionStart = buddyService.session.flatMap {
            $0.id == effectiveBuddySessionId ? $0.startedAtDate : nil
        }
        // This phone is recording now: the lock-screen countdown card goes,
        // and the workout's own Live Activity takes its place.
        BuddyWalkActivityManager.shared.endForRecording()
        BuddyLateStart.resolve(sessionStartedAt: sessionStart) { seed in
            // The query can take a moment; don't start under a stop or a
            // back-out the user asked for meanwhile (`isTracking` was set
            // just above; `startWorkout`'s lock refuses a second workout).
            guard !isStopping, isTracking else { return }
            startWorkout(lateStart: seed)
        }
        return true
    }

    // MARK: - Pre-start navigation

    /// Every pre-start step off at once. Used by anything that jumps straight
    /// to tracking (the buddy hand-off, workout recovery) — a single call so a
    /// new step can never be forgotten in one of them.
    private func clearPreStartSteps() {
        showActivitySelection = false
        showLocationTypeSelection = false
        showRaceModeSelection = false
        showGhostOptions = false
        showIndoorMethod = false
        showTreadmillConnect = false
        showPresenceConsent = false
        showCountdown = false
        // The buddy questions and the lobby are steps of this wizard too now,
        // so they clear with the rest of it — a hand-off that left this set
        // would drop the lobby back on top of a running workout.
        buddyFlowEntry = nil
    }

    /// Forward one step: haptic, slide direction, animate.
    private func advance(_ change: @escaping () -> Void) {
        MADHaptics.action()
        wizardGoingBack = false
        withAnimation(.easeInOut(duration: 0.28)) { change() }
    }

    /// Back one step. `from` turns the current step off, `to` turns the
    /// previous one on — kept as two closures so call sites read in the
    /// direction the user is travelling.
    private func goBack(to: @escaping () -> Void, from: @escaping () -> Void) {
        MADHaptics.tap()
        wizardGoingBack = true
        withAnimation(.easeInOut(duration: 0.28)) {
            from()
            to()
        }
    }

    /// A Start My Mile request's walk/run, applied once to a FRESH wizard.
    /// `onAppear` re-fires whenever a sheet over this cover dismisses, so it
    /// only acts while the wizard is still on its first step with nothing
    /// chosen — Back to the activity step keeps `selectedActivityType`, so it
    /// can't bounce the user forward again.
    private func applyPreselectedActivity() {
        guard let preselectedActivity,
              effectiveBuddySessionId == nil,
              !isTracking, !showCountdown,
              showActivitySelection,
              selectedActivityType == nil
        else { return }
        selectedActivityType = preselectedActivity
        showActivitySelection = false
        showLocationTypeSelection = true
    }

    private func selectActivity(_ activityType: HKWorkoutActivityType) {
        selectedActivityType = activityType
        advance {
            showActivitySelection = false
            showLocationTypeSelection = true
        }
    }

    private func selectLocationType(
        _ locationType: HKWorkoutSessionLocationType,
        from step: PreStartStep = .location
    ) {
        selectedLocationType = locationType
        // Anything but a proven treadmill (Outdoor, "Track with my phone",
        // or after Back from a connected one): that machine isn't wanted.
        if step != .treadmill { TreadmillLink.shared.disconnect() }
        advance {
            showLocationTypeSelection = false
            showIndoorMethod = false
            showTreadmillConnect = false
            showRaceModeSelection = true
        }
    }

    private func chooseIndoor() {
        selectedLocationType = .indoor
        advance {
            showLocationTypeSelection = false
            showIndoorMethod = true
        }
    }

    private func chooseTreadmill() {
        advance {
            showIndoorMethod = false
            showTreadmillConnect = true
        }
    }


    /// Step 3's answer. Choosing the race opens its options rather than arming
    /// anything — nothing is armed until a target is actually picked. Also the
    /// "Skip the race" exit from step 4, hence both flags being cleared.
    private func chooseRaceMode(ghost: Bool) {
        // Plan mode and the ghost race are exclusive; either answer here
        // replaces a plan armed earlier (wizard or plan screen).
        PlanRunCoachV2.shared.disarm()
        HIITCoach.shared.disarm()
        guard ghost else {
            raceArmed = false
            advance {
                showRaceModeSelection = false
                showGhostOptions = false
                proceedPastRaceChoice()
            }
            return
        }
        advance {
            showRaceModeSelection = false
            showGhostOptions = true
        }
    }

    /// Step 3's plan answer (Run Plans v2): the coach is already armed by
    /// `PlanRunModeOption`; go. Exclusive with the ghost race.
    private func choosePlanRun() {
        HIITCoach.shared.disarm()
        raceArmed = false
        advance {
            showRaceModeSelection = false
            showGhostOptions = false
            proceedPastRaceChoice()
        }
    }

    /// Step 3's HIIT answer: `HIITPreStartSheet` armed the session; go.
    /// Exclusive with a plan run and the ghost race.
    private func chooseHIIT() {
        PlanRunCoachV2.shared.disarm()
        raceArmed = false
        advance {
            showRaceModeSelection = false
            showGhostOptions = false
            proceedPastRaceChoice()
        }
    }

    /// Step 4's answer: arm this target and start.
    private func armGhost(_ target: BestEffortStore.GhostTarget) {
        storeRaceTarget(target)
        raceArmed = true
        hasArmedGhostRaceOnce = true
        advance {
            showGhostOptions = false
            proceedPastRaceChoice()
        }
    }

    /// The single door out of the race choice, so the once-ever presence
    /// question can't be skipped by whichever step happens to come last.
    /// Called from INSIDE an `advance` block — it flips flags, it doesn't
    /// animate.
    private func proceedPastRaceChoice() {
        // First tracked workout on this build: one explicit presence choice
        // before the countdown. Asked exactly once, ever — after that the
        // toggle lives in notification settings.
        guard hasAnsweredLivePresenceConsent else {
            showPresenceConsent = true
            return
        }
        showCountdown = true
        countdownNumber = 3 // Reset countdown
    }

    private func resolvePresenceConsent(share: Bool) {
        hasAnsweredLivePresenceConsent = true
        LivePresenceService.setSharePresence(share)
        MADHaptics.action()
        withAnimation {
            showPresenceConsent = false
            showCountdown = true
            countdownNumber = 3
        }
    }

    /// One-time interstitial between picking a location and the countdown:
    /// an explicit yes/no on live presence (5.1.1-friendly — no location is
    /// ever shared, and either answer proceeds straight into the workout).
    private var presenceConsentContent: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.12))
                        .frame(width: 96, height: 96)
                    Image(systemName: "person.2.wave.2.fill")
                        .font(.system(size: 40))
                        .foregroundColor(.white)
                }

                Text("Share that you're out?")
                    .madFont(size: 30, weight: .bold, design: .rounded)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)

                Text("While you track a walk or run, friends who are also out see \u{201C}you're out right now\u{201D} — and their hypes land on your Live Activity mid-walk. Never your location, only that you're moving. You'll see them too either way.")
                    .madFont(size: 15, weight: .medium, design: .rounded)
                    .foregroundColor(.white.opacity(0.82))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 32)

            Spacer()

            VStack(spacing: 14) {
                Button {
                    resolvePresenceConsent(share: true)
                } label: {
                    Text("Share when I'm out")
                        .madFont(size: 18, weight: .bold, design: .rounded)
                        .foregroundColor(Color(red: 0.5, green: 0.15, blue: 0.2))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(RoundedRectangle(cornerRadius: 16).fill(.white))
                }
                .buttonStyle(.plain)

                Button {
                    resolvePresenceConsent(share: false)
                } label: {
                    Text("Not now")
                        .madFont(size: 16, weight: .semibold, design: .rounded)
                        .foregroundColor(.white.opacity(0.85))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(
                            RoundedRectangle(cornerRadius: 16)
                                .strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)

                Text("Change any time in notification settings.")
                    .madFont(size: 12, weight: .medium, design: .rounded)
                    .foregroundColor(.white.opacity(0.55))
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 48)
        }
        // No scroll view here, and two fixed-height buttons: the copy grows,
        // but only as far as one screen holds.
        .madTypeCap(.madFixedChromeCap)
    }

    /// The 3-2-1. Retained in `countdownTimer` so Cancel can actually stop it:
    /// as a bare `scheduledTimer` it outlived the view, so tearing the screen
    /// down still fired `startWorkout()` three seconds later.
    private func startCountdown() {
        // onAppear can run again (re-entering after a cancel) — never leave a
        // second timer racing the first.
        countdownTimer?.invalidate()

        // Haptic feedback for countdown
        let impact = UIImpactFeedbackGenerator(style: .heavy)

        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { timer in
            if countdownNumber > 1 {
                countdownNumber -= 1
                impact.impactOccurred()
            } else {
                timer.invalidate()
                countdownTimer = nil
                // Start workout
                withAnimation {
                    showCountdown = false
                    isTracking = true
                }
                startWorkout()
            }
        }
    }

    /// Back out before anything is created. Returns to the first step rather
    /// than dismissing, because the common reason to cancel is picking Run when
    /// you meant Walk — and from there Back still leaves.
    private func cancelCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        PlanRunCoachV2.shared.disarm()
        HIITCoach.shared.disarm()
        MADHaptics.tap()
        wizardGoingBack = true
        withAnimation(.easeInOut(duration: 0.28)) {
            showCountdown = false
            countdownNumber = 3
            showActivitySelection = true
        }
    }

    /// - Parameter lateStart: A buddy walk joined late (`BuddyLateStart`):
    ///   the workout starts at the walk's shared start with the pedometer's
    ///   distance since then already on it.
    private func startWorkout(lateStart: BuddyLateStart.Seed? = nil) {
        // Acquire workout lock to enforce single workout at a time
        guard InProgressWorkoutStore.acquireLock() else {
            endWorkoutErrorMessage = "Another Mile A Day workout is already active. Please finish or cancel that workout first."
            showEndWorkoutError = true
            return
        }
        // Weight and sex for the finish's calorie estimate (only if Health
        // already allows reading them; never prompts).
        CalorieInputs.shared.preload()

        // A treadmill proven in the start wizard: start where its console
        // is, so the clock and distance match the machine's from the first
        // second (its distance arrives via `startTracking`). Not on a buddy
        // walk: the crew starts together, and ground walked before the walk
        // isn't the room's.
        let treadmillSeed: TreadmillConsoleSeed? =
            effectiveBuddySessionId == nil
                && WorkoutLocationManager.canFeedTreadmill(locationType: selectedLocationType)
            ? TreadmillLink.shared.consoleSeed()
            : nil
        workoutStartDate = treadmillSeed?.startDate ?? lateStart?.startDate ?? Date()
        let seededMiles = lateStart?.miles ?? 0
        if let lateStart {
            print("[WorkoutTracking] Late buddy start: crediting \(lateStart.miles) mi since \(lateStart.startDate)")
            // Say so: the walker opened the app expecting 0.00 (or, worse,
            // didn't know it hadn't been counting) and sees a number instead.
            // After the hand-off's own animation, so the toast isn't lost
            // under the wizard leaving.
            let credited = lateStart.miles.distanceFormatted
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                showImportToast(
                    String(localized: "Added \(credited) you walked before your phone started recording"),
                    ok: true)
            }
        }

        // Resolve the ghost the user armed on the location step (resolved
        // once, so a best set MID-session doesn't morph the target).
        raceFinalDelta = nil
        recapWorkoutId = nil
        recapWasIndoor = false
        recapUsedTreadmill = false
        // This view instance survives across sessions — a stale frozen clock
        // would be handed to the next workout's ended Live Activity.
        finalActiveElapsed = nil
        if raceArmed, let ghost = resolvedGhost {
            raceGhost = ghost.effort
            raceGhostName = ghost.shortName
            GhostCoach.shared.start(
                ghostName: ghost.shortName,
                isRun: selectedActivityType == .running,
                ghostSeconds: ghost.effort.seconds,
                targetDistance: ghost.effort.distanceMiles
            )
        } else {
            raceGhost = nil
            raceGhostName = "your best mile"
            // The coach is not the race. With no ghost armed it still calls
            // splits, the interval line and the halfway turnaround — those are
            // properties of the RUN, and gating them on having armed a ghost
            // is what made coaching an opt-in of an opt-in.
            GhostCoach.shared.start(
                ghostName: "your best mile",
                isRun: selectedActivityType == .running,
                ghostSeconds: nil,
                targetDistance: max(goalDistance, 0.1)
            )
        }

        // Live presence session (fire-and-forget; the share pref only gates
        // being SEEN — server-side — so this always starts).
        livePresence.startSession(
            workoutType: selectedActivityType == .running ? "running" : "walking"
        )

        // Fresh session: drop mid-run snaps left over from a previous workout
        // ONLY when today's goal was already met before this one. A workout on
        // an already-completed day is "extra", so a stale snap shouldn't hijack
        // its prompt. But when the goal ISN'T met yet, keep leftover snaps so a
        // photo taken on an earlier sub-goal effort survives into the workout
        // that finally finishes the mile (24h prune still bounds staleness).
        if startingDistance >= goalDistance {
            MidRunPhotoStash.clear()
            midRunSnapCount = 0
        } else {
            // Keep SAME-DAY leftover snaps (a photo from an earlier sub-goal
            // effort should survive into the workout that finishes the mile),
            // but drop any from a previous day so a fresh day's mile never
            // inherits — or re-shares — yesterday's snaps.
            MidRunPhotoStash.dropBeforeToday()
            midRunSnapCount = MidRunPhotoStash.count
        }

        // Immediately persist initial workout state
        let initialState = InProgressWorkoutState(
            isActive: true,
            isPaused: false,
            startTime: workoutStartDate!,
            elapsedTime: 0,
            pausedTime: 0,
            currentDistance: seededMiles,
            startingDistance: startingDistance,
            totalDailyDistance: totalDailyDistance,
            goalDistance: goalDistance,
            activityType: selectedActivityType == .running ? "Running" : "Walking",
            locationTypeRawValue: selectedLocationType.rawValue,
            workoutUUID: UUID().uuidString,
            lastSaveTime: Date(),
            routePoints: [],
            isUsingPedometer: selectedLocationType == .indoor,
            liveActivityID: nil,
            // Latched at START (see InProgressWorkoutState.stealth).
            stealth: StealthModeStore.shared.isOn ? true : nil,
            // The room this workout belongs to, so a relaunch rejoins it.
            buddySessionId: effectiveBuddySessionId
        )
        InProgressWorkoutStore.save(initialState)
        // Run Plans v2: coach today's session if it was picked on the mode
        // step. Never alongside a ghost race; consumes the arm either way.
        // Keyed to this workout so a relaunch resumes into it, not another.
        PlanRunCoachV2.shared.begin(allowed: raceGhost == nil, workoutKey: initialState.workoutUUID)
        // HIIT, when its sheet armed one. Never beside a ghost race or a plan run.
        HIITCoach.shared.begin(allowed: raceGhost == nil && !PlanRunCoachV2.shared.isActive)
        let coachedRun = PlanRunCoachV2.shared.isActive || HIITCoach.shared.isActive
        // A plan run asks the paired Watch for live heart rate and puts the
        // plan on the wrist (`WatchWorkoutLink`); any indoor workout asks it
        // for its steps too (`IndoorMotionFusion`). Not on a buddy walk (the
        // Watch may be recording that one itself). No Watch = no change.
        if WatchWorkoutLink.wantsWatch(planRun: coachedRun, locationType: selectedLocationType),
           effectiveBuddySessionId == nil {
            WatchWorkoutLink.shared.runStarted(
                activityType: selectedActivityType ?? .running, locationType: selectedLocationType)
        }
        // No Watch needed: a saved Bluetooth heart-rate sensor (a strap, or a
        // band sharing its heart rate) feeds the plan coach the same way.
        if coachedRun { HeartRateSensorLink.shared.runStarted() }
        // What Start My Mile pre-answers next time.
        TrackerLaunchPreference.record(selectedActivityType)

        // Start location/pedometer tracking (fresh workout: from 0, or from a
        // late buddy start's back-filled miles)
        locationManager.startTracking(
            locationType: selectedLocationType,
            initialDistance: seededMiles,
            treadmillSeed: treadmillSeed,
            lateStart: lateStart
        )

        // Start Live Activity
        startLiveActivity()

        // Start the timer IMMEDIATELY — don't wait for HealthKit authorization.
        // The timer drives both the UI clock and periodic state persistence.
        startWorkoutTimer()
        // A console-seeded clock is already minutes in: show it now, not on
        // the first tick.
        elapsedTime = activeElapsedTime

        // Set up HKWorkoutBuilder in the background (non-blocking).
        // If this fails, the workout still tracks distance; it just won't save to HealthKit.
        healthManager.requestAuthorization { authorized in
            guard authorized else { return }

            let configuration = HKWorkoutConfiguration()
            configuration.activityType = self.selectedActivityType ?? .walking
            configuration.locationType = self.selectedLocationType

            // The app's ONE long-lived store (HealthKitManager holds it for the
            // process). A freshly-made `HKHealthStore()` here is owned by nothing
            // but this scope, and HealthKit requires the store to outlive every
            // operation started on it — see the route builder in `endWorkout`,
            // where the same shape costs the walk its map, silently.
            let healthStore = self.healthManager.healthStore
            let builder = HKWorkoutBuilder(healthStore: healthStore, configuration: configuration, device: .local())
            self.workoutBuilder = builder

            builder.beginCollection(withStart: self.workoutStartDate ?? Date()) { _, _ in }
        }
    }

    /// Start (or restart) the workout timer that drives the UI clock and periodic state saves.
    private func startWorkoutTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [self] _ in
            guard workoutStartDate != nil else { return }
            // Don't persist state while we're in the middle of stopping
            guard !isStopping else { return }
            // Ended on the treadmill's console: end it here too (the manager
            // already paused it at that moment, so the save stops there).
            if locationManager.treadmillEndedWorkout, isTracking {
                stopWorkout()
                return
            }
            // Freezes on its own while manually paused — `pausedSeconds` grows
            // at exactly the rate wall time does for the length of the pause.
            elapsedTime = activeElapsedTime
            updateLiveActivity()

            // Ghost coach rides this tick rather than owning a timer. It reads
            // the SAME delta the chip renders, so the voice can never say
            // something the screen contradicts.
            //
            // Fired on EVERY tick, ghost or not: the coach's own `isActive`
            // gate decides whether there's anything to say. Gating the call
            // itself on `raceGhost` is what used to make the whole feature
            // vanish for anyone who hadn't armed one — and made it fall silent
            // at the finish line for everyone who had.
            GhostCoach.shared.update(
                GhostCoach.Sample(
                    distance: locationManager.liveDistance,
                    raceClock: locationManager.raceClockSeconds,
                    delta: raceDeltaSeconds,
                    ghostSeconds: raceGhost?.seconds,
                    recentPace: locationManager.recentPaceSecondsPerMile,
                    targetDistance: coachTargetDistance,
                    // The DAY's miles, not this walk's — the same figure the
                    // ring fills with and the Live Activity prints as
                    // "Daily:". Only the goal milestones read it; splits,
                    // intervals, pace and the race stay on this workout.
                    goalProgress: totalDailyDistance
                )
            )
            // Plan coach (Run Plans v2): same tick, speaks through GhostCoach.
            // No-op unless a plan run is live. Segment time is WALL time
            // minus manual pauses (`elapsedTime`), never `raceClockSeconds`:
            // the moving clock stands still while you do, so a timed recovery
            // spent standing would never end.
            //
            // Watch link first: a pause/resume/end the runner made on the
            // Watch is followed BEFORE the tick sends the phone's state back.
            let watch = WatchWorkoutLink.shared
            switch watch.takeRemoteCommand() {
            case .pause?:
                if !locationManager.isPaused { pauseWorkout() }
            case .resume?:
                if locationManager.isPaused { resumeWorkout() }
            case .end?:
                if isTracking {
                    stopWorkout()
                    return
                }
            case nil:
                break
            }
            let planEvents = PlanRunCoachV2.shared.update(
                distance: locationManager.liveDistance, clock: elapsedTime, heartRate: LiveHeartRate.bpm)
            watch.tick(miles: locationManager.liveDistance, elapsed: elapsedTime,
                       paused: locationManager.isPaused, events: planEvents)
            HIITCoach.shared.update(clock: elapsedTime, heartRate: LiveHeartRate.bpm)
            // Foreground heartbeat driver (self-throttled to ~45s). The
            // background driver is the location/pedometer callback path.
            livePresence.tick()

            // Buddy Walk: piggyback on the tick that already exists rather than
            // adding a second timer. The service throttles this to one network
            // call every 5s, and that call's response carries the whole roster
            // back — so an actively-tracking client never polls separately.
            if effectiveBuddySessionId != nil {
                let distance = currentDistance
                let elapsed = elapsedTime
                // The pause travels with EVERY report, not just the edge. This
                // tick used to omit it, so the default said "not paused" and
                // overwrote the paused state five seconds after the user hit
                // pause — with the tracking screen open, which is exactly when
                // someone is watching their own tile.
                let paused = locationManager.isPausedForCrew
                Task { @MainActor in
                    await BuddySessionService.shared.reportProgress(
                        distanceMiles: distance,
                        durationSeconds: elapsed,
                        isPaused: paused
                    )
                }
            }
        }
    }

    private func stopWorkout() {
        guard !isStopping else { return }
        isStopping = true

        // Final distance IS the displayed distance — no finish-time
        // re-arbitration. `liveDistance` (ratcheted max of the jitter-gated
        // GPS span and the calibrated pedometer span; raw accrual indoors)
        // is the number the user watched, so it saves verbatim.
        let finalDistance = locationManager.liveDistance

        // Capture the pause timeline BEFORE `stopTracking()` below clears it.
        // Ending while still paused is legitimate (pause, decide you're done,
        // tap End), and leaves the last interval open — it gets closed at
        // `endDate` when the HealthKit events are built, so that final stretch
        // is excluded rather than silently counted.
        let pauseIntervals = locationManager.pauseIntervals
        let pausedSeconds = locationManager.pausedSeconds

        // Ghost race bookkeeping — runs for EVERY session (an unraced mile
        // still quietly becomes the baseline/best, keeping future ghosts
        // honest); racing only changes what gets celebrated. The curve already
        // samples `liveDistance`, so the scale is 1.0 in practice — it stays
        // as the guard for the last sample landing a hair short of the saved
        // number (the sampler throttles at 0.02 mi).
        let curveDistance = locationManager.effortCurve.last?.d ?? 0
        let raceOutcome = BestEffortStore.recordFinish(
            activityKey: raceActivityKey,
            rawCurve: locationManager.effortCurve,
            distanceScale: curveDistance > 0 ? finalDistance / curveDistance : 1.0,
            workoutId: nil
        )
        celebrateRaceOutcome(raceOutcome)

        // Quarter splits vs the ghost, captured HERE because stopTracking()
        // below clears the effort curve — the recap renders after teardown, so
        // by the time it exists the raw material is gone.
        if let ghost = raceGhost {
            recapRaceSplits = BestEffortStore.raceSplits(
                rawCurve: locationManager.effortCurve,
                distanceScale: curveDistance > 0 ? finalDistance / curveDistance : 1.0,
                ghost: ghost
            )
            recapGhostName = raceGhostName
        } else {
            recapRaceSplits = []
        }

        // Freeze the recap stats now, before anything refreshes underneath us
        recapDistance = finalDistance
        // Pause-excluded, matching what HealthKit will compute from the events
        // written below and therefore what the backend stores as
        // `total_duration`. The recap must not be the one surface quoting a
        // wall-clock number nothing else agrees with.
        // Held as a local as well, like every other value the async save chain
        // reads (finalDistance, pauseIntervals, routeLocations): the energy
        // sample is built inside an escaping closure, and @State read back
        // through a captured `self` is not a promise of the value just written.
        let activeSeconds = workoutStartDate
            .map { max(0, Date().timeIntervalSince($0) - pausedSeconds) } ?? elapsedTime
        recapDuration = activeSeconds
        finalActiveElapsed = activeSeconds
        recapStartingDistance = startingDistance
        recapGoalDistance = goalDistance
        recapWasIndoor = selectedLocationType == .indoor
        recapUsedTreadmill = locationManager.usedTreadmill

        // Calories, decided once: the Watch's measurement when it was on the
        // run, else heart rate (Keytel), else the gait equation
        // (`WorkoutEnergyEstimate`). Read before `runEnded()` below; staged
        // with the save so a retry writes the same number.
        let energy = resolvedWorkoutEnergy(miles: finalDistance, activeSeconds: activeSeconds)
        let energyKilocalories = energy?.kilocalories
        WorkoutEnergyEstimate.noteFallbackMass(energy?.usedFallbackMass == true)

        // Buddy Walk: report the RECONCILED final distance (not the raw live
        // sum) and mark this participant done, so the standings everyone sees
        // match the number this phone is about to save to HealthKit. The
        // server later replaces even this with the synced HKWorkout.
        if effectiveBuddySessionId != nil {
            let reportedDistance = finalDistance
            let reportedDuration = recapDuration
            Task { @MainActor in
                await BuddySessionService.shared.finish(
                    finalDistanceMiles: reportedDistance,
                    durationSeconds: reportedDuration
                )
            }
        }

        // Flush any buffered route points
        InProgressWorkoutStore.flushRoutePoints()

        // Capture the GPS trace NOW — finishCleanup() clears the store, and the
        // HealthKit route write below happens after that. Without this route,
        // in-app workouts never got an HKWorkoutRoute, so the sync (which reads
        // routes back from HealthKit) uploaded them route-less and the feed
        // could never draw their maps.
        // Cleaned once here — despiked, smoothed, simplified — because this
        // is the single point every route consumer flows through (HealthKit
        // route → backend sync → feed maps).
        let persistedState = InProgressWorkoutStore.load()
        let routeLocations = WorkoutRouteCleanup.cleaned(
            (persistedState?.routePoints ?? []).map { $0.toCLLocation() }
        )
        // Read the Stealth latch NOW. `markEnded()` below flips the state
        // inactive, and `load()` deletes an inactive state on its next read —
        // so reading it later (as the metadata block used to) always came back
        // nil, and a walk started in Stealth with the toggle turned off
        // mid-walk lost its stealth stamp.
        let latchedStealth = persistedState?.stealth == true
        let stealthStamp = latchedStealth || StealthModeStore.shared.isOn

        // Stage the walk on disk BEFORE anything can fail. `markEnded()` and
        // `finishCleanup()` below take the in-progress store away, and every
        // number that counts reads an HKWorkout back — so a save that failed,
        // or only outran the 10s timeout, used to leave the walk existing
        // NOWHERE while a toast promised it would sync later. Resolved when
        // HealthKit hands back a workout; otherwise PendingWorkoutSaver
        // re-saves it on the next foreground. The session id rides the
        // workout's metadata so a late-landing first save is never doubled.
        let endDate = Date()
        let pendingSessionId = persistedState?.workoutUUID ?? UUID().uuidString
        if let stagedStart = workoutStartDate ?? persistedState?.startTime,
           endDate > stagedStart, finalDistance > 0 {
            PendingWorkoutSaveStore.stage(PendingWorkoutSave(
                sessionId: pendingSessionId,
                startDate: stagedStart,
                endDate: endDate,
                distanceMiles: finalDistance,
                activityTypeRaw: (selectedActivityType ?? .walking).rawValue,
                locationTypeRaw: selectedLocationType.rawValue,
                activeSeconds: activeSeconds,
                movingSeconds: locationManager.movingSeconds,
                pauseIntervals: pauseIntervals,
                stealth: stealthStamp,
                routePoints: routeLocations.map { WorkoutRoutePoint(from: $0) },
                stagedAt: endDate,
                attempts: 0,
                activeKilocalories: energyKilocalories
            ))
        }

        // The user has ENDED this workout — record that synchronously, before
        // the async HealthKit save. finishCleanup() clears the store only at
        // the end of that chain, and locking or swipe-killing the app right
        // after tapping End left `isActive` true — so the next launch
        // auto-presented the tracker and made the same mile get ended again.
        InProgressWorkoutStore.markEnded()

        // Run Plans v2: freeze the plan's segment stats for the grade upload
        // (before `stopTracking()` resets the distance it was measured on).
        PlanRunCoachV2.shared.end(distance: finalDistance, clock: elapsedTime, sessionKey: pendingSessionId,
                                  distanceSource: locationManager.distanceSource)
        // HIIT: keep the session it learns from.
        HIITCoach.shared.end()
        // The Watch ends and DISCARDS its heart-rate session: this phone's
        // workout is the one saved.
        WatchWorkoutLink.shared.runEnded()
        HeartRateSensorLink.shared.runEnded()

        // Stop timer and location tracking
        timer?.invalidate()
        timer = nil
        locationManager.stopTracking()
        livePresence.endSession()

        // End the Live Activity NOW, at the user's decision, not at the far
        // end of the HealthKit chain. Location updates just stopped, so
        // nothing keeps the process alive any more; a user who taps End and
        // locks the phone was suspended before `finishCleanup` ran, the
        // activity was never ended, and three minutes later its staleDate
        // turned it into TRACKING INTERRUPTED — on a walk they had finished.
        endLiveActivity()

        // And ask for the time the save chain needs.
        if finishBackgroundTask == .invalid {
            finishBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "FinishWorkout") {
                endFinishBackgroundTask()
            }
        }

        // Safety timeout: if HealthKit callbacks never fire, force-cleanup after 10s
        let timeout = DispatchWorkItem { [self] in
            finishCleanup(workoutSaved: false)
        }
        endWorkoutTimeoutTask = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timeout)

        // If we have no builder (e.g. HK auth failed), skip straight to cleanup
        guard let builder = workoutBuilder, let startDate = workoutStartDate else {
            finishCleanup(workoutSaved: false)
            return
        }

        // Clear references now (the local `builder` variable keeps the object alive for callbacks)
        workoutSession = nil
        workoutBuilder = nil

        // Async chain: add distance sample → end collection → finish workout →
        // attach GPS route → cleanup. Every step proceeds regardless of whether
        // the previous step failed.
        let addCompletion: (Bool, Error?) -> Void = { added, addError in
            // The distance sample's fate used to be discarded here (`{ _, _ in`).
            // It can genuinely fail — Workouts share access granted while
            // "Walking + Running Distance" is denied is one tap apart in
            // Settings — and the workout then saved with NO distance at all,
            // silently, with the tracked number gone forever. It isn't gone
            // now: the ledger below is what every screen reads.
            if !added {
                print("[WorkoutTracking] ⚠️ Sample batch rejected (distance + estimated energy): \(String(describing: addError)) — the tracked \(String(format: "%.2f", finalDistance)) mi stands via the ledger")
            }
            builder.endCollection(withEnd: endDate) { _, endError in
                if let endError {
                    print("[WorkoutTracking] ⚠️ endCollection failed: \(endError)")
                }
                builder.finishWorkout { workout, error in
                    let saved = (workout != nil && error == nil)
                    // THE receipt. Written before anything reads the workout
                    // back, so no surface — and no sync — can report a smaller
                    // number than the one the user watched being measured.
                    if let workout, saved {
                        TrackedWorkoutLedger.shared.record(
                            workoutId: workout.uuid.uuidString, miles: finalDistance)
                        // Landed — even if the 10s timeout already gave up on
                        // it and showed the fallback toast.
                        PendingWorkoutSaveStore.resolve(sessionId: pendingSessionId)
                        DispatchQueue.main.async {
                            self.recapWorkoutId = workout.uuid.uuidString
                            // Plan run: pre-load the plan's shoe and queue the
                            // grade upload for once this syncs. No-op otherwise.
                            PlanRunCoachV2.shared.workoutSaved(workoutId: workout.uuid.uuidString,
                                                               sessionKey: pendingSessionId)
                        }
                    }
                    let finalize = {
                        DispatchQueue.main.async {
                            self.finishCleanup(workoutSaved: saved)
                            if saved {
                                // Force the workout cache to refetch. It holds
                                // itself fresh for an hour, so the Workouts
                                // screen would otherwise show today WITHOUT the
                                // walk that just finished — a day total that
                                // visibly drops the moment you stop tracking.
                                self.healthManager.invalidateWorkoutCacheFreshness()
                                self.healthManager.fetchAllWorkoutData()
                            }
                        }
                    }
                    // Whatever HealthKit ended up storing, the server must hear
                    // the tracked number. The route branch below already
                    // re-uploads; this covers everything else (indoor sessions,
                    // a route that failed to write, a rejected distance sample)
                    // where the observer-raced first upload read HealthKit
                    // before this receipt existed.
                    if let workout, saved,
                       abs((workout.totalDistance?.doubleValue(for: .mile()) ?? 0) - finalDistance) > 0.005,
                       routeLocations.count < 2 {
                        let workoutId = workout.uuid
                        Task { await WorkoutSyncService.shared.uploadWorkout(withId: workoutId) }
                    }
                    // Write the tracked GPS trace as the workout's
                    // HKWorkoutRoute, then re-upload THIS workout with the
                    // route attached. The HealthKit observer fires the moment
                    // finishWorkout writes the workout — usually BEFORE the
                    // route exists — so the observer-raced sync uploads it
                    // route-less and marks it synced, and the feed map never
                    // appears (while Apple Fitness, reading HealthKit
                    // directly, shows the route fine). The targeted re-push
                    // after finishRoute is what actually lands the map;
                    // best-effort: a failed route write still finalizes the
                    // workout itself.
                    guard let workout, saved, routeLocations.count >= 2 else {
                        // An outdoor walk that reaches here has a workout but no
                        // trace to attach, which is a different fault from a
                        // failed write and needs saying so: the fixes live at
                        // opposite ends (accrual gates in WorkoutLocationManager
                        // vs. the HealthKit write below).
                        if saved, self.selectedLocationType == .outdoor {
                            print("[WorkoutTracking] ⚠️ Outdoor walk saved with no route to attach (\(routeLocations.count) usable pts) — nothing was captured during the walk")
                        }
                        finalize()
                        return
                    }
                    // Same long-lived store as the workout builder. A temporary
                    // `HKHealthStore()` passed inline has no owner once this
                    // statement returns, and HealthKit reports nothing when a
                    // deallocated store drops the work — the route simply never
                    // lands, so Apple Fitness (and our own maps) show the walk
                    // with no map and nothing anywhere says why.
                    let routeBuilder = HKWorkoutRouteBuilder(
                        healthStore: self.healthManager.healthStore, device: .local()
                    )
                    // A denied Route switch is the one failure that looks
                    // identical to "this walk had no GPS", so name it in both
                    // logs rather than leaving a bare error to be guessed at.
                    let routeDenied = self.healthManager.isRouteSharingDenied()
                    routeBuilder.insertRouteData(routeLocations) { inserted, insertError in
                        guard inserted else {
                            print("[WorkoutTracking] ⚠️ Route insert failed (\(routeLocations.count) pts, route sharing denied: \(routeDenied)): \(String(describing: insertError))")
                            finalize()
                            return
                        }
                        routeBuilder.finishRoute(with: workout, metadata: nil) { route, finishError in
                            if route == nil {
                                print("[WorkoutTracking] ⚠️ Route finish failed (\(routeLocations.count) pts, route sharing denied: \(routeDenied)): \(String(describing: finishError))")
                            } else {
                                let workoutId = workout.uuid
                                Task { await WorkoutSyncService.shared.uploadWorkout(withId: workoutId) }
                            }
                            finalize()
                        }
                    }
                }
            }
        }

        let beginSave = {
            let distanceMeters = finalDistance / 0.000621371
            var samples: [HKQuantitySample] = []

            if finalDistance > 0 {
                // Indoors there's no route to time splits from: save the
                // distance in short timed pieces (treadmill and pedometer
                // runs get splits). Outdoors one sample, timed by the route.
                if self.selectedLocationType == .indoor,
                   let pieces = self.locationManager.indoorDistanceSamples(start: startDate, end: endDate, totalMiles: finalDistance) {
                    samples.append(contentsOf: pieces)
                } else {
                    let distanceQuantity = HKQuantity(unit: HKUnit.meter(), doubleValue: distanceMeters)
                    samples.append(HKQuantitySample(
                        type: HKQuantityType.quantityType(forIdentifier: .distanceWalkingRunning)!,
                        quantity: distanceQuantity,
                        start: startDate,
                        end: endDate
                    ))
                }
            }

            // Active energy, estimated — HealthKit computes none for a workout
            // this app builds (only the Watch's live data source measures it),
            // so without this the walk lands in Apple Fitness with no calories
            // beside every Watch workout that shows them.
            //
            // Rides the SAME `add` call as distance rather than taking a second
            // one: every extra call is another completion the finish chain can
            // never come back from, and the workout is already staked on this
            // one. That makes the denied-permission case the thing to handle
            // up front — `add` accepts or rejects a batch as a UNIT, and
            // "Active Energy" is a separate switch from Workouts in Settings,
            // so an unasked sample for a denied type would take the distance
            // down with it. Share status is reliable, so it is asked, not
            // guessed; the estimate itself is finite and positive by
            // construction.
            if !self.healthManager.isActiveEnergySharingDenied(),
               let energySample = WorkoutEnergyEstimate.sample(
                   kilocalories: energyKilocalories,
                   start: startDate,
                   end: endDate
               ) {
                samples.append(energySample)
            }

            if samples.isEmpty {
                addCompletion(true, nil)
            } else {
                builder.add(samples, completion: addCompletion)
            }
        }

        // Stamp the tracker's moving time (and a ghost win) on the workout
        // itself — the sync reads HKWorkouts back, so this is how the display
        // pace divisor and the race result travel. Best-effort: a metadata
        // failure still saves the workout.
        var metadata: [String: Any] = [:]
        // Say OUTDOOR/INDOOR explicitly, the way Apple's own Workout app
        // does. The builder's `locationType` is not written into the workout's
        // metadata for us, and Apple Fitness decides whether a workout gets a
        // map from what the WORKOUT says about itself — an outdoor walk with a
        // perfectly good route attached and no `HKMetadataKeyIndoorWorkout`
        // key is exactly the shape that draws the route in our feed (we read
        // the route directly) and no map in Fitness.
        metadata[HKMetadataKeyIndoorWorkout] = (self.selectedLocationType == .indoor)
        if locationManager.usedTreadmill {
            metadata[WorkoutLocationManager.distanceSourceMetadataKey] = "treadmill"
        } else if locationManager.distanceSource == "watch_motion" {
            // Indoors, the Watch's steps measured most of it (`IndoorMotionFusion`).
            metadata[WorkoutLocationManager.distanceSourceMetadataKey] = "watch_motion"
        }
        let movingSeconds = locationManager.movingSeconds
        if movingSeconds > 0 {
            metadata[WorkoutLocationManager.movingSecondsMetadataKey] = movingSeconds
        }
        if let race = pendingRaceStamp {
            // Signed — a negative margin is a race that was lost, and it is
            // stored just as deliberately as a win.
            metadata[WorkoutLocationManager.ghostMarginMetadataKey] = race.marginSeconds
            metadata[WorkoutLocationManager.ghostTargetMetadataKey] = race.ghostSeconds
            // Only present when the ghost was a friend's — that's what lets
            // the server tell them they were caught (and only when it was a
            // win; the server re-checks the sign).
            if let friendId = race.friendUserId {
                metadata[WorkoutLocationManager.ghostFriendMetadataKey] = friendId
            }
        }
        // Stealth Mode: the latch from START, OR'd with "on now" — turning it
        // OFF mid-walk keeps the walk hidden, turning it ON mid-walk hides it.
        // The sync reads this back off the HKWorkout and keeps the trace on
        // the phone; the route is still written to HealthKit below (the owner
        // keeps their own map in Apple Fitness).
        if stealthStamp {
            metadata[StealthModeStore.metadataKey] = true
        }
        // What PendingWorkoutSaver probes for before any re-save.
        metadata[PendingWorkoutSave.sessionMetadataKey] = pendingSessionId
        let addMetadataThenSave = {
            if metadata.isEmpty {
                beginSave()
            } else {
                builder.addMetadata(metadata) { _, _ in
                    beginSave()
                }
            }
        }

        // Manual pauses become HealthKit pause/resume events, which is what
        // makes `HKWorkout.duration` come back pause-excluded — and that
        // property is the whole reason no backend change is needed: the sync
        // uploads `workout.duration` as `totalDuration` and the server stores
        // it unchanged. It also puts an in-app walk in line with the Watch and
        // with every third-party workout arriving through HealthKit, all of
        // which already carry pause-excluded durations.
        //
        // Built from the persisted intervals rather than events accumulated in
        // memory, so a workout paused before its builder finished authorizing
        // — or one that survived a relaunch — still records its pauses.
        var pauseEvents: [HKWorkoutEvent] = []
        for interval in pauseIntervals {
            // Clamp into the workout's own window; a pause outside it would be
            // rejected and take the whole batch with it.
            let pauseStart = min(max(interval.start, startDate), endDate)
            // An open interval means the user ended while paused — close it at
            // the workout end so the stretch is excluded, not left ambiguous.
            let pauseEnd = min(max(interval.end ?? endDate, pauseStart), endDate)
            guard pauseEnd > pauseStart else { continue }
            pauseEvents.append(
                HKWorkoutEvent(
                    type: .pause,
                    dateInterval: DateInterval(start: pauseStart, duration: 0),
                    metadata: nil
                )
            )
            pauseEvents.append(
                HKWorkoutEvent(
                    type: .resume,
                    dateInterval: DateInterval(start: pauseEnd, duration: 0),
                    metadata: nil
                )
            )
        }

        if pauseEvents.isEmpty {
            addMetadataThenSave()
        } else {
            // Sequenced rather than fired alongside: these must land before
            // `endCollection`, and concurrent builder mutations aren't ordered.
            builder.addWorkoutEvents(pauseEvents) { added, error in
                if !added {
                    print("[WorkoutTracking] ⚠️ Pause events rejected: \(String(describing: error)) — duration will read as elapsed")
                }
                addMetadataThenSave()
            }
        }
    }

    /// The workout's active energy (`WorkoutEnergyEstimate.resolve`). The
    /// heart rate and the Watch's measured kcal come from `WatchWorkoutLink`
    /// (a Watch on the run); weight and sex from `CalorieInputs`; age and
    /// VO₂max from the Run Plans profile when there is one.
    private func resolvedWorkoutEnergy(miles: Double, activeSeconds: TimeInterval) -> WorkoutEnergyEstimate.Result? {
        let link = WatchWorkoutLink.shared.runEnergy
        let inputs = CalorieInputs.shared
        return WorkoutEnergyEstimate.resolve(WorkoutEnergyEstimate.Inputs(
            meters: miles * 1609.344,
            activeSeconds: activeSeconds,
            gait: WorkoutEnergyEstimate.gait(for: selectedActivityType ?? .walking),
            bodyMassKilograms: inputs.bodyMassKilograms,
            ageYears: inputs.ageYears,
            sex: inputs.sex,
            averageHeartRate: link.averageHeartRate ?? HeartRateSensorLink.shared.averageHeartRate,
            vo2max: inputs.vo2max,
            watchKilocalories: link.watchKilocalories,
            watchCoverageSeconds: link.watchCoverageSeconds))
    }

    /// Force-end a stuck workout without saving to HealthKit.
    private func forceEndWorkout() {
        endWorkoutTimeoutTask?.cancel()
        endWorkoutTimeoutTask = nil
        timer?.invalidate()
        timer = nil
        locationManager.stopTracking()
        endLiveActivity()
        InProgressWorkoutStore.clear()
        PlanRunCoachV2.shared.stop()
        HIITCoach.shared.stop()
        WatchWorkoutLink.shared.runEnded()
        HeartRateSensorLink.shared.runEnded()
        workoutSession = nil
        workoutBuilder = nil
        isStopping = false
        isTracking = false
        dismiss()
    }

    // MARK: - Workout Cleanup

    /// Final cleanup after a workout ends. Always clears persisted state to prevent zombie sessions.
    private func finishCleanup(workoutSaved: Bool) {
        // Guard against double-execution (timeout + normal callback both fire)
        guard isStopping else { return }

        // Cancel timeout (we got here normally)
        endWorkoutTimeoutTask?.cancel()
        endWorkoutTimeoutTask = nil

        // End Live Activity
        endLiveActivity()

        // ALWAYS clear persisted state. Leaving it active on failure was causing
        // permanent corruption that required reinstalling the app.
        InProgressWorkoutStore.clear()

        // Mark stopping as done BEFORE showing UI, so no timer/update callbacks can re-save state
        isStopping = false
        isTracking = false

        // Ghost race is opt-in PER SESSION: disarm so the next workout starts
        // clean (this view instance survives across sessions). The CHOSEN
        // target survives in @AppStorage — re-arming is one tap, and the
        // picker opens on what they raced last time.
        raceArmed = false
        raceGhost = nil
        raceGhostName = "your best mile"
        raceFinalDelta = nil
        pendingRaceStamp = nil
        GhostCoach.shared.stop()
        PlanRunCoachV2.shared.stop()
        HIITCoach.shared.stop()
        WatchWorkoutLink.shared.runEnded()
        HeartRateSensorLink.shared.runEnded()

        endFinishBackgroundTask()

        // Show result to user. A failed (or merely slow) save is staged in
        // PendingWorkoutSaveStore and re-saved on the next foreground, so it is
        // never a lost workout — tailor the messaging to the cause instead of
        // alarming. (This comment used to claim the mile counted "via
        // GPS/pedometer sync" regardless; nothing did that, and the walk was
        // simply gone.)
        if workoutSaved {
            withAnimation { showRecap = true }
        } else if healthManager.isWorkoutSharingDenied() {
            // Health write access is turned off — this fails on EVERY workout
            // until the user re-enables it, so give them a way to fix it.
            showHealthAccessAlert = true
        } else {
            // Transient save failure with Health access intact. Don't block —
            // show a quiet toast and slip back to the dashboard, and give the
            // staged walk its first retry once the in-flight save has had its
            // chance (a timeout here usually means it lands on its own).
            withAnimation { showSaveFallbackToast = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 65) {
                Task { await PendingWorkoutSaver.shared.retryIfNeeded() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                dismiss()
            }
        }
    }

    private func endFinishBackgroundTask() {
        guard finishBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(finishBackgroundTask)
        finishBackgroundTask = .invalid
    }

    // MARK: - Live Activity Management

    private func startLiveActivity() {
        // CRITICAL FIX: Check for existing Live Activities before creating a new one
        // This prevents creating multiple activities when app restarts

        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            print("Live Activities are not enabled")
            return
        }

        // First, check if we already have a reference to an active Live Activity
        if let existingActivity = workoutActivity {
            print("✅ Live Activity already exists in memory: \(existingActivity.id)")
            return
        }

        // Second, check for any running Live Activities (in case app was killed and restarted)
        let existingActivities = Activity<WorkoutActivityAttributes>.activities
        print("🔍 Found \(existingActivities.count) existing Live Activities")

        // Try to find an active Live Activity that matches our current workout
        if let matchingActivity = existingActivities.first(where: { activity in
            let timeDiff = abs(activity.attributes.startTime.timeIntervalSince(workoutStartDate ?? Date()))
            return timeDiff < 5.0 // Within 5 seconds of our workout start time
        }) {
            print("✅ Found matching Live Activity from previous session: \(matchingActivity.id)")
            workoutActivity = matchingActivity

            // Save the Live Activity ID to persistent storage
            if var state = InProgressWorkoutStore.load() {
                state.liveActivityID = matchingActivity.id
                InProgressWorkoutStore.save(state)
            }
            return
        }

        // Clean up any orphaned Live Activities that don't match our workout
        for orphanedActivity in existingActivities {
            let timeDiff = abs(orphanedActivity.attributes.startTime.timeIntervalSince(workoutStartDate ?? Date()))
            if timeDiff > 5.0 {
                print("🗑️ Ending orphaned Live Activity: \(orphanedActivity.id)")
                Task {
                    await orphanedActivity.end(nil, dismissalPolicy: .immediate)
                }
            }
        }

        // No matching activity found, create a new one
        print("📱 Creating new Live Activity...")

        let attributes = WorkoutActivityAttributes(
            startTime: workoutStartDate ?? Date(),
            goalDistance: goalDistance
        )

        // Pause-excluded, like every other clock in the app. This path also
        // runs on recovery, where the workout may come back PAUSED — an
        // activity created with a live anchor there would tick away on the
        // lock screen over a frozen workout.
        let realTimeElapsed = activeElapsedTime
        let paused = locationManager.isPaused

        let initialState = WorkoutActivityAttributes.ContentState(
            distance: currentDistance,
            totalDailyDistance: totalDailyDistance,
            elapsedTime: realTimeElapsed,
            goalDistance: goalDistance,
            activityType: selectedActivityType == .running ? "Running" : "Walking",
            timerStartDate: paused ? nil : Date().addingTimeInterval(-realTimeElapsed),
            streak: userManager.currentUser.streak,
            movingSeconds: locationManager.movingSeconds,
            isAutoPaused: locationManager.isAutoPaused,
            ghostDeltaSeconds: raceDeltaSeconds,
            hypeCount: livePresence.sessionHypes.isEmpty ? nil : livePresence.sessionHypes.count,
            latestHypeName: livePresence.sessionHypes.last?.senderName,
            isPaused: paused
        )

        // If the goal was already met before this workout (post-goal extra
        // miles), don't fire the "mile complete" island alert mid-session.
        if goalDistance > 0 && totalDailyDistance >= goalDistance {
            hasSentGoalAlert = true
            InProgressWorkoutStore.markCelebrated(goalAlert: true)
        }

        do {
            let activity = try Activity.request(
                attributes: attributes,
                // staleDate from the FIRST content: if iOS kills the app
                // before the first 30s update ever lands, the activity still
                // flips to its "tracking interrupted" rendering.
                content: .init(state: initialState, staleDate: Date().addingTimeInterval(180)),
                pushType: nil
            )
            workoutActivity = activity
            print("✅ Live Activity created: \(activity.id)")

            // CRITICAL: Save the Live Activity ID to persistent storage
            if var state = InProgressWorkoutStore.load() {
                state.liveActivityID = activity.id
                InProgressWorkoutStore.save(state)
                print("✅ Live Activity ID saved to persistent storage")
            }
        } catch {
            print("❌ Failed to start Live Activity: \(error)")
        }
    }

    /// Called once per second by the workout timer.
    /// Updates the Live Activity and persists current state for recovery.
    private func updateLiveActivity() {
        // CRITICAL: Never persist state while stopping — finishCleanup may have already cleared it.
        guard !isStopping else { return }

        // Ghost race: settle the verdict as soon as the mile completes, so
        // this update (and the on-screen chip) carry the frozen result.
        updateRaceFreezeIfNeeded()

        // The displayed figure — saved verbatim at Finish — so the lock
        // screen / Dynamic Island never outruns what will persist.
        let freshDistance = locationManager.liveDistance
        let freshTotalDaily = startingDistance + freshDistance
        let realTimeElapsed = activeElapsedTime
        let paused = locationManager.isPaused

        // Update Live Activity (if we have one). Only CREATE one for a
        // workout that is actually running — this is reached from the hype
        // handler and the disappear hook too, and an activity raised for a
        // workout that isn't recording goes stale into TRACKING INTERRUPTED.
        if workoutActivity == nil, isTracking, InProgressWorkoutStore.load() != nil {
            startLiveActivity()
        }
        if let activity = workoutActivity {
            // Goal crossed during THIS workout → one celebratory alert update
            // that briefly expands the Dynamic Island / lights up the watch.
            // freshTotalDaily rides the monotonic saved-verbatim estimator,
            // so this "streak safe" promise can never be walked back. At the
            // FULL goal, matching the on-screen celebration — the 0.95
            // tolerance is the server's never-break-a-streak safety net, not
            // the finish line.
            let goalJustCompleted = goalDistance > 0
                && freshTotalDaily >= goalDistance
                && !hasSentGoalAlert

            // Throttle: push on goal-cross, when distance moved ≥ 0.01 mi, or
            // every 30s (keeps pace fresh and renews the staleDate). The
            // elapsed clock needs no pushes at all — it ticks natively.
            // A HIIT block change is pushed at once: the card counts the
            // block down from its end date, so a late push is a wrong clock.
            let hiitCard = HIITCoach.shared.isActive
                ? HIITLockCard(HIITCoach.shared.live, paused: paused) : nil
            let hiitChanged = hiitCard.map { $0.differs(from: lastHIITCard) } ?? (lastHIITCard != nil)
            let shouldPush = goalJustCompleted
                || hiitChanged
                || abs(freshDistance - lastPushedDistance) >= 0.01
                || Date().timeIntervalSince(lastActivityPushDate) >= 30

            if shouldPush {
                if goalJustCompleted {
                    hasSentGoalAlert = true
                    // Stamp the WORKOUT, not just this presentation — the
                    // @State flag dies with the cover and re-entry would
                    // otherwise re-alert (sound + vibration) every time.
                    InProgressWorkoutStore.markCelebrated(goalAlert: true)
                }
                lastActivityPushDate = Date()
                lastPushedDistance = freshDistance
                lastHIITCard = hiitCard

                let updatedState = WorkoutActivityAttributes.ContentState(
                    distance: freshDistance,
                    totalDailyDistance: freshTotalDaily,
                    elapsedTime: realTimeElapsed,
                    goalDistance: goalDistance,
                    activityType: selectedActivityType == .running ? "Running" : "Walking",
                    // No anchor while paused: `Text(timerInterval:)` is
                    // rendered by the SYSTEM and keeps ticking with no updates
                    // from us, which is exactly wrong on a frozen workout.
                    // Dropping the anchor falls the view back to the static
                    // pushed value — the same mechanism the ended activity
                    // already uses to show a final time.
                    timerStartDate: paused ? nil : Date().addingTimeInterval(-realTimeElapsed),
                    streak: userManager.currentUser.streak,
                    movingSeconds: locationManager.movingSeconds,
                    isAutoPaused: locationManager.isAutoPaused,
                    ghostDeltaSeconds: raceDeltaSeconds,
                    hypeCount: livePresence.sessionHypes.isEmpty ? nil : livePresence.sessionHypes.count,
                    latestHypeName: livePresence.sessionHypes.last?.senderName,
                    isPaused: paused,
                    hiitLabel: hiitCard?.label,
                    hiitPhaseEndsAt: hiitCard?.endsAt,
                    hiitTint: hiitCard?.tint,
                    hiitDetail: hiitCard?.detail
                )
                // staleDate lets the system dim the activity if the app dies and
                // stops sending updates, instead of showing confident stale data.
                let content = ActivityContent(state: updatedState, staleDate: Date().addingTimeInterval(180))
                let planRunLive = PlanRunCoachV2.shared.isActive || HIITCoach.shared.isActive

                Task {
                    // A plan run gets no "Mile complete!" alert (sound,
                    // vibration, a lit-up Watch) mid-session either.
                    if goalJustCompleted, !planRunLive {
                        await activity.update(
                            content,
                            alertConfiguration: AlertConfiguration(
                                title: "Mile complete! 🔥",
                                body: "Your streak is safe for today.",
                                sound: .default
                            )
                        )
                    } else {
                        await activity.update(content)
                    }
                }
            }
        }

        // Persist state for recovery (only update EXISTING state, never create new).
        // Throttled: each save re-encodes every route point, and doing it once
        // a second on the main thread is what made a long walk's tracker stop
        // answering taps. Distance has its own 2s persist in the location
        // manager, pauses write through on each edge, and the clock is derived
        // from `startTime` — so 5s loses nothing a relaunch needs.
        let now = Date()
        guard now.timeIntervalSince(lastStatePersistDate) >= 5 else { return }
        lastStatePersistDate = now
        InProgressWorkoutStore.flushRoutePoints()
        if var existingState = InProgressWorkoutStore.load() {
            existingState.elapsedTime = realTimeElapsed
            existingState.currentDistance = freshDistance
            existingState.totalDailyDistance = freshTotalDaily
            existingState.lastSaveTime = Date()
            existingState.liveActivityID = workoutActivity?.id
            InProgressWorkoutStore.save(existingState)
        }
    }

    private func endLiveActivity() {
        // End all Live Activities for this workout.
        // NOTE: This does NOT clear InProgressWorkoutStore — the caller is responsible
        // for clearing state after confirming HealthKit save status.
        print("🔚 Ending Live Activity...")

        // Use FRESH data for the final state (identical to what Finish saves)
        let freshDistance = locationManager.liveDistance
        let freshTotalDaily = startingDistance + freshDistance
        // Frozen at Finish — see `finalActiveElapsed`. By the time this runs,
        // `stopTracking()` has already cleared the pause timeline.
        let realTimeElapsed = finalActiveElapsed ?? activeElapsedTime

        // Final state: no timerStartDate, so the ended activity shows the
        // frozen final time instead of a clock that keeps ticking.
        let finalState = WorkoutActivityAttributes.ContentState(
            distance: freshDistance,
            totalDailyDistance: freshTotalDaily,
            elapsedTime: realTimeElapsed,
            goalDistance: goalDistance,
            activityType: selectedActivityType == .running ? "Running" : "Walking",
            timerStartDate: nil,
            streak: userManager.currentUser.streak,
            movingSeconds: locationManager.movingSeconds,
            isAutoPaused: false,
            isPaused: false
        )

        // Capture the ID before clearing the reference so the orphan cleanup can exclude it
        let endedActivityID = workoutActivity?.id

        // End the Live Activity we have a reference to
        if let activity = workoutActivity {
            Task {
                await activity.end(
                    ActivityContent(state: finalState, staleDate: nil),
                    dismissalPolicy: .after(.now + 5) // Keep visible for 5 seconds
                )
                print("✅ Ended Live Activity: \(activity.id)")
            }
            workoutActivity = nil
        }

        // Also end any orphaned Live Activities (e.g. from previous crashed sessions)
        Task {
            let allActivities = Activity<WorkoutActivityAttributes>.activities
            for orphanedActivity in allActivities {
                // Skip anything already ended (including the one just ended
                // above) — re-ending it `.immediate` would cut its 5s linger.
                guard orphanedActivity.activityState == .active
                        || orphanedActivity.activityState == .stale else { continue }
                if orphanedActivity.id != endedActivityID {
                    print("🗑️ Cleaning up orphaned Live Activity: \(orphanedActivity.id)")
                    await orphanedActivity.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
    }
}
