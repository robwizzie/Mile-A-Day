import SwiftUI

// Flexible plan (contract `mad-run-plans-flex-contract`, Dec 2 2026): the
// week as a budget (`RunPlanFlexWeekCard`) and today's options from
// `GET /flex/options` (`RunPlanFlexTodaySection`). Every number is the
// server's; a tap on an option is the decision (`RunPlanV2Store.pickFlexOption`).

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

    /// "Rest day · 2 banked".
    static func restTitle(banked: Int?) -> String {
        guard let n = banked else { return String(localized: "Rest day") }
        return String(localized: "Rest day · \(n) banked")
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

// MARK: - Week budget

/// What the week still needs: each session done / left / dropped, the
/// week's miles, the zone 2 balance and the rest bank.
struct RunPlanFlexWeekCard: View {
    let plan: RunPlanV2Plan

    var body: some View {
        RPV2Card(radius: 20, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                RPV2Eyebrow(text: String(localized: "This week"))
                if let budget = plan.week_budget {
                    if let text = budget.text, !text.isEmpty {
                        Text(text)
                            .madFont(size: 13, weight: .semibold, design: .rounded)
                            .foregroundStyle(.white.opacity(0.8))
                            .madBodyLines(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !budget.items.isEmpty {
                        VStack(spacing: 6) {
                            ForEach(budget.items) { item in itemRow(item) }
                        }
                    }
                    milesBar(budget)
                }
                if let z = plan.zone2, let text = z.text, !text.isEmpty {
                    meter(icon: "heart.fill", tint: RPV2Colors.green, text: text,
                          fraction: fraction(Double(z.done_min ?? 0), of: Double(z.planned_min ?? 0)))
                }
                if let bank = plan.rest_bank {
                    meter(icon: "moon.zzz.fill", tint: RPV2Colors.blue, text: bankLine(bank),
                          fraction: bank.progress.map { min(max($0, 0), 1) })
                }
            }
        }
    }

    private func fraction(_ done: Double, of total: Double) -> Double? {
        total > 0 ? min(max(done / total, 0), 1) : nil
    }

    private func bankLine(_ bank: RunPlanV2RestBank) -> String {
        if let t = bank.text, !t.isEmpty { return t }
        let days = bank.days ?? 0
        if let cap = bank.cap { return String(localized: "Rest bank: \(days) of \(cap)") }
        return String(localized: "Rest bank: \(days)")
    }

    private func itemRow(_ item: RunPlanV2WeekBudgetItem) -> some View {
        let status = item.budgetStatus
        let dim = status == .dropped || status == .done
        return HStack(spacing: 8) {
            statusGlyph(status, kind: item.dayKind)
            if let date = item.local_date, !date.isEmpty {
                Text(RPV2Format.weekdayShort(date))
                    .madFont(size: 11, weight: .black, design: .rounded, maxScale: 1.3)
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .frame(minWidth: 30, alignment: .leading)
            }
            Text(itemTitle(item))
                .madFont(size: 13, weight: .heavy, design: .rounded)
                .foregroundStyle(.white.opacity(dim ? 0.5 : 0.9))
                .strikethrough(status == .dropped)
                .madNameLines()
                .frame(maxWidth: .infinity, alignment: .leading)
            if item.isKey, status == .left {
                Text(String(localized: "Key"))
                    .madFont(size: 10, weight: .black, design: .rounded, maxScale: 1.3)
                    .foregroundStyle(RPV2Colors.tint(item.dayKind))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(RPV2Colors.tint(item.dayKind).opacity(0.13)))
                    .lineLimit(1)
                    .fixedSize()
            }
            if let label = statusLabel(status) {
                Text(label)
                    .madFont(size: 11, weight: .bold, design: .rounded, maxScale: 1.3)
                    .foregroundStyle(status == .done ? RPV2Colors.green : .white.opacity(0.5))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func itemTitle(_ item: RunPlanV2WeekBudgetItem) -> String {
        if let t = item.title, !t.isEmpty { return t }
        if let mi = item.distance_mi, mi > 0 { return "\(RPV2Format.kindLabel(item.dayKind)) \(RPV2Format.distance(mi))" }
        return RPV2Format.kindLabel(item.dayKind)
    }

    @ViewBuilder
    private func statusGlyph(_ status: RunPlanV2WeekBudgetItem.Status, kind: RunPlanV2DayKind) -> some View {
        Group {
            switch status {
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(RPV2Colors.green)
            case .dropped: Image(systemName: "minus.circle").foregroundStyle(.white.opacity(0.4))
            case .rest: Image(systemName: "moon.zzz.fill").foregroundStyle(RPV2Colors.blue)
            case .left: Image(systemName: "circle").foregroundStyle(RPV2Colors.tint(kind))
            }
        }
        .madFont(size: 13, weight: .bold, maxScale: 1.15)
        .frame(width: 18)
        .accessibilityHidden(true)
    }

    /// Nothing for a session still to run (the open circle says it): "Left"
    /// read as a side, not as "to do" (Dec 2 2026).
    private func statusLabel(_ status: RunPlanV2WeekBudgetItem.Status) -> String? {
        switch status {
        case .done: return String(localized: "Done")
        case .left: return nil
        case .dropped: return String(localized: "Skipped")
        case .rest: return String(localized: "Rest")
        }
    }

    @ViewBuilder
    private func milesBar(_ budget: RunPlanV2WeekBudget) -> some View {
        if let planned = budget.miles_planned, planned > 0 {
            let done = max(budget.miles_done ?? 0, 0)
            let unit = DistanceUnits.current.abbreviation
            meter(icon: "figure.run", tint: RPV2Colors.orange,
                  text: String(localized: "\(RPV2Format.number(done)) of \(RPV2Format.number(planned)) \(unit) run"),
                  fraction: min(done / planned, 1))
        }
    }

    private func meter(icon: String, tint: Color, text: String, fraction: Double?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: icon)
                    .madFont(size: 11, weight: .bold, maxScale: 1.15)
                    .foregroundStyle(tint)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                Text(text)
                    .madFont(size: 12, weight: .semibold, design: .rounded)
                    .foregroundStyle(.white.opacity(0.7))
                    .madBodyLines(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let fraction {
                GeometryReader { bar in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.1))
                        Capsule().fill(tint).frame(width: bar.size.width * fraction)
                    }
                }
                .frame(height: 5)
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Today's options

/// Today on a flexible plan: the code's top pick big with "Do this", the
/// others (up to 3) as compact rows. Reads and picks through the store.
struct RunPlanFlexTodaySection: View {
    @ObservedObject private var store = RunPlanV2Store.shared
    var date: String = RunPlanV2Date.todayKey()
    /// Eyebrow above the section.
    var title: String = String(localized: "Today")
    @State private var busyId: String?
    @State private var error: String?

    private var options: RunPlanV2FlexOptions? {
        store.flexOptionsDate == date ? store.flexOptions : nil
    }

    /// The option today holds now: the server's `current` (a local id went
    /// stale when a pick rearranged the week).
    private var pickedId: String? { options?.options.first(where: \.isCurrent)?.id }
    /// The runner asked to see options without checking in first.
    @State private var skippedCheckin = false
    /// The check-in card is open again to change today's answers.
    @State private var editingCheckin = false

    private var checkedIn: Bool { options?.readiness?.from_checkin ?? false }

    private var banked: Int? { options?.rest_bank?.days ?? store.plan?.rest_bank?.days }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RPV2Eyebrow(text: title)
            if options != nil, (!checkedIn && !skippedCheckin) || editingCheckin {
                // How you feel first: the options are ranked by it.
                RunPlanFlexCheckinCard(date: date, initial: options?.readiness,
                                       onDone: { editingCheckin = false },
                                       onSkip: checkedIn ? nil : { skippedCheckin = true })
            } else if let options, let top = options.recommended {
                if let r = options.readiness, checkedIn { readinessLine(r) }
                recommendedCard(top)
                ForEach(Array(options.alternatives.prefix(3))) { option in
                    alternativeRow(option)
                }
            } else if store.flexOptionsLoading {
                RPV2Card(radius: 20, padding: 14) {
                    ProgressView().tint(.white).frame(maxWidth: .infinity, minHeight: 80)
                }
            } else if store.flexOptionsFailed {
                Button { Task { await store.loadFlexOptions(date: date, force: true) } } label: {
                    RPV2Notice(icon: "arrow.clockwise", text: String(localized: "Couldn't load today's options. Tap to try again."),
                               tint: RPV2Colors.orange)
                }
                .buttonStyle(.plain)
            } else if options != nil {
                RPV2Notice(icon: "calendar", text: String(localized: "Nothing left to pick today. Any run still counts."))
            }
            if let error {
                RPV2Notice(icon: "exclamationmark.triangle.fill", text: error, tint: RPV2Colors.orange)
            }
        }
        .task(id: date) { await store.loadFlexOptions(date: date) }
    }

    private func label(_ option: RunPlanV2FlexOption) -> String {
        if option.isRest { return RunPlanFlexCopy.restTitle(banked: banked) }
        if let l = option.label, !l.isEmpty { return l }
        if option.isOwn { return String(localized: "Your own run") }
        if let day = option.day { return RPV2Format.title(day) }
        return String(localized: "Option")
    }

    private func recommendedCard(_ option: RunPlanV2FlexOption) -> some View {
        let picked = pickedId == option.id
        return RPV2Card(stroke: RPV2Colors.orange.opacity(0.4), radius: 20, padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(String(localized: "Suggested"))
                        .madFont(size: 11, weight: .black, design: .rounded, maxScale: 1.3)
                        .foregroundStyle(RPV2Colors.orange)
                        .lineLimit(1)
                        .fixedSize()
                    Spacer(minLength: 4)
                    if let day = option.day, !option.isRest { RPV2KindPill(kind: day.dayKind) }
                }
                Text(label(option))
                    .madFont(size: 22, weight: .black, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .fixedSize(horizontal: false, vertical: true)
                if let m = minutesText(option) {
                    Label(m, systemImage: "clock")
                        .madFont(size: 13, weight: .heavy, design: .rounded)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
                if let reason = option.reason, !reason.isEmpty {
                    Text(reason)
                        .madFont(size: 13, design: .rounded)
                        .foregroundStyle(.white.opacity(0.7))
                        .madBodyLines(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                details(option)
                warnings(option.warnings, max: 3)
                if picked {
                    pickedLine
                } else {
                    RPV2Button(title: String(localized: "Do this"), icon: "checkmark",
                               isBusy: busyId == option.id) { pick(option) }
                        .disabled(busyId != nil)
                        .padding(.top, 2)
                }
            }
        }
    }

    /// What else the option moves or drops in the week.
    @ViewBuilder
    private func details(_ option: RunPlanV2FlexOption) -> some View {
        if !option.changes.isEmpty || !option.dropped.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(option.changes.prefix(3).enumerated()), id: \.offset) { _, c in
                    detailLine(icon: "arrow.right", text: changeText(c))
                }
                ForEach(Array(option.dropped.prefix(3).enumerated()), id: \.offset) { _, d in
                    detailLine(icon: "minus", text: droppedText(d))
                }
            }
        }
    }

    private func changeText(_ c: RunPlanV2FlexChange) -> String {
        let day = c.local_date.map(RPV2Format.weekdayShort) ?? ""
        let after = RPV2Format.changeLine(c.after)
        if let before = c.before_title, !before.isEmpty {
            return String(localized: "\(day): \(before) becomes \(after)")
        }
        return String(localized: "\(day): \(after)")
    }

    private func droppedText(_ d: RunPlanV2FlexDropped) -> String {
        let day = d.local_date.map(RPV2Format.weekdayShort) ?? ""
        let title = d.title ?? d.distance_mi.map(RPV2Format.distance) ?? String(localized: "a run")
        return String(localized: "\(day): \(title) dropped")
    }

    private func detailLine(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon)
                .madFont(size: 10, weight: .black, maxScale: 1.15)
                .foregroundStyle(.white.opacity(0.45))
                .padding(.top, 2)
                .accessibilityHidden(true)
            Text(text)
                .madFont(size: 12, weight: .medium, design: .rounded)
                .foregroundStyle(.white.opacity(0.6))
                .madBodyLines(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func warnings(_ list: [String], max: Int) -> some View {
        ForEach(Array(list.prefix(max).enumerated()), id: \.offset) { _, w in
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .madFont(size: 10, weight: .bold, maxScale: 1.15)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                Text(w)
                    .madFont(size: 12, weight: .semibold, design: .rounded)
                    .madBodyLines(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(RPV2Colors.orange)
        }
    }

    /// "About 45 min"; nil for rest or an unknown length.
    private func minutesText(_ option: RunPlanV2FlexOption) -> String? {
        guard !option.isRest, let m = option.minutes ?? option.day?.est_duration_s.map({ Int((Double($0) / 60).rounded()) }), m > 0 else { return nil }
        return String(localized: "About \(m) min")
    }

    /// Today's check-in answers, with a way to change them.
    private func readinessLine(_ r: RunPlanV2FlexReadiness) -> some View {
        var parts: [String] = []
        if let e = r.energy { parts.append(String(localized: "Energy \(e)/10")) }
        if let s = r.soreness { parts.append(String(localized: "Soreness \(s)/10")) }
        if let t = r.time_available_min { parts.append(t >= 240 ? String(localized: "60+ min") : String(localized: "\(t) min")) }
        return HStack(spacing: 8) {
            Text(parts.joined(separator: " · "))
                .madFont(size: 12, weight: .bold, design: .rounded)
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 4)
            Button(String(localized: "Change")) { editingCheckin = true }
                .madFont(size: 12, weight: .black, design: .rounded)
                .foregroundStyle(RPV2Colors.orange)
                .fixedSize()
        }
    }

    private var pickedLine: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
            Text(String(localized: "Today's run"))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .madFont(size: 13, weight: .black, design: .rounded)
        .foregroundStyle(RPV2Colors.green)
        .padding(.top, 2)
    }

    private func alternativeRow(_ option: RunPlanV2FlexOption) -> some View {
        let picked = pickedId == option.id
        return Button { if !picked { pick(option) } } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(label(option))
                        .madFont(size: 15, weight: .black, design: .rounded)
                        .foregroundStyle(.white)
                        .madNameLines()
                    if let m = minutesText(option) {
                        Label(m, systemImage: "clock")
                            .madFont(size: 12, weight: .heavy, design: .rounded)
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                    }
                    if let reason = option.reason, !reason.isEmpty {
                        Text(reason)
                            .madFont(size: 12, design: .rounded)
                            .foregroundStyle(.white.opacity(0.55))
                            .madBodyLines(2)
                            .multilineTextAlignment(.leading)
                    }
                    if let w = option.warnings.first {
                        Label { Text(w).madBodyLines(1) } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                        }
                        .madFont(size: 11, weight: .semibold, design: .rounded)
                        .foregroundStyle(RPV2Colors.orange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if busyId == option.id {
                        ProgressView().tint(.white)
                    } else if picked {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(RPV2Colors.green)
                    } else {
                        Image(systemName: "chevron.right").foregroundStyle(.white.opacity(0.35))
                    }
                }
                .madFont(size: 13, weight: .bold, maxScale: 1.15)
                .accessibilityHidden(true)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(RPV2Colors.card)
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(picked ? RPV2Colors.green.opacity(0.5) : RPV2Colors.cardStroke, lineWidth: 1))
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(busyId != nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(picked ? "" : String(localized: "Makes this today's run"))
    }

    private func pick(_ option: RunPlanV2FlexOption) {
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


// MARK: - Check-in before the options

/// "How do you feel today?" on a flexible plan: time, energy and soreness,
/// sent as today's check-in; the options are then ranked by it.
struct RunPlanFlexCheckinCard: View {
    @ObservedObject private var store = RunPlanV2Store.shared
    let date: String
    var initial: RunPlanV2FlexReadiness?
    var onDone: () -> Void = {}
    /// nil = no skip (changing answers already given).
    var onSkip: (() -> Void)?

    @State private var timeMin: Int?
    @State private var energy: Double = 6
    @State private var soreness: Double = 2
    @State private var sending = false
    @State private var error: String?
    @State private var seeded = false

    var body: some View {
        RPV2Card(radius: 20, padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                Text(String(localized: "How do you feel today?"))
                    .madFont(size: 18, weight: .black, design: .rounded, maxScale: 1.3)
                    .foregroundStyle(.white)
                Text(String(localized: "Your options are ranked by this."))
                    .madFont(size: 12, design: .rounded)
                    .foregroundStyle(.white.opacity(0.6))
                timeChips
                slider(String(localized: "Energy"), value: $energy, left: String(localized: "Drained"),
                       right: String(localized: "Energized"), tint: RPV2Colors.green)
                slider(String(localized: "Soreness"), value: $soreness, left: String(localized: "None"),
                       right: String(localized: "Very sore"), tint: RPV2Colors.orange)
                if let error {
                    RPV2Notice(icon: "exclamationmark.triangle.fill", text: error, tint: RPV2Colors.orange)
                }
                RPV2Button(title: String(localized: "See today's options"), icon: "arrow.right", isBusy: sending) { send() }
                    .disabled(sending)
                if let onSkip {
                    Button(String(localized: "Skip for now")) { onSkip() }
                        .madFont(size: 13, weight: .bold, design: .rounded)
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .onAppear {
            guard !seeded else { return }
            seeded = true
            if let r = initial {
                if let e = r.energy { energy = Double(e) }
                if let s = r.soreness { soreness = Double(s) }
                timeMin = r.time_available_min
            }
        }
    }

    private var timeChips: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Time available")).madFont(size: 13, weight: .bold, design: .rounded)
            HStack(spacing: 5) {
                ForEach([20, 30, 45, 240], id: \.self) { t in
                    let on = timeMin == t
                    Button {
                        MADHaptics.tap()
                        timeMin = on ? nil : t
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(t == 240 ? "60+" : "\(t)")
                                .madFont(size: 13, weight: .black, design: .rounded, maxScale: 1.3)
                            Text(String(localized: "min"))
                                .madFont(size: 10, weight: .heavy, design: .rounded, maxScale: 1.3)
                                .opacity(0.7)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(on ? .black : .white)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(on ? RPV2Colors.orange : Color.white.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t == 240 ? String(localized: "60 minutes or more") : String(localized: "\(t) minutes"))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, left: String, right: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).madFont(size: 13, weight: .bold, design: .rounded)
                Spacer(minLength: 4)
                Text("\(Int(value.wrappedValue))/10")
                    .madFont(size: 13, weight: .black, design: .rounded)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.8))
            }
            Slider(value: value, in: 0...10, step: 1)
                .tint(tint)
                .accessibilityLabel(title)
                .accessibilityValue("\(Int(value.wrappedValue)) / 10")
            HStack {
                Text(left)
                Spacer()
                Text(right)
            }
            .madFont(size: 11, weight: .heavy, design: .rounded)
            .foregroundStyle(.white.opacity(0.45))
        }
    }

    private func send() {
        MADHaptics.tap()
        sending = true
        error = nil
        Task {
            defer { sending = false }
            do {
                var req = RunPlanV2CheckinRequest()
                req.local_date = date
                req.time_available_min = timeMin
                req.energy = Int(energy)
                req.soreness = Int(soreness)
                _ = try await store.checkIn(req)
                await store.loadFlexOptions(date: date, force: true)
                onDone()
            } catch let e as RunPlanV2Error {
                error = e.message
            } catch {
                self.error = RunPlanV2Error.offline.message
            }
        }
    }
}
