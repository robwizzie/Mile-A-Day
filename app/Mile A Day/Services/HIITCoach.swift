import AudioToolbox
import Foundation
import Observation

// HIIT: a guided run/walk interval session, started from the tracker's mode
// step, with or without a run plan. Hard runs end on TIME; the walks between
// end on HEART RATE when a sensor is live (`LiveHeartRate`), else on time.
// Every finished session is kept on the phone (`HIITStore`) and the next
// one is planned from it (`HIITPlanner`): the belt speed that actually took
// the runner into the zone, how fast they came back down, how many reps
// they finished.
//
// Separate from `PlanRunCoachEngine` on purpose: that engine coaches a plan
// day whose every number came from the server. Here the phone sets the
// numbers, and a recovery has no fixed length.

// MARK: - Records

/// One finished hard run.
struct HIITRepRecord: Codable, Equatable {
    /// The speed it was run at: the belt's own reading when a treadmill is
    /// connected (`beltMeasured`), else the speed the coach asked for.
    var mph: Double
    var beltMeasured: Bool
    /// Highest steady reading, through the first seconds of the walk after
    /// (heart rate peaks just after the effort ends).
    var peakHR: Int?
    /// How long the walk after it lasted. nil after the last rep.
    var recoverSeconds: Int?
    /// The walk hit its cap with heart rate still above the line.
    var slowRecovery: Bool = false
}

struct HIITSessionRecord: Codable, Equatable, Identifiable {
    var id = UUID()
    var date: Date
    var plannedReps: Int
    var runMph: Double
    var walkMph: Double
    var maxHR: Int?
    var reps: [HIITRepRecord]
    /// The coach ended the hard work early (heart rate stayed up twice).
    var stoppedEarly: Bool
    /// The runner's own answer, asked before the next session when there was
    /// no heart rate to go on: -1 too easy, 0 about right, 1 too hard.
    var feel: Int?

    var hadHeartRate: Bool { reps.contains { $0.peakHR != nil } }
    var completed: Bool { !stoppedEarly && reps.count >= plannedReps }
    var peakHR: Int? { reps.compactMap(\.peakHR).max() }
}

/// What the last session changed about the next one. The pre-start sheet
/// turns it into a sentence.
enum HIITAdjustment: String, Codable {
    case first, faster, slower, moreReps, hold
}

struct HIITProfile: Codable, Equatable {
    var runMph: Double?
    var walkMph: Double?
    var reps: Int?
    /// Highest heart rate seen in any session: raises an age estimate that
    /// turned out too low.
    var observedPeakHR: Int?
    var lastAdjustment: HIITAdjustment?
    var sessions: [HIITSessionRecord] = []
    /// Every session the account has ever saved (`HIITSync`); `sessions`
    /// holds only the latest. nil until the first sync.
    var totalCount: Int?
    /// The account this history belongs to (`HIITSync`); nil = recorded
    /// before backup existed, claimed by the next sync.
    var ownerId: String?

    /// How many sessions this runner has done, on any phone.
    var sessionCount: Int { max(totalCount ?? 0, sessions.count) }

    /// "Session #N" for the one at `index` of `sessions`.
    func number(at index: Int) -> Int { sessionCount - (sessions.count - 1 - index) }

    /// Sessions in the 7 days up to `now`.
    func sessions(inLast days: Int, now: Date = Date()) -> [HIITSessionRecord] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return sessions.filter { $0.date > cutoff && $0.date <= now }
    }

    /// The last session, when it's still waiting for a "how did it feel".
    var unratedSession: HIITSessionRecord? {
        guard let last = sessions.last, !last.hadHeartRate, last.feel == nil else { return nil }
        return last
    }
}

enum HIITStore {
    private static let key = "MAD_HIITProfileV1"
    private static let kept = 40

    static func load() -> HIITProfile {
        guard let data = UserDefaults.standard.data(forKey: key),
              let profile = try? JSONDecoder().decode(HIITProfile.self, from: data) else { return HIITProfile() }
        return profile
    }

    static func save(_ profile: HIITProfile) {
        var trimmed = profile
        if trimmed.sessions.count > kept { trimmed.sessions.removeFirst(trimmed.sessions.count - kept) }
        if let data = try? JSONEncoder().encode(trimmed) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

// MARK: - Plan

/// What the app knows about the runner from elsewhere (the run-plan fitness
/// profile). All optional: HIIT works from nothing and learns.
struct HIITInputs: Equatable {
    var maxHR: Int?
    var age: Double?
    var criticalSpeedMps: Double?
    var easyPaceSecondsPerMile: Int?
}

/// One session, fully decided before it starts.
struct HIITPlan: Equatable {
    var reps: Int
    var runMph: Double
    var walkMph: Double
    var maxHR: Int?

    // The shape (see docs/conventions/ios.md, "HIIT"): one-minute runs, the
    // most studied time-efficient format, with enough reps to bank 6–10
    // minutes of hard work.
    var warmWalkSeconds = 120
    var warmJogSeconds = 180
    var workSeconds = 60
    /// A walk never ends sooner, however fast heart rate drops.
    var recoverMinSeconds = 45
    /// Nor runs longer: a heart rate that won't come down ends the hard work.
    var recoverMaxSeconds = 180
    /// The walk's length when there's no heart rate to end it.
    var recoverTimedSeconds = 90
    var cooldownSeconds = 240
    /// Notice before each run: a belt takes seconds to get up to speed.
    var leadSeconds = 10

    var workLow: Int? { maxHR.map { Int((Double($0) * 0.85).rounded()) } }
    var workHigh: Int? { maxHR.map { Int((Double($0) * 0.95).rounded()) } }
    var recoverBelow: Int? { maxHR.map { Int((Double($0) * 0.75).rounded()) } }

    /// Easy jog for the second half of the warm-up.
    var jogMph: Double {
        let mid = walkMph + (runMph - walkMph) * 0.5
        return (min(mid, runMph - 1.0).clamped(walkMph, runMph) * 10).rounded() / 10
    }

    /// Whole minutes, with typical walks between.
    var estimatedMinutes: Int {
        let walks = max(0, reps - 1) * recoverTimedSeconds
        let total = warmWalkSeconds + warmJogSeconds + reps * workSeconds + walks + cooldownSeconds
        return Int((Double(total) / 60).rounded())
    }
}

private extension Double {
    func clamped(_ low: Double, _ high: Double) -> Double { Swift.max(low, Swift.min(high, self)) }
}

enum HIITPlanner {
    static let runRange = 3.5...12.0
    static let walkRange = 2.0...4.5
    static let repRange = 4...10
    static let firstReps = 6

    private static func tenth(_ value: Double) -> Double { (value * 10).rounded() / 10 }

    /// Best estimate of max heart rate: the run-plan profile's, else Tanaka
    /// from age, never below a peak actually seen. With neither, a peak seen
    /// in a hard session stands in (those top out around 95%).
    static func maxHR(profile: HIITProfile, inputs: HIITInputs) -> Int? {
        let tanaka = inputs.age.map { Int((208 - 0.7 * $0).rounded()) }
        if let estimate = inputs.maxHR ?? tanaka {
            return max(estimate, profile.observedPeakHR ?? 0)
        }
        return profile.observedPeakHR.map { Int((Double($0) / 0.95).rounded()) }
    }

    static func plan(profile: HIITProfile, inputs: HIITInputs) -> HIITPlan {
        let run: Double
        if let learned = profile.runMph {
            run = learned
        } else if let critical = inputs.criticalSpeedMps, critical > 0 {
            // The fastest speed held for a long time: a safe first hard minute.
            run = critical * 2.236936
        } else if let easy = inputs.easyPaceSecondsPerMile, easy > 0 {
            run = 3600 / Double(easy) * 1.25
        } else {
            run = 6.0
        }
        let runMph = tenth(run.clamped(runRange.lowerBound, runRange.upperBound))
        let walk = profile.walkMph ?? min(3.0, runMph - 1.5)
        return HIITPlan(
            reps: (profile.reps ?? firstReps).clampedTo(repRange),
            runMph: runMph,
            walkMph: tenth(walk.clamped(walkRange.lowerBound, walkRange.upperBound)),
            maxHR: maxHR(profile: profile, inputs: inputs))
    }

    /// (belt speed, peak heart rate) pairs worth learning from: recent
    /// sessions, skipping each one's first two runs (heart rate is still
    /// catching up there, so they read low for their speed).
    private static func pairs(_ profile: HIITProfile) -> [(mph: Double, hr: Double)] {
        profile.sessions.suffix(8).flatMap { session -> [(mph: Double, hr: Double)] in
            let reps = session.reps.count > 3 ? Array(session.reps.dropFirst(2)) : session.reps
            return reps.compactMap { rep in rep.peakHR.map { (mph: rep.mph, hr: Double($0)) } }
        }
    }

    /// The speed→heart-rate line through the runner's own reps. nil until
    /// there are enough of them at different enough speeds to trust a slope.
    static func fit(_ profile: HIITProfile) -> (slope: Double, intercept: Double)? {
        let points = pairs(profile)
        guard points.count >= 6 else { return nil }
        let speeds = points.map(\.mph)
        guard let low = speeds.min(), let high = speeds.max(), high - low >= 0.4 else { return nil }
        let n = Double(points.count)
        let meanX = speeds.reduce(0, +) / n
        let meanY = points.map(\.hr).reduce(0, +) / n
        var sxy = 0.0, sxx = 0.0
        for point in points {
            sxy += (point.mph - meanX) * (point.hr - meanY)
            sxx += (point.mph - meanX) * (point.mph - meanX)
        }
        guard sxx > 0 else { return nil }
        let slope = sxy / sxx
        // A person's heart rate climbs a few to a few dozen beats per mph.
        guard slope >= 3, slope <= 40 else { return nil }
        return (slope, meanY - slope * meanX)
    }

    /// The heart rate this runner's reps predict at `mph`.
    static func predictedPeak(at mph: Double, profile: HIITProfile) -> Int? {
        fit(profile).map { Int(($0.slope * mph + $0.intercept).rounded()) }
    }

    /// Fold a finished session into the profile: the next session's speed
    /// and reps come out of this.
    static func learn(_ session: HIITSessionRecord, into profile: inout HIITProfile) {
        profile.sessions.append(session)
        if let total = profile.totalCount { profile.totalCount = total + 1 }
        profile.walkMph = session.walkMph
        if let peak = session.peakHR, peak <= 215 {
            profile.observedPeakHR = max(profile.observedPeakHR ?? 0, peak)
        }

        let scored = session.reps.count > 3 ? Array(session.reps.dropFirst(2)) : session.reps
        let base = scored.isEmpty ? session.runMph : scored.map(\.mph).reduce(0, +) / Double(scored.count)
        let peaks = scored.compactMap(\.peakHR)
        var run = base
        var reps = session.plannedReps
        var adjustment = HIITAdjustment.hold

        if let maxHR = session.maxHR, maxHR > 0, !peaks.isEmpty, peaks.count * 2 >= scored.count {
            let share = Double(peaks.reduce(0, +)) / Double(peaks.count) / Double(maxHR)
            if session.stoppedEarly || share > 0.95 {
                run = base - (session.stoppedEarly ? 0.2 : 0.3)
                adjustment = .slower
            } else if share < 0.85 {
                run = base + (share < 0.80 ? 0.4 : 0.2)
                adjustment = .faster
            } else if session.completed {
                let slowest = session.reps.compactMap(\.recoverSeconds).max() ?? 0
                if reps < repRange.upperBound {
                    reps += 1
                    adjustment = .moreReps
                } else if slowest <= 90 {
                    run = base + 0.2
                    adjustment = .faster
                }
            }
            // Once the runner's own line is known, aim it at the middle of
            // the zone, a step at a time and never against the call above.
            if adjustment == .faster || adjustment == .slower, let line = fit(profile) {
                let aimed = ((Double(maxHR) * 0.90 - line.intercept) / line.slope).clamped(base - 0.5, base + 0.5)
                run = adjustment == .faster ? max(aimed, base + 0.1) : min(aimed, base - 0.1)
            }
        } else {
            // No heart rate: the runner's answer decides (`rate`).
            run = session.runMph
        }

        profile.runMph = tenth(run.clamped(runRange.lowerBound, runRange.upperBound))
        profile.reps = reps.clampedTo(repRange)
        profile.lastAdjustment = profile.sessions.count == 1 && adjustment == .hold ? .first : adjustment
    }

    /// The answer to "how did the last one feel", for a session with no
    /// heart rate. Applied once.
    static func rate(feel: Int, profile: inout HIITProfile) {
        guard let index = profile.sessions.indices.last, profile.sessions[index].feel == nil else { return }
        profile.sessions[index].feel = feel
        let session = profile.sessions[index]
        var run = profile.runMph ?? session.runMph
        var reps = profile.reps ?? session.plannedReps
        var adjustment = HIITAdjustment.hold
        if feel > 0 || session.stoppedEarly {
            run -= 0.2
            adjustment = .slower
        } else if feel < 0 {
            run += 0.3
            adjustment = .faster
        } else if session.completed {
            if reps < repRange.upperBound {
                reps += 1
                adjustment = .moreReps
            } else {
                run += 0.1
                adjustment = .faster
            }
        }
        profile.runMph = tenth(run.clamped(runRange.lowerBound, runRange.upperBound))
        profile.reps = reps.clampedTo(repRange)
        profile.lastAdjustment = adjustment
    }
}

private extension Int {
    func clampedTo(_ range: ClosedRange<Int>) -> Int { Swift.max(range.lowerBound, Swift.min(range.upperBound, self)) }
}

// MARK: - Live

enum HIITPhase: String {
    case warmWalk, warmJog, work, recover, cooldown, done

    var isWarmup: Bool { self == .warmWalk || self == .warmJog }
}

/// What the live page shows this second.
struct HIITLive: Equatable {
    var phase: HIITPhase
    /// The run being done, or the next one up. 0 before the first.
    var rep: Int
    var reps: Int
    var completedReps: Int
    /// Seconds left on the clock; nil while a walk waits on heart rate.
    var remaining: Int?
    var elapsedInPhase: Int
    var targetMph: Double
    var nextPhase: HIITPhase?
    var nextMph: Double?
    /// Run: the zone to reach. Walk: `hrHigh` is the line to drop under.
    var hrLow: Int?
    var hrHigh: Int?
    var bpm: Int?
    var beltMph: Double?
    /// This walk ends on heart rate.
    var heartRateLed: Bool
    var stoppedEarly: Bool
    var sessionPeakHR: Int?
}

/// The session as the lock-screen card shows it (`WorkoutLiveActivity`'s
/// `hiit…` fields): worded here because the widget can't see these types.
struct HIITLockCard: Equatable {
    var label: String
    /// nil while a walk waits on heart rate, when paused, and once done.
    var endsAt: Date?
    /// "work" or "rest".
    var tint: String
    var detail: String?

    /// Worth a push of its own: a new block, or a clock that moved by more
    /// than the tick's own jitter (a walk the coach just cut short or held).
    func differs(from old: HIITLockCard?) -> Bool {
        guard let old else { return true }
        if label != old.label || tint != old.tint || detail != old.detail { return true }
        switch (endsAt, old.endsAt) {
        case (nil, nil): return false
        case let (a?, b?): return abs(a.timeIntervalSince(b)) > 2
        default: return true
        }
    }

    init?(_ live: HIITLive?, paused: Bool, now: Date = Date()) {
        guard let live else { return nil }
        let speed = PlanRunLines.speedText(live.targetMph)
        switch live.phase {
        case .warmWalk, .warmJog:
            label = String(localized: "Warm up")
            tint = "rest"
            detail = speed
        case .work:
            label = String(localized: "Run \(live.rep) of \(live.reps)")
            tint = "work"
            detail = speed
        case .recover:
            label = String(localized: "Walk")
            tint = "rest"
            detail = live.remaining == nil
                ? String(localized: "Until your heart rate settles")
                : String(localized: "Next: run \(live.rep) of \(live.reps)")
        case .cooldown:
            label = String(localized: "Cool down")
            tint = "rest"
            detail = speed
        case .done:
            label = String(localized: "Intervals done")
            tint = "rest"
            detail = nil
        }
        endsAt = (paused || live.phase == .done) ? nil : live.remaining.map { now.addingTimeInterval(Double($0)) }
    }
}

/// Runs a HIIT session on the tracker's 1 Hz tick, like `PlanRunCoachV2`:
/// `arm` from the pre-start sheet, `begin` in `startWorkout`, `update` on
/// the tick, `end` at Stop (keeps the session), `stop` at cleanup or discard
/// (keeps nothing more). Speaks through `GhostCoach.sayPlanLine`, so the
/// voice follows Coach mode (`RunPlanCoachMode`).
///
/// Not restored after the app is killed mid-session: the workout itself
/// resumes as an ordinary tracked run.
@Observable
final class HIITCoach {
    static let shared = HIITCoach()

    private(set) var isActive = false
    private(set) var plan: HIITPlan?
    private(set) var live: HIITLive?
    /// The last cue, for the page when the voice is off.
    private(set) var line: String?
    private(set) var lineWasSpoken = true
    private(set) var armedPlan: HIITPlan?

    @ObservationIgnored private var phase = HIITPhase.warmWalk
    @ObservationIgnored private var phaseStart: TimeInterval = 0
    @ObservationIgnored private var lastClock: TimeInterval = -1
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var runMph = 0.0
    /// The walk speed now: eased mid-session when heart rate won't come down.
    @ObservationIgnored private var walkMph = 0.0
    @ObservationIgnored private var records: [HIITRepRecord] = []
    @ObservationIgnored private var stoppedEarly = false
    @ObservationIgnored private var slowStreak = 0
    // This phase.
    @ObservationIgnored private var leadCued = false
    @ObservationIgnored private var endCued = false
    @ObservationIgnored private var goAt: TimeInterval?
    @ObservationIgnored private var nudged = false
    @ObservationIgnored private var sawHeartRate = false
    @ObservationIgnored private var explainedHeartRate = false
    @ObservationIgnored private var recentBpm: [Int] = []
    @ObservationIgnored private var repPeak: Int?
    @ObservationIgnored private var beltSamples: [Double] = []

    private init() {}

    // MARK: Lifetime

    func arm(_ plan: HIITPlan) { armedPlan = plan }
    func disarm() { armedPlan = nil }

    /// Consumes the arm either way. `allowed`: not beside a ghost race or a
    /// plan run.
    func begin(allowed: Bool) {
        let pending = armedPlan
        armedPlan = nil
        guard allowed, let pending else { return }
        plan = pending
        isActive = true
        runMph = pending.runMph
        walkMph = pending.walkMph
        records = []
        stoppedEarly = false
        slowStreak = 0
        explainedHeartRate = false
        lastClock = -1
        startedAt = Date()
        line = nil
        GhostCoach.shared.setPlanMode(true, keepsSplits: false)
        enter(.warmWalk, at: 0)
        publish(clock: 0, bpm: nil, belt: nil)
    }

    /// Stop: keep what was done (one finished run is enough to learn from).
    func end() {
        guard isActive, let plan else { return }
        if !records.isEmpty {
            let session = HIITSessionRecord(
                date: startedAt, plannedReps: plan.reps, runMph: plan.runMph, walkMph: walkMph,
                maxHR: plan.maxHR, reps: records, stoppedEarly: stoppedEarly, feel: nil)
            var profile = HIITStore.load()
            HIITPlanner.learn(session, into: &profile)
            HIITStore.save(profile)
            HIITSync.syncSoon()
        }
        clear()
    }

    /// Cleanup, or a discarded workout that never reached `end`.
    func stop() {
        armedPlan = nil
        guard isActive else { return }
        clear()
    }

    private func clear() {
        isActive = false
        plan = nil
        live = nil
        line = nil
        records = []
        GhostCoach.shared.setPlanMode(false, keepsSplits: true)
    }

    // MARK: Tick

    /// `clock`: the tracker's active time (stands still while paused).
    func update(clock: TimeInterval, heartRate: Double?) {
        guard isActive, let plan else { return }
        let bpm = heartRate.map { Int($0.rounded()) }
        let treadmill = TreadmillLink.shared
        let belt = treadmill.isConnected ? treadmill.speedKmh.map { $0 / 1.609344 } : nil
        guard clock > lastClock else {
            publish(clock: clock, bpm: bpm, belt: belt)
            return
        }
        lastClock = clock
        let t = clock - phaseStart

        switch phase {
        case .warmWalk:
            if t >= Double(plan.warmWalkSeconds) { enter(.warmJog, at: clock) }
        case .warmJog:
            let left = Double(plan.warmJogSeconds) - t
            if left <= Double(plan.leadSeconds), !leadCued {
                leadCued = true
                say(String(localized: "First run in \(plan.leadSeconds) seconds. Set the belt to \(PlanRunLines.speedText(runMph))."))
            }
            if left <= 0 { enter(.work, at: clock) }
        case .work:
            track(bpm: bpm)
            if let belt, belt > 2, t >= Double(plan.workSeconds) - 30 { beltSamples.append(belt) }
            let left = Double(plan.workSeconds) - t
            if left <= 10, !endCued {
                endCued = true
                let last = records.count + 1 >= plan.reps
                say(last
                    ? String(localized: "10 seconds. Last one.")
                    : String(localized: "10 seconds. Then walk at \(PlanRunLines.speedText(walkMph))."))
            }
            if left <= 0 { finishRep(at: clock) }
        case .recover:
            recover(t: t, clock: clock, bpm: bpm)
        case .cooldown:
            if t >= Double(plan.cooldownSeconds) { enter(.done, at: clock) }
        case .done:
            break
        }
        publish(clock: clock, bpm: bpm, belt: belt)
    }

    /// Peak = the highest reading that held for three ticks, so one stray
    /// spike from a strap doesn't become the runner's max.
    private func track(bpm: Int?) {
        guard let bpm, bpm >= 40, bpm <= 215 else { return }
        recentBpm.append(bpm)
        if recentBpm.count > 3 { recentBpm.removeFirst() }
        if recentBpm.count == 3, let held = recentBpm.min() {
            repPeak = max(repPeak ?? 0, held)
        }
    }

    private func finishRep(at clock: TimeInterval) {
        guard let plan else { return }
        let measured = beltSamples.isEmpty ? nil : beltSamples.reduce(0, +) / Double(beltSamples.count)
        records.append(HIITRepRecord(
            mph: ((measured ?? runMph) * 10).rounded() / 10, beltMeasured: measured != nil,
            peakHR: repPeak, recoverSeconds: nil))
        if records.count >= plan.reps {
            enter(.cooldown, at: clock)
        } else {
            enter(.recover, at: clock)
        }
    }

    private func recover(t: Double, clock: TimeInterval, bpm: Int?) {
        guard let plan else { return }
        // Heart rate tops out a few seconds into the walk: still that run's.
        if t <= 15 {
            track(bpm: bpm)
            if let repPeak, let index = records.indices.last { records[index].peakHR = repPeak }
        } else if !nudged {
            nudged = true
            nudgeSpeed()
        }

        if let goAt {
            if clock >= goAt {
                if let index = records.indices.last { records[index].recoverSeconds = Int(t.rounded()) }
                enter(.work, at: clock)
            }
            return
        }

        let lead = Double(plan.leadSeconds)
        let reading = bpm != nil && plan.recoverBelow != nil
        if reading { sawHeartRate = true }
        let down = reading && (bpm ?? 999) < (plan.recoverBelow ?? 0)
        let capped = t >= Double(plan.recoverMaxSeconds) - lead

        if down, t >= Double(plan.recoverMinSeconds) - lead {
            slowStreak = 0
            callNextRun(at: clock, heartRateDown: true)
        } else if !sawHeartRate, t >= Double(plan.recoverTimedSeconds) - lead {
            callNextRun(at: clock, heartRateDown: false)
        } else if capped {
            guard reading else {
                callNextRun(at: clock, heartRateDown: false)
                return
            }
            // Heart rate still up at the cap. First time: an easier walk.
            // Second in a row: an easier run too. Third: the hard work is done.
            slowStreak += 1
            if let index = records.indices.last { records[index].slowRecovery = true }
            if slowStreak >= 3 {
                if let index = records.indices.last { records[index].recoverSeconds = Int(t.rounded()) }
                stoppedEarly = true
                enter(.cooldown, at: clock)
                return
            }
            if slowStreak == 2 {
                runMph = max(HIITPlanner.runRange.lowerBound, ((runMph - 0.3) * 10).rounded() / 10)
            }
            let easier = max(HIITPlanner.walkRange.lowerBound, ((walkMph - 0.5) * 10).rounded() / 10)
            let eased = easier < walkMph - 0.05
            walkMph = easier
            goAt = clock + Double(plan.leadSeconds)
            let run = PlanRunLines.speedText(runMph)
            say(eased
                ? String(localized: "Heart rate is still up. Run in \(plan.leadSeconds) seconds at \(run), then walk slower: \(PlanRunLines.speedText(easier)).")
                : String(localized: "Heart rate is still up. Run in \(plan.leadSeconds) seconds at \(run), then take the walk easy."))
        }
    }

    private func callNextRun(at clock: TimeInterval, heartRateDown: Bool) {
        guard let plan else { return }
        goAt = clock + Double(plan.leadSeconds)
        let speed = PlanRunLines.speedText(runMph)
        say(heartRateDown
            ? String(localized: "Heart rate's down. Run in \(plan.leadSeconds) seconds. Set the belt to \(speed).")
            : String(localized: "Run in \(plan.leadSeconds) seconds. Set the belt to \(speed)."))
    }

    /// Mid-session correction, from the third run on (the first two read
    /// low while heart rate catches up): small steps, bounded.
    private func nudgeSpeed() {
        guard let plan, records.count >= 2, let peak = records.last?.peakHR,
              let low = plan.workLow, let high = plan.workHigh else { return }
        var next = runMph
        if peak > high {
            next = max(plan.runMph - 0.9, runMph - 0.3)
        } else if peak < low - 4 {
            next = min(plan.runMph + 0.6, runMph + 0.2)
        }
        next = ((next * 10).rounded() / 10).clamped(HIITPlanner.runRange.lowerBound, HIITPlanner.runRange.upperBound)
        guard abs(next - runMph) > 0.05 else { return }
        let faster = next > runMph
        runMph = next
        say(faster
            ? String(localized: "Heart rate stayed under the zone. Next run a touch faster: \(PlanRunLines.speedText(next)).")
            : String(localized: "Heart rate went over the zone. Next run a touch easier: \(PlanRunLines.speedText(next))."),
            change: false)
    }

    // MARK: Phases

    private func enter(_ next: HIITPhase, at clock: TimeInterval) {
        guard let plan else { return }
        phase = next
        phaseStart = clock
        leadCued = false
        endCued = false
        goAt = nil
        nudged = false
        let walk = PlanRunLines.speedText(walkMph)
        switch next {
        case .warmWalk:
            say(String(localized: "HIIT. Warm up first: walk at \(walk) for \(plan.warmWalkSeconds / 60) minutes."))
        case .warmJog:
            say(String(localized: "Easy jog now: \(PlanRunLines.speedText(plan.jogMph)) for \(plan.warmJogSeconds / 60) minutes."))
        case .work:
            recentBpm = []
            repPeak = nil
            beltSamples = []
            say(String(localized: "Run. Rep \(records.count + 1) of \(plan.reps)."), interrupt: true)
        case .recover:
            sawHeartRate = false
            if LiveHeartRate.bpm != nil, let below = plan.recoverBelow, !explainedHeartRate {
                explainedHeartRate = true
                say(String(localized: "Walk at \(walk). I'll call the next run when your heart rate is under \(below)."), interrupt: true)
            } else {
                say(String(localized: "Walk. \(walk)."), interrupt: true)
            }
        case .cooldown:
            let minutes = plan.cooldownSeconds / 60
            say(stoppedEarly
                ? String(localized: "Your heart rate isn't coming down between runs, so that's the hard work done for today. Cool down: walk at \(walk) for \(minutes) minutes.")
                : String(localized: "Last run done. Cool down: walk at \(walk) for \(minutes) minutes."),
                interrupt: true)
        case .done:
            say(String(localized: "HIIT complete. Nice work. End the workout when you're ready."))
        }
    }

    private func publish(clock: TimeInterval, bpm: Int?, belt: Double?) {
        guard let plan else { return }
        let t = max(0, clock - phaseStart)
        var remaining: Int?
        var target = walkMph
        let lead = Double(plan.leadSeconds)
        var nextPhase: HIITPhase?
        var nextMph: Double?
        var low: Int?
        var high: Int?
        var led = false
        func left(_ seconds: Int) -> Int { max(0, Int((Double(seconds) - t).rounded(.up))) }

        switch phase {
        case .warmWalk:
            remaining = left(plan.warmWalkSeconds)
            nextPhase = .warmJog; nextMph = plan.jogMph
        case .warmJog:
            remaining = left(plan.warmJogSeconds)
            // The belt is being brought up to the run's speed by now.
            target = Double(plan.warmJogSeconds) - t <= lead ? runMph : plan.jogMph
            nextPhase = .work; nextMph = runMph
        case .work:
            remaining = left(plan.workSeconds)
            target = runMph
            low = plan.workLow; high = plan.workHigh
            let last = records.count + 1 >= plan.reps
            nextPhase = last ? .cooldown : .recover; nextMph = walkMph
        case .recover:
            high = plan.recoverBelow
            if let goAt {
                remaining = max(0, Int((goAt - clock).rounded(.up)))
                target = runMph
            } else if sawHeartRate || (bpm != nil && plan.recoverBelow != nil) {
                led = true
            } else {
                remaining = left(plan.recoverTimedSeconds)
            }
            nextPhase = .work; nextMph = runMph
        case .cooldown:
            remaining = left(plan.cooldownSeconds)
        case .done:
            remaining = 0
        }

        let rep = phase == .work ? records.count + 1 : (phase.isWarmup ? 0 : records.count)
        let next = HIITLive(
            phase: phase, rep: rep, reps: plan.reps, completedReps: records.count,
            remaining: remaining, elapsedInPhase: Int(t), targetMph: target,
            nextPhase: nextPhase, nextMph: nextMph, hrLow: low, hrHigh: high,
            bpm: bpm, beltMph: belt, heartRateLed: led, stoppedEarly: stoppedEarly,
            sessionPeakHR: records.compactMap(\.peakHR).max())
        if next != live { live = next }
    }

    // MARK: Voice

    /// Every cue lands on time, so each is forced past the voice's floor.
    /// Voice off: a buzz at each change, so a pocketed phone still marks it.
    private func say(_ text: String, change: Bool = true, interrupt: Bool = false) {
        line = text
        var spoken = false
        if RunPlanCoachMode.isOn {
            spoken = GhostCoach.shared.sayPlanLine(text, force: true, interrupt: interrupt)
        }
        lineWasSpoken = spoken
        if !spoken, change {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
    }
}
