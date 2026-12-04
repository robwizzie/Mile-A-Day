import AVFoundation
import AudioToolbox
import Combine
import Foundation

/// The voice in your ear during a workout.
///
/// It exists because the delta chip is unreadable while you're actually
/// running: the phone is in a pocket or a strap, and the one thing you want to
/// know — am I ahead or behind — is the one thing you can't check without
/// breaking stride. So the run says it out loud.
///
/// Design rules, in the order they matter:
///
///  - **Say little.** A coach that talks constantly gets muted, and a muted
///    coach helps nobody. There is a hard floor between lines, milestones fire
///    once each, and a loss at the finish stays silent — the same rule the
///    celebration follows, because being told you lost isn't coaching.
///  - **Never stop the music.** The session ducks (`.duckOthers`) rather than
///    interrupting, and it is only ACTIVE while an utterance is in flight —
///    holding it open for a whole workout would leave the user's music quiet
///    the entire time.
///  - **Every line is also text.** `lastLine` is published so the tracking
///    screen can show what was said, which is what makes this usable with the
///    volume down or the coach off.
///
/// Two lifetimes, and keeping them apart is what lets the coach outlive the
/// race: `isActive` is the WORKOUT (started at the first step, ended at Finish)
/// and `isRacing` is the GHOST (ends the moment the target distance is
/// crossed). Folding them together is what used to make the coach go silent at
/// exactly one mile — the split, pace and interval lines below all belong to
/// the workout, so mile 2, 3 and 4 keep getting called.
final class GhostCoach: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = GhostCoach()

    /// User preference. Default ON — most people want it, and it announces
    /// itself in the first ten seconds so it's easy to find and turn off.
    static let enabledKey = "ghostCoachEnabledV1"
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }
    static func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: enabledKey)
    }

    /// How often the coach calls out distance + pace, in miles. 0 turns the
    /// interval line off without silencing splits, milestones or the race.
    ///
    /// `object(forKey:)` rather than `double(forKey:)` on purpose: the latter
    /// reads an unset key as 0, which is a real setting here (off), so an
    /// untouched install would come up with the feature disabled.
    static let intervalKey = "coachIntervalMilesV1"
    /// No 1.0 option: the per-mile split already fires on every whole mile and
    /// re-anchors this marker, so "every 1 mile" would be indistinguishable
    /// from "off" — a setting that visibly does nothing is worse than one that
    /// isn't offered.
    static let intervalChoices: [Double] = [0, 0.1, 0.25, 0.5]
    static var intervalMiles: Double {
        UserDefaults.standard.object(forKey: intervalKey) as? Double ?? 0.5
    }
    static func setIntervalMiles(_ miles: Double) {
        UserDefaults.standard.set(miles, forKey: intervalKey)
    }

    /// The most recent line, for the on-screen echo. Cleared by `stop()`.
    @Published private(set) var lastLine: String?

    /// Whether a call is up right now, for the tracking screen's echo — so a
    /// coach that has gone quiet reads as "buzzing instead" rather than
    /// broken. Mirrors `callIsUp`, which is what `say` actually asks.
    @Published private(set) var isOnCall = false

    private let synthesizer = AVSpeechSynthesizer()

    /// Call detection uses NO CallKit, on purpose. China's MIIT requires
    /// CallKit to be deactivated in every app on the China App Store, and
    /// App Review rejected 1.2.07 TWICE under Guideline 5 — the second time
    /// against a build that only created a `CXCallObserver` off the China
    /// storefront. Review judges the BINARY (linking CallKit is enough), so a
    /// runtime region gate does not pass. Never `import CallKit` again.
    ///
    /// What replaces it is the audio ROUTE, which AVFoundation reports with
    /// no entitlement: the phone at your ear (`.builtInReceiver`) and
    /// Bluetooth earbuds in their two-way call profile (`.bluetoothHFP` —
    /// music plays over A2DP) are both what a call looks like, and they cover
    /// the two ways people actually take a call mid-walk. Speakerphone and
    /// wired headphones read the same as music and are invisible to it; there
    /// the coach talks over the call, as it did before detection existed.
    /// A false positive (a voice memo, dictation on AirPods) only costs a
    /// buzz instead of a sentence, so the heuristic errs toward it.
    private var routeObserver: NSObjectProtocol?

    /// How much a line is worth interrupting for.
    ///
    /// The floor adapts because a race decided by three seconds deserves more
    /// talk than a rout: a fixed interval either nags during a blowout or goes
    /// quiet exactly when it matters.
    enum Urgency {
        /// Lead changes, milestones, a close race — the moments worth hearing.
        case high
        /// Effort nudges in a race that isn't close.
        case normal

        var floor: TimeInterval {
            switch self {
            case .high: return 15
            case .normal: return 40
            }
        }
    }

    /// Where you stand against the goal pace, with a dead band so a stride's
    /// worth of drift doesn't get announced.
    enum PaceState {
        case ahead
        case on
        case behind

        var spoken: String {
            switch self {
            case .ahead: return "You're now ahead of pace."
            case .on: return "You're now on pace."
            case .behind: return "You're now behind pace."
            }
        }
    }

    private var ghostName = "your ghost"
    /// A Run Plans session is live (`PlanRunCoachV2`): it owns the pace talk,
    /// so the distance/pace metronome stands down. `planKeepsSplits` (easy
    /// and long days) keeps the mile splits and milestones; a structured
    /// session drops them so they can't land on top of a countdown.
    private var planModeActive = false
    private var planKeepsSplits = true
    /// Whether lines are SPOKEN right now. On a plan run the voice follows
    /// Coach mode (`RunPlanCoachMode`, the pre-run toggle and the live
    /// page's switch), not the everyday mute: someone who keeps ordinary
    /// walks quiet still asked for a coached run, and the plan page has no
    /// `enabledKey` control to undo the mute with.
    private var voiceOn: Bool { planModeActive ? RunPlanCoachMode.isOn : Self.isEnabled }
    /// The GHOST is live — lead changes, chase lines, the verdict.
    private var isRacing = false
    /// The WORKOUT is live — splits, intervals, pace state. Outlives the race.
    private var isActive = false
    private var lastSpokeAt = Date.distantPast
    private var firedMilestones: Set<String> = []
    /// Nil until the first meaningful delta — the first few steps are noise.
    private var wasAhead: Bool?

    /// The distance the goal is stated over: the race distance when a ghost is
    /// armed, else the day's goal. Milestones are FRACTIONS of this, so they
    /// still mean something over a 5K.
    private var targetDistance: Double = 1.0
    /// Seconds per mile the goal implies. Nil when nothing was targeted, which
    /// is what silences the ahead/behind lines rather than inventing a pace.
    private var goalPace: Double?

    /// Seeded from the first sample, never from zero: the coach can be started
    /// mid-workout (a re-entered tracker, a mid-run ghost arm), and counting
    /// from 0 would announce every mile already run in one breath.
    private var hasSeededProgress = false
    private var lastMileCompleted = 0
    private var lastMileClock: TimeInterval = 0
    private var lastIntervalMark: Double = 0
    private var paceState: PaceState?
    /// A line the floor refused, waiting for its turn. See `hold(_:urgency:)`.
    private var pendingLine: (text: String, urgency: Urgency, expires: Date)?
    /// True when the runner actually CHOSE the distance (an armed ghost),
    /// false when it's just the day's goal standing in. Only an explicit
    /// choice earns the turnaround cue — half of a 1-mile daily goal is not
    /// the halfway point of a 6-mile run.
    private var targetIsExplicit = false

    private override init() {
        super.init()
        synthesizer.delegate = self
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshCallState()
        }
        refreshCallState()
    }

    /// Re-reads the route for the tracking screen's echo. `say` asks
    /// `callIsUp` fresh at the moment it speaks, so this only drives the UI.
    private func refreshCallState() {
        let up = callIsUp
        DispatchQueue.main.async {
            if self.isOnCall != up { self.isOnCall = up }
        }
    }

    /// A call is "up" while the system audio route is a call route — see
    /// `routeObserver` for which routes and what that misses.
    private var callIsUp: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains {
            $0.portType == .builtInReceiver || $0.portType == .bluetoothHFP
        }
    }

    // MARK: - Lifecycle

    /// Start the coach for a workout.
    ///
    /// `ghostSeconds` nil means there is no ghost — the coach still calls
    /// splits, intervals and the halfway turnaround, which is the whole point
    /// of it being a coach rather than a scoreboard.
    func start(
        ghostName: String,
        isRun: Bool,
        ghostSeconds: Double?,
        targetDistance: Double = 1.0
    ) {
        refreshCallState()
        // Started muted or not, the coach runs: muting only stops the VOICE
        // (`say`), so it can be turned back on mid-workout and pick up where
        // the workout is, with every line on screen meanwhile.
        self.ghostName = ghostName
        self.targetDistance = max(targetDistance, 0.1)
        isActive = true
        isRacing = ghostSeconds != nil
        lastSpokeAt = .distantPast
        firedMilestones = []
        wasAhead = nil
        hasSeededProgress = false
        lastMileCompleted = 0
        lastMileClock = 0
        lastIntervalMark = 0
        paceState = nil
        pendingLine = nil
        targetIsExplicit = ghostSeconds != nil
        goalPace = ghostSeconds.map { $0 / self.targetDistance }

        guard let ghostSeconds else { return }
        // The brief. A target in the abstract is hard to run to; a per-mile
        // pace is a number you can actually check yourself against, and over
        // anything longer than a mile it's the only one that travels.
        if self.targetDistance > 1.01, let goalPace {
            // `formatClock`, not `formatSeconds`: the latter is mm:ss and
            // renders a half marathon target as "117:59".
            say(
                "Racing \(ghostName). \(BestEffortStore.formatClock(ghostSeconds)) "
                    + "for \(milesSpoken(self.targetDistance)) — \(paceText(goalPace)).",
                force: true
            )
        } else {
            let quarter = ghostSeconds / 4
            say(
                "Racing \(ghostName). \(BestEffortStore.formatSeconds(ghostSeconds)) "
                    + "for the mile — \(BestEffortStore.formatSeconds(quarter)) a quarter.",
                force: true
            )
        }
    }

    /// Everything the coach needs, sampled at one instant.
    ///
    /// A struct rather than loose arguments because the lines are only honest
    /// if the figures agree with each other — `delta` and `recentPace` read
    /// from the same tick, so the coach can't say "slipping" off a stale pace
    /// while quoting a fresh delta.
    struct Sample {
        /// Miles so far — `liveDistance`, the same number the ring shows.
        let distance: Double
        /// Race clock in seconds (moving time outdoors).
        let raceClock: TimeInterval
        /// Seconds ahead(+)/behind(−), the SAME figure the chip renders. Nil
        /// once the race is decided, or when none was armed.
        let delta: TimeInterval?
        /// The ghost's total time over the target distance. Nil when no ghost.
        let ghostSeconds: Double?
        /// Pace over roughly the last minute, seconds/mile. Nil when the
        /// runner has gone quiet — the coach must then say nothing about
        /// effort rather than guess.
        let recentPace: Double?
        /// The distance the goal is stated over. Defaults to the mile so every
        /// existing caller keeps its meaning.
        var targetDistance: Double = 1.0
        /// Miles toward the DAY'S GOAL — this walk plus everything already
        /// banked today, the figure the ring and the Live Activity's "Daily:"
        /// line both show. Nil falls back to `distance`, which is only ever
        /// right on a day whose first workout this is.
        ///
        /// It exists because "your goal" is a statement about the DAY and
        /// every other number here is about this workout. Measuring the goal
        /// against the workout told someone who had already banked 0.52 mi,
        /// and had just crossed the mile on their second walk, that they were
        /// "half way to your goal" — over a ring reading 100%.
        var goalProgress: Double?

        init(
            distance: Double,
            raceClock: TimeInterval,
            delta: TimeInterval?,
            ghostSeconds: Double?,
            recentPace: Double?,
            targetDistance: Double = 1.0,
            goalProgress: Double? = nil
        ) {
            self.distance = distance
            self.raceClock = raceClock
            self.delta = delta
            self.ghostSeconds = ghostSeconds
            self.recentPace = recentPace
            self.targetDistance = targetDistance
            self.goalProgress = goalProgress
        }

        /// Seconds per mile needed over what's left to finish level with the
        /// ghost. Pure arithmetic — no curve lookup, because the finish line
        /// is a fixed distance and the ghost's total is a fixed time.
        var requiredPace: Double? {
            guard let ghostSeconds else { return nil }
            let remaining = targetDistance - distance
            guard remaining > 0.02 else { return nil }
            let budget = ghostSeconds - raceClock
            guard budget > 0 else { return nil }
            return budget / remaining
        }

        /// Average pace for everything run so far. The honest fallback when
        /// there's no recent-pace derivative to quote.
        var averagePace: Double? {
            guard distance > 0.05, raceClock > 30 else { return nil }
            let pace = raceClock / distance
            // A workout ADOPTED mid-run (relaunch recovery) restarts the
            // moving clock at zero while `liveDistance` carries the miles
            // already run, so the first samples imply an impossible pace.
            // Bounded rather than trusted: "0 minute pace" is not a thing to
            // say out loud, and it would resolve as wildly ahead of goal.
            guard pace > 180, pace < 3600 else { return nil }
            return pace
        }
    }

    /// Called from the tracker's existing 1 Hz tick — no timer of its own.
    ///
    /// Ordered by what a runner most wants to hear, and every branch that
    /// speaks RETURNS: two lines in one breath is how a coach gets muted.
    func update(_ sample: Sample) {
        // Not gated on the mute: the markers must keep moving while it's
        // off, or unmuting would announce a split from a mile ago.
        guard isActive else { return }

        // The target is LATCHED at `start()` and never re-read from the tick.
        // The tracker is a fullScreenCover whose @State dies every time the
        // user peeks at the dashboard, taking `raceGhost` with it — so the
        // sample's target silently falls back to the day's goal mid-race.
        // Re-scaling here moved every milestone with it: "Three quarters." at
        // 0.75 mi of a 5K, a quarter of the way in.
        //
        // Losing the ghost that way also means the finish can never be
        // detected (the tracker bails on a nil ghost), so a race that loses
        // its ghost is over as far as the coach is concerned — otherwise
        // `isRacing` stays true forever and `standing()`/`chaseLine()` return
        // empty strings that get spoken as a line of pure whitespace.
        if isRacing, sample.ghostSeconds == nil {
            isRacing = false
            wasAhead = nil
        }

        // A held line beats a new one: it was worth saying, the floor is the
        // only reason it wasn't, and everything held here is still true.
        if let pending = pendingLine {
            if Date() >= pending.expires {
                pendingLine = nil
            } else if say(pending.text, urgency: pending.urgency) {
                pendingLine = nil
                return
            }
        }

        // Adopt wherever the run already is, silently. Only the FIRST sample
        // takes this path, so nothing below can fire for ground already covered.
        guard hasSeededProgress else {
            hasSeededProgress = true
            lastMileCompleted = Int(sample.distance)
            lastMileClock = sample.raceClock
            // Snapped to the interval grid, like `intervalLine` itself does:
            // seeding at the raw distance put every later callout off-grid
            // until the next whole mile re-anchored it.
            let interval = Self.intervalMiles
            lastIntervalMark = interval > 0
                ? (sample.distance / interval).rounded(.down) * interval
                : sample.distance
            // Milestones already behind the runner are not news. `start()`
            // clears `firedMilestones` (a fresh workout must get its halfway),
            // but the coach is also started MID-RUN — relaunch recovery, a
            // re-entered tracker — and this seed used to leave the set empty,
            // so the first tick found "half" unfired at 0.98 mi and said
            // "Half way to your goal." twelve strides from the finish. In a
            // race it was worse: quarter, half and three-quarters queued up
            // one floor-window apart.
            // Measured the same way the lines are: a walk started on a day
            // whose goal is ALREADY met seeds every milestone as behind, and
            // the coach says nothing about a goal there is nothing left to
            // say about.
            let seedMeasure = goalMeasure(sample)
            for milestone in Self.milestones
            where seedMeasure >= milestone.fraction * targetDistance {
                firedMilestones.insert(milestone.id)
            }
            return
        }

        // A lead CHANGE is the most useful thing to hear, so it outranks
        // everything else — while there is still a race to lead.
        if isRacing, let delta = sample.delta {
            // Under 2 seconds either way is inside the noise — calling it a
            // lead would have the coach flip-flopping every few strides.
            let ahead = delta >= 2
            let behind = delta <= -2
            if ahead || behind {
                if let was = wasAhead, was != ahead {
                    say(
                        ahead
                            ? "You're ahead of \(ghostName) by \(seconds(delta)). \(holdLine(sample))"
                            : "\(ghostName.capitalizedFirst) is up by \(seconds(delta)). \(chaseLine(sample))",
                        urgency: .high
                    )
                    wasAhead = ahead
                    return
                }
                if wasAhead == nil { wasAhead = ahead }
            }
        }

        // A completed mile is the headline of any run, so it is the one line
        // allowed past the floor: it carries two numbers you can't reconstruct
        // later (that mile's split, and the average it moved).
        // A structured plan session (intervals, tempo): the plan coach owns
        // every line. Seeded above, so nothing fires late if it ends.
        if planModeActive, !planKeepsSplits { return }

        if let mileLine = mileSplitLine(sample) {
            // HELD rather than forced. Winning a one-mile race speaks the
            // verdict on the very tick that crosses the mile, so forcing put
            // two lines in one breath and flooring it dropped the split
            // entirely — on exactly the run the runner most wants it. A split
            // is still true fifteen seconds later, so it waits its turn.
            hold(mileLine, urgency: .high)
            return
        }

        // Fractions of the TARGET, not of a mile — over a 5K the useful
        // halfway is 1.55 miles, and it's the one a there-and-back turns on.
        // Not on a plan run: "Half way" / "Last stretch" measure the DAY's
        // goal, which means nothing in the middle of the plan's session (the
        // plan card shows the session's own progress).
        if !planModeActive, let milestoneLine = milestoneLine(sample) {
            hold(milestoneLine, urgency: .high)
            return
        }

        // Crossing between ahead / on / behind the goal pace. Hysteresis in
        // `resolvedPaceState` is what keeps this from narrating every stride.
        if let stateLine = paceStateLine(sample) {
            hold(stateLine, urgency: .high)
            return
        }

        // The metronome: where you are and how fast, every N miles.
        //
        // `.high` because the CADENCE IS THE USER'S CHOICE — at 0.1 mi and a
        // 6:00 pace a callout is due every 36 seconds, and the 40-second
        // normal floor would have silently eaten every other one. Not held:
        // "you're at 1.25 miles" stops being true almost immediately, and the
        // next one is never far away.
        if !planModeActive, let intervalLine = intervalLine(sample) {
            say(intervalLine, urgency: .high)
            return
        }

        // Effort. This is the line that makes it a coach rather than a
        // scoreboard, and it's the one that needs a real pace derivative —
        // silence is correct when `recentPace` is nil.
        if isRacing, let delta = sample.delta, let effort = effortLine(sample) {
            say(effort, urgency: closeRace(delta) ? .high : .normal)
        }
    }

    // MARK: - Lines

    /// "Mile 2. 8 oh 5. Average 8 oh 9."
    ///
    /// Fires on the whole mile only, and re-anchors the interval marker so the
    /// two lines can't stack up a stride apart.
    private func mileSplitLine(_ sample: Sample) -> String? {
        let mile = Int(sample.distance)
        guard mile > lastMileCompleted, mile >= 1 else { return nil }
        // More than one boundary since the last look means the ticks that
        // should have called mile 2 never ran (a backgrounded run, a long
        // dashboard peek). The elapsed time then covers BOTH miles, so
        // reporting it as this mile's split would be a made-up number —
        // re-anchor silently instead.
        let skippedAMile = mile - lastMileCompleted > 1
        let split = sample.raceClock - lastMileClock
        lastMileCompleted = mile
        lastMileClock = sample.raceClock
        lastIntervalMark = Double(mile)
        // A split needs a clock that actually ran. A workout adopted mid-run,
        // or a mile crossed while the clock was frozen, has nothing to report.
        guard !skippedAMile, split > 1, let average = sample.averagePace else { return nil }
        return "Mile \(mile). \(clockText(split)). Average \(paceText(average))."
    }

    /// What the milestones are measured against.
    ///
    /// A RACE is run over this workout, so its fractions are the workout's.
    /// The day's goal is not: it is a fact about the whole day, and the walk
    /// in progress may be the second or third of them. Reading the workout
    /// there is what made "half way to your goal" arrive on a day already
    /// past its mile.
    private func goalMeasure(_ sample: Sample) -> Double {
        targetIsExplicit ? sample.distance : (sample.goalProgress ?? sample.distance)
    }

    /// Quarter / half / three-quarter / last stretch, as fractions of the
    /// target. Only the halfway line fires when there's no ghost — the others
    /// are race furniture, and a plain run doesn't need a countdown.
    private func milestoneLine(_ sample: Sample) -> String? {
        let measure = goalMeasure(sample)
        for milestone in Self.milestones {
            let at = milestone.fraction * targetDistance
            guard measure >= at else { continue }
            guard !firedMilestones.contains(milestone.id) else { continue }
            guard isRacing || milestone.id == "half" else { continue }
            firedMilestones.insert(milestone.id)
            if milestone.id == "half" {
                // The turnaround cue is the whole reason this one is spoken on
                // a plain run — but it is only honest when the runner SAID how
                // far they were going. Against a bare 1-mile daily goal it
                // would tell someone half a mile into a six-mile run to turn
                // around, so that case gets the goal framing instead.
                guard targetIsExplicit else { return "Half way to your goal." }
                let head = "Half way. \(milesSpoken(sample.distance)). Turn around if you're heading back."
                return isRacing ? "\(head) \(standing(sample.delta))" : head
            }
            return "\(milestone.label) \(standing(sample.delta)) \(chaseLine(sample))"
        }
        return nil
    }

    /// Announce only TRANSITIONS, and only once the run is long enough for an
    /// average to mean anything.
    private func paceStateLine(_ sample: Sample) -> String? {
        guard let goalPace, let average = sample.averagePace else { return nil }
        guard sample.distance >= 0.25 else { return nil }
        let resolved = resolvedPaceState(average: average, goal: goalPace)
        // The FIRST resolution is a reading, not a transition — "you're now
        // behind pace" as the opening line describes a change that never
        // happened. Seed it silently and announce only real crossings.
        guard let previous = paceState else {
            paceState = resolved
            return nil
        }
        guard resolved != previous else { return nil }
        paceState = resolved
        return resolved.spoken
    }

    /// Dead band plus hysteresis: inside 6 seconds a mile is "on pace", and it
    /// takes 10 to claim a side. Without the gap between those two numbers a
    /// runner hovering on the boundary gets narrated every few strides.
    private func resolvedPaceState(average: Double, goal: Double) -> PaceState {
        let drift = average - goal
        if drift <= -10 { return .ahead }
        if drift >= 10 { return .behind }
        if abs(drift) <= 6 { return .on }
        // The 6–10 band is the hysteresis gap: hold whatever we already were.
        // With NO prior state it must name the side it is actually on —
        // defaulting to `.on` told a runner sitting eight seconds a mile down
        // that they were on pace.
        if let paceState { return paceState }
        return drift < 0 ? .ahead : .behind
    }

    /// "You're at 1.25 miles, running at 8 12 pace."
    ///
    /// Prefers the recent-pace derivative — that's the number that answers "am
    /// I running well RIGHT NOW" — and falls back to the average rather than
    /// going silent, since the whole line is about where you are.
    private func intervalLine(_ sample: Sample) -> String? {
        let interval = Self.intervalMiles
        guard interval > 0 else { return nil }
        guard sample.distance >= lastIntervalMark + interval else { return nil }
        // Snap to the interval grid rather than to where the tick happened to
        // land, or a slow GPS second permanently offsets every later call.
        lastIntervalMark = (sample.distance / interval).rounded(.down) * interval
        guard let pace = sample.recentPace ?? sample.averagePace else { return nil }
        return "You're at \(milesSpoken(sample.distance)), running at \(paceText(pace))."
    }

    /// Fading or holding, judged against what it currently takes to win.
    ///
    /// Only speaks when the gap is big enough to act on: telling someone
    /// they're two seconds per mile off is noise, and being told to push when
    /// you're already pushing is worse than silence.
    private func effortLine(_ sample: Sample) -> String? {
        guard let recent = sample.recentPace, let required = sample.requiredPace
        else { return nil }
        // Enough of the target is left that a correction is still possible.
        let progress = sample.distance / targetDistance
        guard progress >= 0.15, progress <= 0.92 else { return nil }

        let drift = recent - required
        if drift > 20 {
            return "You're slipping. \(paceText(required)) to take it back."
        }
        if drift < -20, (sample.delta ?? 0) > 0 {
            return "That's the pace. You're pulling away."
        }
        return nil
    }

    /// What it takes from here, when that's still a real question.
    private func chaseLine(_ sample: Sample) -> String {
        guard let required = sample.requiredPace else { return "" }
        return "\(paceText(required)) to win."
    }

    private func holdLine(_ sample: Sample) -> String {
        guard sample.requiredPace != nil else { return "" }
        return "Hold it."
    }

    /// A race decided by a handful of seconds deserves more talk than a rout.
    private func closeRace(_ delta: TimeInterval) -> Bool { abs(delta) < 6 }

    /// The verdict, spoken once. A loss stays silent by design.
    ///
    /// Ends the RACE and nothing else: the coach keeps calling splits and pace
    /// for as long as the workout runs, which is what makes a goal pace set
    /// over one mile still useful on mile four.
    func finish(won: Bool, marginSeconds: TimeInterval) {
        guard isRacing else { return }
        isRacing = false
        wasAhead = nil
        guard won else { return }
        say("You beat \(ghostName) by \(seconds(marginSeconds)). Nice.", force: true)
    }

    // MARK: - Run plan mode

    /// `PlanRunCoachV2` turns this on for a plan run and off at its end.
    func setPlanMode(_ on: Bool, keepsSplits: Bool) {
        planModeActive = on
        planKeepsSplits = keepsSplits
    }

    /// A plan line, through the same voice, call-buzz, floor and on-screen
    /// echo as every other line. `force` is for segment changes and
    /// countdowns, which have to land on time; corrections respect the floor.
    /// `interrupt` cuts off whatever is mid-sentence ("3, 2, 1, go" can't
    /// queue behind a split). Returns false when the floor held it back.
    @discardableResult
    func sayPlanLine(_ line: String, force: Bool, interrupt: Bool = false) -> Bool {
        // The caller already checked Coach mode, the plan run's own voice
        // switch, so the everyday mute doesn't apply here.
        if interrupt, synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        return say(line, urgency: .high, force: force, ignoringMute: true)
    }

    func stop() {
        isRacing = false
        isActive = false
        planModeActive = false
        planKeepsSplits = true
        firedMilestones = []
        wasAhead = nil
        hasSeededProgress = false
        lastMileCompleted = 0
        lastMileClock = 0
        lastIntervalMark = 0
        paceState = nil
        pendingLine = nil
        targetIsExplicit = false
        goalPace = nil
        synthesizer.stopSpeaking(at: .immediate)
        DispatchQueue.main.async { self.lastLine = nil }
        deactivateSession()
    }

    // MARK: - Lines

    private struct Milestone {
        let id: String
        let fraction: Double
        let label: String
    }

    private static let milestones: [Milestone] = [
        Milestone(id: "quarter", fraction: 0.25, label: "Quarter of the way."),
        Milestone(id: "half", fraction: 0.5, label: "Half way."),
        Milestone(id: "threequarter", fraction: 0.75, label: "Three quarters."),
        Milestone(id: "last", fraction: 0.9, label: "Last stretch."),
    ]

    private func standing(_ delta: TimeInterval?) -> String {
        guard let delta else { return "" }
        if delta >= 2 { return "\(seconds(delta)) ahead." }
        if delta <= -2 { return "\(seconds(delta)) behind." }
        return "Dead even."
    }

    /// "8:05" — the WRITTEN form, because every line is also text.
    ///
    /// This used to return "8 oh 5", the form the synthesizer needs, and that
    /// string went to the screen as well as the speaker — so a 20:03 split was
    /// printed on the tracking screen as "20 oh 3". `Self.spokenForm` now does
    /// that translation at the one point a line becomes audio, which lets this
    /// build for the eye.
    private func clockText(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds.rounded()))
        let minutes = whole / 60
        let secs = whole % 60
        // Read bare (a mile split), so this one has to be plural-correct:
        // "Mile 2. 8 minutes." `paceText` never routes an exact-minute value
        // here — it has its own "8 minute pace" phrasing — so the two can't
        // disagree.
        if secs == 0 { return "\(minutes) minute\(minutes == 1 ? "" : "s")" }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// "8:40 pace".
    private func paceText(_ secondsPerMile: Double) -> String {
        let whole = max(0, Int(secondsPerMile.rounded()))
        if whole % 60 == 0 { return "\(whole / 60) minute pace" }
        return "\(clockText(secondsPerMile)) pace"
    }

    /// "1.25 miles" / "3 miles" — trailing zeros are noise to a synthesizer.
    private func milesSpoken(_ miles: Double) -> String {
        let rounded = (miles * 100).rounded() / 100
        if rounded == rounded.rounded() {
            let whole = Int(rounded)
            return "\(whole) mile\(whole == 1 ? "" : "s")"
        }
        // Trailing zero stripped: the DEFAULT interval is half a mile, so
        // every other callout lands on x.5 and "1.50 miles" is spoken
        // "one point five zero".
        var text = String(format: "%.2f", rounded)
        if text.hasSuffix("0") { text = String(text.dropLast()) }
        return "\(text) miles"
    }

    private func seconds(_ value: TimeInterval) -> String {
        let whole = max(1, Int(abs(value).rounded()))
        return whole == 1 ? "1 second" : "\(whole) seconds"
    }

    // MARK: - Speech

    /// Hold a line that the floor refused, and re-offer it on later ticks.
    ///
    /// Every producer commits its own "already said that" state BEFORE the
    /// floor gets a vote — `firedMilestones`, `lastMileCompleted`, `paceState`
    /// are all advanced by the function that builds the string. Without this,
    /// a line the floor suppressed was gone permanently: a pace transition
    /// three seconds after a milestone was recorded as announced and never
    /// spoken, which is precisely the "tell me every time it changes" the
    /// feature promises. Only lines that stay TRUE while they wait are held.
    private func hold(_ line: String, urgency: Urgency, holdFor: TimeInterval = 90) {
        if say(line, urgency: urgency) { return }
        pendingLine = (line, urgency, Date().addingTimeInterval(holdFor))
    }

    @discardableResult
    private func say(_ line: String, urgency: Urgency = .normal, force: Bool = false, ignoringMute: Bool = false) -> Bool {
        if !force, Date().timeIntervalSince(lastSpokeAt) < urgency.floor {
            return false
        }
        lastSpokeAt = Date()
        DispatchQueue.main.async { self.lastLine = line }

        // Muted still COUNTS as delivered: the line goes on screen, the floor
        // advances, and `hold` doesn't park it as pending. The on-screen echo
        // is the documented half of this feature ("works with the coach
        // switched off") — but `say` used to bail before publishing, so
        // muting silenced the text too, and with the text gone so did the
        // only mute button on the tracking screen. You could turn the coach
        // off mid-walk and have no way to turn it back on.
        guard ignoringMute || voiceOn else { return true }

        // On a call, buzz instead of talking. Reported by a user and
        // obviously right: the coach's whole audio path is a `.playback`
        // session with `.duckOthers`, so speaking a split does not just talk
        // over the conversation, it DUCKS the person on the other end for the
        // length of the sentence. Counts as delivered — the line is on screen
        // and the floor advances — so nothing is queued up to be shouted the
        // moment they hang up.
        if callIsUp {
            Self.buzz(urgency)
            return true
        }

        activateSession()
        let utterance = AVSpeechUtterance(string: Self.spokenForm(line))
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        // The session is activated with `.duckOthers` one line above, and the
        // duck ramps over ~200ms. Speaking into that ramp put the first
        // syllable underneath whatever the user is listening to, which reads
        // as the coach clipping its own words.
        utterance.preUtteranceDelay = 0.2
        utterance.postUtteranceDelay = 0
        utterance.voice = Self.preferredVoice
        synthesizer.speak(utterance)
        return true
    }

    /// The same line, rewritten for the synthesizer.
    ///
    /// The screen and the speaker want different strings for one thought: a
    /// 20:03 split is written "20:03" and READ ALOUD "twenty oh three". Using
    /// the spoken form for both is what printed "20 oh 3" on the tracking
    /// screen; using the written form for both makes the voice say "twenty
    /// colon zero three", or read it as two unrelated numbers, depending on
    /// which voice is installed. So the line is built for the eye and
    /// translated here — once, at the only point where it becomes audio.
    ///
    /// Only `M:SS` is rewritten. A colon is the one thing that never appears
    /// in a coach line for any other reason (distances are "1.25 miles",
    /// counts are "Mile 2"), so the pattern can't catch anything it shouldn't.
    private static func spokenForm(_ line: String) -> String {
        guard let regex = clockRegex else { return line }
        var out = ""
        var cursor = line.startIndex
        for match in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            guard
                let whole = Range(match.range, in: line),
                let first = Range(match.range(at: 1), in: line),
                let second = Range(match.range(at: 2), in: line)
            else { continue }
            let third = Range(match.range(at: 3), in: line).map { String(line[$0]) }
            out += line[cursor..<whole.lowerBound]
            out += Self.spokenClock(String(line[first]), String(line[second]), third)
            cursor = whole.upperBound
        }
        out += line[cursor...]
        return out
    }

    /// Reads the captured fields of `clockRegex`, which do not have fixed
    /// meanings — hence raw positional names rather than minutes/seconds.
    ///
    /// TWO fields is `M:SS`, a split or a pace: "8", "05" -> "8 oh 5". "oh" is
    /// what a person says for a leading zero, and it is the only reliable way
    /// to stop a synthesizer reading 8:05 as two separate numbers. Written
    /// down it looks like a typo, which is precisely why it may only exist on
    /// this side of the split.
    ///
    /// THREE is `H:MM:SS`, and the first field shifts from minutes to HOURS —
    /// the trap this signature exists to make obvious. It only ever comes from
    /// `BestEffortStore.formatClock`, i.e. a race target of an hour or more
    /// (the half-marathon ghost). Runner shorthand ("two oh seven eighteen")
    /// is ambiguous read aloud at that length, and this is one line at the
    /// start of a race rather than something repeated every mile, so it is
    /// spelled out in full instead.
    private static func spokenClock(_ first: String, _ second: String, _ third: String?) -> String {
        if let third {
            let hours = Int(first) ?? 0
            let minutes = Int(second) ?? 0
            let seconds = Int(third) ?? 0
            var parts = ["\(hours) hour\(hours == 1 ? "" : "s")"]
            if minutes > 0 { parts.append("\(minutes) minute\(minutes == 1 ? "" : "s")") }
            if seconds > 0 { parts.append("\(seconds) second\(seconds == 1 ? "" : "s")") }
            return parts.joined(separator: " ")
        }
        // Unreachable from clockText/paceText (both spell an exact minute out
        // in words), but a bare minute count is the right answer if it ever is.
        if second == "00" { return first }
        if second.hasPrefix("0") { return "\(first) oh \(second.dropFirst())" }
        return "\(first) \(second)"
    }

    private static let clockRegex = try? NSRegularExpression(
        pattern: #"\b(\d{1,3}):([0-5]\d)(?::([0-5]\d))?\b"#
    )

    /// Stop mid-sentence. Muting while the coach is talking has to shut it up
    /// NOW — waiting out the line it already started is the whole reason the
    /// user reached for the button.
    func silenceCurrentLine() {
        synthesizer.stopSpeaking(at: .immediate)
        deactivateSession()
    }

    /// The silent form of a line.
    ///
    /// `AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)`, not
    /// `MADHaptics`: `UIFeedbackGenerator` only fires for a FOREGROUND-active
    /// app, and this fires during a call with the phone in a pocket and the
    /// screen off — which is every time it will ever be used. The system
    /// vibration works from the background for a running app (ours is kept
    /// alive by the `location` background mode), needs no audio session, and
    /// so cannot duck the call it is being polite about.
    ///
    /// Two buzzes for the lines worth breaking stride for, one otherwise —
    /// chained on the completion rather than a guessed delay, so the pair
    /// reads as a pair on every device.
    private static func buzz(_ urgency: Urgency) {
        switch urgency {
        case .normal:
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        case .high:
            AudioServicesPlaySystemSoundWithCompletion(kSystemSoundID_Vibrate) {
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            }
        }
    }

    // MARK: - Voice

    /// The best voice actually installed for the user's language.
    ///
    /// This is what "why does it sound like a robot" was. The old line asked
    /// for `AVSpeechSynthesisVoice(language: Locale.current.identifier)`, and
    /// that argument is wrong twice over:
    ///
    ///  - `Locale.current.identifier` is an ICU identifier with an UNDERSCORE
    ///    ("en_US"); the initialiser wants BCP-47 ("en-US"). It therefore
    ///    returned nil on essentially every device and fell through to the
    ///    hardcoded `en-US` — so a British or Australian user was read to in
    ///    an American accent regardless.
    ///  - `AVSpeechSynthesisVoice(language:)` hands back the DEFAULT-quality
    ///    voice for that language, which is the small compact one shipped in
    ///    the OS image. That is the flat, buzzy voice people mean by "robotic";
    ///    the enhanced and premium voices are a different instrument.
    ///
    /// So: enumerate what's installed and take the best, preferring the user's
    /// exact region and falling back to any voice in the same language.
    /// Novelty voices (Bells, Bubbles, and friends) are excluded — they are
    /// default-quality, so a user who installed one for fun could otherwise
    /// have it picked as their coach — and so is Personal Voice, which is
    /// authorization-gated and far too personal to conscript by surprise.
    ///
    /// ## And that STILL shipped the Stephen Hawking voice
    ///
    /// Enhanced and premium voices are a ~100MB download from Settings that
    /// no API can start, and Siri's voices are not available to third-party
    /// apps at all — so on a stock iPhone EVERY candidate here is
    /// `.default` quality and the quality ranking above decides nothing. The
    /// whole choice fell through to the tie-break, which took the lowest
    /// identifier, and the identifier namespace sorts worst-first:
    ///
    ///     com.apple.eloquence.en-US.Eddy          ← picked
    ///     com.apple.speech.synthesis.voice.Fred
    ///     com.apple.ttsbundle.Samantha-compact
    ///     com.apple.voice.compact.en-US.Samantha
    ///
    /// Eloquence IS the DECtalk-lineage formant synth — the actual Stephen
    /// Hawking instrument, shipped on iOS 17+ as an accessibility voice, not
    /// flagged novelty, and therefore sailing through every filter above to
    /// win on the letter "e". MacinTalk's Fred is the same story one letter
    /// later. Meanwhile Samantha and Daniel — the modern voices that are
    /// preinstalled, sound fine, and cost nobody a download — sort last and
    /// could never be reached.
    ///
    /// So the FAMILY is ranked under quality: a downloaded enhanced voice
    /// still wins, but among the default-quality voices everyone actually
    /// has, the modern synthesizer beats the formant one. The legacy families
    /// are ranked to the bottom rather than filtered out, so a language whose
    /// only voice is one of them still gets read to.
    ///
    /// Computed once per process: the list doesn't change while the app runs
    /// unless the user leaves to download a voice, and `speechVoices()` is too
    /// heavy to call on every line.
    private static let preferredVoice: AVSpeechSynthesisVoice? = {
        let language = Locale.current.language
        let code = language.languageCode?.identifier ?? "en"
        // `language.region.map`, NOT `region?.identifier.map` — the latter maps
        // over the identifier's CHARACTERS and yields ["en-U", "en-S"].
        let regional: String? = language.region.map { "\(code)-\($0.identifier)" }

        func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
            switch voice.quality {
            case .premium: return 3
            case .enhanced: return 2
            default: return 1
            }
        }

        /// Which synthesizer built it — see the note above. Only consulted
        /// when two voices are the same quality, which on a stock device is
        /// all of them.
        func family(_ voice: AVSpeechSynthesisVoice) -> Int {
            let id = voice.identifier
            // The two legacy formant engines. Bottom of the pile: these are
            // what "robotic" means, and one of them was winning outright.
            if id.hasPrefix("com.apple.eloquence.") { return 0 }
            if id.hasPrefix("com.apple.speech.synthesis.voice.") { return 0 }
            // Siri-styled compacts. Genuinely good, but Apple withholds Siri
            // voices from third-party apps and these are the ones that go
            // missing when it does — usable, never preferred.
            if id.contains(".siri_") { return 1 }
            // The modern preinstalled voices: Samantha, Daniel, Karen, Moira
            // and the rest. This is the tier that makes the coach acceptable
            // with nothing downloaded, which is the whole point.
            if id.hasPrefix("com.apple.voice.") { return 3 }
            if id.hasPrefix("com.apple.ttsbundle.") { return 3 }
            // Something we don't recognise — a future family, or a
            // third-party synthesizer the user installed. Above the formant
            // engines, below the ones we've actually heard.
            return 2
        }

        let usable = AVSpeechSynthesisVoice.speechVoices().filter {
            !$0.voiceTraits.contains(.isNoveltyVoice)
                && !$0.voiceTraits.contains(.isPersonalVoice)
        }

        // Exact region first ("en-GB"), then the language at large ("en-*").
        // `identifier` breaks ties so the coach doesn't change voice between
        // launches when two voices are equally good.
        func best(_ matching: (AVSpeechSynthesisVoice) -> Bool) -> AVSpeechSynthesisVoice? {
            usable.filter(matching).max { a, b in
                if rank(a) != rank(b) { return rank(a) < rank(b) }
                if family(a) != family(b) { return family(a) < family(b) }
                // Same quality and same synthesizer: the lowest identifier
                // wins, so the coach keeps the same voice launch to launch.
                return a.identifier > b.identifier
            }
        }

        if let regional, let voice = best({ $0.language == regional }) { return voice }
        if let voice = best({ $0.language.hasPrefix(code + "-") }) { return voice }
        // Nothing in their language at all: the system default beats silence.
        return AVSpeechSynthesisVoice(language: "en-US")
    }()

    /// True when nothing better than a preinstalled voice is available.
    ///
    /// This is an OFFER, not a defect: since the family ranking above, a
    /// default-quality voice is Samantha or Daniel rather than a formant
    /// synth, and the coach sounds fine with nothing downloaded. Settings
    /// mentions the free upgrade; nowhere tells anyone the feature needs one,
    /// and the tracking screen — where you cannot act on it anyway — no
    /// longer says anything at all.
    static var usingBasicVoice: Bool {
        guard let voice = preferredVoice else { return true }
        return voice.quality == .default
    }

    /// Activated only around an utterance. `.duckOthers` lowers music instead
    /// of stopping it; `.mixWithOthers` keeps anything else playing alive.
    ///
    /// NOTE: for this to be audible with the phone LOCKED — i.e. for most of a
    /// real run — the app target needs `audio` in `UIBackgroundModes`. Without
    /// it, iOS silences the session on background and the coach only speaks
    /// while the screen is on.
    private func activateSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playback,
                mode: .voicePrompt,
                options: [.duckOthers, .mixWithOthers]
            )
            try session.setActive(true)
        } catch {
            // Never let audio setup break a workout — the on-screen line still
            // lands, which is the part that always works.
            print("[GhostCoach] audio session failed: \(error)")
        }
    }

    private func deactivateSession() {
        do {
            try AVAudioSession.sharedInstance()
                .setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            // Deactivation failing just means music stays ducked a moment
            // longer; not worth surfacing.
        }
    }

    // MARK: - AVSpeechSynthesizerDelegate

    func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        // Hand the audio back so the user's music comes straight back up.
        deactivateSession()
    }

    func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        deactivateSession()
    }
}

private extension String {
    /// "your best" → "Your best", for a line that starts with the ghost's name.
    var capitalizedFirst: String {
        guard let first else { return self }
        return String(first).uppercased() + dropFirst()
    }
}
