import AudioToolbox
import Foundation
import Observation

/// Run Plans v2 (Mile A Day+) live coaching on the iPhone: walks today's
/// segments during a tracked run, counts the changes down, corrects pace,
/// and says how it should feel when there's no heart rate.
///
/// The decisions (when to speak) are `PlanRunCoachEngine`'s, shared with the
/// Watch in HealthKitManager.swift; this class owns the WORDS and the plumbing.
/// It owns NO voice: every line goes out through `GhostCoach.sayPlanLine`, so
/// the synthesizer, the music ducking, the on-a-call buzz, the mute switch
/// and the on-screen echo are the ones the tracker already has. It rides the
/// tracker's existing 1 Hz tick (`update`, beside `GhostCoach.update`) and
/// keeps no timer of its own.
///
/// Heart rate: the paired Watch's, live over a mirrored workout session
/// (`WatchWorkoutLink`, started for plan runs); the tracker passes it to
/// `update`. Without a Watch the run coaches on pace and feel.
/// `update` returns the tick's events so the link can mirror them.
///
/// Lifetimes: `arm` from the start wizard's Run plan option, `begin` in
/// `startWorkout` (exclusive with a ghost race), `resume` when a relaunched
/// tracker restores the workout, `end` at Stop, `workoutSaved` once
/// HealthKit hands back the workout, `stop` at cleanup. A singleton because
/// the tracker's `@State` dies whenever its cover is re-presented mid-run.
@Observable
final class PlanRunCoachV2 {
    static let shared = PlanRunCoachV2()

    // MARK: Settings

    /// Coach mode (spoken plan cues): the pre-run screen's toggle
    /// (`RunPlanCoachMode`, remembered). Default on.
    static var coachModeOn: Bool { RunPlanCoachMode.isOn }

    /// "Fewer cues": longer gaps, fewer corrections, no on-pace confirmations.
    static let fewerCuesKey = "planRunFewerCuesV2"
    static var fewerCues: Bool { UserDefaults.standard.bool(forKey: fewerCuesKey) }
    static func setFewerCues(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: fewerCuesKey)
        shared.engine?.fewerCues = on
    }

    // MARK: Live state (the card reads these)

    /// Where the run is in the plan. nil = not a plan run (the card hides).
    private(set) var status: PlanRunStatus?
    private(set) var day: PlanRunDay?
    /// Pace the coach judged (smoothed, or the belt's), seconds per mile.
    private(set) var pace: Double?
    /// 15 s average bpm from the Watch (`WatchWorkoutLink`); nil without one.
    /// What the coach DECIDES on (single optical readings are noisy).
    private(set) var heartRate: Double?
    /// The Watch's newest reading, what the card SHOWS, so the phone and
    /// the wrist show the same number (the average trailed it ~8 s).
    private(set) var latestHeartRate: Double?
    /// The plan's last line.
    private(set) var line: String?
    /// False when the line was only shown (voice muted or coach mode off).
    private(set) var lineWasSpoken = false
    /// The next segment, while its countdown runs (lead said, change not yet).
    private(set) var countingDownTo: PlanRunSegment?
    /// Seconds left on the up-next countdown (`PlanRunCoachEngine.countdownLeft`):
    /// the 10 s panel's number. nil = no countdown.
    private(set) var countdown: Double?
    /// When that countdown reaches 0, on the wall clock: screens draw the
    /// number from this (`PlanRunCountdownClock`), not from the 1 Hz tick,
    /// which drifts against whole seconds and skipped or held numbers.
    private(set) var countdownEndsAt: Date?
    /// Wall-clock anchors for every other plan timer (`PlanRunSteadyClock`):
    /// when the run's clock read 0, when this block's time runs out (a timed
    /// block, or a distance block at the current pace) and when this block
    /// began. Screens redraw from these; nil = not known.
    private(set) var runStartedAt: Date?
    private(set) var blockEndsAt: Date?
    private(set) var blockStartedAt: Date?
    @ObservationIgnored private var runClock = PlanRunSteadyClock()
    @ObservationIgnored private var blockEndClock = PlanRunSteadyClock()
    @ObservationIgnored private var blockStartClock = PlanRunSteadyClock()
    /// A paired treadmill is feeding this run (targets in belt speed).
    private(set) var onTreadmill = false
    /// The belt's speed, mph.
    private(set) var beltMph: Double?
    /// The target the coach moved this block to after a heart-rate call
    /// (s/mi; `PlanRunCoachEngine.adjustedPace`). The card shows it as the
    /// target; nil = the plan's.
    private(set) var adjustedPace: Double?
    /// The start-of-run climb is on (`PlanRunClimb`): the target is quicker
    /// than the block's own speed until the heart rate reaches the zone.
    private(set) var climbing = false
    /// A walk break the coach called: run again under this heart rate.
    private(set) var walkResumeUnder: Int?
    /// What the runner can change mid-run (the Details page's "Change this
    /// run"); nil = nothing (no server limits, plan done).
    private(set) var changes: PlanRunChangeOptions?

    // MARK: Post-run

    enum GradeState: Equatable {
        /// Waiting for HealthKit to save, then for the workout to sync.
        case waiting
        case graded(score: Int?)
        /// Upload gave up; the server grades on its own from the sync.
        case serverGrades
    }

    /// The plan run that just ended, until the next one starts.
    struct FinishedRun: Equatable {
        let date: String
        let title: String
        var workoutId: String?
        var state: GradeState
    }

    private(set) var finishedRun: FinishedRun?

    // MARK: Internals

    private struct Armed {
        let day: PlanRunDay
        let at: Date
    }

    private struct PendingGrade: Codable {
        let date: String
        /// The tracker session the stats were measured in (its save id).
        /// Only a workout saved from this session may adopt them.
        var sessionKey: String?
        var workoutId: String?
        let upload: Stats
        var attempts: Int
        let endedAt: Date

        struct Stats: Codable {
            let actualMiles: Double
            let segments: [PlanRunSegmentStats]
            let repPaces: [Double]
            let avgHR: Double?
            /// "treadmill" | "gps" | "watch_motion" | "phone_motion"
            /// (`WorkoutLocationManager.distanceSource`). Optional: uploads
            /// persisted by an older build have none.
            var distanceSource: String?
            /// The run's 15 s series and what it shows (contract §2).
            var series: PlanRunSeries?
            var derived: PlanRunDerived?
            var prescriptionVersion: Int?
            /// Mid-run changes and the run's final prescription (contract
            /// §6); nil when the runner changed nothing. Optional, last.
            var audibles: [PlanRunAudible]? = nil
            var segmentsOverride: [PlanRunSegment]? = nil
        }
    }

    @ObservationIgnored private var armed: Armed?
    @ObservationIgnored private var engine: PlanRunCoachEngine?
    /// `InProgressWorkoutState.workoutUUID` of the run being coached: the
    /// persisted coach only resumes into the same workout.
    @ObservationIgnored private var workoutKey: String?
    @ObservationIgnored private var lastPersistAt = Date.distantPast
    @ObservationIgnored private var pendingGrade: PendingGrade?
    @ObservationIgnored private var uploadObserver: NSObjectProtocol?
    @ObservationIgnored private var uploading = false

    /// An arm older than this (wizard abandoned) never starts a plan.
    private static let armLifetime: TimeInterval = 30 * 60
    private static let snapshotKey = "planRunCoachSnapshotV2"
    private static let pendingGradeKey = "planRunPendingGradeV2"

    private init() {
        pendingGrade = Self.loadPendingGrade()
        uploadObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("MAD_WorkoutsUploaded"), object: nil, queue: .main
        ) { [weak self] _ in
            self?.tryUploadGrade()
        }
        watchGradeObserver = NotificationCenter.default.addObserver(
            forName: .madWatchPlanRunGrade, object: nil, queue: .main
        ) { [weak self] note in
            guard let data = note.object as? Data else { return }
            self?.adoptWatchGrade(data)
        }
    }

    @ObservationIgnored private var watchGradeObserver: NSObjectProtocol?

    /// A Watch-only plan run's grade (`PlanRunWatchGrade`): queued like the
    /// phone's own, keyed by the Watch's HKWorkout UUID, uploaded once that
    /// workout syncs. Never replaces a phone run's pending grade.
    func adoptWatchGrade(_ data: Data) {
        guard let g = try? JSONDecoder().decode(PlanRunWatchGrade.self, from: data) else { return }
        guard pendingGrade == nil, Date().timeIntervalSince(g.endedAt) < 24 * 3600 else { return }
        let stats = PendingGrade.Stats(
            actualMiles: g.actualMiles, segments: g.segments, repPaces: g.repPaces, avgHR: g.avgHR,
            distanceSource: "watch_motion", series: g.series, derived: g.derived,
            prescriptionVersion: g.prescriptionVersion)
        pendingGrade = PendingGrade(date: g.date, sessionKey: nil, workoutId: g.workoutUUID, upload: stats,
                                    attempts: 0, endedAt: g.endedAt)
        savePendingGrade()
        for delay in [10.0, 45.0, 120.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.tryUploadGrade() }
        }
    }

    /// The runner's bpm per m/s from the last run that measured it
    /// (`derived.hr_per_mps`): sizes the live coach's target moves.
    private static let hrPerMpsKey = "planRunHrPerMpsV1"
    static var storedHrPerMps: Double? {
        get {
            let v = UserDefaults.standard.double(forKey: hrPerMpsKey)
            return v > 5 && v < 120 ? v : nil
        }
        set { UserDefaults.standard.set(newValue ?? 0, forKey: hrPerMpsKey) }
    }

    /// The first easy block's start (`PlanRunClimb`): the runner's own
    /// first-mile zone-2 speed over their settled one (`climbRatio`, from the
    /// profile), plus a correction learned after every run that climbed
    /// (`climbDeltaMph`, `PlanRunClimbOutcome.deltaChange`: mostly what they
    /// set the belt to themselves). V2 key: Dec 3's factor (V1) is dropped.
    private static let climbDeltaKey = "planRunClimbDeltaMphV2"
    static var climbDeltaMph: Double {
        get { min(max(UserDefaults.standard.double(forKey: climbDeltaKey), -1), 1) }
        set { UserDefaults.standard.set(min(max(newValue, -1), 1), forKey: climbDeltaKey) }
    }

    static var climbRatio: Double? {
        guard Thread.isMainThread else { return nil }
        let profile: RunPlanV2FitnessProfile? = MainActor.assumeIsolated { RunFitnessAnalyzer.shared.profile }
        guard let start = profile?.zone2_start_speed_mps, let hold = profile?.zone2_speed_mps, hold > 0.5 else { return nil }
        return min(max(start / hold, PlanRunCoachEngine.climbRatioRange.lowerBound), PlanRunCoachEngine.climbRatioRange.upperBound)
    }

    /// Zone 2's ceiling (the profile's zones), for warm-ups.
    static var zone2Ceiling: Double? {
        guard Thread.isMainThread, let zones = profileZones else { return nil }
        return zones[1].upperBound
    }

    /// Zone 2's floor (the profile's zones), for warm-ups, which carry only
    /// a ceiling.
    static var zone2Floor: Double? {
        guard Thread.isMainThread, let zones = profileZones else { return nil }
        return zones[1].lowerBound
    }

    /// The fitness profile's five HR zones, for time-in-zone.
    /// Main thread only (the tracker's finish): the analyzer is main-actor.
    static var profileZones: [ClosedRange<Double>]? {
        let raw: [RunPlanV2Zone] = MainActor.assumeIsolated { RunFitnessAnalyzer.shared.profile?.zones ?? [] }
        let zones = raw
            .compactMap { z -> (Int, ClosedRange<Double>)? in
                guard let n = z.zone, let lo = z.low, let hi = z.high, hi >= lo else { return nil }
                return (n, Double(lo)...Double(hi))
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
        return zones.count == 5 ? zones : nil
    }

    var isActive: Bool { status != nil }

    /// Today's armed plan (from the plan screen's "Start today's run", or the
    /// wizard), still fresh.
    var armedDay: PlanRunDay? {
        guard let armed, armed.day.isForToday, Date().timeIntervalSince(armed.at) < Self.armLifetime else { return nil }
        return armed.day
    }

    // MARK: Lifecycle

    /// The runner chose today's plan. False when the day has nothing to coach.
    @discardableResult
    func arm(day: RunPlanV2Day) -> Bool {
        guard var live = day.planRunDay, live.isForToday, !live.segments.isEmpty else { return false }
        if live.limits != nil, Thread.isMainThread {
            live.finishBlock = MainActor.assumeIsolated { Self.finishTemplate(for: day) }
        }
        armed = Armed(day: live, at: Date())
        if live.limits != nil { refreshThresholdPace() }
        return true
    }

    func disarm() {
        armed = nil
    }

    /// Called from `startWorkout`. Starts the plan when one was armed for
    /// today and no ghost race is (`allowed`). Always consumes the arm.
    func begin(allowed: Bool, workoutKey: String?) {
        let pending = armedDay
        armed = nil
        stop()
        guard allowed, let pending else { return }
        // On a treadmill the belt takes seconds to reach a stride's speed:
        // a 20 s stride becomes 30 s so ~20 s of it is actually at speed.
        var coached = pending
        if TreadmillLink.shared.isConnected {
            coached.segments = coached.segments.map { seg in
                var s = seg
                if s.isStride, (s.durationSeconds ?? 0) <= 25 { s.durationSeconds = 30 }
                return s
            }
        }
        var fresh = PlanRunCoachEngine(day: coached, fewerCues: Self.fewerCues)
        fresh.hrPerMps = Self.storedHrPerMps
        fresh.climbRatio = Self.climbRatio
        fresh.climbDeltaMph = Self.climbDeltaMph
        fresh.zone2Floor = Self.zone2Floor
        fresh.zone2Ceiling = Self.zone2Ceiling
        fresh.strideSeconds = TreadmillLink.shared.isConnected ? 30 : 20
        engine = fresh
        self.workoutKey = workoutKey
        day = coached
        finishedRun = nil
        status = engine?.tracker.status(miles: 0, clock: 0)
        GhostCoach.shared.setPlanMode(true, keepsSplits: pending.isEasyDay)
        persist(force: true)
    }

    /// A relaunched tracker restored `workoutKey`: pick the plan back up
    /// where it was (segment, its start, the stats so far). Silent.
    func resume(workoutKey: String) {
        guard engine == nil,
              let data = UserDefaults.standard.data(forKey: Self.snapshotKey),
              let saved = try? JSONDecoder().decode(StoredSnapshot.self, from: data),
              saved.workoutKey == workoutKey, saved.snapshot.day.isForToday else { return }
        var resumed = PlanRunCoachEngine(snapshot: saved.snapshot, fewerCues: Self.fewerCues)
        resumed.hrPerMps = Self.storedHrPerMps
        resumed.climbRatio = Self.climbRatio
        resumed.climbDeltaMph = Self.climbDeltaMph
        resumed.zone2Floor = Self.zone2Floor
        resumed.zone2Ceiling = Self.zone2Ceiling
        resumed.strideSeconds = TreadmillLink.shared.isConnected ? 30 : 20
        engine = resumed
        self.workoutKey = workoutKey
        // With any mid-run changes (the tracker carries the revised blocks).
        day = resumed.liveDay
        status = nil
        GhostCoach.shared.setPlanMode(true, keepsSplits: saved.snapshot.day.isEasyDay)
    }

    /// The run ended (Stop). Freezes the plan's stats for the grade upload;
    /// the card goes away with the tracker.
    /// `sessionKey`: the tracker's save session id (`PendingWorkoutSave.sessionId`),
    /// passed again to `workoutSaved` with the saved workout.
    func end(distance: Double, clock: TimeInterval, sessionKey: String, distanceSource: String? = nil) {
        guard var engine, let day else { return }
        engine.close(clock: clock, miles: distance)
        let derived = PlanRunDerivedBuilder.compute(
            series: engine.recorder.rows, segments: engine.tracker.segments, stats: engine.stats,
            zones: Self.profileZones, cues: engine.cueLog, source: distanceSource,
            indoor: WorkoutLocationManager.shared.isUsingPedometer, avgHRSettled: engine.averageHeartRateSettled)
        if let k = derived.hr_per_mps, k > 5, k < 120 { Self.storedHrPerMps = k }
        if let outcome = engine.climbOutcome { Self.climbDeltaMph += outcome.deltaChange }
        let stats = PendingGrade.Stats(
            actualMiles: distance,
            segments: engine.stats,
            repPaces: engine.repPaces,
            avgHR: engine.averageHeartRate,
            distanceSource: distanceSource,
            series: engine.recorder.rows.isEmpty ? nil : PlanRunSeries(rows: engine.recorder.rows),
            derived: derived,
            prescriptionVersion: day.version,
            audibles: engine.audibles.isEmpty ? nil : engine.audibles,
            segmentsOverride: engine.revisedSegments)
        pendingGrade = PendingGrade(date: day.date, sessionKey: sessionKey, workoutId: nil, upload: stats,
                                    attempts: 0, endedAt: Date())
        savePendingGrade()
        finishedRun = FinishedRun(date: day.date, title: day.title, workoutId: nil, state: .waiting)
        self.engine = nil
        clearLive()
        UserDefaults.standard.removeObject(forKey: Self.snapshotKey)
    }

    /// HealthKit saved the plan run (`recapWorkoutId`): queues the grade
    /// upload for once it syncs. (Plans no longer pick a shoe, Nov 30 2026:
    /// the runner picks it on the recap like any workout.)
    func workoutSaved(workoutId: String, sessionKey: String) {
        // Only the run that just ended, matched by its tracker session: a
        // plan run whose save never landed must not hand its stats to a
        // later, unrelated workout.
        guard var pending = pendingGrade, pending.workoutId == nil else { return }
        guard pending.sessionKey == sessionKey, Date().timeIntervalSince(pending.endedAt) < 10 * 60 else {
            // Another session's save, or too late: the plan run's own save
            // failed. The server grades it if it ever syncs.
            pendingGrade = nil
            savePendingGrade()
            if finishedRun?.workoutId == nil { finishedRun?.state = .serverGrades }
            return
        }
        pending.workoutId = workoutId
        pendingGrade = pending
        savePendingGrade()
        finishedRun?.workoutId = workoutId
        // The sync usually lands within seconds of the save; the upload
        // notification retries it, these cover a quiet observer.
        for delay in [8.0, 30.0, 90.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.tryUploadGrade() }
        }
    }

    /// Cleanup at the end of a workout (or a cancelled one). Leaves
    /// `finishedRun` and the pending grade alone.
    func stop() {
        engine = nil
        workoutKey = nil
        clearLive()
        GhostCoach.shared.setPlanMode(false, keepsSplits: true)
        UserDefaults.standard.removeObject(forKey: Self.snapshotKey)
    }

    /// The recap's post-run sheet was seen.
    func clearFinishedRun() {
        finishedRun = nil
    }

    private func clearLive() {
        status = nil
        day = nil
        pace = nil
        heartRate = nil
        latestHeartRate = nil
        line = nil
        lineWasSpoken = false
        countingDownTo = nil
        countdown = nil
        countdownEndsAt = nil
        cancelCountIn()
        runStartedAt = nil
        blockEndsAt = nil
        blockStartedAt = nil
        runClock = PlanRunSteadyClock()
        blockEndClock = PlanRunSteadyClock()
        blockStartClock = PlanRunSteadyClock()
        onTreadmill = false
        beltMph = nil
        adjustedPace = nil
        climbing = false
        walkResumeUnder = nil
        changes = nil
    }

    // MARK: Tick

    /// The tracker's 1 Hz tick. `distance` = `liveDistance` (belt distance
    /// included on a paired treadmill); `clock` = the tracker's `elapsedTime`
    /// (wall time minus MANUAL pauses — never the moving clock, which freezes
    /// while the runner stands, so a timed recovery spent standing would
    /// never end).
    @discardableResult
    func update(distance: Double, clock: TimeInterval, heartRate bpm: Double? = nil) -> [PlanRunEvent] {
        guard var walker = engine else { return [] }
        let link = TreadmillLink.shared
        let belt = link.isConnected ? link.speedKmh.map { $0 / 1.609344 } : nil
        let beltPace = belt.flatMap { $0 > 0.5 ? 3600 / $0 : nil }
        let location = WorkoutLocationManager.shared
        let extras = PlanRunTickExtras(
            hrAgeSeconds: WatchWorkoutLink.shared.heartRateAge,
            speedSource: link.isConnected ? "ftms" : (location.isUsingPedometer ? "pedometer" : "gps"),
            inclinePct: link.isConnected ? link.inclinePercent : nil,
            cadenceSpm: location.cadenceSpm)
        let events = walker.tick(clock: clock, miles: distance, beltPace: beltPace, heartRate: bpm, extras: extras)
        engine = walker
        guard let fresh = walker.status else { return events }

        if status != fresh { status = fresh }
        if pace != walker.pace { pace = walker.pace }
        if heartRate != walker.heartRate { heartRate = walker.heartRate }
        let shownBpm = bpm.map { $0.rounded() }
        if latestHeartRate != shownBpm { latestHeartRate = shownBpm }
        if adjustedPace != walker.adjustedPace { adjustedPace = walker.adjustedPace }
        if climbing != (walker.climb != nil) { climbing = walker.climb != nil }
        if countdown != walker.countdownLeft { countdown = walker.countdownLeft }
        let endsAt = walker.countdownEndClock.map { Date().addingTimeInterval($0 - clock) }
        if !PlanRunCountdownClock.same(countdownEndsAt, endsAt) { countdownEndsAt = endsAt }
        updateClocks(fresh, clock: clock, pace: walker.pace)
        if walkResumeUnder != walker.walkResumeUnder { walkResumeUnder = walker.walkResumeUnder }
        if onTreadmill != link.isConnected { onTreadmill = link.isConnected }
        let roundedBelt = belt.map { ($0 * 10).rounded() / 10 }
        if beltMph != roundedBelt { beltMph = roundedBelt }
        let options = walker.changeOptions()
        if changes != options { changes = options }

        for event in events { handle(event, status: fresh) }
        persist(force: !events.isEmpty)
        return events
    }

    /// The plan timers' wall-clock anchors (`runStartedAt`, `blockEndsAt`,
    /// `blockStartedAt`), each published only when it really moved.
    private func updateClocks(_ status: PlanRunStatus, clock: TimeInterval, pace: Double?) {
        let now = Date()
        runClock.update(key: 0, to: now.addingTimeInterval(-clock), exact: true, now: now)
        blockStartClock.update(key: status.index, to: now.addingTimeInterval(-status.segmentSeconds), exact: true, now: now)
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
        blockEndClock.update(key: status.index, to: end, exact: exact, now: now)
        if runStartedAt != runClock.date { runStartedAt = runClock.date }
        if blockStartedAt != blockStartClock.date { blockStartedAt = blockStartClock.date }
        if blockEndsAt != blockEndClock.date { blockEndsAt = blockEndClock.date }
    }

    private func handle(_ event: PlanRunEvent, status: PlanRunStatus) {
        let words = PlanRunLines(status: status, treadmill: onTreadmill, hasHeartRate: heartRate != nil,
                                 day: day, pace: pace, beltMph: beltMph, adjustedPace: adjustedPace)
        switch event {
        case .began:
            countingDownTo = nil
            say(words.intro(), force: true, change: true)
        case .lead(let next):
            countingDownTo = next
            say(words.lead(next), force: true, change: false)
        case .go(let next):
            countIn(next, words: words)
        case .advanced(let countedDown):
            countingDownTo = nil
            if countedDown {
                // The block ended before the count-in's last word (a distance
                // block's end is an estimate): say it now, with what follows.
                let late = countInFinal
                cancelCountIn()
                let follow = words.afterCountdown()
                if let late {
                    say([late, follow].compactMap { $0 }.joined(separator: " "), force: true, interrupt: true, change: true)
                } else if let follow {
                    say(follow, force: true, change: false)
                }
            } else {
                say(words.intro(), force: true, change: true)
            }
        case .finished:
            countingDownTo = nil
            say(words.finished(), force: true, change: true)
        case .pace(let call):
            say(words.pace(call), force: false, change: false)
        case .heartRate(let call):
            switch call {
            case .climbStart, .climbStep:
                // Timed steps the screen already shows: never dropped.
                say(words.heartRate(call), force: true, change: false)
            default:
                say(words.heartRate(call), force: false, change: false)
            }
        case .feel(let text):
            say(words.feel(text), force: false, change: false)
        }
    }

    // MARK: Count-in

    @ObservationIgnored private var countInItems: [DispatchWorkItem] = []
    /// The count-in's last word ("Go.") while it's still to be said.
    @ObservationIgnored private var countInFinal: String?

    /// "3", "2", "1", "Go." as four lines, each on its second of the
    /// countdown (`countdownEndsAt`), so the voice matches the screen: one
    /// "3, 2, 1, go." spoken at ~3.4 s used to start on the 4 and finish by
    /// the 2. Each is started 0.2 s early for the voice's own lead-in
    /// (`GhostCoach.say`'s `preUtteranceDelay`).
    private func countIn(_ next: PlanRunSegment, words: PlanRunLines) {
        cancelCountIn()
        line = words.go(next)
        let deadline = countdownEndsAt ?? Date().addingTimeInterval(min(countdown ?? 3, 3))
        let final = words.goWord(next)
        countInFinal = final
        let steps: [(String, Double)] = [("3", 3), ("2", 2), ("1", 1), (final, 0)]
        for (text, before) in steps {
            let isFinal = before == 0
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if isFinal { self.countInFinal = nil }
                self.say(text, force: true, interrupt: true, change: isFinal, show: false)
            }
            countInItems.append(item)
            let wait = max(0, deadline.timeIntervalSinceNow - before - 0.2)
            // A number whose second has already gone is skipped, never said late.
            if !isFinal, deadline.timeIntervalSinceNow - before < -0.3 { continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
        }
    }

    private func cancelCountIn() {
        countInItems.forEach { $0.cancel() }
        countInItems = []
        countInFinal = nil
    }

    /// `change`: a segment boundary (buzzes when the line wasn't spoken).
    /// `show`: false keeps the line on screen as it is (the count-in's
    /// numbers are spoken, the screen keeps "3, 2, 1, go.").
    private func say(_ text: String, force: Bool, interrupt: Bool = false, change: Bool, show: Bool = true) {
        if show { line = text }
        var spoken = false
        if Self.coachModeOn {
            spoken = GhostCoach.shared.sayPlanLine(text, force: force, interrupt: interrupt)
        }
        lineWasSpoken = spoken
        // Voice off: a buzz at each change, so a pocketed phone still marks it.
        if !spoken, change {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
    }

    // MARK: Mid-run changes (contract §6)

    /// The runner confirmed a change on the Details page. The engine checks
    /// it against today's limits again (the live-run version of tapping
    /// Apply), the screens take the new blocks at once, and the coach says
    /// what changed. False = no longer on offer (nothing changed).
    @discardableResult
    func applyChange(_ change: PlanRunChange) -> Bool {
        guard var walker = engine, let before = walker.changeOptions() else { return false }
        guard walker.revise(change) else { return false }
        engine = walker
        day = walker.liveDay
        status = walker.status
        countdown = walker.countdownLeft
        countdownEndsAt = nil
        cancelCountIn()
        countingDownTo = nil
        changes = walker.changeOptions()
        if let status {
            let words = PlanRunLines(status: status, treadmill: onTreadmill, hasHeartRate: heartRate != nil,
                                     day: day, pace: pace, beltMph: beltMph, adjustedPace: adjustedPace)
            say(words.changed(change, options: before), force: true, change: true)
        }
        persist(force: true)
        return true
    }

    /// The plan's tempo block for a fast finish: a tempo day's work block
    /// this week (the server's pace, band and HR), else the plan's threshold
    /// pace from the coach context (`refreshThresholdPace`). nil = none known.
    @MainActor
    static func finishTemplate(for day: RunPlanV2Day) -> PlanRunSegment? {
        let store = RunPlanV2Store.shared
        let days = [day] + [store.today].compactMap { $0 } + store.week
        for candidate in days where candidate.dayKind == .tempo {
            if let block = candidate.segments.first(where: { $0.isWork && ($0.target_pace_s ?? 0) > 0 }) {
                return block.live(index: 0)
            }
        }
        return storedThresholdPace.map(thresholdBlock)
    }

    /// A tempo block at the plan's threshold pace (the server builds its
    /// tempo work the same way: ±8 s/mi).
    private static func thresholdBlock(_ pace: Double) -> PlanRunSegment {
        PlanRunSegment(index: 0, kind: "work", targetPace: pace, paceLow: pace - 8, paceHigh: pace + 8,
                       speedMph: (3600 / pace * 10).rounded() / 10, scoreBy: "pace",
                       feel: "Comfortably hard. You could say a few words, not sentences.")
    }

    /// The plan's threshold pace (s/mi, `paces.threshold_s`), kept so a fast
    /// finish works offline.
    private static let thresholdPaceKey = "planRunThresholdPaceV1"
    static var storedThresholdPace: Double? {
        get {
            let v = UserDefaults.standard.double(forKey: thresholdPaceKey)
            return v >= 180 && v <= 1200 ? v : nil
        }
        set { UserDefaults.standard.set(newValue ?? 0, forKey: thresholdPaceKey) }
    }

    /// Reads the plan's threshold pace from the server and hands a tempo
    /// block to the armed day or the run in progress that has none yet.
    private func refreshThresholdPace() {
        Task { @MainActor [weak self] in
            guard let context = try? await RunPlanV2Service.coachContext(daysBack: 1, daysAhead: 1).0,
                  let seconds = context.paces?.threshold_s, seconds >= 180, seconds <= 1200 else { return }
            Self.storedThresholdPace = Double(seconds)
            guard let self else { return }
            let block = Self.thresholdBlock(Double(seconds))
            if let armed = self.armed, armed.day.finishBlock == nil {
                var day = armed.day
                day.finishBlock = block
                self.armed = Armed(day: day, at: armed.at)
            }
            if var walker = self.engine, walker.day.finishBlock == nil {
                walker.setFinishBlock(block)
                self.engine = walker
                self.changes = walker.changeOptions()
            }
        }
    }

    // MARK: Persistence (survives a mid-run relaunch)

    private struct StoredSnapshot: Codable {
        let workoutKey: String
        let snapshot: PlanRunSnapshot
    }

    private func persist(force: Bool) {
        guard let engine, let workoutKey else { return }
        guard force || Date().timeIntervalSince(lastPersistAt) >= 10 else { return }
        lastPersistAt = Date()
        if let data = try? JSONEncoder().encode(StoredSnapshot(workoutKey: workoutKey, snapshot: engine.snapshot)) {
            UserDefaults.standard.set(data, forKey: Self.snapshotKey)
        }
    }

    // MARK: Grade upload

    private func savePendingGrade() {
        if let pendingGrade, let data = try? JSONEncoder().encode(pendingGrade) {
            UserDefaults.standard.set(data, forKey: Self.pendingGradeKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.pendingGradeKey)
        }
    }

    private static func loadPendingGrade() -> PendingGrade? {
        guard let data = UserDefaults.standard.data(forKey: pendingGradeKey),
              let pending = try? JSONDecoder().decode(PendingGrade.self, from: data) else { return nil }
        // A day-old upload is the server's to grade now.
        guard Date().timeIntervalSince(pending.endedAt) < 24 * 3600 else {
            UserDefaults.standard.removeObject(forKey: pendingGradeKey)
            return nil
        }
        return pending
    }

    /// Posts the phone's segment stats (`POST /run-plans/grades`) once the
    /// workout has a server id. Called on every upload notification and a few
    /// timed retries; gives up after 6 tries (the server then grades from
    /// distance, average pace and splits).
    func tryUploadGrade() {
        guard !uploading, var pending = pendingGrade, let workoutId = pending.workoutId else { return }
        uploading = true
        pending.attempts += 1
        pendingGrade = pending
        savePendingGrade()
        let body = RunPlanV2GradeUpload(
            today: RunPlanV2Date.todayKey(),
            local_date: pending.date,
            workout_id: workoutId,
            actual_distance_mi: (pending.upload.actualMiles * 100).rounded() / 100,
            segments: pending.upload.segments.filter { $0.index >= 0 }.map(Self.wire),
            rep_paces_s: pending.upload.repPaces.map { Int($0.rounded()) },
            easy_hr_drift_pct: pending.upload.derived?.decoupling_pct,
            avg_hr: pending.upload.avgHR.map { Int($0.rounded()) },
            distance_source: pending.upload.distanceSource,
            prescription_version: pending.upload.prescriptionVersion,
            series: pending.upload.series,
            derived: pending.upload.derived,
            audibles: pending.upload.audibles,
            segments_override: pending.upload.segmentsOverride.map { $0.map(RunPlanV2OverrideSegment.init(live:)) })
        let attempts = pending.attempts
        let date = pending.date
        Task { @MainActor [weak self] in
            var upload = body
            upload.effort = await PlanRunCoachV2.effortGuess(workoutId: workoutId, date: date)
            do {
                let result = try await RunPlanV2Store.shared.uploadGrade(upload)
                self?.gradeUploaded(result.grade)
                // The plan's after-run pass (refetch + Apple's coach).
                RunPlanV2Store.shared.workoutDidSync()
            } catch {
                self?.gradeFailed(attempts: attempts)
            }
        }
    }

    private func gradeUploaded(_ grade: RunPlanV2Grade?) {
        uploading = false
        pendingGrade = nil
        savePendingGrade()
        finishedRun?.state = .graded(score: grade?.score)
    }

    private func gradeFailed(attempts: Int) {
        uploading = false
        guard attempts >= 6 else { return }
        pendingGrade = nil
        savePendingGrade()
        finishedRun?.state = .serverGrades
    }

    /// The phone's effort guess (`RunEffortEstimator`), sent inside the grade
    /// upload. Nil when HealthKit can't read the run: the post-run screen
    /// tries again on its own.
    @MainActor
    private static func effortGuess(workoutId: String, date: String) async -> RunPlanV2GradeEffort? {
        let store = RunPlanV2Store.shared
        let day = ([store.today].compactMap { $0 } + store.week).first { $0.dateKey == date }
        guard day?.isWalk != true else { return nil }
        let profile = RunFitnessAnalyzer.shared.profile
        guard let e = await RunEffortEstimator.estimate(workoutId: workoutId, day: day, profile: profile) else { return nil }
        return RunPlanV2GradeEffort(run_type: day == nil ? nil : e.runType.rawValue,
                                    raw_guess: e.rawGuess, features: e.features)
    }

    private static func wire(_ stat: PlanRunSegmentStats) -> RunPlanV2SegmentStat {
        RunPlanV2SegmentStat(
            index: stat.index,
            scored_s: Int(stat.scoredSeconds.rounded()),
            in_band_s: Int(stat.inBandSeconds.rounded()),
            too_fast_s: Int(stat.fastSeconds.rounded()),
            too_slow_s: Int(stat.slowSeconds.rounded()),
            avg_pace_s: stat.avgPace.map { Int($0.rounded()) },
            avg_hr: stat.avgHR.map { Int($0.rounded()) })
    }
}

// MARK: - Shoe pre-load


// MARK: - Wire → live

/// One block of `segments_override` (contract §6): the served segment shape,
/// plus the `index` the phone's per-segment stats use (original blocks keep
/// theirs, added ones come after the last original). In run order.
struct RunPlanV2OverrideSegment: Codable, Equatable, Sendable {
    var index: Int
    var kind: String
    var distance_mi: Double?
    var duration_s: Int?
    var rep: Int?
    var reps: Int?
    var target_pace_s: Int?
    var pace_low_s: Int?
    var pace_high_s: Int?
    var speed_mph: Double?
    var hr_low: Int?
    var hr_high: Int?
    var zone: Int?
    var score_by: String?
    var feel: String?

    init(live s: PlanRunSegment) {
        index = s.index
        kind = s.kind
        distance_mi = s.distanceMiles.map { ($0 * 100).rounded() / 100 }
        duration_s = s.distanceMiles == nil ? s.durationSeconds.map { Int($0.rounded()) } : nil
        rep = s.rep
        reps = s.reps
        target_pace_s = s.targetPace.map { Int($0.rounded()) }
        pace_low_s = s.paceLow.map { Int($0.rounded()) }
        pace_high_s = s.paceHigh.map { Int($0.rounded()) }
        speed_mph = s.speedMph
        hr_low = s.hrLow.map { Int($0.rounded()) }
        hr_high = s.hrHigh.map { Int($0.rounded()) }
        zone = s.zone
        score_by = s.scoreBy
        feel = s.feel
    }
}

extension RunPlanV2Segment {
    func live(index: Int) -> PlanRunSegment {
        PlanRunSegment(
            index: index,
            kind: kind ?? "steady",
            distanceMiles: distance_mi,
            durationSeconds: duration_s.map(Double.init),
            targetPace: target_pace_s.map(Double.init),
            paceLow: pace_low_s.map(Double.init),
            paceHigh: pace_high_s.map(Double.init),
            speedMph: speed_mph,
            hrLow: hr_low.map(Double.init),
            hrHigh: hr_high.map(Double.init),
            zone: zone,
            scoreBy: score_by,
            feel: feel,
            rep: rep,
            reps: reps)
    }
}

extension RunPlanV2Day {
    /// Segments the live coach can walk: each needs a distance or a time (an
    /// open-ended one is kept only as the last). A day with no segments but a
    /// distance becomes one steady block (index -1: not graded per segment).
    var livePlanSegments: [PlanRunSegment] {
        let all = segments.enumerated().map { $0.element.live(index: $0.offset) }
        let kept = all.enumerated().filter { pair in
            pair.element.isDistanceBased || pair.element.isDurationBased || pair.offset == all.count - 1
        }.map(\.element)
        if !kept.isEmpty { return kept }
        guard miles > 0 else { return [] }
        return [PlanRunSegment(index: -1, kind: "steady", distanceMiles: miles)]
    }

    /// The live coach's copy of this day; nil without a date.
    var planRunDay: PlanRunDay? {
        guard let local_date, !local_date.isEmpty else { return nil }
        return PlanRunDay(
            date: local_date,
            kind: dayKind.rawValue,
            title: title ?? dayKind.rawValue.capitalized,
            subtitle: subtitle,
            estDurationSeconds: est_duration_s.map(Double.init),
            shoeId: nil,
            shoeName: nil,
            segments: livePlanSegments,
            version: version,
            limits: limits.map { PlanRunLimits(maxMi: $0.max_mi, hardFinishOk: $0.hard_finish_ok, stridesOk: $0.strides_ok) })
    }

    /// Worth a plan run: a run (not a walk day), not already done, with
    /// something to coach. Callers also check it's dated today.
    var offersPlanRun: Bool {
        !isWalk && dayStatus != .done && dayStatus != .walkDone && !livePlanSegments.isEmpty
    }
}

// MARK: - Words

/// The plan coach's spoken lines. Built for the eye ("7:10 pace"); `GhostCoach`
/// turns clocks into speech ("7 10") at the one point a line becomes audio.
/// Paces and distances follow the display unit; belt speeds are mph (km/h for
/// kilometre users), as the treadmill's own console shows them.
struct PlanRunLines {
    let status: PlanRunStatus
    let treadmill: Bool
    let hasHeartRate: Bool
    let day: PlanRunDay?
    let pace: Double?
    let beltMph: Double?
    /// The block's coach-moved target (s/mi), when a heart-rate call moved it.
    var adjustedPace: Double? = nil

    private var segment: PlanRunSegment { status.segment }

    // MARK: Segment changes

    func intro() -> String {
        var parts: [String] = []
        switch segment.kind {
        case "warmup":
            parts.append("Warm up, easy for \(Self.span(segment)).")
        case "work":
            parts.append(workIntro())
        case "recover":
            parts.append("Recover. \(recoverSpan()).")
        case "cooldown":
            parts.append("Cool down. Easy for \(Self.span(segment)).")
        case "walk":
            parts.append("Walk for \(Self.span(segment)).")
        default:
            parts.append(steadyIntro())
        }
        if let feel = feelForStart() { parts.append(feel) }
        return parts.joined(separator: " ")
    }

    /// After "3, 2, 1": only what the countdown didn't already say.
    func afterCountdown() -> String? {
        switch segment.kind {
        case "recover":
            if status.workCount > 1 {
                return "That's \(status.workDone) of \(status.workCount). \(recoverSpan())."
            }
            return "\(recoverSpan())."
        case "cooldown":
            return "Main set done. Cool down for \(Self.span(segment))."
        case "steady", "warmup":
            return feelForStart()
        default:
            return nil
        }
    }

    /// Ten seconds out.
    func lead(_ next: PlanRunSegment) -> String {
        switch next.kind {
        case "work":
            var head = ""
            if status.nextIsLastWork, status.workCount > 1 {
                head = "Last one. "
            } else if status.workCount > 1 {
                head = "Interval \(status.upcomingWorkNumber) of \(status.workCount). "
            }
            if treadmill, let mph = Self.speed(of: next) {
                return "\(head)Set the belt to \(Self.speedText(mph)) in 10 seconds."
            }
            if let pace = next.quotedPace {
                return "\(head)Speed up to \(Self.paceClock(pace)) pace in 10 seconds."
            }
            return "\(head)Pick it up in 10 seconds."
        case "recover":
            if treadmill, let mph = Self.speed(of: next) {
                return "Belt down to \(Self.speedText(mph)) in 10 seconds."
            }
            return "Ease off to a jog in 10 seconds."
        case "cooldown":
            if treadmill, let mph = Self.speed(of: next) {
                return "Cool down in 10 seconds. Belt to \(Self.speedText(mph))."
            }
            return "Cool down in 10 seconds. Ease right off."
        case "walk":
            return "Walk in 10 seconds."
        default:
            if treadmill, let mph = Self.speed(of: next) {
                return "Set the belt to \(Self.speedText(mph)) in 10 seconds."
            }
            if let pace = next.quotedPace {
                return "Settle into \(Self.paceClock(pace)) pace in 10 seconds."
            }
            return "Easy running in 10 seconds."
        }
    }

    func go(_ next: PlanRunSegment) -> String {
        next.isWork ? "3, 2, 1, go." : "3, 2, 1, and ease off."
    }

    /// The count-in's last word, said on 0 (`PlanRunCoachV2.countIn`).
    func goWord(_ next: PlanRunSegment) -> String {
        next.isWork ? "Go." : "Ease off."
    }

    func finished() -> String {
        "Plan done. Nice work. Keep going, or end the run when you're ready."
    }

    /// After a mid-run change: what changed, said once. `options` = what
    /// was on offer when it was confirmed (the blocks it made).
    func changed(_ change: PlanRunChange, options: PlanRunChangeOptions) -> String {
        switch change {
        case .addStrides:
            guard let stride = options.stride else { return "Strides added after this block." }
            let length = Self.duration(stride.durationSeconds ?? 20, adjective: false)
            if treadmill, let mph = Self.speed(of: stride) {
                return "Strides added. After this block, 4 times \(length) at \(Self.speedText(mph)), with a minute's easy jog between."
            }
            if let pace = stride.quotedPace {
                return "Strides added. After this block, 4 times \(length) at about \(Self.paceClock(pace)) pace, with a minute's easy jog between."
            }
            return "Strides added. After this block, 4 times \(length) quick and relaxed, with a minute's easy jog between."
        case .fastFinish:
            guard let tempo = options.fastFinish else { return "Fast finish on." }
            let whose = options.fastFinishInCurrent ? "this block" : "your last steady block"
            let target: String
            if treadmill, let mph = Self.speed(of: tempo) {
                target = Self.speedText(mph)
            } else if let pace = tempo.quotedPace {
                target = "\(Self.paceClock(pace)) pace"
            } else {
                target = "tempo effort"
            }
            return "Fast finish on. The last \(Self.span(tempo)) of \(whose) at \(target). Comfortably hard."
        case .goLonger(let miles):
            let whose: String
            if options.longerInCurrent {
                whose = "this block"
            } else if options.longerBlock?.isCooldown == true {
                whose = "the cool down"
            } else {
                whose = "your last easy block"
            }
            return "Going longer: \(Self.distance(miles)) more on \(whose). Keep it easy."
        case .cutShort:
            return "Cutting it short. The plan ends after this block. Nice work."
        }
    }

    // MARK: Corrections

    func pace(_ call: PlanRunPaceCall) -> String {
        let easy = !segment.isWork && (day?.isEasyDay ?? false)
        // The coach's moved target when it moved one: the number on screen.
        let moved = adjustedPace.flatMap { $0 > 0 ? (3600 / $0 * 10).rounded() / 10 : nil }
        if treadmill, let belt = beltMph, let target = moved ?? Self.speed(of: segment) {
            switch call {
            case .onTarget: return "That's it. Right on target."
            case .fast: return "The belt's at \(Self.speedText(belt)). The plan says \(Self.speedText(target))."
            case .slow: return "The belt's at \(Self.speedText(belt)). Bring it up to \(Self.speedText(target))."
            }
        }
        switch call {
        case .onTarget:
            return "That's it. Right on pace."
        case .fast(let drift):
            return easy
                ? "\(Self.seconds(drift)) fast. Easy days stay easy."
                : "\(Self.seconds(drift)) fast. Ease off a touch."
        case .slow(let drift):
            return "\(Self.seconds(drift)) slow. Pick it up a little."
        }
    }

    func heartRate(_ call: PlanRunHRCall) -> String {
        switch call {
        case .high(let bpm, let ceiling):
            if day?.holdsHeartRate ?? false {
                return "Heart rate's \(bpm). Ease off and let the pace slow. Keep it under \(ceiling)."
            }
            return "Heart rate's \(bpm), over \(ceiling). Ease off\(beltHint)."
        case .rising(let bpm, let ceiling):
            return "Heart rate's \(bpm) and climbing. Ease off now\(beltHint) to stay under \(ceiling)."
        case .low(let bpm, let floor):
            if status.segment.isWork {
                return "Heart rate's only \(bpm). You can push a bit harder."
            }
            // Zone 1 marks a recovery block, held in the bottom of zone 2.
            let range = status.segment.zone == 1 ? "your recovery range" : status.segment.zone.map { "zone \($0)" } ?? "the zone"
            return "Heart rate's \(bpm), under \(floor). Pick it up\(beltHint) to stay in \(range)."
        case .walk(let bpm, let resume):
            return "Heart rate's \(bpm). Walk for a minute; start running again under \(resume)."
        case .runAgain(let bpm):
            return "Heart rate's back to \(bpm). Run again\(beltHint), nice and easy."
        case .unwind(let bpm):
            return "Heart rate's settled at \(bpm). You can pick it up\(beltHint)."
        case .climbStart(let floor):
            if treadmill, let target = adjustedPace {
                return "Start at \(Self.speedText(3600 / target)) to bring your heart rate up past \(floor). Once it's in the middle of the zone I'll bring the belt down a little at a time."
            }
            if let target = adjustedPace {
                return "Start at about \(Self.paceClock(target)) a mile to bring your heart rate up past \(floor). Once it's in the middle of the zone I'll ease you back a little at a time."
            }
            return "Start a little quicker to bring your heart rate up past \(floor)."
        case .climbStep(let bpm, let first, let last):
            let over = (status.segment.hrHigh ?? .infinity) < Double(bpm)
            let target = adjustedPace ?? status.segment.quotedPace
            let to: String
            if treadmill, let target {
                to = "Belt to \(Self.speedText(3600 / target))"
            } else if let target {
                to = "About \(Self.paceClock(target)) a mile"
            } else {
                to = "Ease off a touch"
            }
            if over { return "Heart rate's \(bpm). \(to) and hold it there." }
            if first, last { return "Heart rate's \(bpm), you're in the zone. \(to) and hold it there." }
            if first { return "Heart rate's \(bpm), you're in the zone. \(to); a little lower each minute while it stays up." }
            return last ? "\(to). Hold it there." : "\(to)."
        }
    }

    /// The speed or pace to go to: the coach's moved target
    /// (`adjustedPace`, the same number the card shows), else 0.3 mph under
    /// the belt.
    private var beltHint: String {
        if let target = adjustedPace, target > 0 {
            if treadmill { return ": belt to about \(Self.speedNumber(3600 / target))" }
            return " to about \(Self.paceClock(target)) a mile"
        }
        guard treadmill, let mph = beltMph, mph > 1 else { return " a little" }
        return ": belt to about \(Self.speedNumber(max(1, mph - 0.3)))"
    }

    func feel(_ text: String) -> String {
        text.isEmpty ? Self.defaultFeel(segment, day: day) : text
    }

    /// No heart rate: say how it should feel when a block starts (reps get
    /// their pace instead).
    private func feelForStart() -> String? {
        guard !hasHeartRate, !segment.isWork, !segment.isWalk else { return nil }
        return feel(segment.feel ?? "")
    }

    static func defaultFeel(_ segment: PlanRunSegment, day: PlanRunDay?) -> String {
        if segment.isWork { return "Hard but controlled." }
        if segment.kind == "steady", segment.quotedPace != nil, day?.kind == "tempo" || day?.kind == "race" {
            return "Comfortably hard: a few words at a time, not full sentences."
        }
        return "Easy: you should still be able to talk in full sentences."
    }

    // MARK: Pieces

    private func workIntro() -> String {
        var head = "Go."
        if status.workCount > 1, let n = status.workNumber {
            head = n == status.workCount ? "Last one. Go." : "Interval \(n) of \(status.workCount). Go."
        }
        if treadmill, let mph = Self.speed(of: segment) {
            return "\(head) \(Self.span(segment)) at \(Self.speedText(mph))."
        }
        if let pace = segment.quotedPace {
            return "\(head) \(Self.span(segment)) at \(Self.paceClock(pace)) pace."
        }
        return "\(head) \(Self.span(segment)), strong."
    }

    private func steadyIntro() -> String {
        guard segment.isDistanceBased || segment.isDurationBased else { return "Run easy." }
        if treadmill, let mph = Self.speed(of: segment) {
            return "Steady at \(Self.speedText(mph)) for \(Self.span(segment))."
        }
        if let pace = segment.quotedPace {
            return "Steady at \(Self.paceClock(pace)) pace for \(Self.span(segment))."
        }
        return "Easy for \(Self.span(segment)), any pace."
    }

    private func recoverSpan() -> String {
        if segment.isDurationBased, let t = segment.durationSeconds {
            return "\(Self.duration(t, adjective: true)) jog"
        }
        return "Easy jog for \(Self.span(segment))"
    }

    // MARK: Formatting (shared with the live card)

    /// The belt speed a segment asks for, mph: the server's, else from its pace.
    static func speed(of segment: PlanRunSegment) -> Double? {
        if let mph = segment.speedMph, mph > 0 { return mph }
        guard let pace = segment.quotedPace, pace > 0 else { return nil }
        return (3600 / pace * 10).rounded() / 10
    }

    /// "9.0 mph" / "14.5 km/h".
    static func speedText(_ mph: Double) -> String {
        if DistanceUnits.current == .kilometers {
            return String(format: "%.1f km/h", mph * 1.609344)
        }
        return String(format: "%.1f mph", mph)
    }

    /// Speed number only, for the card: "9.0".
    static func speedNumber(_ mph: Double) -> String {
        String(format: "%.1f", DistanceUnits.current == .kilometers ? mph * 1.609344 : mph)
    }

    static var speedUnit: String { DistanceUnits.current == .kilometers ? "km/h" : "mph" }

    /// Seconds per mile → "6:40" in the display unit.
    static func paceClock(_ secondsPerMile: Double) -> String {
        PlanRunFormat.clock(secondsPerMile.pacePerDisplayUnit)
    }

    /// A drift (s/mi) in the display unit: "14 seconds".
    static func seconds(_ driftPerMile: Double) -> String {
        let n = max(1, Int(driftPerMile.pacePerDisplayUnit.rounded()))
        return n == 1 ? "1 second" : "\(n) seconds"
    }

    /// "half a mile", "400 meters", "5 minutes".
    static func span(_ segment: PlanRunSegment) -> String {
        if segment.isDistanceBased, let mi = segment.distanceMiles { return distance(mi) }
        if segment.isDurationBased, let t = segment.durationSeconds { return duration(t, adjective: false) }
        return "a while"
    }

    static func distance(_ miles: Double) -> String {
        let unit = DistanceUnits.current
        if miles < 0.95 {
            if unit == .miles {
                if abs(miles - 0.5) < 0.02 { return "half a mile" }
                if abs(miles - 0.25) < 0.02 { return "a quarter mile" }
                if abs(miles - 0.75) < 0.02 { return "three quarters of a mile" }
            }
            let meters = Int((miles * 1609.344 / 50).rounded() * 50)
            return "\(meters) meters"
        }
        let value = miles.inDisplayUnit
        var number = String(format: "%.2f", (value * 100).rounded() / 100)
        while number.contains("."), number.hasSuffix("0") { number.removeLast() }
        if number.hasSuffix(".") { number.removeLast() }
        return "\(number) \(number == "1" ? unit.singular : unit.plural)"
    }

    /// "2 minute" (adjective) / "2 minutes" / "20 seconds" / "2:30".
    static func duration(_ seconds: Double, adjective: Bool) -> String {
        let s = max(1, Int(seconds.rounded()))
        if s >= 60, s % 60 == 0 {
            let m = s / 60
            return adjective || m == 1 ? "\(m) minute" : "\(m) minutes"
        }
        if s < 120 {
            return adjective || s == 1 ? "\(s) second" : "\(s) seconds"
        }
        return PlanRunFormat.clock(Double(s))
    }

    /// A segment's length, short: "400m", "2 mi", "2:00".
    static func short(_ segment: PlanRunSegment) -> String {
        if segment.isDistanceBased, let mi = segment.distanceMiles {
            if mi < 0.95 { return "\(Int((mi * 1609.344 / 50).rounded() * 50))m" }
            return mi.distanceFormatted
        }
        if segment.isDurationBased, let t = segment.durationSeconds { return PlanRunFormat.clock(t) }
        return ""
    }
}
