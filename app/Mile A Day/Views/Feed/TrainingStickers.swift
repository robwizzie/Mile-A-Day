import SwiftUI

// Stickers that show off a HIIT session or a run plan. Baked into the photo
// by `PostCanvas` like every other sticker (see PostStickers.swift): fixed
// sizes, nothing asynchronous. Their numbers come from `TrainingStickerFacts`,
// read once when the composer opens, so the bake can't disagree with the
// editor.

/// What the phone knows about the training behind the workout being posted.
/// nil parts are simply not offered in the tray.
struct TrainingStickerFacts: Equatable {
    struct HIIT: Equatable {
        /// Hard runs finished.
        var reps: Int
        var workSeconds: Int
        var runMph: Double
        /// Whole session, warm-up to cool-down.
        var minutes: Int
        /// This was the runner's Nth HIIT session.
        var number: Int
        /// Sessions in the 7 days up to and including this one.
        var thisWeek: Int
        /// Bar widths for the Intervals sticker, in seconds.
        var warmSeconds: Int
        var restSeconds: Int
        var coolSeconds: Int

        /// "6 × 1 min".
        var repsText: String {
            let length = workSeconds % 60 == 0
                ? String(localized: "\(workSeconds / 60) min")
                : String(localized: "\(workSeconds) s")
            return "\(reps) × \(length)"
        }
    }

    struct Plan: Equatable {
        /// "5K under 28:00", "Burn more calories".
        var goal: String
        var week: Int
        /// Only for a plan with a target date.
        var totalWeeks: Int?
        var weekRunsDone: Int
        var weekRunsPlanned: Int
        /// The plan day this workout completed, when it is one.
        var sessionTitle: String?
        var sessionMiles: Double?
        /// Days until the plan's target date, when it has one ahead of it.
        var daysToGoal: Int?
    }

    var hiit: HIIT?
    var plan: Plan?

    var isEmpty: Bool { hiit == nil && plan == nil }

    /// Read from the HIIT history (`HIITStore`) and the plan store. `start`
    /// and `end` are the posted workout's; without them the latest HIIT
    /// session of the last few hours stands in.
    @MainActor
    static func load(workoutId: String?, start: Date?, end: Date?, durationSeconds: Double?,
                     now: Date = Date()) -> TrainingStickerFacts {
        TrainingStickerFacts(hiit: hiit(start: start, end: end, durationSeconds: durationSeconds, now: now),
                             plan: plan(workoutId: workoutId, now: now))
    }

    private static func hiit(start: Date?, end: Date?, durationSeconds: Double?, now: Date) -> HIIT? {
        let sessions = HIITStore.load().sessions
        let index: Int?
        if let start {
            // The coach starts with the workout; allow for the countdown.
            let window = start.addingTimeInterval(-180)...(end ?? start.addingTimeInterval(3 * 3600))
            index = sessions.lastIndex { window.contains($0.date) }
        } else {
            index = sessions.lastIndex { now.timeIntervalSince($0.date) < 3 * 3600 && $0.date <= now }
        }
        guard let index, !sessions[index].reps.isEmpty else { return nil }
        let session = sessions[index]
        let shape = HIITPlan(reps: session.reps.count, runMph: session.runMph, walkMph: session.walkMph, maxHR: nil)
        let rests = session.reps.compactMap(\.recoverSeconds)
        let rest = rests.isEmpty ? shape.recoverTimedSeconds : rests.reduce(0, +) / rests.count
        let weekStart = session.date.addingTimeInterval(-7 * 86_400)
        let week = sessions[...index].filter { $0.date > weekStart }.count
        let fastest = session.reps.map(\.mph).max() ?? session.runMph
        return HIIT(
            reps: session.reps.count, workSeconds: shape.workSeconds, runMph: fastest,
            minutes: durationSeconds.map { Int(($0 / 60).rounded()) } ?? shape.estimatedMinutes,
            number: index + 1, thisWeek: week,
            warmSeconds: shape.warmWalkSeconds + shape.warmJogSeconds, restSeconds: max(20, rest),
            coolSeconds: shape.cooldownSeconds)
    }

    @MainActor
    private static func plan(workoutId: String?, now: Date) -> Plan? {
        let store = RunPlanV2Store.shared
        guard let plan = store.plan, let goal = plan.primaryGoal ?? plan.goals.first else { return nil }
        let week = store.week
        let runs = week.filter { $0.dayKind.isRun }
        var days = week
        if let today = store.today { days.append(today) }
        let session = workoutId.flatMap { id in
            days.first { $0.completed?.workout_ids.contains(id) ?? false }
        }
        let target = (plan.target_date ?? goal.target_date).flatMap(RunPlanV2Date.date(from:))
        let today = Calendar.current.startOfDay(for: now)
        var daysToGoal: Int?
        var totalWeeks: Int?
        if let target {
            let left = Calendar.current.dateComponents([.day], from: today, to: target).day ?? 0
            if left > 0 { daysToGoal = left }
            if let begin = plan.start_date.flatMap(RunPlanV2Date.date(from:)) {
                let span = Calendar.current.dateComponents([.day], from: begin, to: target).day ?? 0
                let weeks = Int((Double(span + 1) / 7).rounded(.up))
                if weeks >= plan.weekNumber { totalWeeks = weeks }
            }
        }
        return Plan(
            goal: RPV2Format.goalTitle(goal), week: plan.weekNumber, totalWeeks: totalWeeks,
            weekRunsDone: runs.filter { $0.dayStatus.isComplete }.count,
            weekRunsPlanned: runs.count,
            sessionTitle: session.map { $0.title ?? String(localized: "Plan run") },
            sessionMiles: session?.completed?.distance_mi ?? session?.distance_mi,
            daysToGoal: daysToGoal)
    }
}

/// Raw values are persisted (`StickerMemory`): add cases, never rename.
enum TrainingSticker: String, CaseIterable, Identifiable {
    case hiitIntervals, hiitPill, hiitCount
    case planProgress, planStamp, planCountdown
    var id: String { rawValue }

    var isHIIT: Bool {
        switch self {
        case .hiitIntervals, .hiitPill, .hiitCount: return true
        case .planProgress, .planStamp, .planCountdown: return false
        }
    }

    var title: String {
        switch self {
        case .hiitIntervals: return String(localized: "HIIT · Intervals")
        case .hiitPill: return String(localized: "HIIT · Pill")
        case .hiitCount: return String(localized: "HIIT · Count")
        case .planProgress: return String(localized: "Plan · Progress")
        case .planStamp: return String(localized: "Plan · On plan")
        case .planCountdown: return String(localized: "Plan · Countdown")
        }
    }

    var keywords: String {
        (isHIIT ? "hiit intervals treadmill workout training " : "run plan training week goal coach ")
            + title.lowercased()
    }

    /// Only stickers this workout can fill in.
    func isAvailable(_ facts: TrainingStickerFacts?) -> Bool {
        switch self {
        case .hiitIntervals, .hiitPill, .hiitCount: return facts?.hiit != nil
        case .planProgress: return facts?.plan != nil
        case .planStamp: return facts?.plan?.sessionTitle != nil
        case .planCountdown: return facts?.plan?.daysToGoal != nil
        }
    }

    static func available(for facts: TrainingStickerFacts?) -> [TrainingSticker] {
        allCases.filter { $0.isAvailable(facts) }
    }
}

/// Any training sticker, drawn. Renders nothing without its facts (a
/// remembered sticker on a post that has none).
struct TrainingStickerView: View {
    let sticker: TrainingSticker
    let facts: TrainingStickerFacts?
    let accent: StickerAccent

    private var ink: Color { Color(red: 0.08, green: 0.06, blue: 0.08) }
    private var onAccent: Color { accent == .mono ? ink : .white }
    private var panel: Color { Color.black.opacity(0.72) }

    var body: some View {
        Group {
            switch sticker {
            case .hiitIntervals: if let hiit = facts?.hiit { intervals(hiit) }
            case .hiitPill: if let hiit = facts?.hiit { pill(hiit) }
            case .hiitCount: if let hiit = facts?.hiit { count(hiit) }
            case .planProgress: if let plan = facts?.plan { progress(plan) }
            case .planStamp: if let plan = facts?.plan, let title = plan.sessionTitle { stamp(plan, title: title) }
            case .planCountdown: if let plan = facts?.plan, let days = plan.daysToGoal { countdown(plan, days: days) }
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }

    // MARK: HIIT

    private func repsText(_ hiit: TrainingStickerFacts.HIIT) -> String { hiit.repsText }

    private func kicker(_ text: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 13, weight: .black))
            Text(text)
                .font(.system(size: 13, weight: .black, design: .rounded))
                .tracking(1.5)
        }
        .foregroundColor(accent.color)
        .lineLimit(1)
    }

    /// The session drawn to scale: warm-up, a tall bar per run, the walks
    /// between, cool-down.
    private func intervals(_ hiit: TrainingStickerFacts.HIIT) -> some View {
        let width: CGFloat = 214
        return VStack(alignment: .leading, spacing: 10) {
            kicker("HIIT", icon: "bolt.fill")
            HIITIntervalBars(hiit: hiit, width: width, height: 52, tint: accent.color)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(repsText(hiit))
                    .font(.system(size: 30, weight: .black, design: .rounded))
                    .foregroundColor(.white)
                Spacer(minLength: 0)
                Text("\(hiit.minutes) min")
                    .font(.system(size: 14, weight: .heavy, design: .rounded))
                    .foregroundColor(.white.opacity(0.75))
            }
            .monospacedDigit()
            .lineLimit(1)
            .frame(width: width)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(panel))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.3), radius: 10, x: 0, y: 5)
    }

    private func pill(_ hiit: TrainingStickerFacts.HIIT) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "bolt.fill").font(.system(size: 17, weight: .black))
            Text("HIIT · \(repsText(hiit).uppercased())")
                .font(.system(size: 19, weight: .black, design: .rounded))
                .tracking(0.6)
                .monospacedDigit()
        }
        .lineLimit(1)
        .foregroundColor(onAccent)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Capsule().fill(accent.color))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.3), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 8, x: 0, y: 4)
        .rotationEffect(.degrees(-4))
        .padding(10)
    }

    private func count(_ hiit: TrainingStickerFacts.HIIT) -> some View {
        VStack(spacing: 2) {
            Text("HIIT SESSION")
                .font(.system(size: 15, weight: .black, design: .rounded))
                .tracking(3)
                .foregroundColor(accent.color)
            Text(verbatim: "#\(hiit.number)")
                .font(.system(size: 104, weight: .black, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white)
            HStack(spacing: 6) {
                // Three pips: the most hard sessions a week worth having.
                ForEach(0..<3, id: \.self) { n in
                    Capsule()
                        .fill(n < hiit.thisWeek ? accent.color : Color.white.opacity(0.35))
                        .frame(width: 24, height: 8)
                }
                Text("\(hiit.thisWeek) this week")
                    .font(.system(size: 14, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.leading, 2)
            }
        }
        .lineLimit(1)
        .shadow(color: .black.opacity(0.55), radius: 8, x: 0, y: 3)
        .padding(8)
    }

    // MARK: Run plan

    private func progress(_ plan: TrainingStickerFacts.Plan) -> some View {
        let width: CGFloat = 214
        let planned = min(max(plan.weekRunsPlanned, 1), 7)
        return VStack(alignment: .leading, spacing: 9) {
            kicker(String(localized: "RUN PLAN"), icon: "calendar")
            Text(plan.goal)
                .font(.system(size: 15, weight: .heavy, design: .rounded))
                .foregroundColor(.white.opacity(0.8))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: width, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Week \(plan.week)")
                    .font(.system(size: 34, weight: .black, design: .rounded))
                    .foregroundColor(.white)
                if let total = plan.totalWeeks {
                    Text("of \(total)")
                        .font(.system(size: 16, weight: .heavy, design: .rounded))
                        .foregroundColor(.white.opacity(0.7))
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            if plan.weekRunsPlanned > 0 {
                HStack(spacing: 4) {
                    ForEach(0..<planned, id: \.self) { n in
                        Capsule()
                            .fill(n < plan.weekRunsDone ? accent.color : Color.white.opacity(0.25))
                            .frame(height: 8)
                    }
                }
                .frame(width: width)
                Text("\(plan.weekRunsDone) of \(plan.weekRunsPlanned) runs this week")
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .foregroundColor(.white.opacity(0.75))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(panel))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.3), radius: 10, x: 0, y: 5)
    }

    private func stamp(_ plan: TrainingStickerFacts.Plan, title: String) -> some View {
        let detail = plan.sessionMiles.map { "\(title) · \($0.distanceFormatted)" } ?? title
        return VStack(spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.system(size: 22, weight: .black))
                Text("ON PLAN")
                    .font(.system(size: 28, weight: .black, design: .rounded))
                    .tracking(2)
            }
            .foregroundColor(accent.color)
            Text(detail)
                .font(.system(size: 15, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .frame(maxWidth: 220)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.black.opacity(0.45)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(accent.color, lineWidth: 4))
        .shadow(color: .black.opacity(0.35), radius: 8, x: 0, y: 4)
        .rotationEffect(.degrees(-7))
        .padding(16)
    }

    private func countdown(_ plan: TrainingStickerFacts.Plan, days: Int) -> some View {
        VStack(spacing: 0) {
            Text(verbatim: "\(days)")
                .font(.system(size: 104, weight: .black, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white)
            Text(days == 1 ? String(localized: "DAY TO GO") : String(localized: "DAYS TO GO"))
                .font(.system(size: 18, weight: .black, design: .rounded))
                .tracking(2.5)
                .foregroundColor(accent.color)
            Text(plan.goal)
                .font(.system(size: 14, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .frame(maxWidth: 230)
                .minimumScaleFactor(0.7)
                .padding(.top, 2)
        }
        .lineLimit(1)
        .shadow(color: .black.opacity(0.55), radius: 8, x: 0, y: 3)
        .padding(8)
    }
}

/// A HIIT session drawn to scale: warm-up, a tall bar per run, the walks
/// between, cool-down. Fixed size, so it bakes.
struct HIITIntervalBars: View {
    let hiit: TrainingStickerFacts.HIIT
    let width: CGFloat
    let height: CGFloat
    let tint: Color

    var body: some View {
        let reps = max(1, hiit.reps)
        let gap: CGFloat = 3
        let total = hiit.warmSeconds + hiit.workSeconds * reps + hiit.restSeconds * (reps - 1) + hiit.coolSeconds
        let scale = (width - CGFloat(reps * 2) * gap) / CGFloat(max(1, total))
        let low = height * 0.27
        HStack(alignment: .bottom, spacing: gap) {
            bar(.white.opacity(0.55), CGFloat(hiit.warmSeconds) * scale, low)
            ForEach(0..<reps, id: \.self) { n in
                bar(tint, CGFloat(hiit.workSeconds) * scale, height)
                if n < reps - 1 {
                    bar(.white.opacity(0.55), CGFloat(hiit.restSeconds) * scale, low)
                }
            }
            bar(.white.opacity(0.55), CGFloat(hiit.coolSeconds) * scale, low)
        }
        .frame(width: width, height: height, alignment: .bottomLeading)
        .accessibilityHidden(true)
    }

    private func bar(_ fill: Color, _ width: CGFloat, _ height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(fill)
            .frame(width: max(2, width), height: height)
    }
}

// MARK: - Post tag

/// The training a post is tagged with (`training_tag` on the wire). A value
/// this build doesn't know draws nothing.
enum PostTrainingTag: String {
    case hiit, plan

    /// Set once the poster switches the tag off; the composer starts there
    /// next time.
    static let offKey = "postTrainingTagOffV1"

    init?(_ raw: String?) {
        guard let raw, let tag = PostTrainingTag(rawValue: raw) else { return nil }
        self = tag
    }

    var label: String {
        switch self {
        case .hiit: return String(localized: "HIIT")
        case .plan: return String(localized: "RUN PLAN")
        }
    }

    var icon: String {
        switch self {
        case .hiit: return "bolt.fill"
        case .plan: return "calendar"
        }
    }

    var tint: Color {
        switch self {
        case .hiit: return .orange
        case .plan: return Color(red: 0.25, green: 0.6, blue: 0.95)
        }
    }

    var toggleTitle: String {
        switch self {
        case .hiit: return String(localized: "Tag as HIIT")
        case .plan: return String(localized: "Tag as a plan run")
        }
    }

    var accessibilityText: String {
        switch self {
        case .hiit: return String(localized: "HIIT session")
        case .plan: return String(localized: "Run plan session")
        }
    }
}

/// The chip beside a post's run line, and its preview in the composer.
struct PostTrainingTagChip: View {
    let tag: PostTrainingTag

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: tag.icon)
                .madFont(size: 9, weight: .black, maxScale: 1.15)
                .accessibilityHidden(true)
            Text(tag.label)
                .madFont(size: 11, weight: .heavy, design: .rounded, maxScale: 1.15)
                .tracking(0.4)
                .lineLimit(1)
        }
        .foregroundColor(tag.tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(tag.tint.opacity(0.16)))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tag.accessibilityText)
    }
}
