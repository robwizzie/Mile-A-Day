import SwiftUI

// Flexible plan page (contract `mad-run-plans-flex-contract` §9, mockup
// /m/mad-run-plan-flex-page "B v2" + "B v3", Dec 2 2026): the week header
// (`RunPlanFlexWeekHeader`), the next few days as tiles (`RunPlanFlexNextDays`,
// tap one to plan it in `RunPlanFlexDaySheet`), and today: the runner's
// locked pick (`RunPlanFlexLockedTodayCard`) or today's options inline
// (`RunPlanFlexPickList`). Every number is the server's; a tap on an option
// is the decision (`RunPlanV2Store.pickFlexOption`), and it locks that day.

// MARK: - Copy

enum RunPlanFlexCopy {
    /// "Every Thursday".
    static func weekdayName(_ weekday: Int?) -> String {
        guard let w = weekday, (0..<7).contains(w) else { return String(localized: "A weekday") }
        // Monday-first, like `RunPlanEffortStep.weekdayNames`.
        let symbols = Calendar.current.standaloneWeekdaySymbols
        guard symbols.count == 7 else { return String(localized: "A weekday") }
        return String(localized: "Every \(symbols[(w + 1) % 7])")
    }

    static func ruleLabel(_ kind: RunPlanV2DayRuleKind?) -> String {
        switch kind {
        case .rest: return String(localized: "No run")
        case .busy: return String(localized: "Short and easy, up to 30 min")
        case .noHard: return String(localized: "No hard or long run")
        case .none: return String(localized: "Plan around it")
        }
    }

    static func ruleIcon(_ kind: RunPlanV2DayRuleKind?) -> String {
        switch kind {
        case .rest: return "moon.zzz.fill"
        case .busy: return "clock.fill"
        case .noHard: return "tortoise.fill"
        case .none: return "calendar"
        }
    }

    /// "1 of 3 banked" (the rest option's line).
    static func bankedLine(_ bank: RunPlanV2RestBank?) -> String? {
        guard let days = bank?.days else { return nil }
        if let cap = bank?.cap { return String(localized: "\(days) of \(cap) banked") }
        return String(localized: "\(days) banked")
    }

    /// An option's title: the session's own name ("5K time trial"), else the
    /// server's label.
    static func optionTitle(_ option: RunPlanV2FlexOption) -> String {
        if option.isRest { return String(localized: "Rest day") }
        if option.isAuto { return String(localized: "Remove my pick") }
        if option.kind == "session", let t = option.day?.title, !t.isEmpty { return t }
        if let l = option.label, !l.isEmpty { return l }
        if option.isOwn { return String(localized: "Your own run") }
        if let day = option.day { return RPV2Format.title(day) }
        return String(localized: "Option")
    }

    /// The session's minutes; nil for rest or an unknown length.
    static func minutes(_ option: RunPlanV2FlexOption) -> Int? {
        guard !option.isRest else { return nil }
        guard let m = option.minutes ?? option.day.flatMap({ dayMinutes($0) }), m > 0 else { return nil }
        return m
    }

    static func dayMinutes(_ day: RunPlanV2Day) -> Int? {
        guard let s = day.est_duration_s, s > 0 else { return nil }
        return Int((Double(s) / 60).rounded())
    }

    /// "4.4 mi · 48 min · key".
    static func optionMeta(_ option: RunPlanV2FlexOption) -> String {
        var parts: [String] = []
        if let day = option.day, !day.isWalk, day.miles > 0 { parts.append(RPV2Format.distance(day.miles)) }
        if let m = minutes(option) { parts.append(String(localized: "\(m) min")) }
        if option.day?.isKey == true { parts.append(String(localized: "key")) }
        return parts.joined(separator: " · ")
    }

    /// The days other than `date` an option changes (moved, replaced, re-sized).
    static func otherChanges(_ option: RunPlanV2FlexOption, date: String) -> [RunPlanV2FlexChange] {
        option.changes.filter { ($0.local_date ?? date) != date }
    }

    /// A pick that changes or drops any other day opens the confirm step
    /// first (`RunPlanFlexConfirmSheet`): the plan never changes a day the
    /// runner didn't pick without showing what and why (Dec 5 2026).
    static func needsConfirm(_ option: RunPlanV2FlexOption, date: String) -> Bool {
        !otherChanges(option, date: date).isEmpty || !option.dropped.isEmpty
    }

    /// The row's note: "Changes 2 other days · tap to see"; nil = none.
    static func changesNote(_ option: RunPlanV2FlexOption, date: String) -> String? {
        let n = otherChanges(option, date: date).count + option.dropped.count
        guard n > 0 else { return nil }
        return n == 1 ? String(localized: "Changes 1 other day · tap to see")
                      : String(localized: "Changes \(n) other days · tap to see")
    }

    /// "This week", "Next week", "Week of Dec 14".
    static func weekLabel(_ monday: String) -> String {
        let cal = Calendar(identifier: .gregorian)
        let today = RunPlanV2Date.date(from: RunPlanV2Date.todayKey()) ?? Date()
        let offset = (cal.component(.weekday, from: today) + 5) % 7
        let thisMonday = cal.date(byAdding: .day, value: -offset, to: today) ?? today
        guard let m = RunPlanV2Date.date(from: monday) else { return String(localized: "This week") }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: thisMonday), to: cal.startOfDay(for: m)).day ?? 0
        if days == 0 { return String(localized: "This week") }
        if days == 7 { return String(localized: "Next week") }
        return String(localized: "Week of \(monthDay(monday))")
    }

    /// The first thing an option moves for `date`: "5K time trial moves to Sat".
    static func moveNote(_ option: RunPlanV2FlexOption, date: String) -> String? {
        if let change = option.changes.first(where: { ($0.local_date ?? date) != date }),
           let when = change.local_date {
            let day = RPV2Format.weekdayShort(when)
            if let after = change.after, !after.isWalk {
                return String(localized: "\(RPV2Format.title(after)) moves to \(day)")
            }
            return String(localized: "\(day) becomes a rest day")
        }
        if let dropped = option.dropped.first {
            let title = dropped.title ?? dropped.distance_mi.map(RPV2Format.distance) ?? String(localized: "A run")
            return String(localized: "\(title) is left out this week")
        }
        return nil
    }

    /// The rows in order: the recommended option first, then the other
    /// sessions, then rest. `auto` is never a row (the sheet's link).
    static func orderedRows(_ options: RunPlanV2FlexOptions) -> [RunPlanV2FlexOption] {
        let list = options.options.filter { !$0.isAuto }
        guard let top = list.first(where: \.isRecommended) ?? list.first(where: { !$0.isRest }) ?? list.first else { return [] }
        let others = list.filter { $0.id != top.id && !$0.isRest }
        let rest = list.filter { $0.id != top.id && $0.isRest }
        return [top] + others + rest
    }

    /// A tile's or row's colour: the run type's, blue for a walk / rest day.
    static func tint(_ day: RunPlanV2Day?) -> Color {
        guard let day else { return .white.opacity(0.3) }
        return day.isWalk ? RPV2Colors.blue : RPV2Colors.tint(day.dayKind)
    }

    static func tint(_ option: RunPlanV2FlexOption) -> Color {
        if option.isRest { return RPV2Colors.blue }
        return tint(option.day)
    }

    /// A tile's short label: "Long", "Recovery", "Test", "Walk".
    static func shortLabel(_ day: RunPlanV2Day) -> String {
        if day.isWalk { return String(localized: "Walk") }
        if day.isOwnRun { return String(localized: "Your run") }
        if day.spec?.test == true || day.dayKind == .calibration { return String(localized: "Test") }
        if day.spec?.recovery == true { return String(localized: "Recovery") }
        return RPV2Format.kindLabel(day.dayKind)
    }

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEE")
        return f
    }()

    private static let monthDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM d")
        return f
    }()

    /// "Friday".
    static func weekdayName(of key: String) -> String {
        weekdayFormatter.string(from: RunPlanV2Date.date(from: key) ?? Date())
    }

    /// "Dec 4".
    static func monthDay(_ key: String) -> String {
        monthDayFormatter.string(from: RunPlanV2Date.date(from: key) ?? Date())
    }

    /// The setup's one line on the rest bank, from the contract's formula
    /// (`restBank` in engine.ts): R = 7 − runs, earn max(R, 1) per `runs`
    /// run days, cap min(R + 2, 6).
    static func restBankLine(runsPerWeek runs: Int) -> String {
        let r = 7 - runs
        let earn = max(r, 1)
        let cap = min(r + 2, 6)
        let walkNote = String(localized: "A rest day is a walk day, so your streak holds.")
        let first: String
        if runs <= 1 {
            first = String(localized: "You earn \(earn) rest days for every run day, and can bank up to \(cap).")
        } else if earn == 1 {
            first = String(localized: "You earn 1 rest day for every \(runs) run days, and can bank up to \(cap).")
        } else {
            first = String(localized: "You earn \(earn) rest days for every \(runs) run days, and can bank up to \(cap).")
        }
        return first + " " + walkNote
    }
}

// MARK: - Week header

/// "0 / 13 mi this week", the miles bar, and "Zone 2 0 / 120 min · 1 rest
/// day banked".
struct RunPlanFlexWeekHeader: View {
    let plan: RunPlanV2Plan

    private var done: Double { max(plan.week_budget?.miles_done ?? 0, 0) }
    private var planned: Double { max(plan.week_budget?.miles_planned ?? 0, 0) }
    private var fraction: Double { planned > 0 ? min(done / planned, 1) : 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(RPV2Format.number(done))
                        .foregroundStyle(.white)
                    Text(verbatim: "/ \(RPV2Format.number(planned)) \(RPV2Format.unit)")
                        .foregroundStyle(.white.opacity(0.4))
                }
                .madFont(size: 26, weight: .black, design: .rounded, maxScale: 1.4)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                Spacer(minLength: 6)
                Text(String(localized: "this week"))
                    .madFont(size: 12, weight: .heavy, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                    .fixedSize()
            }
            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(RPV2Colors.orange).frame(width: max(bar.size.width * fraction, fraction > 0 ? 6 : 0))
                }
            }
            .frame(height: 6)
            .padding(.top, 8)
            .accessibilityHidden(true)
            if let line = detailLine {
                Text(line)
                    .madFont(size: 12, weight: .heavy, design: .rounded)
                    .foregroundStyle(.white.opacity(0.55))
                    .madBodyLines(2)
                    .padding(.top, 6)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var detailLine: String? {
        var parts: [String] = []
        if let z = plan.zone2, let total = z.week_planned_min, total > 0 {
            parts.append(String(localized: "Zone 2 \(z.week_done_min ?? 0) / \(total) min"))
        }
        if let n = plan.rest_bank?.days {
            parts.append(n == 1 ? String(localized: "1 rest day banked") : String(localized: "\(n) rest days banked"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Next few days

/// The day sheet's target (`.sheet(item:)`).
struct RunPlanFlexDayTarget: Identifiable, Hashable {
    let date: String
    var id: String { date }
}

/// One week, Monday to Sunday, always all 7 tiles (a plan that started
/// mid-week shows its earlier days as blanks, David Dec 2 2026): weekday,
/// date, a ring in the run type's colour with the miles, a short label, a
/// lock on the runner's picks and an orange dot on days the last pick moved.
/// A tap on a day that can still be planned (today … today + 6, not done)
/// opens its plan sheet (`onSelect`); any other day is shown below
/// (`onView`), and tapping the shown day again deselects it.
struct RunPlanFlexNextDays: View {
    @ObservedObject private var store = RunPlanV2Store.shared
    /// The week's Monday (`RunPlanV2Store.weekStart`).
    let week: String
    /// The day shown below the strip (not today), outlined.
    var selected: String? = nil
    let onSelect: (String) -> Void
    var onView: (String) -> Void = { _ in }

    private var today: String { RunPlanV2Date.todayKey() }
    private var dates: [String] { (0..<7).compactMap { RunPlanV2Date.addingDays($0, to: week) } }
    /// Days the flexible picker accepts (server: today … today + 6).
    private func plannable(_ key: String) -> Bool {
        guard let last = RunPlanV2Date.addingDays(6, to: today) else { return false }
        return key >= today && key <= last
    }

    /// Weeks other than this one that the tiles reach.
    private var laterWeeks: [String] {
        let thisWeek = RunPlanV2Store.weekStart(of: today)
        var weeks: [String] = []
        for key in dates {
            let monday = RunPlanV2Store.weekStart(of: key)
            if monday != thisWeek, !weeks.contains(monday) { weeks.append(monday) }
        }
        return weeks
    }

    private func day(_ key: String) -> RunPlanV2Day? {
        store.days(weekOf: RunPlanV2Store.weekStart(of: key))?.first { $0.dateKey == key }
    }

    var body: some View {
        let moved = store.flexMovedDates
        let keys = dates
        let anyLocked = keys.contains { day($0)?.isFlexLocked == true }
        let anyMoved = !moved.isDisjoint(with: keys)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                RPV2Eyebrow(text: week == RunPlanV2Store.weekStart(of: today)
                            ? String(localized: "This week")
                            : String(localized: "Week of \(RPV2Format.dayHeader(week))"))
                Spacer(minLength: 6)
                Text(String(localized: "tap a day to plan it"))
                    .madFont(size: 11, weight: .bold, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            HStack(spacing: 4) {
                ForEach(keys, id: \.self) { key in
                    tile(key, day: day(key), moved: moved.contains(key))
                }
            }
            if anyLocked || anyMoved {
                HStack(spacing: 12) {
                    if anyLocked {
                        HStack(spacing: 4) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9, weight: .black))
                                .accessibilityHidden(true)
                            Text(String(localized: "Your pick"))
                        }
                    }
                    if anyMoved {
                        HStack(spacing: 5) {
                            Circle().fill(RPV2Colors.orange).frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Text(String(localized: "Moved to fit"))
                        }
                    }
                }
                .madFont(size: 11, weight: .bold, design: .rounded, maxScale: 1.4)
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
        }
        // Next week's days, when the tiles reach past Sunday (reloads when
        // the store drops its other weeks after a fresh plan).
        .task(id: weekTaskId) {
            for monday in laterWeeks { await store.loadWeek(monday) }
        }
    }

    private var weekTaskId: String {
        today + "|" + laterWeeks.map { "\($0):\(store.days(weekOf: $0) == nil)" }.joined(separator: ",")
    }

    @ViewBuilder
    private func tile(_ key: String, day: RunPlanV2Day?, moved: Bool) -> some View {
        let label = accessibility(key, day: day, moved: moved)
        if let day, !day.dayStatus.isComplete, plannable(key) {
            Button {
                MADHaptics.tap()
                onSelect(key)
            } label: {
                face(key, day: day, moved: moved)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityHint(String(localized: "Plans this day"))
        } else if day != nil {
            // Past, done, or too far ahead to plan: show it below; again = deselect.
            Button {
                MADHaptics.tap()
                onView(key)
            } label: {
                face(key, day: day, moved: moved)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityHint(selected == key ? String(localized: "Back to today") : String(localized: "Shows this day"))
            .accessibilityAddTraits(selected == key ? .isSelected : [])
        } else if store.days(weekOf: RunPlanV2Store.weekStart(of: key)) != nil {
            // Loaded, no plan day (before the plan started): a blank.
            face(key, day: nil, moved: false)
                .opacity(0.45)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
        } else if day == nil {
            Button {
                Task { await store.loadWeek(RunPlanV2Store.weekStart(of: key)) }
            } label: {
                face(key, day: nil, moved: false)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
        } else {
            face(key, day: day, moved: moved)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
        }
    }

    private func face(_ key: String, day: RunPlanV2Day?, moved: Bool) -> some View {
        let isToday = key == today
        let tint = RunPlanFlexCopy.tint(day)
        return VStack(spacing: 2) {
            Text(isToday ? String(localized: "Today").uppercased() : RPV2Format.weekdayShort(key).uppercased())
                .madFont(size: 11, weight: .black, design: .rounded, maxScale: 1.2)
                .foregroundStyle(isToday ? Color.white : Color.white.opacity(0.5))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(RPV2Format.dayOfMonth(key))
                .madFont(size: 15, weight: .black, design: .rounded, maxScale: 1.2)
                .foregroundStyle(.white)
                .lineLimit(1)
            ring(day, tint: tint)
                .frame(width: 30, height: 30)
                .padding(.top, 2)
            Text(day.map(RunPlanFlexCopy.shortLabel) ?? " ")
                .madFont(size: 11, weight: .heavy, design: .rounded, maxScale: 1.2)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.top, 2)
            ZStack {
                if day?.isFlexLocked == true {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9, weight: .black))
                        .foregroundStyle(.white.opacity(0.75))
                } else if moved {
                    Circle().fill(RPV2Colors.orange).frame(width: 6, height: 6)
                }
            }
            .frame(height: 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .padding(.horizontal, 2)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isToday ? Color(red: 0.118, green: 0.102, blue: 0.078) : RPV2Colors.card)
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected == key ? RPV2Colors.orange : isToday ? Color.white : RPV2Colors.cardStroke,
                                  lineWidth: selected == key ? 2 : 1))
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private func ring(_ day: RunPlanV2Day?, tint: Color) -> some View {
        ZStack {
            if let day, day.dayStatus.isComplete {
                Circle().fill(RPV2Colors.green)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .black))
                    .foregroundStyle(.black)
            } else if let day {
                Circle().strokeBorder(tint, lineWidth: 2)
                Text(day.isWalk ? String(localized: "Rest") : RPV2Format.number(day.miles))
                    .font(.system(size: 11, weight: .black, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(tint)
                    .padding(3)
            } else {
                Circle().strokeBorder(Color.white.opacity(0.15), lineWidth: 2)
                Text(verbatim: "–")
                    .font(.system(size: 11, weight: .black, design: .rounded))
                    .foregroundStyle(.white.opacity(0.4))
            }
        }
    }

    private func accessibility(_ key: String, day: RunPlanV2Day?, moved: Bool) -> String {
        var parts = [RPV2Format.dayHeader(key)]
        if key == today { parts.insert(String(localized: "Today"), at: 0) }
        if let day {
            parts.append(day.isWalk ? String(localized: "Rest day") : RPV2Format.title(day))
            if day.dayStatus.isComplete { parts.append(String(localized: "done")) }
            if day.isFlexLocked { parts.append(String(localized: "your pick")) }
        } else {
            parts.append(String(localized: "not loaded"))
        }
        if moved { parts.append(String(localized: "moved to fit")) }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Today, locked

/// Today is the runner's pick: "YOUR PICK" with a lock, the title, "4.5 mi ·
/// about 62 min · zone 2", Start (the plan's start-run path) and Change
/// (the day sheet for today).
struct RunPlanFlexLockedTodayCard: View {
    let day: RunPlanV2Day
    let onStart: () -> Void
    let onChange: () -> Void

    var body: some View {
        RPV2Card(stroke: RPV2Colors.green.opacity(0.53), radius: 20, padding: 14) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10, weight: .black))
                        .accessibilityHidden(true)
                    Text(String(localized: "Your pick").uppercased())
                        .madFont(size: 11, weight: .black, design: .rounded, maxScale: 1.3)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundStyle(RPV2Colors.green)
                Spacer(minLength: 6)
                Button(String(localized: "Change")) {
                    MADHaptics.tap()
                    onChange()
                }
                .madFont(size: 12, weight: .black, design: .rounded, maxScale: 1.4)
                .foregroundStyle(.white.opacity(0.6))
                .buttonStyle(.plain)
                .frame(minHeight: 32)
                .fixedSize()
                .accessibilityHint(String(localized: "Pick a different run for today"))
            }
            Text(RPV2Format.title(day))
                .madFont(size: 26, weight: .black, design: .rounded, maxScale: 1.4)
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .padding(.top, 2)
            if let meta {
                Text(meta)
                    .madFont(size: 14, weight: .heavy, design: .rounded)
                    .foregroundStyle(.white.opacity(0.8))
                    .madBodyLines(2)
                    .padding(.top, 2)
            }
            if !day.isWalk {
                RPV2Button(title: String(localized: "Start"), icon: "play.fill", action: onStart)
                    .padding(.top, 12)
            }
        }
    }

    /// "4.5 mi · about 62 min · zone 2".
    private var meta: String? {
        var parts: [String] = []
        if day.isWalk {
            return String(localized: "Walk days still keep your streak: 1 mile or 10k steps.")
        }
        if day.miles > 0 { parts.append(RPV2Format.distance(day.miles)) }
        if let m = RunPlanFlexCopy.dayMinutes(day) { parts.append(String(localized: "about \(m) min")) }
        if day.dayKind == .easy || day.dayKind == .long { parts.append(String(localized: "zone 2")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Option rows

/// One option: a colour bar, RECOMMENDED on its own line above the title,
/// "mi · N min · key", the first thing it moves (day sheet), and a red Do
/// (today's recommended) or a chevron. The whole row is the button.
struct RunPlanFlexOptionRow: View {
    let option: RunPlanV2FlexOption
    var recommended = false
    /// Red "Do" instead of the chevron (today's recommended option).
    var showsDo = false
    /// The option's first move, in orange (the day sheet).
    var note: String? = nil
    /// The rest option's "1 of 3 banked".
    var restLine: String? = nil
    var busy = false
    /// What the day holds now (no tap).
    var checked = false
    let onTap: () -> Void

    private static let recommendedFill = Color(red: 0.106, green: 0.086, blue: 0.067)

    private var meta: String {
        option.isRest ? (restLine ?? "") : RunPlanFlexCopy.optionMeta(option)
    }

    var body: some View {
        Button {
            guard !checked else { return }
            onTap()
        } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    if recommended {
                        Text(String(localized: "Recommended").uppercased())
                            .madFont(size: 11, weight: .black, design: .rounded, maxScale: 1.3)
                            .tracking(0.4)
                            .foregroundStyle(RPV2Colors.orange)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(RPV2Colors.orange.opacity(0.13)))
                            .padding(.bottom, 3)
                    }
                    Text(RunPlanFlexCopy.optionTitle(option))
                        .madFont(size: 15, weight: .black, design: .rounded)
                        .foregroundStyle(.white)
                        .madNameLines()
                    if !meta.isEmpty {
                        Text(meta)
                            .madFont(size: 12, weight: .heavy, design: .rounded)
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    if let note, !note.isEmpty {
                        Text(note)
                            .madFont(size: 11, weight: .bold, design: .rounded)
                            .foregroundStyle(RPV2Colors.orange)
                            .madBodyLines(2)
                            .multilineTextAlignment(.leading)
                    }
                    if let warning = option.warnings.first {
                        Text(warning)
                            .madFont(size: 11, weight: .semibold, design: .rounded)
                            .foregroundStyle(RPV2Colors.orange.opacity(0.85))
                            .madBodyLines(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .leading) {
                Rectangle().fill(RunPlanFlexCopy.tint(option)).frame(width: 4)
            }
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(recommended ? Self.recommendedFill : RPV2Colors.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(stroke, style: StrokeStyle(lineWidth: 1, dash: option.isRest ? [4, 3] : [])))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(checked ? [.isButton, .isSelected] : .isButton)
    }

    private var stroke: Color {
        if checked { return RPV2Colors.green.opacity(0.5) }
        if recommended { return RPV2Colors.orange.opacity(0.67) }
        return RPV2Colors.cardStroke
    }

    private var trailing: some View {
        ZStack {
            if busy {
                ProgressView().tint(.white)
            } else if checked {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .black))
                    .foregroundStyle(RPV2Colors.green)
            } else if showsDo {
                Text(String(localized: "Do"))
                    .madFont(size: 14, weight: .black, design: .rounded, maxScale: 1.3)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .black))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(.horizontal, showsDo ? 12 : 0)
        .frame(minWidth: 40, minHeight: 34)
        .background(Capsule().fill(showsDo && !checked && !busy ? RPV2Colors.red : Color.white.opacity(0.08)))
        .accessibilityHidden(true)
    }
}

// MARK: - Today's options (inline)

/// "PICK TODAY'S RUN": today's options from the store's cached read, the
/// recommended one first with a red Do. A tap is the pick (and locks today).
struct RunPlanFlexPickList: View {
    @ObservedObject private var store = RunPlanV2Store.shared
    var date: String = RunPlanV2Date.todayKey()
    var title: String = String(localized: "Pick today's run")
    /// Tick the option the day holds now (the pre-run screen).
    var showsCurrent = false
    /// Offered when there is nothing to pick (or the read failed).
    var onStart: (() -> Void)? = nil
    @State private var busyId: String?
    @State private var error: String?
    /// The option waiting on the confirm step (it changes other days).
    @State private var confirming: RunPlanV2FlexOption?

    private var options: RunPlanV2FlexOptions? {
        store.flexOptionsDate == date ? store.flexOptions : nil
    }

    var body: some View {
        let rows = options.map(RunPlanFlexCopy.orderedRows) ?? []
        VStack(alignment: .leading, spacing: 8) {
            RPV2Eyebrow(text: title)
            if !rows.isEmpty {
                let topId = rows.first?.id
                let restLine = RunPlanFlexCopy.bankedLine(options?.rest_bank ?? store.plan?.rest_bank)
                ForEach(rows) { option in
                    RunPlanFlexOptionRow(option: option,
                                         recommended: option.id == topId,
                                         showsDo: option.id == topId,
                                         note: RunPlanFlexCopy.changesNote(option, date: date),
                                         restLine: restLine,
                                         busy: busyId == option.id,
                                         checked: showsCurrent && option.isCurrent) { tap(option) }
                        .disabled(busyId != nil)
                }
            } else if store.flexOptionsLoading {
                RPV2Card(radius: 16, padding: 14) {
                    ProgressView().tint(.white).frame(maxWidth: .infinity, minHeight: 60)
                }
            } else if store.flexOptionsFailed {
                Button { Task { await store.loadFlexOptions(date: date, force: true) } } label: {
                    RPV2Notice(icon: "arrow.clockwise", text: String(localized: "Couldn't load today's options. Tap to try again."),
                               tint: RPV2Colors.orange)
                }
                .buttonStyle(.plain)
                startFallback
            } else if options != nil {
                RPV2Notice(icon: "calendar", text: String(localized: "Nothing left to pick today. Any run still counts."))
                startFallback
            }
            if let error {
                RPV2Notice(icon: "exclamationmark.triangle.fill", text: error, tint: RPV2Colors.orange)
            }
        }
        .task(id: date) { await store.loadFlexOptions(date: date) }
        .sheet(item: $confirming) { option in
            RunPlanFlexConfirmSheet(option: option, date: date) {
                confirming = nil
                pick(option)
            }
        }
    }

    /// A pick that touches no other day applies at once; one that does opens
    /// the confirm step first.
    private func tap(_ option: RunPlanV2FlexOption) {
        if RunPlanFlexCopy.needsConfirm(option, date: date) {
            MADHaptics.tap()
            confirming = option
        } else {
            pick(option)
        }
    }

    @ViewBuilder
    private var startFallback: some View {
        if let onStart {
            RPV2Button(title: String(localized: "Start today's run"), icon: "play.fill", action: onStart)
        }
    }

    private func pick(_ option: RunPlanV2FlexOption) {
        guard busyId == nil else { return }
        MADHaptics.tap()
        busyId = option.id
        error = nil
        Task {
            defer { busyId = nil }
            do {
                try await store.pickFlexOption(option, date: date)
                MADHaptics.success()
            } catch let e as RunPlanV2Error {
                error = e.message
            } catch {
                self.error = RunPlanV2Error.offline.message
            }
        }
    }
}

// MARK: - Day sheet

/// "Plan Friday": that date's options (its own read, any date today … today
/// + 6) in the row style, each with the first thing it moves, then Rest day,
/// then "Let the plan decide" (the `auto` option, only when offered). A tap
/// picks, refreshes the plan and closes the sheet.
struct RunPlanFlexDaySheet: View {
    let date: String
    @ObservedObject private var store = RunPlanV2Store.shared
    @Environment(\.dismiss) private var dismiss
    @State private var options: RunPlanV2FlexOptions?
    @State private var failed = false
    @State private var busyId: String?
    @State private var error: String?
    /// The option waiting on the confirm step (it changes other days).
    @State private var confirming: RunPlanV2FlexOption?

    private static let sheetFill = Color(red: 0.055, green: 0.055, blue: 0.067)

    private var isToday: Bool { date == RunPlanV2Date.todayKey() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                header
                content
                if let error {
                    RPV2Notice(icon: "exclamationmark.triangle.fill", text: error, tint: RPV2Colors.orange)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 24)
        }
        .background(Self.sheetFill.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .task(id: date) { await load() }
        .sheet(item: $confirming) { option in
            RunPlanFlexConfirmSheet(option: option, date: date) {
                confirming = nil
                pick(option)
            }
        }
    }

    /// A pick that touches no other day applies at once; one that does opens
    /// the confirm step first.
    private func tap(_ option: RunPlanV2FlexOption) {
        if RunPlanFlexCopy.needsConfirm(option, date: date) {
            MADHaptics.tap()
            confirming = option
        } else {
            pick(option)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(isToday ? String(localized: "Plan today")
                             : String(localized: "Plan \(RunPlanFlexCopy.weekdayName(of: date))"))
                    .madFont(size: 22, weight: .black, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                Button(String(localized: "Done")) { dismiss() }
                    .madFont(size: 13, weight: .black, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white.opacity(0.6))
                    .buttonStyle(.plain)
                    .frame(minHeight: 32)
                    .fixedSize()
            }
            Text(String(localized: "\(RunPlanFlexCopy.monthDay(date)) · the rest of the week fits around it"))
                .madFont(size: 12, weight: .bold, design: .rounded)
                .foregroundStyle(.white.opacity(0.55))
                .madBodyLines(2)
        }
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var content: some View {
        if let options {
            let rows = RunPlanFlexCopy.orderedRows(options)
            let topId = rows.first?.id
            let restLine = RunPlanFlexCopy.bankedLine(options.rest_bank ?? store.plan?.rest_bank)
            if rows.isEmpty {
                RPV2Notice(icon: "calendar", text: String(localized: "Nothing to plan for this day."))
            }
            ForEach(rows) { option in
                RunPlanFlexOptionRow(option: option,
                                     recommended: option.id == topId,
                                     note: RunPlanFlexCopy.changesNote(option, date: date),
                                     restLine: restLine,
                                     busy: busyId == option.id,
                                     checked: option.isCurrent) { tap(option) }
                    .disabled(busyId != nil)
            }
            if let auto = options.options.first(where: \.isAuto) {
                Button { tap(auto) } label: {
                    Group {
                        if busyId == auto.id {
                            ProgressView().tint(.white)
                        } else {
                            VStack(spacing: 2) {
                                Label(String(localized: "Remove my pick"), systemImage: "lock.open")
                                    .madFont(size: 14, weight: .black, design: .rounded)
                                    .foregroundStyle(.white)
                                Text(String(localized: "The plan picks this day again"))
                                    .madFont(size: 11, weight: .bold, design: .rounded)
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(busyId != nil)
                .accessibilityHint(String(localized: "Unlocks this day so the plan can move it"))
                .padding(.top, 4)
            }
        } else if failed {
            Button { Task { await load() } } label: {
                RPV2Notice(icon: "arrow.clockwise", text: String(localized: "Couldn't load this day's options. Tap to try again."),
                           tint: RPV2Colors.orange)
            }
            .buttonStyle(.plain)
        } else {
            ProgressView().tint(.white).frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    private func load() async {
        failed = false
        do {
            options = try await store.fetchFlexOptions(for: date)
        } catch {
            if options == nil { failed = true }
        }
    }

    private func pick(_ option: RunPlanV2FlexOption) {
        guard busyId == nil else { return }
        MADHaptics.tap()
        busyId = option.id
        error = nil
        Task {
            defer { busyId = nil }
            do {
                try await store.pickFlexOption(option, date: date)
                MADHaptics.success()
                dismiss()
            } catch let e as RunPlanV2Error {
                error = e.message
                if e == .invalid("option_gone") { await load() }
            } catch {
                self.error = RunPlanV2Error.offline.message
            }
        }
    }
}

// MARK: - Confirm a pick that changes other days

/// Before a pick that moves, replaces or drops any other day: every such day
/// with before → after and the server's plain reason (`why`), what's left
/// out, and the weeks' planned miles before → after. Nothing changes until
/// "Pick it" (David's rule, Dec 5 2026; mockup /m/mad-run-plan-pick-confirm).
struct RunPlanFlexConfirmSheet: View {
    let option: RunPlanV2FlexOption
    let date: String
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    private static let sheetFill = Color(red: 0.055, green: 0.055, blue: 0.067)

    private var changes: [RunPlanV2FlexChange] {
        RunPlanFlexCopy.otherChanges(option, date: date).sorted { ($0.local_date ?? "") < ($1.local_date ?? "") }
    }

    private var count: Int { changes.count + option.dropped.count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "\(RunPlanFlexCopy.optionTitle(option)) on \(RunPlanFlexCopy.weekdayName(of: date))"))
                        .madFont(size: 20, weight: .black, design: .rounded, maxScale: 1.4)
                        .foregroundStyle(.white)
                        .madBodyLines(2)
                    Text(count == 1 ? String(localized: "Changes 1 other day. Nothing changes until you confirm.")
                                    : String(localized: "Changes \(count) other days. Nothing changes until you confirm."))
                        .madFont(size: 13, weight: .bold, design: .rounded)
                        .foregroundStyle(.white.opacity(0.6))
                        .madBodyLines(3)
                }
                ForEach(Array(changes.enumerated()), id: \.offset) { _, change in
                    changeCard(change)
                }
                ForEach(Array(option.dropped.enumerated()), id: \.offset) { _, dropped in
                    droppedCard(dropped)
                }
                if !option.weeks.isEmpty {
                    VStack(spacing: 3) {
                        ForEach(Array(option.weeks.enumerated()), id: \.offset) { _, week in
                            weekLine(week)
                        }
                    }
                    .padding(.top, 2)
                }
                RPV2Button(title: String(localized: "Pick it")) {
                    dismiss()
                    onConfirm()
                }
                .padding(.top, 4)
                Button { dismiss() } label: {
                    Text(String(localized: "Keep my plan as it is"))
                        .madFont(size: 14, weight: .black, design: .rounded)
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 24)
        }
        .background(Self.sheetFill.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }

    private func dayLabel(_ key: String?) -> String {
        guard let key else { return "" }
        return "\(RPV2Format.weekdayShort(key)) \(RunPlanFlexCopy.monthDay(key))".uppercased()
    }

    private func changeCard(_ change: RunPlanV2FlexChange) -> some View {
        RPV2Card(radius: 16, padding: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(dayLabel(change.local_date))
                    .madFont(size: 11, weight: .black, design: .rounded, maxScale: 1.3)
                    .tracking(0.6)
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { beforeAfter(change) }
                    VStack(alignment: .leading, spacing: 2) { beforeAfter(change) }
                }
                if let why = change.why, !why.isEmpty {
                    Text(why)
                        .madFont(size: 12, weight: .bold, design: .rounded)
                        .foregroundStyle(.white.opacity(0.62))
                        .madBodyLines(4)
                }
            }
        }
    }

    @ViewBuilder
    private func beforeAfter(_ change: RunPlanV2FlexChange) -> some View {
        if let before = change.before_title, !before.isEmpty {
            Text(before)
                .madFont(size: 14, weight: .black, design: .rounded)
                .strikethrough()
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Image(systemName: "arrow.right")
                .madFont(size: 11, weight: .black, maxScale: 1.15)
                .foregroundStyle(.white.opacity(0.6))
                .accessibilityLabel(String(localized: "becomes"))
        }
        Text(change.after.map(RPV2Format.title) ?? String(localized: "Rest day"))
            .madFont(size: 14, weight: .black, design: .rounded)
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private func droppedCard(_ dropped: RunPlanV2FlexDropped) -> some View {
        RPV2Card(stroke: RPV2Colors.orange.opacity(0.45), radius: 16, padding: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "\(dropped.title ?? String(localized: "A run")) · left out").uppercased())
                    .madFont(size: 11, weight: .black, design: .rounded, maxScale: 1.3)
                    .tracking(0.6)
                    .foregroundStyle(RPV2Colors.orange)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                Text(dropped.why ?? String(localized: "No day left for it in the next 7 days."))
                    .madFont(size: 12, weight: .bold, design: .rounded)
                    .foregroundStyle(.white.opacity(0.62))
                    .madBodyLines(4)
            }
        }
    }

    private func weekLine(_ week: RunPlanV2FlexWeek) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(week.monday.map(RunPlanFlexCopy.weekLabel) ?? String(localized: "This week"))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text("\(RPV2Format.distance(week.before_mi ?? 0)) → \(RPV2Format.distance(week.after_mi ?? 0))")
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .madFont(size: 13, weight: .heavy, design: .rounded)
    }
}

// MARK: - Settings rows

/// A saved pattern or day note in plan settings, with its delete button.
struct RunPlanScheduleRuleRow: View {
    let title: String
    let kind: RunPlanV2DayRuleKind?
    let note: String?
    var busy = false
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            SettingsGlyph(icon: RunPlanFlexCopy.ruleIcon(kind), tint: RPV2Colors.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .madFont(size: 16, weight: .medium, design: .rounded)
                    .foregroundStyle(.primary)
                    .madNameLines()
                Text(verbatim: subtitle)
                    .madFont(size: 12, design: .rounded)
                    .foregroundStyle(.secondary)
                    .madBodyLines(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDelete) {
                Group {
                    if busy { ProgressView() } else { Image(systemName: "trash") }
                }
                .madFont(size: 15, weight: .semibold, maxScale: 1.3)
                .foregroundStyle(.red)
                .frame(minWidth: 36, minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityLabel(String(localized: "Delete"))
        }
        .padding(.vertical, 6)
    }

    private var subtitle: String {
        let rule = RunPlanFlexCopy.ruleLabel(kind)
        guard let note, !note.isEmpty else { return rule }
        return "\(rule) · \(note)"
    }
}
