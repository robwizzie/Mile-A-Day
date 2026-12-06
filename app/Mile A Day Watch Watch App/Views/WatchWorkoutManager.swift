import CoreLocation
import Combine
import CoreMotion
import Foundation
import HealthKit
import WatchConnectivity
import WatchKit

final class WatchWorkoutManager: NSObject, ObservableObject {
    // Published UI state
    @Published var distance: Double = 0.0 // miles
    @Published var elapsedTime: TimeInterval = 0
    @Published var currentHeartRate: Double = 0
    @Published var averageHeartRate: Double = 0
    @Published var calories: Double = 0
    @Published var isPaused: Bool = false
    @Published var sessionState: HKWorkoutSessionState = .notStarted

    /// Why the workout could not be STARTED (Health unavailable, Workouts
    /// sharing denied, the session wouldn't construct). Previously each of
    /// these only printed, so the countdown finished into a tracker that read
    /// 0.00 forever with nothing on screen to explain it.
    @Published var startupFailure: String?

    /// True from the moment Stop is tapped until HealthKit has answered, so the
    /// button can show that the tap landed. A stop that takes two seconds and a
    /// stop that is never going to finish looked identical before.
    @Published var isEnding: Bool = false

    /// The workout could not be written to HealthKit. The recap says so rather
    /// than implying the miles were banked.
    @Published var saveFailed: Bool = false

    /// The session ended without the user asking (the paired iPhone ended it,
    /// watchOS reclaimed it, or it failed). The tracker follows it to the recap
    /// instead of sitting on a screen whose numbers have stopped moving.
    @Published var endedWithoutRequest: Bool = false

    /// Run Plans v2 (Mile A Day+): where the run is in today's plan. nil = not
    /// a plan run. Walked on this manager's 1 Hz tick (not a view's), so the
    /// change haptics still land with the wrist down. The Watch is the HR
    /// source: `currentHeartRate` feeds the coach's HR cues.
    @Published var planStatus: PlanRunStatus?
    /// Smoothed pace (20 s), seconds per mile (plan runs only).
    @Published var planPace: Double?
    /// The coach's moved target after a heart-rate call (s/mi), nil = the plan's.
    @Published var planAdjustedPace: Double?
    /// 15 s average heart rate (plan runs only).
    @Published var planHeartRate: Double?
    /// The coach's last cue, shown for a few seconds (`planCueAt`).
    @Published var planCue: String?
    @Published var planCueAt: Date = .distantPast
    /// The lead ("in 10 seconds") was given; the change hasn't happened yet.
    @Published var planCountingDown: Bool = false
    /// Seconds left on the up-next countdown (the engine's, or the phone's).
    @Published var planCountdown: Double?
    /// When that countdown reaches 0 (wall clock), what the panel draws from.
    @Published var planCountdownEndsAt: Date?
    /// Wall-clock anchors for the plan page's timers (`PlanRunSteadyClock`):
    /// the run's start, this block's end (timed, or at the current pace) and
    /// its start. The page redraws from these, a steady second a second, not
    /// from the 2 s phone messages or the 1 Hz tick.
    @Published var planRunStartedAt: Date?
    @Published var planBlockEndsAt: Date?
    @Published var planBlockStartedAt: Date?
    private var planRunClock = PlanRunSteadyClock()
    private var planBlockEndClock = PlanRunSteadyClock()
    private var planBlockStartClock = PlanRunSteadyClock()

    /// `now` = when `clock` was read (a phone message: when the phone sent it).
    private func updatePlanClocks(_ status: PlanRunStatus?, clock: Double, pace: Double?, now: Date) {
        guard let status else { return }
        planRunClock.update(key: 0, to: now.addingTimeInterval(-clock), exact: true, now: now)
        planBlockStartClock.update(key: status.index, to: now.addingTimeInterval(-status.segmentSeconds), exact: true, now: now)
        var end: Date?
        var exact = true
        if !status.finished {
            if let seconds = status.remainingSeconds {
                end = now.addingTimeInterval(seconds)
            } else if let miles = status.remainingMiles, let p = pace ?? status.segment.quotedPace, p > 0 {
                end = now.addingTimeInterval(max(0, miles) * p)
                exact = false
            }
        }
        planBlockEndClock.update(key: status.index, to: end, exact: exact, now: now)
        if planRunStartedAt != planRunClock.date { planRunStartedAt = planRunClock.date }
        if planBlockStartedAt != planBlockStartClock.date { planBlockStartedAt = planBlockStartClock.date }
        if planBlockEndsAt != planBlockEndClock.date { planBlockEndsAt = planBlockEndClock.date }
    }
    /// A walk break the coach called: run again under this bpm.
    @Published var planWalkResumeUnder: Int?
    /// The phone's run is on a paired treadmill: targets read as belt speed.
    @Published var planOnTreadmill = false
    /// The belt's speed (mph) the phone reads; nil off a treadmill.
    @Published var planBeltMph: Double?
    private var planEngine: PlanRunCoachEngine?

    /// A run the iPhone records (`startCompanion`, from
    /// `WatchAppDelegate.handle(_:)`): this session is the heart-rate source
    /// and the wrist's copy of the phone's plan screen. It mirrors to the
    /// phone, takes distance, clock and plan from it (`WorkoutMirrorMessage`)
    /// and DISCARDS its workout at the end: the phone saves the run.
    private(set) var isCompanion = false
    /// The companion run is over (either side ended it, or the phone went
    /// quiet): the phone-run screen closes.
    @Published var companionFinished = false
    private var lastPhoneMessageAt = Date()
    /// When the latest heart-rate reading was MEASURED (its sample's end
    /// date, from the builder's statistics), and the one last sent.
    private var latestHRDate: Date?
    private var lastHRSentDate: Date?
    /// Don't send `.ended` to the phone: it ended the run itself, or this
    /// session is standing down while the phone's run goes on.
    private var phoneEnded = false
    private var sessionEndCalled = false
    /// No word from the phone for this long: stop recording heart rate
    /// nobody is reading (the phone app died, or the run ended unseen).
    private let phoneSilenceLimit: TimeInterval = 15 * 60

    /// Indoor companion runs: the Watch's own step distance, sent to the
    /// phone (`WorkoutMirrorMessage.motion`), which blends it with its own
    /// pedometer (`IndoorMotionFusion`). Read with `queryPedometerData`,
    /// never written to Health: the builder's distance collection stays off,
    /// so the phone's workout is the only copy.
    private let motionPedometer = CMPedometer()
    private var motionStart: Date?
    private var lastMotionQueryAt = Date.distantPast
    private var lastEnergySentAt = Date.distantPast
    private let motionInterval: TimeInterval = 5

    /// The manager whose session is live on this Watch (one at a time).
    private(set) static weak var live: WatchWorkoutManager?

    // HealthKit. The store must outlive every operation started on it — a
    // released store answers nothing, silently.
    private let healthStore = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    /// Outdoor only. Without this, a walk recorded here had no route anywhere.
    private var routeBuilder: HKWorkoutRouteBuilder?
    private let locationManager = CLLocationManager()

    // Timing
    private var startDate: Date?
    private var timer: Timer?

    // Teardown bookkeeping. All of it is main-thread only.
    private var endCompletions: [(Bool) -> Void] = []
    private var didStartFinalize = false
    private var endWasUserRequested = false
    private var forceFinalizeWork: DispatchWorkItem?
    private var endDeadlineWork: DispatchWorkItem?

    /// Best effort before giving up on the session reaching `.ended`, and the
    /// hard deadline after which the UI moves on regardless.
    private let forceFinalizeAfter: TimeInterval = 8
    private let endDeadlineAfter: TimeInterval = 20

    // MARK: - Run plan

    /// Coach this run through `day`'s segments. Call before `startWorkout`.
    func armPlan(_ day: PlanRunDay) {
        guard !day.segments.isEmpty else { return }
        let engine = PlanRunCoachEngine(day: day, fewerCues: false)
        planEngine = engine
        planPace = nil
        planAdjustedPace = nil
        planHeartRate = nil
        planCue = nil
        planCountingDown = false
        planCountdown = nil
        planCountdownEndsAt = nil
        planRunStartedAt = nil
        planBlockEndsAt = nil
        planBlockStartedAt = nil
        planRunClock = PlanRunSteadyClock()
        planBlockEndClock = PlanRunSteadyClock()
        planBlockStartClock = PlanRunSteadyClock()
        planWalkResumeUnder = nil
        planOnTreadmill = false
        planBeltMph = nil
        planStatus = engine.tracker.status(miles: 0, clock: 0)
    }

    @available(watchOS 9.0, *)
    private static var runningMetricTypes: Set<HKQuantityType> {
        [HKQuantityType(.runningSpeed), HKQuantityType(.runningPower), HKQuantityType(.runningStrideLength),
         HKQuantityType(.runningGroundContactTime), HKQuantityType(.runningVerticalOscillation)]
    }

    /// A plan run the Watch recorded itself (no iPhone running it): close
    /// the coach and send its grade to the iPhone (`PlanRunWatchGrade`),
    /// which uploads it once this workout syncs. Companion runs never get
    /// here (the phone grades those).
    private func sendPlanGrade(for workout: HKWorkout) {
        guard !isCompanion, var engine = planEngine else { return }
        engine.close(clock: elapsedTime, miles: distance)
        planEngine = engine
        let rows = engine.recorder.rows
        let derived = PlanRunDerivedBuilder.compute(
            series: rows, segments: engine.tracker.segments, stats: engine.stats, zones: nil,
            cues: engine.cueLog, source: "watch_motion", indoor: nil, avgHRSettled: engine.averageHeartRateSettled)
        let grade = PlanRunWatchGrade(
            date: engine.day.date, workoutUUID: workout.uuid.uuidString, actualMiles: distance,
            segments: engine.stats, repPaces: engine.repPaces, avgHR: engine.averageHeartRate,
            series: rows.isEmpty ? nil : PlanRunSeries(rows: rows), derived: derived,
            prescriptionVersion: engine.day.version, endedAt: Date())
        guard let data = try? JSONEncoder().encode(grade), WCSession.isSupported() else { return }
        WCSession.default.transferUserInfo([PlanRunWatchGrade.userInfoKey: data])
    }

    /// Main-thread only; from the timer tick. Clock = the builder's elapsed
    /// time (manual pauses excluded), never a moving clock.
    private func tickPlan() {
        guard var engine = planEngine else { return }
        // A reading older than 20 s is no reading: a sensor that stopped
        // (loose band, cold skin) must not keep steering the coach.
        let age = latestHRDate.map { Date().timeIntervalSince($0) }
        let fresh = currentHeartRate > 0 && (age ?? .infinity) < 20
        let bpm = fresh ? currentHeartRate : nil
        let extras = PlanRunTickExtras(hrAgeSeconds: age, speedSource: "watch")
        let events = engine.tick(clock: elapsedTime, miles: distance, beltPace: nil, heartRate: bpm, extras: extras)
        planEngine = engine
        if planStatus != engine.status { planStatus = engine.status }
        if planPace != engine.pace { planPace = engine.pace }
        if planAdjustedPace != engine.adjustedPace { planAdjustedPace = engine.adjustedPace }
        if planCountdown != engine.countdownLeft { planCountdown = engine.countdownLeft }
        let endsAt = engine.countdownEndClock.map { Date().addingTimeInterval($0 - elapsedTime) }
        if !PlanRunCountdownClock.same(planCountdownEndsAt, endsAt) { planCountdownEndsAt = endsAt }
        updatePlanClocks(engine.status, clock: elapsedTime, pace: engine.pace, now: Date())
        if planWalkResumeUnder != engine.walkResumeUnder { planWalkResumeUnder = engine.walkResumeUnder }
        if planHeartRate != engine.heartRate { planHeartRate = engine.heartRate }
        guard let status = engine.status else { return }
        for event in events { cue(event, status: status) }
    }

    /// A tap at every change (and a lighter one for corrections), plus a few
    /// words on the plan page.
    private func cue(_ event: PlanRunEvent, status: PlanRunStatus) {
        let device = WKInterfaceDevice.current()
        let segment = status.segment
        switch event {
        case .began:
            planCountingDown = false
            show(Self.intro(segment, status: status))
        case .lead(let next):
            planCountingDown = true
            device.play(.click)
            show(next.isWork ? "Speed up in 10s" + (next.quotedPace.map { " · \(PlanRunFormat.clock($0))" } ?? "")
                             : "Ease off in 10s")
        case .go(let next):
            device.play(next.isWork ? .start : .stop)
            show(next.isWork ? "3, 2, 1, go" : "Ease off now")
        case .advanced(let countedDown):
            planCountingDown = false
            if !countedDown { device.play(segment.isWork ? .start : .directionDown) }
            show(Self.intro(segment, status: status))
        case .finished:
            planCountingDown = false
            device.play(.success)
            show("Plan done. Nice work")
        case .pace(let call):
            switch call {
            case .onTarget: show("Right on pace")
            case .fast:
                device.play(.directionDown)
                show("Ease off a touch")
            case .slow:
                device.play(.directionUp)
                show("Pick it up a little")
            }
        case .heartRate(let call):
            switch call {
            case .high(_, let ceiling):
                device.play(.directionDown)
                show("HR high · keep under \(ceiling)")
            case .rising(_, let ceiling):
                device.play(.directionDown)
                show("HR rising · ease off, under \(ceiling)")
            case .low:
                device.play(.directionUp)
                show("Push a bit harder")
            case .walk(_, let resume):
                device.play(.stop)
                show("Walk · run again under \(resume)")
            case .runAgain:
                device.play(.start)
                show("Run again, easy")
            case .unwind:
                device.play(.directionUp)
                show("HR settled · pick it up a touch")
            case .climbStart(let floor):
                device.play(.directionUp)
                show("Start quicker · bring HR up to \(floor)")
            case .climbStep(_, _, let last):
                device.play(.directionDown)
                show(last ? "In zone · hold this pace" : "In zone · ease down a step")
            }
        case .feel(let text):
            show(text.isEmpty ? "Easy: you could still talk" : text)
        }
    }

    private func show(_ text: String) {
        planCue = text
        planCueAt = Date()
    }

    static func intro(_ segment: PlanRunSegment, status: PlanRunStatus) -> String {
        switch segment.kind {
        case "work":
            let head = status.isLastWork && status.workCount > 1 ? "Last one" : "Go"
            return segment.quotedPace.map { "\(head) · \(PlanRunFormat.clock($0)) pace" } ?? "\(head), strong"
        case "recover": return "Jog it out"
        case "warmup": return "Warm up easy"
        case "cooldown": return "Cool down easy"
        case "walk": return "Walk"
        default:
            return segment.quotedPace.map { "Hold \(PlanRunFormat.clock($0))" } ?? "Easy, any pace"
        }
    }

    // MARK: - Lifecycle

    /// The iPhone started a run and asked for this Watch
    /// (`HKHealthStore.startWatchApp(with:)` → `WKApplicationDelegate.handle`).
    func startCompanion(configuration: HKWorkoutConfiguration) {
        isCompanion = true
        lastPhoneMessageAt = Date()
        startWorkout(activityType: configuration.activityType, locationType: configuration.locationType)
    }

    func startWorkout(activityType: HKWorkoutActivityType, locationType: HKWorkoutSessionLocationType) {
        guard HKHealthStore.isHealthDataAvailable() else {
            DispatchQueue.main.async {
                self.startupFailure = "Health isn't available on this watch."
            }
            return
        }

        var typesToShare: Set<HKSampleType> = [
            HKObjectType.workoutType(),
            HKSeriesType.workoutRoute(),
            HKObjectType.quantityType(forIdentifier: .distanceWalkingRunning)!,
            HKObjectType.quantityType(forIdentifier: .activeEnergyBurned)!,
            HKObjectType.quantityType(forIdentifier: .heartRate)!
        ]

        var typesToRead: Set<HKObjectType> = [
            HKObjectType.workoutType(),
            HKObjectType.quantityType(forIdentifier: .distanceWalkingRunning)!,
            HKObjectType.quantityType(forIdentifier: .activeEnergyBurned)!,
            HKObjectType.quantityType(forIdentifier: .heartRate)!
        ]
        // Running form (speed, power, stride, ground contact, bounce) for
        // plan runs: the builder records them on runs the Watch saves, and
        // the plan reads them back as efficiency (watchOS 9+).
        if #available(watchOS 9.0, *) {
            let running = Self.runningMetricTypes
            typesToShare.formUnion(running.map { $0 as HKSampleType })
            typesToRead.formUnion(running.map { $0 as HKObjectType })
        }

        healthStore.requestAuthorization(toShare: typesToShare, read: typesToRead) { [weak self] _, error in
            guard let self else { return }
            DispatchQueue.main.async {
                // `success` only means the sheet was ANSWERED — it is true for a
                // flat refusal — so it says nothing about whether we may write.
                // Write status is the one thing Apple reports exactly, and a
                // denied Workouts switch is the difference between a workout
                // that saves and one that evaporates at Stop.
                if self.healthStore.authorizationStatus(for: HKObjectType.workoutType()) == .sharingDenied {
                    self.startupFailure = "Mile A Day can't save workouts. Turn on Workouts in Watch Settings ▸ Health ▸ Data Access."
                    return
                }
                if let error, self.healthStore.authorizationStatus(for: HKObjectType.workoutType()) == .notDetermined {
                    print("[Watch] HealthKit authorization failed: \(error.localizedDescription)")
                    self.startupFailure = "Mile A Day needs permission to record workouts."
                    return
                }
                self.setupWorkoutSession(activityType: activityType, locationType: locationType)
            }
        }
    }

    private func setupWorkoutSession(activityType: HKWorkoutActivityType, locationType: HKWorkoutSessionLocationType) {
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = activityType
        configuration.locationType = locationType

        do {
            let session = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
            let builder = session.associatedWorkoutBuilder()
            self.session = session
            self.builder = builder

            session.delegate = self
            builder.delegate = self

            let source = HKLiveWorkoutDataSource(
                healthStore: healthStore,
                workoutConfiguration: configuration
            )
            if isCompanion {
                // The iPhone measures distance (GPS or treadmill) and saves
                // the workout. This session collects heart rate, and active
                // energy so the phone can write the Watch's MEASURED
                // calories as the workout's (`WorkoutMirrorMessage.energy`);
                // Health's totals de-duplicate the Watch's own samples
                // against the phone's by source priority.
                let phoneOwned: [HKQuantityTypeIdentifier] = [.distanceWalkingRunning]
                for identifier in phoneOwned {
                    if let type = HKQuantityType.quantityType(forIdentifier: identifier) {
                        source.disableCollection(for: type)
                    }
                }
            }
            builder.dataSource = source
            Self.live = self

            guard isCompanion else {
                beginActivity(session: session, builder: builder, locationType: locationType)
                return
            }
            // Mirror first, then start (Apple's order): the phone gets the
            // session in its `workoutSessionMirroringStartHandler`.
            session.startMirroringToCompanionDevice { [weak self] success, error in
                let reason = error?.localizedDescription
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard success else {
                        print("[Watch] startMirroringToCompanionDevice failed: \(reason ?? "unknown")")
                        self.startupFailure = "Couldn't connect to your iPhone's run."
                        self.standDownCompanion()
                        return
                    }
                    self.beginActivity(session: session, builder: builder, locationType: locationType)
                }
            }
        } catch {
            print("[Watch] Failed to create workout session: \(error.localizedDescription)")
            startupFailure = "Couldn't start this workout."
        }
    }

    private func beginActivity(session: HKWorkoutSession, builder: HKLiveWorkoutBuilder,
                               locationType: HKWorkoutSessionLocationType) {
        let start = Date()
        startDate = start
        session.startActivity(with: start)
        builder.beginCollection(withStart: start) { [weak self] success, error in
            guard success == false || error != nil else { return }
            print("[Watch] beginCollection failed: \(error?.localizedDescription ?? "unknown")")
            DispatchQueue.main.async {
                // Nothing is being collected, so the distance would never
                // move and Stop would have nothing to end. Say so now
                // rather than at the end of a walk that recorded nothing.
                self?.startupFailure = "Couldn't start recording this workout."
            }
        }

        startTimer()
        // A companion run's route is the phone's.
        if locationType == .outdoor, !isCompanion { startRoute() }
        // Indoors with the phone recording: the wrist's steps help measure.
        // Needs the Watch app's Motion usage string (reading motion without
        // one is a crash) and a permission that isn't refused.
        if locationType == .indoor, isCompanion, CMPedometer.isDistanceAvailable(),
           Bundle.main.object(forInfoDictionaryKey: "NSMotionUsageDescription") != nil,
           CMPedometer.authorizationStatus() != .denied, CMPedometer.authorizationStatus() != .restricted {
            motionStart = start
        }
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            DispatchQueue.main.async {
                // A companion run's clock, distance and plan are the phone's.
                if self.isCompanion {
                    self.companionTick()
                    return
                }
                // The builder's own clock already excludes paused time, and it
                // is the clock of the workout HealthKit will actually save — so
                // the screen can't drift away from the saved duration the way
                // the hand-rolled pause arithmetic this replaced could.
                if let builder = self.builder {
                    self.elapsedTime = builder.elapsedTime
                } else if let start = self.startDate {
                    self.elapsedTime = Date().timeIntervalSince(start)
                }
                self.tickPlan()
            }
        }
    }

    // MARK: - Companion (a run the iPhone records)

    /// Main-thread only; the 1 Hz tick. Each NEW heart-rate reading goes to
    /// the phone once, stamped with when it was measured. Never re-sent or
    /// re-stamped: a sensor that stops reading must go stale on the phone
    /// (20 s), whose HR tile then waits and whose HR cues stop. Also stops
    /// the session when the phone has gone quiet for good.
    private func companionTick() {
        guard !isEnding else { return }
        if Date().timeIntervalSince(lastPhoneMessageAt) > phoneSilenceLimit {
            print("[Watch] No word from the iPhone; ending the companion session")
            standDownCompanion()
            return
        }
        sendMotionIfDue()
        sendEnergyIfDue()
        let bpm = currentHeartRate
        guard bpm > 0, let measured = latestHRDate, measured != lastHRSentDate else { return }
        lastHRSentDate = measured
        sendToPhone(.heartRate(bpm: bpm, at: measured))
    }

    /// Every 5 s on a companion run: the session's active energy so far.
    private func sendEnergyIfDue() {
        guard let builder, session?.state == .running || session?.state == .paused else { return }
        let now = Date()
        guard now.timeIntervalSince(lastEnergySentAt) >= 5 else { return }
        guard let type = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned),
              let kcal = builder.statistics(for: type)?.sumQuantity()?.doubleValue(for: .kilocalorie()),
              kcal.isFinite, kcal >= 0 else { return }
        lastEnergySentAt = now
        sendToPhone(.energy(kcal: kcal, at: now))
    }

    /// Every 5 s on an indoor companion run: the Watch's step distance since
    /// the run began, as of now. Sent even when it hasn't moved (an arm
    /// resting on a desk): "no motion here" is what lets the phone credit its
    /// own pedometer instead. Paused or not, the phone does the pause maths.
    private func sendMotionIfDue() {
        guard let start = motionStart, session?.state == .running || session?.state == .paused else { return }
        let now = Date()
        guard now.timeIntervalSince(lastMotionQueryAt) >= motionInterval, now > start else { return }
        lastMotionQueryAt = now
        motionPedometer.queryPedometerData(from: start, to: now) { [weak self] data, error in
            guard error == nil, let metres = data?.distance?.doubleValue else { return }
            let miles = metres / 1609.344
            DispatchQueue.main.async {
                guard let self, !self.isEnding else { return }
                self.sendToPhone(.motion(miles: miles, at: now))
            }
        }
    }

    /// The relaunched iPhone app asked again: mirror the running session to it.
    func remirrorCompanion() {
        guard isCompanion, !isEnding, let session, session.state == .running || session.state == .paused else { return }
        lastPhoneMessageAt = Date()
        session.startMirroringToCompanionDevice { _, error in
            if let error { print("[Watch] re-mirror: \(error.localizedDescription)") }
        }
    }

    /// End this companion session WITHOUT ending the phone's run (it goes on
    /// without heart rate).
    func standDownCompanion() {
        guard isCompanion else { return }
        phoneEnded = true
        endWorkout { _ in }
    }

    private func sendToPhone(_ message: WorkoutMirrorMessage) {
        guard isCompanion, let session, let data = message.encoded else { return }
        session.sendToRemoteWorkoutSession(data: data) { _, error in
            if let error { print("[Watch] send to iPhone failed: \(error.localizedDescription)") }
        }
    }

    /// Main-thread only.
    private func applyFromPhone(_ message: WorkoutMirrorMessage) {
        guard isCompanion else { return }
        lastPhoneMessageAt = Date()
        switch message {
        case .run(let run):
            guard !isEnding else { return }
            distance = run.miles
            elapsedTime = run.elapsed
            if planStatus != run.status { planStatus = run.status }
            if planPace != run.pace { planPace = run.pace }
            if planAdjustedPace != run.adjustedPace { planAdjustedPace = run.adjustedPace }
            if planCountdown != run.countdown { planCountdown = run.countdown }
            // The phone's number at the moment it was sent, so the delivery's
            // lag doesn't shift it.
            let endsAt = run.countdown.map { run.at.addingTimeInterval($0) }
            if !PlanRunCountdownClock.same(planCountdownEndsAt, endsAt) { planCountdownEndsAt = endsAt }
            updatePlanClocks(run.status, clock: run.elapsed, pace: run.pace, now: run.at)
            if planWalkResumeUnder != run.walkResumeUnder { planWalkResumeUnder = run.walkResumeUnder }
            let onTreadmill = run.onTreadmill ?? false
            if planOnTreadmill != onTreadmill { planOnTreadmill = onTreadmill }
            if planBeltMph != run.beltMph { planBeltMph = run.beltMph }
            // Taps for what's happening now; a batch delivered late (this app
            // was suspended) only updates the screen.
            if let status = run.status, Date().timeIntervalSince(run.at) < 10 {
                for event in run.events { cue(event, status: status) }
            }
        case .ended:
            phoneEnded = true
            if !isEnding { endWorkout { _ in } }
        case .heartRate, .motion, .energy:
            break
        }
    }

    /// `end()` once. A companion end tells the phone first (unless the phone
    /// ended it), giving the message a moment before the session goes.
    private func endSession(_ session: HKWorkoutSession) {
        guard !sessionEndCalled else { return }
        guard isCompanion, !phoneEnded else {
            sessionEndCalled = true
            session.end()
            return
        }
        guard let data = WorkoutMirrorMessage.ended.encoded else {
            sessionEndCalled = true
            session.end()
            return
        }
        session.sendToRemoteWorkoutSession(data: data) { [weak self] _, _ in
            DispatchQueue.main.async { self?.endSessionNow(session) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.endSessionNow(session)
        }
    }

    private func endSessionNow(_ session: HKWorkoutSession) {
        guard !sessionEndCalled else { return }
        sessionEndCalled = true
        if session.state != .ended { session.end() }
    }

    /// Best effort: a walk with no location permission still saves, without a map.
    private func startRoute() {
        routeBuilder = HKWorkoutRouteBuilder(healthStore: healthStore, device: nil)
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.activityType = .fitness
        locationManager.requestWhenInUseAuthorization()
        locationManager.startUpdatingLocation()
    }

    func pauseWorkout() {
        guard !isPaused, session != nil else { return }
        isPaused = true // optimistic; the delegate confirms from the session
        session?.pause()
    }

    func resumeWorkout() {
        guard isPaused, session != nil else { return }
        isPaused = false
        session?.resume()
    }

    // MARK: - Ending

    /// Stop the workout and save it. `completion` runs exactly once, on the main
    /// thread, and is GUARANTEED to run — see `armEndDeadline`.
    func endWorkout(completion: @escaping (Bool) -> Void) {
        endCompletions.append(completion)

        // A second Stop tap joins the teardown already in flight. Starting a
        // second one would call `endCollection` on a builder that is already
        // ending, which fails — and that failure was what the user saw.
        guard !isEnding else { return }
        isEnding = true
        endWasUserRequested = true

        timer?.invalidate()
        timer = nil

        guard let session else {
            // The session never came up (denied permission, or it threw). There
            // is nothing to save and nothing to wait for.
            finishEnding(false)
            return
        }

        armEndDeadline()

        if session.state == .ended {
            finalizeBuilder(endingAt: Date())
        } else {
            // `end()` is ASYNCHRONOUS: it walks the session to .stopped and then
            // .ended, and the builder refuses to end its collection before it
            // gets there. Calling `endCollection` right here — which is what
            // this used to do — raced that walk, and the failure was not an
            // error handed back: HealthKit simply never invoked the completion.
            // The timer above was already dead by then, so Stop read as a
            // button that did nothing. Finalizing is now driven by the .ended
            // state transition below, with the deadline as the backstop.
            endSession(session)
        }
    }

    /// Nothing here may leave the user on a frozen tracking screen. The first
    /// stage tries the save anyway if the session never reached `.ended`; the
    /// second gives the UI an answer regardless.
    private func armEndDeadline() {
        forceFinalizeWork?.cancel()
        endDeadlineWork?.cancel()

        let force = DispatchWorkItem { [weak self] in
            guard let self, self.isEnding, !self.didStartFinalize else { return }
            print("[Watch] Session never reached .ended — finalizing anyway")
            self.finalizeBuilder(endingAt: Date())
        }
        forceFinalizeWork = force
        DispatchQueue.main.asyncAfter(deadline: .now() + forceFinalizeAfter, execute: force)

        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.isEnding else { return }
            print("[Watch] Timed out waiting for HealthKit to finish the workout")
            self.finishEnding(false)
        }
        endDeadlineWork = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + endDeadlineAfter, execute: deadline)
    }

    /// Main-thread only.
    private func finalizeBuilder(endingAt date: Date) {
        guard !didStartFinalize else { return }
        didStartFinalize = true
        forceFinalizeWork?.cancel()
        forceFinalizeWork = nil

        guard let builder else {
            finishEnding(false)
            return
        }

        if isCompanion {
            // The iPhone saves this run (its distance, its HKWorkoutBuilder).
            // Saving here too would put a second, Watch-sourced copy of the
            // same run in Health, and into the app's own sync.
            builder.discardWorkout()
            finishEnding(true)
            return
        }

        builder.endCollection(withEnd: date) { [weak self] success, error in
            guard let self else { return }
            guard success, error == nil else {
                print("[Watch] endCollection failed: \(error?.localizedDescription ?? "unknown")")
                DispatchQueue.main.async { self.finishEnding(false) }
                return
            }
            builder.finishWorkout { [weak self] workout, error in
                guard let self else { return }
                DispatchQueue.main.async {
                    if let error {
                        print("[Watch] finishWorkout failed: \(error.localizedDescription)")
                        self.finishEnding(false)
                        return
                    }
                    // Read HealthKit's own totals once more: the last delegate
                    // callback can land before the final samples are folded in,
                    // and the recap should show the numbers that were saved.
                    self.applyFinalStatistics(from: builder)
                    if let workout { self.sendPlanGrade(for: workout) }
                    self.finishEnding(true)

                    if let workout {
                        // Best effort, detached from the UI: the summary screen
                        // never waits on the network, and the iPhone's sync is
                        // the backstop. The route goes first so the upload
                        // that follows can carry it.
                        self.finishRoute(for: workout) {
                            Task { await WatchWorkoutUploader.upload(workout) }
                        }
                    }
                }
            }
        }
    }

    private func finishRoute(for workout: HKWorkout, then done: @escaping () -> Void) {
        locationManager.stopUpdatingLocation()
        guard let routeBuilder else {
            done()
            return
        }
        self.routeBuilder = nil
        routeBuilder.finishRoute(with: workout, metadata: nil) { _, error in
            if let error { print("[Watch] finishRoute failed: \(error.localizedDescription)") }
            done()
        }
    }

    /// Main-thread only. Resolves every waiting caller exactly once.
    private func finishEnding(_ success: Bool) {
        guard isEnding else { return }
        isEnding = false
        forceFinalizeWork?.cancel()
        forceFinalizeWork = nil
        endDeadlineWork?.cancel()
        endDeadlineWork = nil

        timer?.invalidate()
        timer = nil

        saveFailed = !success
        if !endWasUserRequested { endedWithoutRequest = true }
        if Self.live === self { Self.live = nil }
        if isCompanion { companionFinished = true }

        let waiting = endCompletions
        endCompletions = []
        for completion in waiting { completion(success) }
    }

    // MARK: - Statistics

    private func updateForStatistics(_ statistics: HKStatistics?) {
        guard let statistics else { return }
        DispatchQueue.main.async { self.applyStatistics(statistics) }
    }

    private func applyFinalStatistics(from builder: HKLiveWorkoutBuilder) {
        let identifiers: [HKQuantityTypeIdentifier] = [
            .distanceWalkingRunning, .activeEnergyBurned, .heartRate
        ]
        for identifier in identifiers {
            guard let type = HKQuantityType.quantityType(forIdentifier: identifier),
                  let statistics = builder.statistics(for: type) else { continue }
            // Applied synchronously: `finishEnding` runs right after this and
            // reveals the recap, which reads these values.
            applyStatistics(statistics)
        }
    }

    /// Main-thread only.
    private func applyStatistics(_ statistics: HKStatistics) {
        switch statistics.quantityType {
        case HKQuantityType.quantityType(forIdentifier: .distanceWalkingRunning):
            // A companion run's distance is the phone's (`applyFromPhone`).
            guard !isCompanion else { return }
            let meters = statistics.sumQuantity()?.doubleValue(for: HKUnit.meter()) ?? 0
            distance = meters * 0.000621371

        case HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned):
            calories = statistics.sumQuantity()?.doubleValue(for: HKUnit.kilocalorie()) ?? 0

        case HKQuantityType.quantityType(forIdentifier: .heartRate):
            let hrUnit = HKUnit.count().unitDivided(by: HKUnit.minute())
            if let latest = statistics.mostRecentQuantity()?.doubleValue(for: hrUnit) {
                currentHeartRate = latest
                latestHRDate = statistics.mostRecentQuantityDateInterval()?.end
            }
            // HealthKit's own average over the workout. The running mean this
            // replaced averaged one reading per delegate callback, so a minute
            // that produced three callbacks counted three times against a
            // minute that produced one.
            if let average = statistics.averageQuantity()?.doubleValue(for: hrUnit), average > 0 {
                averageHeartRate = average
            }

        default:
            break
        }
    }
}

// MARK: - HKWorkoutSessionDelegate
extension WatchWorkoutManager: HKWorkoutSessionDelegate {
    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {
        DispatchQueue.main.async {
            self.sessionState = toState
            // Follow the SESSION, not only our own button: watchOS can pause a
            // session on its own, and a pause nobody pressed used to leave the
            // screen insisting the workout was still running.
            if toState == .paused || toState == .running {
                self.isPaused = (toState == .paused)
            }

            guard toState == .ended else { return }
            // The only correct moment to end the builder's collection — and it
            // fires whether the user pressed Stop or the session ended on its
            // own, so a workout ended from the iPhone still gets saved.
            if !self.isEnding {
                self.isEnding = true
                self.armEndDeadline()
            }
            self.finalizeBuilder(endingAt: date)
        }
    }

    /// The iPhone's messages for a companion run (`WorkoutMirrorMessage`).
    func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        DispatchQueue.main.async {
            for item in data {
                if let message = WorkoutMirrorMessage.decode(item) { self.applyFromPhone(message) }
            }
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        print("[Watch] Workout session failed: \(error.localizedDescription)")
        DispatchQueue.main.async {
            // A failed session will never reach .ended, so nothing else would
            // ever resolve a Stop that is already waiting on it. Save what was
            // collected rather than dropping the walk.
            if !self.isEnding {
                self.isEnding = true
                self.armEndDeadline()
            }
            self.finalizeBuilder(endingAt: Date())
        }
    }
}

// MARK: - Route
extension WatchWorkoutManager: CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let usable = locations.filter { (0...50).contains($0.horizontalAccuracy) }
        guard !isPaused, !usable.isEmpty else { return }
        routeBuilder?.insertRouteData(usable) { _, error in
            if let error { print("[Watch] route insert failed: \(error.localizedDescription)") }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("[Watch] location failed: \(error.localizedDescription)")
    }
}

// MARK: - HKLiveWorkoutBuilderDelegate
extension WatchWorkoutManager: HKLiveWorkoutBuilderDelegate {
    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        for type in collectedTypes {
            guard let quantityType = type as? HKQuantityType else { continue }
            updateForStatistics(workoutBuilder.statistics(for: quantityType))
        }
    }

    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) { }
}
