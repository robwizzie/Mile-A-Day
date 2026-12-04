import SwiftUI

// Shared pieces of the Run Plans v2 screens (mockup /m/mad-run-plans):
// palette, formatting, Flamey's avatar and note, chips, the tier badge, the
// week strip, the today card, proposal rows and buttons. No emoji anywhere:
// Flamey is a gradient circle with `flame.fill`.

// MARK: - Palette

enum RPV2Colors {
    static let red = MADTheme.Colors.madRed
    static let green = Color(red: 0.2, green: 0.702, blue: 0.302)
    static let orange = Color(red: 1.0, green: 0.584, blue: 0.0)
    static let gold = Color(red: 1.0, green: 0.702, blue: 0.278)
    static let blue = Color(red: 0.251, green: 0.6, blue: 0.949)
    /// Walk days are blue here, as everywhere else in the app.
    static let walk = blue
    /// Long runs (blue went to walk days).
    static let long = Color(red: 0.69, green: 0.55, blue: 1.0)
    /// The one card fill (`DashboardCardSurface`): rimless, colour in the content.
    static let card = Color.white.opacity(0.045)
    static let cardStroke = Color.clear
    /// Text on a green "good news" notice.
    static let mint = Color(red: 0.588, green: 0.882, blue: 0.647)
    static let flamey = LinearGradient(colors: [orange, red], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let aiBadge = LinearGradient(colors: [orange, red], startPoint: .leading, endPoint: .trailing)
    static let difficulty = LinearGradient(colors: [green, orange, red], startPoint: .leading, endPoint: .trailing)

    static func tint(_ kind: RunPlanV2DayKind) -> Color {
        switch kind {
        case .intervals: return red
        case .tempo: return orange
        case .easy: return green
        case .long: return long
        case .race, .calibration: return gold
        case .walk: return walk
        }
    }
}

// MARK: - Formatting (input is ALWAYS miles / seconds per mile)

enum RPV2Format {
    static var unit: String { DistanceUnits.current.abbreviation }

    /// "4" / "3.5" in the display unit, no unit.
    static func number(_ miles: Double) -> String {
        let v = miles.inDisplayUnit
        if abs(v - v.rounded()) < 0.05 { return String(format: "%.0f", v.rounded()) }
        return String(format: "%.1f", v)
    }

    /// "4 mi" / "6.4 km".
    static func distance(_ miles: Double) -> String { "\(number(miles)) \(unit)" }

    /// "1:40", "26:00", "1:52:10".
    static func clock(_ seconds: Int) -> String {
        let total = max(0, seconds)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    /// Seconds per mile → "8:05/mi" (or /km).
    static func pace(_ secondsPerMile: Int) -> String {
        clock(Int(TimeInterval(secondsPerMile).pacePerDisplayUnit.rounded())) + DistanceUnits.current.paceSuffix
    }

    /// "11:30–12:15/mi".
    static func paceRange(_ fast: Int, _ slow: Int) -> String {
        let f = clock(Int(TimeInterval(fast).pacePerDisplayUnit.rounded()))
        let s = clock(Int(TimeInterval(slow).pacePerDisplayUnit.rounded()))
        return "\(f)–\(s)\(DistanceUnits.current.paceSuffix)"
    }

    /// Treadmill belt speed: "9.0 mph" / "14.5 km/h".
    static func speed(_ mph: Double) -> String {
        DistanceUnits.current == .miles
            ? String(format: "%.1f mph", mph)
            : String(format: "%.1f km/h", mph * 1.609344)
    }

    static func kindLabel(_ kind: RunPlanV2DayKind) -> String {
        switch kind {
        case .easy: return String(localized: "Easy")
        case .long: return String(localized: "Long")
        case .tempo: return String(localized: "Tempo")
        case .intervals: return String(localized: "Intervals")
        case .race: return String(localized: "Race")
        case .calibration: return String(localized: "Test run")
        case .walk: return String(localized: "Walk day")
        }
    }

    static func title(_ day: RunPlanV2Day) -> String {
        if let t = day.title, !t.isEmpty { return t }
        if day.isWalk { return kindLabel(.walk) }
        return "\(kindLabel(day.dayKind)) \(distance(day.miles))"
    }

    /// One line for a proposal's before/after: "Tempo 4 mi · 2 mi at 8:15/mi".
    static func changeLine(_ day: RunPlanV2Day?) -> String {
        guard let day else { return String(localized: "Nothing planned") }
        if day.isWalk { return kindLabel(.walk) }
        var line = title(day)
        if let sub = day.subtitle, !sub.isEmpty { line += " · \(sub)" }
        return line
    }

    private static let weekdayShortFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE")
        return f
    }()

    private static let weekdayLetterFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEEE")
        return f
    }()

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("d")
        return f
    }()

    private static let headerFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE MMM d")
        return f
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("h:mm a")
        return f
    }()

    private static func date(_ key: String) -> Date { RunPlanV2Date.date(from: key) ?? Date() }

    static func weekdayLetter(_ key: String) -> String { weekdayLetterFormatter.string(from: date(key)) }
    static func dayOfMonth(_ key: String) -> String { dayFormatter.string(from: date(key)) }
    /// "Mon Nov 23".
    static func dayHeader(_ key: String) -> String { headerFormatter.string(from: date(key)) }
    static func weekdayShort(_ key: String) -> String { weekdayShortFormatter.string(from: date(key)) }

    /// "today 7:42 AM" / "Mon Nov 23".
    static func when(_ timestamp: String?) -> String {
        guard let d = RunPlanV2Date.parseTimestamp(timestamp) else { return "" }
        if Calendar.current.isDateInToday(d) {
            return String(localized: "today \(timeFormatter.string(from: d))")
        }
        return headerFormatter.string(from: d)
    }

    static func goalName(_ goal: RunPlanV2Goal) -> String {
        switch goal.goalType {
        case .justImprove: return String(localized: "Keep improving")
        case .burnCalories: return String(localized: "Burn more calories")
        case .distanceTime:
            let name = distanceName(goal.goalDistance, miles: goal.distance_mi)
            if let t = goal.target_s {
                return goal.goalDistance == .mile
                    ? String(localized: "\(clock(t)) mile")
                    : String(localized: "sub-\(clock(t)) \(name)")
            }
            return goal.goalDistance == .mile ? String(localized: "Faster mile") : name
        }
    }

    static func distanceName(_ d: RunPlanV2GoalDistance?, miles: Double?) -> String {
        switch d {
        case .mile: return String(localized: "Mile")
        case .fiveK: return "5K"
        case .tenK: return "10K"
        case .half: return String(localized: "Half")
        case .marathon: return String(localized: "Marathon")
        case .custom, .none: return miles.map(distance) ?? String(localized: "Custom")
        }
    }

    /// "Faster mile + sub-20:00 5K": the primary first, then the secondary
    /// (legacy extra goals without a role are left out).
    static func goalsLine(_ goals: [RunPlanV2Goal]) -> String {
        let ordered = orderedGoals(goals)
        let names = ordered.map(goalName)
        return names.isEmpty ? String(localized: "Your plan") : names.joined(separator: " + ")
    }

    /// Primary, then secondary; plans from before roles keep their order.
    static func orderedGoals(_ goals: [RunPlanV2Goal]) -> [RunPlanV2Goal] {
        guard goals.contains(where: { $0.role != nil }) else { return Array(goals.prefix(2)) }
        let p = goals.filter { $0.goalRole == .primary }
        let s = goals.filter { $0.goalRole == .secondary }
        return Array(p.prefix(1)) + Array(s.prefix(1))
    }

    static func longDistanceName(_ d: RunPlanV2GoalDistance?, miles: Double?) -> String {
        switch d {
        case .half: return String(localized: "Half marathon")
        default: return distanceName(d, miles: miles)
        }
    }

    /// "5K under 20:00", "Half marathon", "Just improve".
    static func goalTitle(_ goal: RunPlanV2Goal) -> String {
        switch goal.goalType {
        case .justImprove: return String(localized: "Just improve")
        case .burnCalories: return String(localized: "Burn more calories")
        case .distanceTime:
            let name = longDistanceName(goal.goalDistance, miles: goal.distance_mi)
            guard let t = goal.target_s else { return name }
            return String(localized: "\(name) under \(clock(t))")
        }
    }

    /// "9:09/mi pace", "150 min a week on your feet".
    static func goalSubtitle(_ goal: RunPlanV2Goal) -> String {
        switch goal.goalType {
        case .justImprove: return String(localized: "4-week blocks, then a retest every 6 to 8 weeks")
        case .burnCalories:
            let minutes = goal.weekly_minutes ?? 150
            return String(localized: "\(minutes) min a week on your feet")
        case .distanceTime:
            guard let t = goal.target_s, let mi = goal.miles, mi > 0 else {
                return String(localized: "No target time: finish it, then get faster")
            }
            return String(localized: "\(pace(Int((Double(t) / mi).rounded()))) pace")
        }
    }

    private static let monthDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM d")
        return f
    }()

    private static let monthYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM yyyy")
        return f
    }()

    /// "Jan 6" within ~10 months, else "Mar 2028".
    static func projected(_ key: String) -> String {
        let d = date(key)
        let near = d.timeIntervalSinceNow < 300 * 86_400
        return near ? monthDayFormatter.string(from: d) : monthYearFormatter.string(from: d)
    }

    /// The estimate chip: "~Jan 6" (green on track, gold stretch, orange
    /// unlikely) or "Reached".
    static func estimateChip(_ e: RunPlanV2GoalEstimate) -> (text: String, tint: Color)? {
        if e.isAchieved { return (String(localized: "Reached"), RPV2Colors.green) }
        guard let d = e.projected_date, !d.isEmpty else { return nil }
        let tint: Color
        switch e.feasibilityKind {
        case .stretch: tint = RPV2Colors.gold
        case .unlikely: tint = RPV2Colors.orange
        default: tint = RPV2Colors.green
        }
        return (String(localized: "~\(projected(d))"), tint)
    }

    static func feasibilityLabel(_ f: RunPlanV2Feasibility) -> String {
        switch f {
        case .onTrack: return String(localized: "On track for your date")
        case .stretch: return String(localized: "A stretch for your date")
        case .unlikely: return String(localized: "Unlikely by your date")
        case .achieved: return String(localized: "Reached")
        }
    }

    static func limiterLabel(_ l: RunPlanV2Limiter) -> String {
        switch l {
        case .speed: return String(localized: "The gap is speed")
        case .endurance: return String(localized: "The gap is distance")
        }
    }

    /// "Checkpoints: sub-24, then sub-22".
    static func checkpointsLine(_ e: RunPlanV2GoalEstimate) -> String? {
        let labels = e.checkpoints.compactMap(\.label).filter { !$0.isEmpty }
        guard let first = labels.first else { return nil }
        if labels.count == 1 { return String(localized: "Checkpoint: \(first)") }
        let rest = labels.dropFirst().joined(separator: ", ")
        return String(localized: "Checkpoints: \(first), then \(rest)")
    }

    static func difficultyLabel(_ d: RunPlanV2Difficulty) -> String {
        switch d {
        case .easy: return String(localized: "Easy does it")
        case .steady: return String(localized: "Steady")
        case .push: return String(localized: "Push")
        case .allIn: return String(localized: "All in")
        }
    }

    static func phaseLabel(_ plan: RunPlanV2Plan) -> String {
        switch plan.phaseKind {
        case .base: return String(localized: "Base")
        case .build: return String(localized: "Build")
        case .peak: return String(localized: "Peak")
        case .taper: return String(localized: "Taper")
        case .race: return String(localized: "Race week")
        case .cutback: return String(localized: "Easier week")
        case .returning: return String(localized: "Coming back")
        case .rolling, .none:
            if plan.walkMode == .flexible { return String(localized: "Flexible walk days") }
            return String(localized: "Keep improving")
        }
    }
}

// MARK: - Flamey

/// Flamey as an avatar: the runner's OWN dressed Flamey, framed on his face
/// in a soft orange circle (the coach is him, in their outfit).
struct FlameyAvatar: View {
    var size: CGFloat = 26

    var body: some View {
        let look = FlameyFacts.planLook(detail: size < 30 ? .compact : .full)
        ZStack {
            Circle().fill(RPV2Colors.orange.opacity(0.18))
            FlameyPosedFigure(look: look, pose: FlameyPose(), size: size * 1.7, animated: false)
                .offset(y: size * 0.06)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// Flamey's note for a day: avatar + text + where it came from.
struct FlameyNote: View {
    let text: String
    var tag: String? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            // The whole Flamey, hat and all: a face cropped into a small
            // circle cut the hat off and read as a smudge.
            FlameyPosedFigure(look: FlameyFacts.planLook(detail: .compact), pose: FlameyPose(), size: 40, animated: false)
                .frame(width: 34, height: 40)
                .padding(.top, 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                    .madFont(size: 13, weight: .medium, design: .rounded)
                    .foregroundStyle(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                if let tag {
                    Text(tag)
                        .madFont(size: 11, weight: .bold, design: .rounded)
                        .foregroundStyle(.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
        .accessibilityElement(children: .combine)
    }

    static func tag(for source: String?) -> String? {
        switch source {
        case "apple": return String(localized: "Written with Apple Intelligence")
        case "anthropic": return String(localized: "Written by the AI Coach")
        case "overseer", "user_claude": return String(localized: "Written with Claude")
        case "template": return String(localized: "Standard note for this kind of run")
        default: return nil
        }
    }
}

// MARK: - Small pieces

struct RPV2Chip: View {
    let icon: String
    let label: String
    var color: Color = .white.opacity(0.75)

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .madFont(size: 11, weight: .bold, maxScale: 1.15)
                .accessibilityHidden(true)
            Text(label)
                .madFont(size: 12, weight: .heavy, design: .rounded)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.white.opacity(0.07)))
    }
}

/// "AI Coach" (gradient) or "Run Plan" (plain).
struct RPV2TierBadge: View {
    let ai: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: ai ? "sparkles" : "calendar")
                .madFont(size: 10, weight: .bold, maxScale: 1.15)
                .accessibilityHidden(true)
            Text(ai ? String(localized: "AI Coach") : String(localized: "Run Plan"))
                .madFont(size: 11, weight: .black, design: .rounded)
                .lineLimit(1)
                .fixedSize()
        }
        .foregroundStyle(ai ? Color.white : Color.white.opacity(0.8))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background {
            if ai { Capsule().fill(RPV2Colors.aiBadge) } else { Capsule().fill(Color.white.opacity(0.1)) }
        }
    }
}

struct RPV2KindPill: View {
    let kind: RunPlanV2DayKind

    var body: some View {
        Text(RPV2Format.kindLabel(kind))
            .madFont(size: 11, weight: .black, design: .rounded)
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(RPV2Colors.tint(kind))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill(RPV2Colors.tint(kind).opacity(0.13)))
    }
}

/// The small label above a section ("Today · Mon Nov 23"), sentence case.
struct RPV2Eyebrow: View {
    let text: String
    var color: Color = .white.opacity(0.55)

    var body: some View {
        Text(text)
            .madFont(size: 12, weight: .heavy, design: .rounded)
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
    }
}

/// The card every screen here sits on (mockup CARD + hairline).
struct RPV2Card<Content: View>: View {
    /// A tint that marks the card (a suggestion, a pick): a soft wash of it,
    /// never a border. nil = the plain card.
    var stroke: Color? = nil
    var radius: CGFloat = 20
    var padding: CGFloat = 16
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: min(radius, 22), style: .continuous)
                    .fill(stroke.map { $0.opacity(0.08) } ?? RPV2Colors.card)
            )
    }
}

/// Full-width capsule button. Its label shrinks, never truncates.
struct RPV2Button: View {
    let title: String
    var icon: String? = nil
    var fill: Color = RPV2Colors.red
    var text: Color = .white
    var isBusy = false
    let action: () -> Void

    var body: some View {
        Button(action: { MADHaptics.tap(); action() }) {
            HStack(spacing: 8) {
                if isBusy {
                    ProgressView().tint(text)
                } else if let icon {
                    Image(systemName: icon)
                        .madFont(size: 14, weight: .black, maxScale: 1.15)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .madFont(size: 16, weight: .black, design: .rounded, maxScale: 1.3)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .foregroundStyle(text)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }
}

struct RPV2SecondaryButton: View {
    let title: String
    var isBusy = false
    let action: () -> Void

    var body: some View {
        Button(action: { MADHaptics.tap(); action() }) {
            Group {
                if isBusy { ProgressView().tint(.white) } else {
                    Text(title)
                        .madFont(size: 15, weight: .black, design: .rounded)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Capsule().fill(Color.white.opacity(0.1)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }
}

/// A checkmark dot (selection).
struct RPV2CheckDot: View {
    let on: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(on ? RPV2Colors.orange : .clear)
                .overlay(Circle().strokeBorder(on ? .clear : Color.white.opacity(0.25), lineWidth: 1.5))
            if on {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .black))
                    .foregroundStyle(.black)
            }
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }
}

// MARK: - Week strip

struct RPV2WeekStrip: View {
    let days: [RunPlanV2Day]
    var today: String = RunPlanV2Date.todayKey()
    /// Dates with a pending proposal (gold dot).
    var flagged: Set<String> = []
    /// The day the card below shows (white outline). Only with `onSelect`.
    var selected: String? = nil
    /// Set: each day is a button that selects it.
    var onSelect: ((String) -> Void)? = nil
    /// Set: VoiceOver gets "Previous week" / "Next week" actions (-1 / +1).
    var onPage: ((Int) -> Void)? = nil

    var body: some View {
        HStack(spacing: 3) {
            ForEach(days) { day in
                cell(day)
            }
        }
    }

    @ViewBuilder
    private func cell(_ day: RunPlanV2Day) -> some View {
        let key = day.dateKey
        let isToday = key == today
        let isSelected = onSelect != nil && selected == key
        let label = accessibility(day, isToday: isToday, done: day.dayStatus.isComplete, flagged: flagged.contains(key))
        if let onSelect {
            Button {
                MADHaptics.tap()
                onSelect(key)
            } label: {
                face(day, isToday: isToday, isSelected: isSelected)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .modifier(RPV2WeekPageActions(onPage: onPage))
        } else {
            face(day, isToday: isToday, isSelected: false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
        }
    }

    private func face(_ day: RunPlanV2Day, isToday: Bool, isSelected: Bool) -> some View {
        let key = day.dateKey
        let done = day.dayStatus.isComplete
        let tint = RPV2Colors.tint(day.dayKind)
        return VStack(spacing: 3) {
            Text(RPV2Format.weekdayLetter(key))
                .madFont(size: 9, weight: .black, design: .rounded, maxScale: 1.3)
                .foregroundStyle(.white.opacity(0.5))
            Text(RPV2Format.dayOfMonth(key))
                .madFont(size: 12, weight: .black, design: .rounded, maxScale: 1.3)
                .foregroundStyle(.white)
            ZStack {
                if done {
                    Circle().fill(RPV2Colors.green)
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .black)).foregroundStyle(.black)
                } else if day.isWalk {
                    Circle().strokeBorder(Color.white.opacity(0.3), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                    Image(systemName: "figure.walk").font(.system(size: 10, weight: .bold)).foregroundStyle(tint)
                } else {
                    Circle().strokeBorder(tint, lineWidth: 1.5)
                    Text(RPV2Format.number(day.miles))
                        .font(.system(size: 10, weight: .black, design: .rounded))
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(tint)
                        .padding(2)
                }
            }
            .frame(width: 22, height: 22)
            Circle()
                .fill(flagged.contains(key) ? RPV2Colors.gold : .clear)
                .frame(width: 4, height: 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isToday ? RPV2Colors.orange.opacity(0.14) : Color.white.opacity(isSelected ? 0.12 : 0.04))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? Color.white : (isToday ? RPV2Colors.orange : .clear),
                                  lineWidth: isSelected ? 2 : 1.5))
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func accessibility(_ day: RunPlanV2Day, isToday: Bool, done: Bool, flagged: Bool) -> String {
        var parts = [RPV2Format.dayHeader(day.dateKey), RPV2Format.title(day)]
        if isToday { parts.insert(String(localized: "Today"), at: 0) }
        if done { parts.append(String(localized: "done")) }
        if flagged { parts.append(String(localized: "suggested change")) }
        return parts.joined(separator: ", ")
    }
}

/// VoiceOver's way to page the week strip (sighted users swipe it).
struct RPV2WeekPageActions: ViewModifier {
    let onPage: ((Int) -> Void)?

    func body(content: Content) -> some View {
        if let onPage {
            content
                .accessibilityAction(named: Text(String(localized: "Previous week"))) { onPage(-1) }
                .accessibilityAction(named: Text(String(localized: "Next week"))) { onPage(1) }
        } else {
            content
        }
    }
}

/// A week the strip has no days for (yet): seven faint cells, so paging
/// doesn't jump, and one line under them (loading = none).
struct RPV2WeekPlaceholder: View {
    /// The week's Monday.
    let monday: String
    var message: String? = nil
    var onRetry: (() -> Void)? = nil
    var onPage: ((Int) -> Void)? = nil

    private var keys: [String] {
        (0..<7).compactMap { RunPlanV2Date.addingDays($0, to: monday) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 3) {
                ForEach(keys, id: \.self) { key in
                    VStack(spacing: 3) {
                        Text(RPV2Format.weekdayLetter(key))
                            .madFont(size: 9, weight: .black, design: .rounded, maxScale: 1.3)
                            .foregroundStyle(.white.opacity(0.35))
                        Text(RPV2Format.dayOfMonth(key))
                            .madFont(size: 12, weight: .black, design: .rounded, maxScale: 1.3)
                            .foregroundStyle(.white.opacity(0.5))
                        Circle()
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1.5)
                            .frame(width: 22, height: 22)
                        Color.clear.frame(width: 4, height: 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.03)))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "Week of \(RPV2Format.dayHeader(monday))"))
            .modifier(RPV2WeekPageActions(onPage: onPage))
            if let message {
                Group {
                    if let onRetry {
                        Button(action: onRetry) {
                            Text(message).foregroundStyle(RPV2Colors.orange)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(message).foregroundStyle(.white.opacity(0.55))
                    }
                }
                .madFont(size: 12, weight: .bold, design: .rounded)
                .madBodyLines(2)
                .modifier(RPV2WeekPageActions(onPage: onPage))
            }
        }
    }
}

/// Under the week strip: the week's miles, run against planned, with a bar.
/// "You've run 4.6 of 14.8 mi this week" / "You ran 13.2 of 14.8 mi" /
/// "14.8 mi planned". Planned = the run days (walk days and the optional
/// flex day aside, like the server's weekly total); run = what was run on
/// those days.
struct RPV2WeekMiles: View {
    let days: [RunPlanV2Day]
    /// This page's Monday, and today's.
    let week: String
    let thisWeek: String

    private var counted: [RunPlanV2Day] { days.filter { !$0.isWalk && !$0.isFlex } }
    private var planned: Double { counted.reduce(0) { $0 + $1.miles } }
    private var ran: Double { counted.reduce(0) { $0 + max(0, $1.completed?.distance_mi ?? 0) } }

    private static func number(_ miles: Double) -> String {
        String(format: "%.1f", (miles.inDisplayUnit * 10).rounded() / 10)
    }

    private var line: String {
        let unit = DistanceUnits.current.abbreviation
        let run = Self.number(ran), total = Self.number(planned)
        if week > thisWeek { return String(localized: "\(total) \(unit) planned this week") }
        if week == thisWeek { return String(localized: "You've run \(run) of \(total) \(unit) this week") }
        return String(localized: "You ran \(run) of \(total) \(unit) that week")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(line)
                .madFont(size: 13, weight: .heavy, design: .rounded, maxScale: 1.3)
                .foregroundStyle(.white.opacity(0.8))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if week <= thisWeek, planned > 0 {
                GeometryReader { bar in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.1))
                        Capsule().fill(RPV2Colors.green)
                            .frame(width: bar.size.width * min(1, ran / planned))
                    }
                }
                .frame(height: 6)
                .accessibilityHidden(true)
            }
        }
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Day card

/// One plan day (today by default, or the day tapped in the week strip):
/// title, the numbered steps, shoe + treadmill chips, Flamey's note, and on
/// a past day what was actually run.
struct RPV2TodayCard: View {
    let day: RunPlanV2Day
    /// Most runs were indoors: belt speeds in the steps, and the treadmill chip.
    var treadmill: Bool = false
    var compactTitle = false
    var today: String = RunPlanV2Date.todayKey()
    /// Today's one action. With it the card is the page's hero: the run in
    /// big type and Start right under it, before the steps and the note.
    var onStart: (() -> Void)? = nil
    /// Only what sits under the title (targets, steps, chips, the note): the
    /// flexible page's done tile (`RunPlanFlexDoneTodayCard`) carries the rest.
    var detailsOnly = false

    /// The "Ran 1 mi · 9:56 · plan grade 56 of 100" line, when there is one.
    var resultLine: String? { result?.text }
    /// Whether `detailsOnly` has anything to draw.
    var hasDetails: Bool {
        !detailLines.isEmpty || !steps.isEmpty || (treadmill && !day.isWalk) || !(day.note ?? "").isEmpty
    }

    private var isToday: Bool { day.dateKey == today }
    private var isPast: Bool { !day.dateKey.isEmpty && day.dateKey < today }
    private var steps: [PlanRunSegment] { day.isWalk ? [] : day.livePlanSegments }

    var body: some View {
        RPV2Card(radius: 24, padding: 16) {
            if !detailsOnly {
                HStack(alignment: .center, spacing: 8) {
                    RPV2Eyebrow(text: eyebrow)
                    Spacer(minLength: 4)
                    RPV2KindPill(kind: day.dayKind)
                }
                Text(RPV2Format.title(day))
                    .madFont(size: compactTitle ? 28 : (onStart != nil ? 44 : 34), weight: .black, design: .rounded, maxScale: 1.3)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
                    .padding(.top, 4)
            }
            ForEach(Array(detailLines.enumerated()), id: \.offset) { i, line in
                Text(line)
                    .madFont(size: 13, weight: .heavy, design: .rounded)
                    .foregroundStyle(.white.opacity(i == 0 ? 0.6 : 0.45))
                    .madBodyLines(2)
                    .padding(.top, i == 0 && !detailsOnly ? 6 : 0)
            }
            if let result, !detailsOnly {
                resultRow(result)
                    .padding(.top, 12)
            }
            if let onStart {
                RPV2Button(title: String(localized: "Start today's run"), icon: "play.fill", action: onStart)
                    .padding(.top, 14)
            }
            if !steps.isEmpty {
                RunPlanStepList(segments: steps, dayKind: day.dayKind.rawValue, treadmill: treadmill)
                    .padding(.top, detailsOnly && detailLines.isEmpty ? 0 : 14)
            }
            chips
                .padding(.top, 12)
            if let note = day.note, !note.isEmpty {
                FlameyNote(text: note, tag: FlameyNote.tag(for: day.note_source))
                    .padding(.top, detailsOnly && detailLines.isEmpty && steps.isEmpty && !(treadmill && !day.isWalk) ? 0 : 12)
            }
        }
    }

    /// "Today · Thu Nov 26" / "Fri Nov 27".
    private var eyebrow: String {
        let header = RPV2Format.dayHeader(day.dateKey)
        return isToday ? String(localized: "Today · \(header)") : header
    }

    private var detailLines: [String] {
        var lines: [String] = []
        if let sub = day.subtitle, !sub.isEmpty {
            lines.append(sub)
        } else if steps.isEmpty {
            // No step list to carry the targets: keep the pace line.
            if let w = day.workSegments.first, let lo = w.pace_low_s, let hi = w.pace_high_s {
                lines.append(RPV2Format.paceRange(lo, hi))
            } else if let seg = day.segments.first(where: { $0.hasPaceBand }), let lo = seg.pace_low_s, let hi = seg.pace_high_s {
                lines.append(RPV2Format.paceRange(lo, hi))
            }
        }
        if day.isWalk {
            lines.append(String(localized: "Walk days still keep your streak: 1 mile or 10k steps."))
        } else if day.dayKind == .intervals || day.dayKind == .tempo, day.miles > 0 {
            lines.append(String(localized: "\(RPV2Format.distance(day.miles)) total with warm-up and cool-down"))
        }
        return lines
    }

    // MARK: What happened (past days, and today once run)

    private struct Result {
        let icon: String
        let text: String
        let tint: Color
    }

    private var result: Result? {
        let status = day.dayStatus
        if let done = day.completed, let mi = done.distance_mi, mi > 0 {
            var parts = [String(localized: "Ran \(RPV2Format.distance(mi))")]
            if let s = done.duration_s, s > 0 { parts.append(RPV2Format.clock(s)) }
            if let score = day.grade?.score { parts.append(String(localized: "plan grade \(score) of 100")) }
            let full = status == .done || status == .walkDone
            return Result(icon: full ? "checkmark.circle.fill" : "circle.lefthalf.filled",
                          text: parts.joined(separator: " · "),
                          tint: full ? RPV2Colors.green : RPV2Colors.gold)
        }
        switch status {
        case .walkDone:
            return Result(icon: "checkmark.circle.fill", text: String(localized: "Walk day done"), tint: RPV2Colors.green)
        case .done:
            return Result(icon: "checkmark.circle.fill", text: String(localized: "Done"), tint: RPV2Colors.green)
        case .partial:
            return Result(icon: "circle.lefthalf.filled", text: String(localized: "Partly done"), tint: RPV2Colors.gold)
        case .missed:
            return Result(icon: "xmark.circle", text: day.isWalk ? String(localized: "No walk logged") : String(localized: "Not run"),
                          tint: .white.opacity(0.55))
        case .planned, .today:
            guard isPast else { return nil }
            return Result(icon: "xmark.circle", text: day.isWalk ? String(localized: "No walk logged") : String(localized: "Not run"),
                          tint: .white.opacity(0.55))
        }
    }

    private func resultRow(_ r: Result) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: r.icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(r.tint)
                .accessibilityHidden(true)
            Text(r.text)
                .madFont(size: 14, weight: .heavy, design: .rounded)
                .foregroundStyle(.white.opacity(0.85))
                .madBodyLines(2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(r.tint.opacity(0.12)))
        .accessibilityElement(children: .combine)
    }

    // MARK: Chips

    @ViewBuilder
    private var chips: some View {
        // The steps carry each block's belt speed; the chip only names it
        // when there is no step list.
        let mph = steps.isEmpty
            ? (day.workSegments.first?.speed_mph ?? day.segments.first(where: { $0.speed_mph != nil })?.speed_mph)
            : nil
        if treadmill && !day.isWalk {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { chipViews(mph: mph) }
                VStack(alignment: .leading, spacing: 6) { chipViews(mph: mph) }
            }
        }
    }

    @ViewBuilder
    private func chipViews(mph: Double?) -> some View {
        if treadmill, !day.isWalk {
            RPV2Chip(icon: "figure.run.treadmill",
                     label: mph.map { String(localized: "Treadmill · \(RPV2Format.speed($0))") } ?? String(localized: "Treadmill"),
                     color: RPV2Colors.green)
        }
    }
}

// MARK: - Proposal pieces

/// One changed day: date, the old version struck through, the new one.
struct RPV2ChangeRow: View {
    let change: RunPlanV2ProposalChange

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            RPV2Eyebrow(text: change.local_date.map(RPV2Format.dayHeader) ?? "")
            Text(RPV2Format.changeLine(change.before))
                .madFont(size: 13, design: .rounded)
                .strikethrough()
                .foregroundStyle(.white.opacity(0.5))
                .madBodyLines(2)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "arrow.down")
                    .madFont(size: 12, weight: .bold, maxScale: 1.15)
                    .foregroundStyle(RPV2Colors.gold)
                    .accessibilityHidden(true)
                Text(RPV2Format.changeLine(change.after))
                    .madFont(size: 14, weight: .black, design: .rounded)
                    .foregroundStyle(.white)
                    .madBodyLines(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
        .accessibilityElement(children: .combine)
    }
}

/// Gold banner: "1 suggested change · tap to decide".
struct RPV2ProposalBanner: View {
    let count: Int

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(RPV2Colors.gold).frame(width: 8, height: 8)
            Text(count == 1
                 ? String(localized: "1 suggested change · tap to decide")
                 : String(localized: "\(count) suggested changes · tap to decide"))
                .madFont(size: 13, weight: .heavy, design: .rounded)
                .foregroundStyle(.white)
                .madBodyLines(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .madFont(size: 13, weight: .bold, maxScale: 1.15)
                .foregroundStyle(.white.opacity(0.4))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(RPV2Colors.gold.opacity(0.12))
        )
    }
}

/// A notice line (green / neutral / orange), icon + text.
struct RPV2Notice: View {
    let icon: String
    let text: String
    var tint: Color = .white.opacity(0.5)
    var fill: Color = Color.white.opacity(0.04)

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .madFont(size: 13, weight: .semibold, maxScale: 1.15)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(text)
                .madFont(size: 12, weight: .medium, design: .rounded)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(tint)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(fill))
    }
}

/// The step header in setup: a progress bar (no "STEP 1 OF 3"), then the
/// question, and Flamey asking it when `pose` is set.
enum RPV2Layout {
    /// A screen under 700pt tall (iPhone SE, mini in zoomed display).
    @MainActor static var isShort: Bool { UIScreen.main.bounds.height < 700 }
}

struct RPV2StepHeader: View {
    let step: Int
    var total: Int = 3
    let title: String
    var subtitle: String? = nil
    var pose: FlameyPose? = nil
    var mood: FlameMoodKind? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RPV2Progress(step: step, total: total)
            if let pose {
                // One big question, Flamey above it, nothing else.
                VStack(spacing: 6) {
                    // A short phone (SE, mini) gets a smaller Flamey, so the
                    // question and its answers share the first screen.
                    let figure: CGFloat = RPV2Layout.isShort ? 92 : 128
                    FlameyPosedFigure(look: FlameyFacts.planLook(mood: mood), pose: pose, mood: mood, size: figure)
                        .frame(height: figure)
                        // Room for a hat under the progress bar.
                        .padding(.top, RPV2Layout.isShort ? 26 : 34)
                    Text(title)
                        .madFont(size: RPV2Layout.isShort ? 26 : 30, weight: .black, design: .rounded, maxScale: 1.4)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .madFont(size: 15, weight: .semibold, design: .rounded)
                            .foregroundStyle(.white.opacity(0.6))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .madFont(size: 28, weight: .black, design: .rounded, maxScale: 1.5)
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .madFont(size: 14, weight: .semibold, design: .rounded)
                            .foregroundStyle(.white.opacity(0.6))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Setup's progress: one segment per step, orange up to this one.
struct RPV2Progress: View {
    let step: Int
    let total: Int

    var body: some View {
        HStack(spacing: 5) {
            ForEach(1...max(total, 1), id: \.self) { i in
                Capsule()
                    .fill(i <= step ? RPV2Colors.orange : Color.white.opacity(0.12))
                    .frame(height: 5)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Step \(step) of \(total)"))
    }
}

// MARK: - Entrance

private struct RPV2StillKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Renders (share images, previews) show the settled frame at once.
    var rpv2Still: Bool {
        get { self[RPV2StillKey.self] }
        set { self[RPV2StillKey.self] = newValue }
    }
}

/// Pieces of a screen arrive one after another, rising a little: `order`
/// is the piece's place in line. Off under Reduce Motion.
private struct RPV2Rise: ViewModifier {
    let order: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.rpv2Still) private var still

    func body(content: Content) -> some View {
        let settled = shown || reduceMotion || still
        content
            .opacity(settled ? 1 : 0)
            .offset(y: settled ? 0 : 18)
            .onAppear {
                guard !shown else { return }
                withAnimation(.spring(response: 0.5, dampingFraction: 0.82).delay(0.06 + Double(order) * 0.07)) { shown = true }
            }
    }
}

extension View {
    func rpv2Rise(_ order: Int) -> some View { modifier(RPV2Rise(order: order)) }
}

/// The one big answer on a setup screen ("5 runs", "Steady") with a line
/// under it.
struct RPV2BigAnswer: View {
    let value: String
    var caption: String? = nil
    var tint: Color = .white
    var captionTint: Color = .white.opacity(0.6)

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .madFont(size: 52, weight: .black, design: .rounded, maxScale: 1.2)
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText())
            if let caption {
                Text(caption)
                    .madFont(size: 16, weight: .heavy, design: .rounded)
                    .foregroundStyle(captionTint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Flamey, posed and talking

/// The runner's own dressed Flamey in a pose, with a speech bubble: the one
/// way a Run Plan screen talks (a short line, never a paragraph).
struct FlameySays: View {
    let text: String
    var detail: String? = nil
    var pose: FlameyPose = .rest
    var mood: FlameMoodKind? = nil
    var size: CGFloat = 96
    /// The bubble is the screen's title (large, a header for VoiceOver).
    var isHeader = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            // Room on his left for a trail he wears (it draws beside him).
            FlameyPosedFigure(look: FlameyFacts.planLook(mood: mood), pose: pose, mood: mood, size: size)
                .frame(width: size * 0.92, height: size)
                .padding(.leading, size * 0.24)
            bubble
                .padding(.bottom, size * 0.28)
                .rpv2Rise(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .madFont(size: isHeader ? 21 : 15, weight: .black, design: .rounded, maxScale: 1.5)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(isHeader ? .isHeader : [])
            if let detail {
                Text(detail)
                    .madFont(size: 13, weight: .semibold, design: .rounded)
                    .foregroundStyle(.white.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RPV2BubbleShape().fill(Color.white.opacity(0.09)))
    }
}

/// A rounded bubble with a small tail on its lower left, toward Flamey.
struct RPV2BubbleShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path(roundedRect: rect, cornerRadius: 18, style: .continuous)
        let y = rect.maxY - 14
        p.move(to: CGPoint(x: rect.minX + 1, y: y - 9))
        p.addQuadCurve(to: CGPoint(x: rect.minX - 8, y: y + 6), control: CGPoint(x: rect.minX - 1, y: y + 2))
        p.addQuadCurve(to: CGPoint(x: rect.minX + 1, y: y + 4), control: CGPoint(x: rect.minX - 2, y: y + 6))
        p.closeSubpath()
        return p
    }
}

// MARK: - Choice row

/// One option of a question: title + one line, an orange wash and a filled
/// radio when picked. Extra content (a day picker) shows under a picked row.
struct RPV2ChoiceRow<Extra: View>: View {
    let title: String
    let text: String
    var icon: String? = nil
    let on: Bool
    let action: () -> Void
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: { MADHaptics.tap(); action() }) {
                HStack(alignment: .center, spacing: 12) {
                    if let icon {
                        Image(systemName: icon)
                            .madFont(size: 17, weight: .bold, maxScale: 1.15)
                            .foregroundStyle(on ? RPV2Colors.orange : .white.opacity(0.55))
                            .frame(width: 24)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).madFont(size: 16, weight: .black, design: .rounded)
                        Text(text).madFont(size: 13, weight: .semibold, design: .rounded)
                            .foregroundStyle(.white.opacity(0.6))
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    RPV2Radio(on: on)
                }
                .foregroundStyle(.white)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
            if on { extra }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(on ? RPV2Colors.orange.opacity(0.10) : RPV2Colors.card)
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(on ? RPV2Colors.orange : .clear, lineWidth: 2))
        )
    }
}

extension RPV2ChoiceRow where Extra == EmptyView {
    init(title: String, text: String, icon: String? = nil, on: Bool, action: @escaping () -> Void) {
        self.init(title: title, text: text, icon: icon, on: on, action: action) { EmptyView() }
    }
}

struct RPV2Radio: View {
    let on: Bool

    var body: some View {
        Circle()
            .strokeBorder(on ? RPV2Colors.orange : Color.white.opacity(0.3), lineWidth: on ? 7 : 2)
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
    }
}

/// A section title in setup ("Runs per week") with an optional right-hand
/// note ("2 walk days").
struct RPV2SectionTitle: View {
    let title: String
    var trailing: String? = nil

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                titleText
                Spacer(minLength: 6)
                trailingText
            }
            VStack(alignment: .leading, spacing: 2) { titleText; trailingText }
        }
    }

    private var titleText: some View {
        Text(title).madFont(size: 17, weight: .black, design: .rounded).foregroundStyle(.white)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var trailingText: some View {
        if let trailing {
            Text(trailing).madFont(size: 13, weight: .heavy, design: .rounded).foregroundStyle(.white.opacity(0.55))
        }
    }
}

extension FlameyFacts {
    /// The runner's own Flamey for a Run Plan screen: what he WEARS (hat,
    /// shades, chest, shorts, shoes, costume, a thing in his hand), without
    /// what floats around him (trail, aura, companion, speech bubble). Those
    /// crowd a screen whose job is the plan, and a small Flamey reads cleaner.
    @MainActor
    static func planLook(mood: FlameMood.Kind? = nil, detail: FlameyRenderDetail = .full) -> FlameyLook {
        ownLook(mood: mood, detail: detail).trimmed(removing: [.trail, .aura, .companion, .bubble])
    }
}
