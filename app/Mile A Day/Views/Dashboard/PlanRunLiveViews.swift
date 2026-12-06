import SwiftUI

// Run Plans v2 at run time, on the tracker: the start wizard's "Run plan"
// option, the live plan card, and the recap's grade row. All three live here,
// not in WorkoutTrackingView, whose body is at the type checker's limit; the
// tracker only places them. The pre-run check-in (`RunPlanPreRunView`) and
// the post-run grade screen (`RunPlanPostRunView`) are the plan screens'
// (Views/RunPlansV2/); these views only present them.

/// Accents for the plan card, readable on the tracker's red gradient.
enum PlanRunPalette {
    static let gold = Color(red: 1.0, green: 0.82, blue: 0.36)
    static let green = Color(red: 0.42, green: 0.92, blue: 0.55)
    static let blue = Color(red: 0.5, green: 0.78, blue: 1.0)
    static let orange = Color(red: 1.0, green: 0.62, blue: 0.3)
    static let panel = Color.black.opacity(0.3)

    static func tint(_ segment: PlanRunSegment, finished: Bool) -> Color {
        if finished { return green }
        switch segment.kind {
        case "work": return gold
        case "recover", "walk": return green
        case "warmup", "cooldown": return blue
        default: return segment.quotedPace == nil ? green : orange
        }
    }
}

// MARK: - Start wizard: Run plan

/// The mode step's "Run plan" option (Mile A Day+, a plan, a run planned
/// today). Opens the pre-run check-in; its Start arms the coach and goes.
/// A plan already armed from the plan screen ("Start today's run") skips the
/// check-in. Renders nothing when there's no plan run to offer.
struct PlanRunModeOption: View {
    let isRunning: Bool
    /// Arms nothing itself: the coach is armed when this fires.
    let onStart: () -> Void

    @ObservedObject private var store = RunPlanV2Store.shared
    @State private var showPreRun = false

    /// Today's plan day, when it can be run now. The server's `today` only
    /// counts when it IS today (a cached read after midnight is yesterday's).
    private var day: RunPlanV2Day? {
        guard isRunning, store.isPlus, let today = store.today,
              today.local_date == RunPlanV2Date.todayKey(), today.offersPlanRun else { return nil }
        return today
    }

    /// Kicks the plan read from the always-present Just Track It card: this
    /// one renders nothing (no lifecycle) until a plan is cached. Plus only,
    /// so a free account doesn't earn a 403 on every wizard.
    @MainActor
    static func refreshIfPlus() async {
        guard PlusStore.shared.isPlus else { return }
        await RunPlanV2Store.shared.refreshIfStale()
    }

    var body: some View {
        // The sheet hangs off a node that outlives the card: a check-in
        // proposal that turns today into a walk day (or anything else that
        // drops `day`) must not dismiss the check-in it came from.
        content
            .sheet(isPresented: $showPreRun) {
                NavigationStack {
                    // Its Start fires after the check-in's proposal was
                    // applied or kept, so the store's `today` is the final day.
                    RunPlanPreRunView(onStart: startFromPreRun)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Cancel") { showPreRun = false }
                            }
                        }
                }
                .madTypeCap(.madCardCap)
            }
    }

    @ViewBuilder
    private var content: some View {
        if let day {
            WizardOptionCard(
                leading: { WizardOptionGlyph(icon: "calendar", width: 46) },
                title: "Run plan",
                subtitle: subtitle(day),
                badge: "PLUS",
                accessory: { WizardOptionChevron() }
            ) {
                MADHaptics.tap()
                if PlanRunCoachV2.shared.armedDay?.date == day.local_date {
                    onStart()
                } else {
                    showPreRun = true
                }
            }
        } else if showPreRun {
            Color.clear.frame(height: 0)
        }
    }

    private func startFromPreRun() {
        // The check-in may have changed today (shorter, or a walk day). Only
        // a runnable day arms the coach; either way the runner asked to start,
        // so the run starts (an unarmed one is an ordinary tracked run).
        if let today = store.today, today.local_date == RunPlanV2Date.todayKey(), today.offersPlanRun {
            PlanRunCoachV2.shared.arm(day: today)
        } else {
            PlanRunCoachV2.shared.disarm()
        }
        showPreRun = false
        // After the sheet is gone, so the wizard's slide is seen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onStart() }
    }

    private func subtitle(_ day: RunPlanV2Day) -> String {
        let title = day.title ?? "Today's run"
        return title
    }
}

// MARK: - Live: the plan run screen

/// While a plan run is live this replaces the tracker's middle (mockup
/// /m/mad-run-plan-live-focus). Two pages, changed only by SWIPE, never a
/// small button mid-run: page 1 is read at a glance while the phone bounces
/// in a hand (what's left of this block, then each TARGET beside what you're
/// doing at the same size, then what's next; in the last 10 s of a block the
/// next block takes the middle), page 2 is what you'd read standing still.
/// Renders nothing unless a plan run is live.
struct PlanRunLivePager: View {
    /// The run's distance (miles) and clock, from the tracker.
    let miles: Double
    let time: String
    let paused: Bool

    private let coach = PlanRunCoachV2.shared
    @State private var page = 0

    var body: some View {
        if coach.status != nil {
            VStack(spacing: 8) {
                TabView(selection: $page) {
                    PlanRunGlancePage(miles: miles, time: time, paused: paused)
                        .tag(0)
                    PlanRunDetailsPage(miles: miles, time: time, paused: paused)
                        .tag(1)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                pageDots
            }
        }
    }

    private var pageDots: some View {
        HStack(spacing: 6) {
            ForEach(0..<2, id: \.self) { index in
                Capsule()
                    .fill(index == page ? Color.white : Color.white.opacity(0.35))
                    .frame(width: index == page ? 20 : 8, height: 8)
            }
        }
        .animation(.easeOut(duration: 0.2), value: page)
        .accessibilityElement()
        .accessibilityLabel(page == 0 ? Text("Run, page 1 of 2") : Text("Details, page 2 of 2"))
        .accessibilityHint(Text("Swipe left or right to change page"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: page = 1
            case .decrement: page = 0
            @unknown default: break
            }
        }
    }
}

// MARK: Left unit

/// How a distance block's "left" reads on the glance page; a tap on the big
/// number moves to the next. Remembered across blocks and runs.
enum PlanRunLeftUnit: String {
    case meters, distance, time

    static let storageKey = "planRunLeftUnitV1"

    var next: PlanRunLeftUnit {
        switch self {
        case .meters: return .distance
        case .distance: return .time
        case .time: return .meters
        }
    }
}

// MARK: Rows

/// One measure on the glance page: the target and what you're doing, side
/// by side at the same size, so the number to hold is as readable as your
/// own while running.
struct PlanRunTargetRow: Identifiable {
    enum Tone { case good, close, off, neutral }

    let id: String
    /// "PACE TARGET", "BELT SPEED TARGET", "HR TARGET · BPM".
    let title: String
    let target: String
    let targetUnit: String
    let you: String
    let youUnit: String
    /// "On pace", "21s slow", "Speed up", "In zone".
    let call: String
    let tone: Tone

    /// A range ("155–172") gets more of the row and drops its unit (the
    /// title carries it), so it can stay big.
    var isWide: Bool { target.count > 5 }

    var fill: Color {
        switch tone {
        case .good: return PlanRunPalette.green
        case .close: return PlanRunPalette.gold
        case .off: return PlanRunPalette.orange
        case .neutral: return Color.white.opacity(0.18)
        }
    }

    var spoken: String {
        String(localized: "\(title.capitalized) \(target) \(targetUnit). You \(you) \(youUnit), \(call).")
    }
}

/// Everything the live plan pages show, read off the coach for one status.
/// Values only: the views decide the sizes.
struct PlanRunLiveRead {
    let coach: PlanRunCoachV2
    let status: PlanRunStatus

    var segment: PlanRunSegment { status.segment }
    var tint: Color { PlanRunPalette.tint(segment, finished: status.finished) }

    // MARK: Timing

    /// The next block, in the last 10 s of this one, and the seconds left:
    /// the coach's own countdown (`PlanRunCoachV2.countdown`), which falls
    /// exactly a second a second once shown, the same clock the voice's
    /// "3", "2", "1" are timed from. 0 = due now (a distance block can end a beat late).
    var upNext: (segment: PlanRunSegment, seconds: Int)? {
        guard !status.finished, let next = status.next, let left = coach.countdown else { return nil }
        return (next, max(0, min(10, Int(left.rounded(.up)))))
    }

    /// The panel's number at `now`, from when the countdown reaches 0
    /// (`PlanRunCoachV2.countdownEndsAt`); nil = not known yet.
    func upNextSeconds(at now: Date) -> Int? {
        coach.countdownEndsAt.map { PlanRunCountdownClock.seconds(until: $0, now: now) }
    }

    // MARK: Words

    /// "INTERVAL 3 OF 5 · 400M", "RECOVER · JOG · 400M", "EASY RUN · 4 MI".
    var headerText: String {
        if status.finished { return String(localized: "PLAN DONE") }
        if coach.walkResumeUnder != nil { return String(localized: "WALK BREAK") }
        let length = PlanRunLines.short(segment).uppercased()
        let suffix = length.isEmpty ? "" : " · \(length)"
        switch segment.kind {
        case "warmup": return String(localized: "WARM UP\(suffix)")
        case "recover": return String(localized: "RECOVER · JOG\(suffix)")
        case "cooldown": return String(localized: "COOL DOWN\(suffix)")
        case "walk": return String(localized: "WALK\(suffix)")
        case "work":
            if status.workCount > 1, let n = status.workNumber {
                return String(localized: "INTERVAL \(n) OF \(status.workCount)\(suffix)")
            }
            return String(localized: "MAIN SET\(suffix)")
        default:
            // Zone 1 = a recovery block (the bottom of zone 2), so its lower
            // heart-rate range never reads as zone 2 (Dec 4 2026).
            if segment.zone == 1 { return String(localized: "RECOVERY RUN\(suffix)") }
            return segment.quotedPace == nil || coach.day?.isEasyDay == true
                ? String(localized: "EASY RUN\(suffix)") : String(localized: "STEADY\(suffix)")
        }
    }

    /// A distance block's "left" can be read in meters, miles (km) or time
    /// at the current pace; a tap on the number changes it.
    var canChangeLeftUnit: Bool {
        !status.finished && status.remainingSeconds == nil && status.remainingMiles != nil
    }

    /// The unit a distance block counts down in: the runner's pick, else
    /// meters under a mile and miles (km) from a mile up.
    func leftUnit(_ chosen: PlanRunLeftUnit?) -> PlanRunLeftUnit {
        chosen ?? ((segment.distanceMiles ?? 0) < 0.95 ? .meters : .distance)
    }

    /// The glance page's huge number, always counting DOWN: time left, or
    /// distance left (in `chosen`'s unit). Only an open-ended block counts up.
    func bigNumber(_ chosen: PlanRunLeftUnit?, at now: Date? = nil) -> (value: String, caption: String) {
        if status.finished { return ("Done", String(localized: "nice work")) }
        // A clock reading, from the wall clock when the run is moving.
        if let now {
            if status.remainingSeconds != nil || (status.remainingMiles != nil && leftUnit(chosen) == .time),
               let end = coach.blockEndsAt {
                let caption = status.remainingSeconds != nil
                    ? (segment.isWork ? String(localized: "left in this rep") : String(localized: "left"))
                    : String(localized: "left at your pace")
                return (PlanRunFormat.clock(PlanRunSteadyClock.seconds(from: now, to: end)), caption)
            }
            if status.remainingSeconds == nil, status.remainingMiles == nil, let start = coach.blockStartedAt {
                return (PlanRunFormat.clock(PlanRunSteadyClock.seconds(from: start, to: now)), String(localized: "so far"))
            }
        }
        if let seconds = status.remainingSeconds {
            return (PlanRunFormat.clock(seconds), segment.isWork ? String(localized: "left in this rep") : String(localized: "left"))
        }
        if let miles = status.remainingMiles {
            let left = max(0, miles)
            switch leftUnit(chosen) {
            case .meters:
                let meters = Int((left * 1609.344 / 10).rounded()) * 10
                return (meters.formatted(), String(localized: "m left"))
            case .distance:
                return (String(format: "%.2f", left.inDisplayUnit),
                        String(localized: "\(DistanceUnits.current.abbreviation) left"))
            case .time:
                guard let pace = coach.pace ?? segment.quotedPace, pace > 0 else {
                    return ("--:--", String(localized: "left at your pace"))
                }
                return (PlanRunFormat.clock(left * pace), String(localized: "left at your pace"))
            }
        }
        return (PlanRunFormat.clock(status.segmentSeconds), String(localized: "so far"))
    }

    /// The run's clock ("12:34", like the tracker's) from its wall-clock
    /// start; nil = not known (the tracker's own string is shown).
    func runClockText(at now: Date) -> String? {
        guard let start = coach.runStartedAt else { return nil }
        let total = Int(PlanRunSteadyClock.seconds(from: start, to: now))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// "Interval 3", "Jog", "Cool down".
    func name(of next: PlanRunSegment) -> String {
        switch next.kind {
        case "work":
            return status.workCount > 1 ? String(localized: "Interval \(status.upcomingWorkNumber)") : String(localized: "Main set")
        case "recover": return String(localized: "Jog")
        case "warmup": return String(localized: "Warm up")
        case "cooldown": return String(localized: "Cool down")
        case "walk": return String(localized: "Walk")
        default: return next.quotedPace == nil ? String(localized: "Easy") : String(localized: "Steady")
        }
    }

    /// The number a block asks you to hold: belt speed on a treadmill, else
    /// pace, else its heart-rate ceiling, else just the effort.
    enum TargetKind { case belt, pace, heartRate, effort }

    func target(of block: PlanRunSegment) -> (kind: TargetKind, label: String, value: String, unit: String) {
        if coach.onTreadmill, let mph = PlanRunLines.speed(of: block) {
            return (.belt, String(localized: "BELT TO"), PlanRunLines.speedNumber(mph), PlanRunLines.speedUnit)
        }
        if let pace = block.quotedPace {
            return (.pace, String(localized: "PACE"), PlanRunLines.paceClock(pace), DistanceUnits.current.paceSuffix)
        }
        if let high = block.hrHigh {
            return (.heartRate, String(localized: "HEART RATE UNDER"), "\(Int(high))", "bpm")
        }
        return (.effort, String(localized: "EFFORT"), block.isWalk ? String(localized: "Walk") : String(localized: "Easy"), "")
    }

    /// The NEXT strip: "Jog · 400m" and "10:30 /mi" / "belt 5.7 mph".
    var nextSummary: (title: String, target: String) {
        guard let next = status.next else {
            return status.finished ? (String(localized: "Keep going or end"), "")
                                   : (String(localized: "Finish"), String(localized: "last block"))
        }
        let length = PlanRunLines.short(next)
        let name = name(of: next)
        let goal = target(of: next)
        let goalText: String
        switch goal.kind {
        case .belt: goalText = String(localized: "belt \(goal.value) \(goal.unit)")
        case .effort: goalText = goal.value.lowercased()
        case .heartRate: goalText = String(localized: "HR under \(goal.value)")
        case .pace: goalText = "\(goal.value) \(goal.unit)"
        }
        return (length.isEmpty ? name : "\(name) · \(length)", goalText)
    }

    // MARK: Rows

    private var shownBpm: Double? { coach.latestHeartRate ?? coach.heartRate }
    var heartRateMissing: Bool { !status.finished && shownBpm == nil }

    /// Effort (belt or pace) and heart rate; heart rate first when the block
    /// is scored on it or the coach called a walk break.
    var rows: [PlanRunTargetRow] {
        guard !status.finished else { return [] }
        let effort = coach.onTreadmill ? beltRow : paceRow
        guard let heart = heartRow else { return [effort] }
        return segment.scoreBy == "hr" || coach.walkResumeUnder != nil ? [heart, effort] : [effort, heart]
    }

    /// The coach's moved target after a heart-rate call, s/mi.
    private var moved: Double? { coach.adjustedPace.flatMap { $0 > 0 ? $0 : nil } }

    private func movedTitle(_ what: String, plan: Double?) -> String? {
        guard let moved, let plan else { return nil }
        // The start-of-run climb: quicker until the heart rate is in the zone.
        if coach.climbing { return String(localized: "\(what) · TO REACH ZONE") }
        return moved > plan ? String(localized: "\(what) · EASED FOR HR") : String(localized: "\(what) · RAISED FOR HR")
    }

    /// The coach called a walk break: the effort target IS walking.
    private func walkRow(id: String, you: String, unit: String) -> PlanRunTargetRow {
        PlanRunTargetRow(id: id, title: String(localized: "COACH SAYS"), target: String(localized: "Walk"), targetUnit: "",
                         you: you, youUnit: unit, call: String(localized: "Walk break"), tone: .neutral)
    }

    private var paceRow: PlanRunTargetRow {
        let unit = DistanceUnits.current.paceSuffix
        let you = coach.pace.map(PlanRunLines.paceClock) ?? "--:--"
        if coach.walkResumeUnder != nil { return walkRow(id: "pace", you: you, unit: unit) }
        guard let target = moved ?? segment.quotedPace else {
            return PlanRunTargetRow(id: "pace", title: String(localized: "PACE"), target: String(localized: "Easy"), targetUnit: "",
                                    you: you, youUnit: unit,
                                    call: segment.isRecover ? String(localized: "Recovering") : String(localized: "Easy effort"),
                                    tone: .neutral)
        }
        let title = movedTitle(String(localized: "PACE"), plan: segment.quotedPace) ?? String(localized: "PACE TARGET")
        let band = segment.effectiveBand(adjusted: moved)
        let call: (String, PlanRunTargetRow.Tone)
        let short: (Double) -> String = { "\(max(1, Int($0.pacePerDisplayUnit.rounded())))s" }
        if let pace = coach.pace, let band {
            if pace < band.lowerBound {
                call = (String(localized: "\(short(band.lowerBound - pace)) fast"), .close)
            } else if pace > band.upperBound {
                // Scored on heart rate: easing off to stay in the zone is right.
                if segment.scoreBy == "hr", coach.heartRate != nil {
                    call = (String(localized: "HR leads"), .neutral)
                } else {
                    call = (String(localized: "\(short(pace - band.upperBound)) slow"), .off)
                }
            } else {
                call = (String(localized: "On pace"), .good)
            }
        } else {
            call = (String(localized: "Finding pace"), .neutral)
        }
        return PlanRunTargetRow(id: "pace", title: title, target: PlanRunLines.paceClock(target), targetUnit: unit,
                                you: you, youUnit: unit, call: call.0, tone: call.1)
    }

    private var beltRow: PlanRunTargetRow {
        let unit = PlanRunLines.speedUnit
        let movedMph = moved.map { (3600 / $0 * 10).rounded() / 10 }
        let you = coach.beltMph.map(PlanRunLines.speedNumber) ?? "--"
        if coach.walkResumeUnder != nil { return walkRow(id: "belt", you: you, unit: unit) }
        guard let target = movedMph ?? PlanRunLines.speed(of: segment) else {
            return PlanRunTargetRow(id: "belt", title: String(localized: "BELT SPEED"), target: String(localized: "Easy"), targetUnit: "",
                                    you: you, youUnit: unit, call: String(localized: "Your choice"), tone: .neutral)
        }
        let title = movedTitle(String(localized: "BELT"), plan: segment.quotedPace) ?? String(localized: "BELT SPEED TARGET")
        let call: (String, PlanRunTargetRow.Tone)
        if let belt = coach.beltMph {
            let diff = belt - target
            if abs(diff) < 0.15 {
                call = (String(localized: "On target"), .good)
            } else if diff < 0 {
                call = (String(localized: "Speed up"), .off)
            } else {
                call = (String(localized: "Slow down"), segment.isWork ? .close : .off)
            }
        } else {
            call = (String(localized: "Reading belt"), .neutral)
        }
        return PlanRunTargetRow(id: "belt", title: title, target: PlanRunLines.speedNumber(target), targetUnit: unit,
                                you: you, youUnit: unit, call: call.0, tone: call.1)
    }

    private var heartRow: PlanRunTargetRow? {
        guard let bpm = shownBpm else { return nil }
        let you = "\(Int(bpm.rounded()))"
        if let resume = coach.walkResumeUnder {
            let ready = bpm <= Double(resume)
            return PlanRunTargetRow(id: "hr", title: String(localized: "RUN AGAIN UNDER"), target: "\(resume)", targetUnit: "bpm",
                                    you: you, youUnit: "bpm",
                                    call: ready ? String(localized: "Run again") : String(localized: "Keep walking"),
                                    tone: ready ? .good : .neutral)
        }
        let floor = segment.hrLow
        let ceiling = segment.hrHigh
        let title: String
        let target: String
        if let floor, let ceiling, ceiling > floor {
            title = segment.zone == 1 ? String(localized: "HR RECOVERY · BPM")
                : segment.zone.map { String(localized: "HR ZONE \($0) · BPM") } ?? String(localized: "HR TARGET · BPM")
            target = "\(Int(floor))–\(Int(ceiling))"
        } else if let ceiling {
            title = String(localized: "HR · STAY UNDER")
            target = "\(Int(ceiling))"
        } else {
            return PlanRunTargetRow(id: "hr", title: String(localized: "HEART RATE"), target: String(localized: "Any"), targetUnit: "",
                                    you: you, youUnit: "bpm", call: String(localized: "No target"), tone: .neutral)
        }
        let call: (String, PlanRunTargetRow.Tone)
        if let ceiling, bpm > ceiling + 2 {
            call = (String(localized: "Ease off"), .off)
        } else if let ceiling, bpm >= ceiling - PlanRunCoachEngine.nearTop(segment) {
            call = (String(localized: "Near the top"), .close)
        } else if let floor, bpm < floor {
            // Any bpm under the floor: the screen never calls it in zone.
            call = (String(localized: "Below zone"), .close)
        } else {
            call = (floor != nil ? String(localized: "In zone") : String(localized: "Under"), .good)
        }
        return PlanRunTargetRow(id: "hr", title: title, target: target, targetUnit: "bpm",
                                you: you, youUnit: "bpm", call: call.0, tone: call.1)
    }

    /// No Watch: what the Bluetooth sensor (`HeartRateSensorLink`) is doing.
    private var sensorNote: String {
        let sensor = HeartRateSensorLink.shared
        guard let saved = sensor.saved else {
            return String(localized: "No heart rate. Cues use pace and feel.")
        }
        switch sensor.phase {
        case .connected: return String(localized: "Waiting for \(saved.name).")
        case .unauthorized, .bluetoothOff: return String(localized: "Bluetooth is off. Cues use pace and feel.")
        default: return String(localized: "Looking for \(saved.name). Is it sharing heart rate?")
        }
    }

    /// Why there's no bpm: the Watch link's state (`WatchWorkoutLink`).
    var noHeartRateNote: String {
        switch WatchWorkoutLink.shared.state {
        case .starting: return String(localized: "Connecting to your Watch.")
        case .connected: return String(localized: "Waiting for your Watch.")
        case .off, .unavailable: return sensorNote
        }
    }
}

// MARK: Page 1: glance

/// Read mid-stride: block + totals, the huge number, TARGET | YOU rows, NEXT.
/// In the last 10 s the next block takes the middle (`PlanRunUpNextPanel`).
/// Live numbers are fixed sizes derived from the page (like the tracker's
/// own distance and time), so Dynamic Type grows the labels only.
struct PlanRunGlancePage: View {
    let miles: Double
    let time: String
    let paused: Bool

    private let coach = PlanRunCoachV2.shared
    /// The runner's pick for distance blocks (`PlanRunLeftUnit`); "" = auto.
    @AppStorage(PlanRunLeftUnit.storageKey) private var leftUnitRaw = ""
    @AppStorage(RunPlanCoachMode.key) private var coachMode = true

    var body: some View {
        if let status = coach.status {
            let read = PlanRunLiveRead(coach: coach, status: status)
            GeometryReader { geo in
                let width = max(0, geo.size.width - 40)
                let fit = rowFit(read, width: width, height: geo.size.height)
                let number = fit.number
                let tight = fit.tight
                VStack(alignment: .leading, spacing: 10) {
                    header(read)
                    if let soon = read.upNext {
                        // Redrawn from the wall clock, so each number holds a
                        // whole second (the 1 Hz tick skipped or held them).
                        TimelineView(.periodic(from: .now, by: 0.1)) { context in
                            PlanRunUpNextPanel(read: read, next: soon.segment,
                                               seconds: read.upNextSeconds(at: context.date) ?? soon.seconds)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                        if let row = read.rows.first { nowLine(row) }
                    } else {
                        hero(read)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .transition(.opacity)
                        // One row at most: with the voice off it carries the
                        // way back to sound AND the line nobody spoke.
                        if !coachMode {
                            voiceOffRow(line: coach.line, lines: tight ? 1 : 2)
                        } else if !coach.lineWasSpoken, let line = coach.line {
                            unspoken(line, lines: tight ? 1 : 2)
                        }
                        ForEach(read.rows) { row in
                            PlanRunTargetRowView(row: row, width: width, number: number)
                        }
                        if read.heartRateMissing {
                            Label(read.noHeartRateNote, systemImage: "heart.slash")
                                .madFont(size: 12, weight: .bold, design: .rounded, maxScale: 1.3)
                                .foregroundColor(.white.opacity(0.65))
                                .lineLimit(tight ? 1 : 2)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                        }
                        nextStrip(read)
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: read.upNext != nil)
                .padding(.horizontal, 20)
                .padding(.bottom, 6)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            }
        }
    }

    /// The page is a fixed height (no scrolling mid-run), so the measure rows
    /// are sized from what's left once everything else on it and a readable
    /// hero are paid for. Without this a short page (small phone, treadmill
    /// row, two measures, a note) squeezed the hero to nothing and ran into
    /// the page dots. Out of the body: plain arithmetic the builder is slow on.
    private func rowFit(_ read: PlanRunLiveRead, width: CGFloat, height: CGFloat) -> (number: CGFloat, tight: Bool) {
        let rowCount = CGFloat(read.rows.count)
        guard rowCount > 0 else { return (34, false) }
        var chrome: CGFloat = 46 + 58 + 10 * rowCount   // header, next strip, gaps
        if !coachMode { chrome += 54 } else if !coach.lineWasSpoken, coach.line != nil { chrome += 34 }
        if read.heartRateMissing { chrome += 28 }
        let heroFloor: CGFloat = 104
        let perRow = (height - chrome - heroFloor) / rowCount
        // 48 pt at 320, ~54 at 375, ~64 at 440. A row is its number (line
        // height ~1.2×) plus ~40 pt of title and padding.
        let number = max(28, min(width * 0.16, (perRow - 40) / 1.2))
        return (number, perRow < 96)
    }

    // MARK: Header

    private func header(_ read: PlanRunLiveRead) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(read.headerText)
                    .madFont(size: 17, weight: .black, design: .rounded, maxScale: 1.2)
                    .tracking(0.5)
                    .foregroundColor(read.tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer(minLength: 6)
                if paused {
                    Text("PAUSED")
                        .madFont(size: 12, weight: .black, design: .rounded, maxScale: 1.2)
                        .tracking(1)
                        .foregroundColor(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.orange))
                        .fixedSize()
                } else {
                    // The run's clock from its wall-clock start, so it steps
                    // once a second like every other plan timer.
                    TimelineView(.periodic(from: .now, by: 0.25)) { context in
                        Text(verbatim: "\(miles.distanceFormatted) · \(read.runClockText(at: context.date) ?? time)")
                            .madFont(size: 13, weight: .bold, design: .rounded, maxScale: 1.2)
                            .monospacedDigit()
                            .foregroundColor(.white.opacity(0.65))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
            progress(read)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func progress(_ read: PlanRunLiveRead) -> some View {
        let status = read.status
        if status.workCount > 1 {
            HStack(spacing: 4) {
                ForEach(1...status.workCount, id: \.self) { n in
                    Capsule()
                        .fill(n <= status.workDone ? read.tint
                              : (status.segment.isWork && !status.finished && n == status.workNumber)
                              ? read.tint.opacity(0.55) : Color.white.opacity(0.2))
                        .frame(height: 6)
                }
            }
        } else {
            Capsule()
                .fill(Color.white.opacity(0.2))
                .frame(height: 6)
                .overlay(alignment: .leading) {
                    GeometryReader { bar in
                        Capsule()
                            .fill(read.tint)
                            .frame(width: bar.size.width * CGFloat(min(max(status.progress, 0), 1)))
                    }
                }
                .clipShape(Capsule())
                .animation(.linear(duration: 0.9), value: status.progress)
        }
    }

    // MARK: Hero

    private func hero(_ read: PlanRunLiveRead) -> some View {
        let chosen = PlanRunLeftUnit(rawValue: leftUnitRaw)
        let big = read.bigNumber(chosen)
        return GeometryReader { box in
            VStack(spacing: 2) {
                // Timers redraw from the wall clock (`PlanRunSteadyClock`):
                // a steady second a second, never the tick's jumps. Never
                // wider than ~80% of the page: "12:34" at full size used to
                // shrink only when it hit both margins.
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    Text(read.bigNumber(chosen, at: paused ? nil : context.date).value)
                        .font(.system(size: max(34, min(box.size.width * 0.34, (box.size.height - 30) * 0.8)),
                                      weight: .black, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                        .frame(maxWidth: box.size.width * 0.8)
                }
                Text(big.caption)
                    .madFont(size: 17, weight: .heavy, design: .rounded, maxScale: 1.3)
                    .foregroundColor(.white.opacity(0.75))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(width: box.size.width, height: box.size.height)
            .contentShape(Rectangle())
            // The whole number is the target (no small buttons mid-run).
            .onTapGesture {
                guard read.canChangeLeftUnit else { return }
                MADHaptics.tap()
                leftUnitRaw = read.leftUnit(chosen).next.rawValue
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(read.headerText.capitalized), \(big.value) \(big.caption)"))
        .accessibilityHint(read.canChangeLeftUnit ? Text("Double-tap to show meters, distance or time left") : Text(verbatim: ""))
        .accessibilityAction {
            guard read.canChangeLeftUnit else { return }
            leftUnitRaw = read.leftUnit(chosen).next.rawValue
        }
    }

    // MARK: Lines

    /// Voice muted or coach mode off: the plan's line, since nothing said it.
    private func unspoken(_ line: String, lines: Int = 2) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "text.bubble.fill")
                .madFont(size: 14, weight: .bold, maxScale: 1.3)
                .foregroundColor(PlanRunPalette.gold)
                .accessibilityHidden(true)
            Text(line)
                .madFont(size: 15, weight: .bold, design: .rounded, maxScale: 1.3)
                .foregroundColor(.white.opacity(0.92))
                .lineLimit(lines)
                .minimumScaleFactor(0.85)
                .id(line)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Only while the voice is off: the way back to sound without leaving
    /// the glance page (the full switch is on Details), with the coach's
    /// line beside it since nothing said it. One row, so it costs the page
    /// no more than the line alone did.
    private func voiceOffRow(line: String?, lines: Int) -> some View {
        Button {
            MADHaptics.tap()
            coachMode = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "speaker.slash.fill")
                    .madFont(size: 15, weight: .bold, maxScale: 1.15)
                    .foregroundColor(.black)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.orange))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    if let line {
                        Text(line)
                            .madFont(size: 15, weight: .bold, design: .rounded, maxScale: 1.3)
                            .foregroundColor(.white.opacity(0.92))
                            .lineLimit(lines)
                            .minimumScaleFactor(0.85)
                            .multilineTextAlignment(.leading)
                    }
                    Text("Voice off. Tap to turn on")
                        .madFont(size: line == nil ? 14 : 11, weight: .bold, design: .rounded, maxScale: 1.3)
                        .foregroundColor(.orange)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Turns the spoken coach on for this run.")
    }

    private func nextStrip(_ read: PlanRunLiveRead) -> some View {
        let next = read.nextSummary
        return HStack(spacing: 10) {
            Text("NEXT")
                .madFont(size: 12, weight: .black, design: .rounded, maxScale: 1.2)
                .tracking(1)
                .foregroundColor(.white.opacity(0.55))
                .fixedSize()
            Text(next.title)
                .madFont(size: 19, weight: .black, design: .rounded, maxScale: 1.2)
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            Text(next.target)
                .madFont(size: 15, weight: .heavy, design: .rounded, maxScale: 1.2)
                .monospacedDigit()
                .foregroundColor(.white.opacity(0.75))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 48)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(PlanRunPalette.panel))
        .accessibilityElement(children: .combine)
    }

    /// Under the up-next panel: this block's first measure, one line.
    private func nowLine(_ row: PlanRunTargetRow) -> some View {
        HStack(spacing: 10) {
            Text("NOW")
                .madFont(size: 12, weight: .black, design: .rounded, maxScale: 1.2)
                .tracking(1)
                .foregroundColor(.white.opacity(0.6))
                .fixedSize()
            Spacer(minLength: 4)
            Text(verbatim: "\(row.you) \(row.youUnit)")
                .madFont(size: 18, weight: .black, design: .rounded, maxScale: 1.2)
                .monospacedDigit()
                .foregroundColor(.white)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(row.call)
                .madFont(size: 13, weight: .black, design: .rounded, maxScale: 1.2)
                .foregroundColor(row.tone == .neutral ? .white : .black)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(row.fill))
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(PlanRunPalette.panel))
        .accessibilityElement(children: .combine)
    }
}

/// TARGET (white) | YOU (filled green / gold / orange), same number size.
struct PlanRunTargetRowView: View {
    let row: PlanRunTargetRow
    /// The row's full width (the page's width less its margins).
    let width: CGFloat
    /// The live-number size for this page.
    let number: CGFloat

    var body: some View {
        let inner = max(0, width - 12 - 8)
        HStack(spacing: 8) {
            half(title: row.title, value: row.target, unit: row.isWide ? "" : row.targetUnit, onFill: false)
                .frame(width: row.isWide ? inner * 0.6 : inner / 2, alignment: .leading)
            half(title: String(localized: "YOU · \(row.call.uppercased())"), value: row.you,
                 unit: row.isWide ? "" : row.youUnit, onFill: row.tone != .neutral)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(row.fill))
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(PlanRunPalette.panel))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(row.spoken))
    }

    private func half(title: String, value: String, unit: String, onFill: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .madFont(size: 11, weight: .black, design: .rounded, maxScale: 1.2)
                .tracking(0.8)
                .foregroundColor(onFill ? .black.opacity(0.65) : .white.opacity(0.7))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                // Live number: fixed size, like the tracker's own figures.
                Text(value)
                    .font(.system(size: number, weight: .black, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(onFill ? .black : .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                if !unit.isEmpty {
                    Text(unit)
                        .madFont(size: 13, weight: .heavy, design: .rounded, maxScale: 1.2)
                        .foregroundColor(onFill ? .black.opacity(0.6) : .white.opacity(0.7))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

/// The last 10 s of a block: the next block, in its own colour, as big as
/// the page's main numbers, so the change never arrives as a surprise.
struct PlanRunUpNextPanel: View {
    let read: PlanRunLiveRead
    let next: PlanRunSegment
    let seconds: Int

    var body: some View {
        let tint = PlanRunPalette.tint(next, finished: false)
        let name = read.name(of: next)
        let length = PlanRunLines.short(next)
        let goal = read.target(of: next)
        GeometryReader { box in
            let w = box.size.width
            let h = box.size.height
            let dial = min(64, max(44, h * 0.17))
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("NEXT IN")
                        .madFont(size: 18, weight: .black, design: .rounded, maxScale: 1.2)
                        .tracking(1)
                        .foregroundColor(tint)
                    Spacer(minLength: 8)
                    Text(verbatim: seconds > 0 ? "\(seconds)" : String(localized: "GO"))
                        .font(.system(size: dial * (seconds > 0 ? 0.52 : 0.36), weight: .black, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.black)
                        .frame(width: dial, height: dial)
                        .background(Circle().fill(seconds <= 3 ? PlanRunPalette.orange : tint))
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 0)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(name)
                        .font(.system(size: min(w * 0.18, h * 0.17), weight: .black, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    if !length.isEmpty {
                        Text(length)
                            .madFont(size: 22, weight: .heavy, design: .rounded, maxScale: 1.2)
                            .foregroundColor(.white.opacity(0.8))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                Text(goal.label)
                    .madFont(size: 13, weight: .black, design: .rounded, maxScale: 1.2)
                    .tracking(1)
                    .foregroundColor(.white.opacity(0.7))
                    .padding(.top, 4)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(goal.value)
                        .font(.system(size: min(w * 0.28, h * 0.27), weight: .black, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                    if !goal.unit.isEmpty {
                        Text(goal.unit)
                            .madFont(size: 22, weight: .heavy, design: .rounded, maxScale: 1.2)
                            .foregroundColor(.white.opacity(0.8))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(18)
            .frame(width: w, height: h, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(tint.opacity(0.16)))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(tint, lineWidth: 3))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Next in \(seconds) seconds: \(name) \(length). \(goal.label.capitalized) \(goal.value) \(goal.unit)"))
    }
}

// MARK: Page 2: details

/// Swiped to from the glance page: totals, the step list, how it should
/// feel, the coach's last line and the cue setting.
struct PlanRunDetailsPage: View {
    let miles: Double
    let time: String
    var paused = false

    private let coach = PlanRunCoachV2.shared
    @AppStorage(PlanRunCoachV2.fewerCuesKey) private var fewerCues = false
    @AppStorage(RunPlanCoachMode.key) private var coachMode = true

    var body: some View {
        if let status = coach.status {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(coach.day?.title.uppercased() ?? String(localized: "RUN PLAN"))
                        .madFont(size: 12, weight: .black, design: .rounded, maxScale: 1.3)
                        .tracking(1)
                        .foregroundColor(.white.opacity(0.7))
                        .lineLimit(2)
                    HStack(spacing: 8) {
                        tile(String(localized: "DISTANCE"), miles.distanceText, DistanceUnits.current.abbreviation)
                        // From the run's wall-clock start: a steady second a second.
                        TimelineView(.periodic(from: .now, by: 0.25)) { context in
                            tile(String(localized: "TIME"), runClock(at: context.date), "")
                        }
                        if let day = coach.day {
                            tile(String(localized: "BLOCK"), "\(min(status.index + 1, day.segments.count))", String(localized: "of \(day.segments.count)"))
                        }
                    }
                    if let day = coach.day, day.segments.count > 1 {
                        PlanRunLiveStepList(day: day, status: status, treadmill: coach.onTreadmill)
                    }
                    if let options = coach.changes, !options.isEmpty {
                        PlanRunChangeSection(options: options, treadmill: coach.onTreadmill)
                    }
                    if !status.finished {
                        card(title: String(localized: "HOW IT SHOULD FEEL"),
                             text: status.segment.feel ?? PlanRunLines.defaultFeel(status.segment, day: coach.day))
                    }
                    if let line = coach.line {
                        card(title: String(localized: "COACH"), text: line)
                    }
                    // The plan run's voice switch (the pre-run "Coach mode").
                    // The everyday Voice coach mute doesn't apply to a plan
                    // run, so this is the one control for its sound.
                    Toggle(isOn: Binding(get: { coachMode }, set: { on in
                        MADHaptics.tap()
                        coachMode = on
                        if !on { GhostCoach.shared.silenceCurrentLine() }
                    })) {
                        Label(coachMode ? String(localized: "Voice cues on") : String(localized: "Voice cues off"),
                              systemImage: coachMode ? "speaker.wave.2.fill" : "speaker.slash.fill")
                            .madFont(size: 15, weight: .bold, design: .rounded, maxScale: 1.4)
                            .foregroundColor(.white)
                    }
                    .tint(PlanRunPalette.gold)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(PlanRunPalette.panel))
                    Toggle(isOn: Binding(get: { fewerCues }, set: { on in
                        MADHaptics.tap()
                        fewerCues = on
                        PlanRunCoachV2.setFewerCues(on)
                    })) {
                        Text("Fewer voice cues")
                            .madFont(size: 15, weight: .bold, design: .rounded, maxScale: 1.4)
                            .foregroundColor(.white)
                    }
                    .tint(PlanRunPalette.gold)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(PlanRunPalette.panel))
                    if coach.onTreadmill {
                        Label("You set the belt. The app reads it and never changes it.", systemImage: "info.circle")
                            .madFont(size: 12, weight: .medium, design: .rounded, maxScale: 1.4)
                            .foregroundColor(.white.opacity(0.6))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func runClock(at now: Date) -> String {
        guard !paused, let start = coach.runStartedAt else { return time }
        let total = Int(PlanRunSteadyClock.seconds(from: start, to: now))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func tile(_ title: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .madFont(size: 10, weight: .black, design: .rounded, maxScale: 1.3)
                .tracking(1)
                .foregroundColor(.white.opacity(0.55))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 24, weight: .black, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if !unit.isEmpty {
                    Text(unit)
                        .madFont(size: 11, weight: .heavy, design: .rounded, maxScale: 1.2)
                        .foregroundColor(.white.opacity(0.6))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(PlanRunPalette.panel))
        .accessibilityElement(children: .combine)
    }

    private func card(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .madFont(size: 10, weight: .black, design: .rounded, maxScale: 1.3)
                .tracking(1)
                .foregroundColor(.white.opacity(0.55))
            Text(text)
                .madFont(size: 14, weight: .medium, design: .rounded)
                .foregroundColor(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(PlanRunPalette.panel))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Live: change this run

/// On the Details page while a plan run is live: Add strides, Fast finish,
/// Go longer, Cut it short (flexible-plan contract §6, only what today's
/// server `limits` allow). Big full-width buttons, since they're hit while
/// moving; each asks one confirm in place, then the coach announces it and
/// both pages take the new blocks (`PlanRunCoachV2.applyChange`).
struct PlanRunChangeSection: View {
    let options: PlanRunChangeOptions
    let treadmill: Bool

    @State private var pending: PlanRunChange?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("CHANGE THIS RUN")
                .madFont(size: 10, weight: .black, design: .rounded, maxScale: 1.3)
                .tracking(1)
                .foregroundColor(.white.opacity(0.55))
                .lineLimit(1)
            if let pending {
                confirm(pending)
            } else {
                choices
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(PlanRunPalette.panel))
        .animation(.easeInOut(duration: 0.2), value: pending)
        // A choice that's no longer on offer (the block ended) drops its confirm.
        .onChange(of: options) { _, fresh in
            if let pending, !Self.offered(pending, in: fresh) { self.pending = nil }
        }
    }

    // MARK: Choices

    @ViewBuilder
    private var choices: some View {
        if let stride = options.stride {
            choice(String(localized: "Add strides"),
                   detail: String(localized: "4 × \(Self.seconds(stride)) quick, 1 min jog between, after this block"),
                   icon: "bolt.fill") { pick(.addStrides) }
        }
        if let tempo = options.fastFinish {
            choice(String(localized: "Fast finish"),
                   detail: String(localized: "Last \(Self.length(tempo)) at \(target(tempo))"),
                   icon: "flame.fill") { pick(.fastFinish) }
        }
        if !options.longer.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Go longer")
                    .madFont(size: 16, weight: .black, design: .rounded, maxScale: 1.3)
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(longerWhere)
                    .madFont(size: 12, weight: .bold, design: .rounded, maxScale: 1.3)
                    .foregroundColor(.white.opacity(0.65))
                    .madBodyLines(2)
                HStack(spacing: 8) {
                    ForEach(options.longer, id: \.self) { extra in
                        Button {
                            pick(.goLonger(miles: extra))
                        } label: {
                            Text(Self.extraText(extra))
                                .madFont(size: 20, weight: .black, design: .rounded, maxScale: 1.3)
                                .monospacedDigit()
                                .foregroundColor(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.14)))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Go longer, add \(Self.extraText(extra))"))
                    }
                }
            }
            .padding(.vertical, 4)
        }
        if options.cutShort {
            choice(String(localized: "Cut it short"),
                   detail: String(localized: "End the plan after this block"),
                   icon: "flag.checkered") { pick(.cutShort) }
        }
    }

    private func choice(_ title: String, detail: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(PlanRunPalette.gold)
                    .frame(width: 26)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .madFont(size: 17, weight: .black, design: .rounded, maxScale: 1.3)
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(detail)
                        .madFont(size: 12, weight: .bold, design: .rounded, maxScale: 1.3)
                        .foregroundColor(.white.opacity(0.65))
                        .madBodyLines(2)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.14)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    // MARK: Confirm

    private func confirm(_ change: PlanRunChange) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(question(change))
                .madFont(size: 18, weight: .black, design: .rounded, maxScale: 1.3)
                .foregroundColor(.white)
                .madBodyLines(3)
            Button {
                MADHaptics.success()
                let applied = PlanRunCoachV2.shared.applyChange(change)
                if !applied { MADHaptics.warning() }
                pending = nil
            } label: {
                Text(yes(change))
                    .madFont(size: 18, weight: .black, design: .rounded, maxScale: 1.3)
                    .foregroundColor(.black)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(PlanRunPalette.gold))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                MADHaptics.tap()
                pending = nil
            } label: {
                Text("Cancel")
                    .madFont(size: 17, weight: .heavy, design: .rounded, maxScale: 1.3)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.14)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func pick(_ change: PlanRunChange) {
        MADHaptics.tap()
        pending = change
    }

    private func question(_ change: PlanRunChange) -> String {
        switch change {
        case .addStrides:
            return String(localized: "Add 4 strides after this block?")
        case .fastFinish:
            guard let tempo = options.fastFinish else { return String(localized: "Fast finish?") }
            return options.fastFinishInCurrent
                ? String(localized: "Run the last \(Self.length(tempo)) of this block at \(target(tempo))?")
                : String(localized: "Run the last \(Self.length(tempo)) of your last steady block at \(target(tempo))?")
        case .goLonger(let miles):
            return String(localized: "Add \(Self.extraText(miles)) to \(longerName)?")
        case .cutShort:
            return String(localized: "End the plan after this block?")
        }
    }

    private func yes(_ change: PlanRunChange) -> String {
        switch change {
        case .addStrides: return String(localized: "Yes, add strides")
        case .fastFinish: return String(localized: "Yes, fast finish")
        case .goLonger(let miles): return String(localized: "Yes, add \(Self.extraText(miles))")
        case .cutShort: return String(localized: "Yes, end after this block")
        }
    }

    // MARK: Words

    private var longerName: String {
        if options.longerInCurrent { return String(localized: "this block") }
        if options.longerBlock?.isCooldown == true { return String(localized: "the cool down") }
        return String(localized: "your last easy block")
    }

    private var longerWhere: String {
        if options.longerInCurrent { return String(localized: "More on this block") }
        if options.longerBlock?.isCooldown == true { return String(localized: "More on the cool down") }
        return String(localized: "More on your last easy block")
    }

    /// Belt speed on a treadmill, else pace.
    private func target(_ block: PlanRunSegment) -> String {
        if treadmill, let mph = PlanRunLines.speed(of: block) {
            return "\(PlanRunLines.speedNumber(mph)) \(PlanRunLines.speedUnit)"
        }
        if let pace = block.quotedPace {
            return "\(PlanRunLines.paceClock(pace)) \(DistanceUnits.current.paceSuffix)"
        }
        return String(localized: "tempo effort")
    }

    /// "0.75 mi" / "1.21 km" / "5:00".
    private static func length(_ block: PlanRunSegment) -> String {
        if block.isDistanceBased, let miles = block.distanceMiles { return miles.distanceFormatted }
        return PlanRunFormat.clock(block.durationSeconds ?? 0)
    }

    /// "20 s".
    private static func seconds(_ block: PlanRunSegment) -> String {
        String(localized: "\(Int((block.durationSeconds ?? 20).rounded())) s")
    }

    /// "+0.5 mi" / "+0.8 km", one decimal in the display unit.
    static func extraText(_ miles: Double) -> String {
        String(format: "+%.1f %@", miles.inDisplayUnit, DistanceUnits.current.abbreviation)
    }

    private static func offered(_ change: PlanRunChange, in options: PlanRunChangeOptions) -> Bool {
        switch change {
        case .addStrides: return options.stride != nil
        case .fastFinish: return options.fastFinish != nil
        case .goLonger(let miles): return options.longer.contains(miles)
        case .cutShort: return options.cutShort
        }
    }
}

// MARK: - Live: the step list

/// On the plan run's Details page: the day's steps. Finished steps are folded and
/// ticked; the current block and the two after it are spelled out one by one
/// ("NOW 400 m at 7.5 mph", "NEXT 200 m at 5.0 mph") so the runner knows
/// whether the fast or the slow part is coming, even inside a "Repeat 4×";
/// everything later stays grouped, as on the plan screen (`PlanRunSteps`).
struct PlanRunLiveStepList: View {
    let day: PlanRunDay
    let status: PlanRunStatus
    let treadmill: Bool

    @AppStorage("planRunLiveStepsHidden") private var hidden = false

    private enum Mark: Equatable {
        case done, now, next, then, later
    }

    private struct Row: Identifiable {
        let id: String
        let number: Int
        let mark: Mark
        let text: String
        let detail: String?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("STEPS")
                    .madFont(size: 10, weight: .black, design: .rounded, maxScale: 1.3)
                    .tracking(1)
                    .foregroundColor(.white.opacity(0.5))
                Spacer(minLength: 6)
                Button {
                    MADHaptics.tap()
                    hidden.toggle()
                } label: {
                    Text(hidden ? "Show" : "Hide")
                        .madFont(size: 12, weight: .heavy, design: .rounded, maxScale: 1.3)
                        .foregroundColor(.white.opacity(0.75))
                        .frame(minWidth: 44, minHeight: 28, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hidden ? "Show steps" : "Hide steps")
            }
            if !hidden {
                ForEach(rows) { row in rowView(row) }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(PlanRunPalette.panel))
    }

    private var rows: [Row] {
        let segments = day.segments
        let current = status.finished ? segments.count : status.index
        let window = current..<min(current + 3, segments.count)
        var out: [Row] = []
        for (n, step) in PlanRunSteps.group(segments).enumerated() {
            let number = n + 1
            let span = step.positions
            if span.upperBound <= current {
                out.append(Row(id: "d\(n)", number: number, mark: .done, text: grouped(step), detail: nil))
                continue
            }
            if span.lowerBound >= window.upperBound {
                out.append(Row(id: "l\(n)", number: number, mark: .later, text: grouped(step), detail: nil))
                continue
            }
            let period = max(1, step.pattern.count)
            for position in span where window.contains(position) {
                let segment = segments[position]
                let mark: Mark = position == current ? .now : (position == current + 1 ? .next : .then)
                var detail = PlanRunSteps.name(segment, dayKind: day.kind)
                if step.isRepeat {
                    detail += " · rep \((position - span.lowerBound) / period + 1) of \(step.count)"
                }
                out.append(Row(id: "p\(position)", number: number, mark: mark,
                               text: PlanRunSteps.line(segment, treadmill: treadmill), detail: detail))
            }
            // The rest of a repeat past the spelled-out window, still grouped.
            if step.isRepeat, span.upperBound > window.upperBound {
                let left = (window.upperBound..<span.upperBound).filter { ($0 - span.lowerBound) % period == 0 }.count
                if left > 0 {
                    let parts = step.pattern.map { PlanRunSteps.line($0, treadmill: treadmill) }.joined(separator: " + ")
                    out.append(Row(id: "r\(n)", number: number, mark: .later,
                                   text: left == 1 ? "1 more: \(parts)" : "\(left) more: \(parts)", detail: nil))
                }
            }
        }
        return out
    }

    /// "Repeat 4×: 400 m at 7.5 mph + 200 m at 5.0 mph" / "1 mi at 6.3 mph".
    private func grouped(_ step: PlanRunStep) -> String {
        let parts = step.pattern.map { PlanRunSteps.line($0, treadmill: treadmill) }.joined(separator: " + ")
        return step.isRepeat ? "Repeat \(step.count)×: \(parts)" : parts
    }

    private func rowView(_ row: Row) -> some View {
        let live = row.mark == .now || row.mark == .next || row.mark == .then
        return HStack(alignment: .center, spacing: 8) {
            badge(row)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.text)
                    .madFont(size: live ? 16 : 14, weight: row.mark == .now ? .black : .heavy, design: .rounded, maxScale: 1.4)
                    .foregroundColor(row.mark == .done ? .white.opacity(0.5) : .white)
                    .strikethrough(row.mark == .done, color: .white.opacity(0.5))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                if let detail = row.detail {
                    Text(detail)
                        .madFont(size: 11, weight: .heavy, design: .rounded, maxScale: 1.3)
                        .foregroundColor(.white.opacity(0.6))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            Spacer(minLength: 4)
            if let tag = tag(row.mark) {
                Text(tag)
                    .madFont(size: 11, weight: .black, design: .rounded, maxScale: 1.3)
                    .foregroundColor(row.mark == .now ? PlanRunPalette.gold : .white.opacity(0.6))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spoken(row))
    }

    private func badge(_ row: Row) -> some View {
        ZStack {
            Circle().fill(row.mark == .done ? PlanRunPalette.green
                          : row.mark == .now ? PlanRunPalette.gold : Color.white.opacity(0.15))
            if row.mark == .done {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .black))
                    .foregroundColor(.black)
            } else {
                Text("\(row.number)")
                    .font(.system(size: 11, weight: .black, design: .rounded))
                    .foregroundColor(row.mark == .now ? .black : .white)
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }

    private func tag(_ mark: Mark) -> String? {
        switch mark {
        case .now: return "NOW"
        case .next: return "NEXT"
        case .then: return "THEN"
        case .done, .later: return nil
        }
    }

    private func spoken(_ row: Row) -> String {
        let lead: String
        switch row.mark {
        case .done: lead = "Done, step \(row.number)"
        case .now: lead = "Now, step \(row.number)"
        case .next: lead = "Next"
        case .then: lead = "Then"
        case .later: lead = "Step \(row.number)"
        }
        return [lead, row.text, row.detail].compactMap { $0 }.joined(separator: ", ")
    }
}

// MARK: - Recap: the plan grade

/// On the recap of a plan run: "Grading your plan run" until the workout
/// syncs and the phone's segment stats are uploaded, then the grade, which
/// opens `RunPlanPostRunView` (opened once on its own when the grade lands
/// while the recap is up). Renders nothing for any other workout.
struct PlanRunRecapCard: View {
    let workoutId: String

    private let coach = PlanRunCoachV2.shared
    @State private var showPostRun = false
    @State private var autoOpened = false

    private var run: PlanRunCoachV2.FinishedRun? {
        guard let run = coach.finishedRun, run.workoutId == workoutId else { return nil }
        return run
    }

    var body: some View {
        if let run {
            Button {
                MADHaptics.tap()
                showPostRun = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "calendar.badge.checkmark")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(PlanRunPalette.gold)
                        .frame(width: 34)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("RUN PLAN")
                            .madFont(size: 10, weight: .heavy, design: .rounded, maxScale: 1.3)
                            .tracking(0.8)
                            .foregroundColor(.white.opacity(0.6))
                        Text(headline(run))
                            .madFont(size: 15, weight: .semibold, design: .rounded)
                            .foregroundColor(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 8)
                    if run.state == .waiting {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white.opacity(0.7))
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.12)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onChange(of: run.state) { _, state in
                if case .graded = state, !autoOpened {
                    autoOpened = true
                    showPostRun = true
                }
            }
            .sheet(isPresented: $showPostRun) {
                // It polls for the grade itself, so it opens fine while
                // the upload is still on its way.
                NavigationStack {
                    RunPlanPostRunView(workoutId: workoutId, onDone: { showPostRun = false })
                }
                .madTypeCap(.madCardCap)
            }
        }
    }

    private func headline(_ run: PlanRunCoachV2.FinishedRun) -> String {
        switch run.state {
        case .waiting: return "Grading \(run.title)…"
        case .graded(let score):
            if let score { return "Plan grade \(score) of 100 · See how you did" }
            return "See how you did"
        case .serverGrades: return "Your grade shows once this run syncs"
        }
    }
}
