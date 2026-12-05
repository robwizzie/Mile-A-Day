import SwiftUI

// Plan home (mockup screens 4, 11, 12): the tier badge, goals line, pending-
// proposal banner, the week strip with walk days, today's card (shoe +
// treadmill chips, Flamey's note), walk-day suggestion cards, Start today's
// run, and Ask Flamey (AI tiers) or the formula-tier note. Flexible plans
// swap the strip and today's card for the plan-ahead page
// (`RunPlanFlexViews.swift`): today's locked pick or today's options, then
// the week card (seven days, paged; tap a day to plan it or look at it).

struct RunPlanHomeView: View {
    @ObservedObject private var store = RunPlanV2Store.shared
    @ObservedObject private var analyzer = RunFitnessAnalyzer.shared
    @State private var showSetup = false
    @State private var showChat = false
    @State private var showConsent = false
    @State private var openProposal: RunPlanV2Proposal?
    @State private var showPreRun = false
    @State private var busyId: String?
    @State private var error: String?
    /// The day the card shows; nil = today (so it rolls over at midnight).
    @State private var selectedDate: String?
    /// The week the strip shows, by its Monday; nil = this week.
    @State private var shownWeek: String?
    /// Direction of the last page turn (the strip slides that way).
    @State private var pageForward = true
    /// Flexible plan: the day whose options sheet is open.
    @State private var flexDay: RunPlanFlexDayTarget?
    /// The run whose "how it went" page is open (the done tile's button).
    @State private var openWorkout: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let current = store.current {
                    content(current)
                } else if store.loaded {
                    RunPlanEmptyState()
                } else {
                    ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 60)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
        }
        // No plan yet: the one action sits at the bottom of the screen, in
        // reach, not wherever the text above it happens to end.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if store.current == nil, store.loaded {
                RPV2Button(title: String(localized: "Build my plan"), icon: "sparkles") { showSetup = true }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
                    .background(Color.black.opacity(0.92))
            }
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(String(localized: "Your plan"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if store.hasPlan {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { RunPlanV2SettingsView() } label: {
                        Image(systemName: "slider.horizontal.3")
                            .accessibilityLabel(String(localized: "Plan settings"))
                    }
                }
            }
        }
        .navigationDestination(item: $openProposal) { p in RunPlanProposalView(proposalId: p.id, initial: p) }
        .navigationDestination(isPresented: $showPreRun) { RunPlanPreRunView() }
        .navigationDestination(item: $openWorkout) { id in RunPlanPostRunView(workoutId: id) }
        .fullScreenCover(isPresented: $showSetup) { RunPlanSetupView() }
        .sheet(isPresented: $showChat) { RunPlanChatView() }
        .sheet(item: $flexDay) { target in RunPlanFlexDaySheet(date: target.date) }
        .sheet(isPresented: $showConsent) {
            RunPlanAnthropicConsentView { _ in showConsent = false }
        }
        .task {
            await store.refreshIfStale()
            if store.ai.needsAnthropicConsent, !RunPlanAnthropicConsentView.askedThisSession {
                RunPlanAnthropicConsentView.askedThisSession = true
                showConsent = true
            }
        }
        .refreshable {
            await store.refresh()
            if store.isFlexible {
                store.clearFlexMoved()
                await store.loadFlexOptions(force: true)
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func content(_ current: RunPlanV2Current) -> some View {
        let tier = store.coachTier
        header(current.plan, ai: tier.isAI)
        RunPlanHealthAccessCard()
        if let notice = store.coachNotice {
            coachNotice(notice)
        }
        let pending = store.pendingProposals
        if !pending.isEmpty {
            Button { openFirst(pending) } label: { RPV2ProposalBanner(count: pending.count) }
                .buttonStyle(.plain)
        }
        if current.plan.isFlexible {
            // Flexible plan (contract §9): today first, then the week.
            if let error {
                RPV2Notice(icon: "exclamationmark.triangle.fill", text: error, tint: RPV2Colors.orange)
            }
            flexToday(current, ai: tier.isAI)
            flexWeek(current.plan)
                .rpv2Rise(1)
            if selectedKey != todayKey {
                // A day tapped to look at (past, done, or too far ahead to plan).
                otherDay(selectedKey, flexible: true)
            }
        } else {
            weekPager(current.plan)
                .rpv2Rise(0)
        }
        ForEach(store.suggestions) { s in
            RunPlanWalkSuggestionCard(proposal: s, busy: busyId == s.id) { apply in
                Task { await decide(s, apply: apply) }
            }
            .rpv2Rise(2)
        }
        if let error, !current.plan.isFlexible {
            RPV2Notice(icon: "exclamationmark.triangle.fill", text: error, tint: RPV2Colors.orange)
        }
        if current.plan.isFlexible {
            // Today sits above the week (see above).
        } else if selectedKey != todayKey {
            otherDay(selectedKey)
        } else if let today = current.today {
            let canStart = !today.isWalk && !today.dayStatus.isComplete
            RPV2TodayCard(day: today, treadmill: treadmill, today: todayKey,
                          onStart: canStart ? { showPreRun = true } : nil)
                .rpv2Rise(1)
            if today.isWalk {
                RunPlanWalkDayStepsCard()
            } else if let id = today.completed?.workout_ids.first {
                seeHowItWent(id)
            }
        } else if let next = current.next_run {
            nextRun(next)
        }
        if tier.isAI {
            // Today's tile already holds Flamey and "Ask Flamey".
            if !flexHeroShown(current) {
                Button { showChat = true } label: { askBar }
                    .buttonStyle(.plain)
            }
        } else {
            RPV2Notice(icon: "info.circle", text: formulaNote)
        }
        historyLink
        RunPlanWeeklyReviewCard()
    }

    // MARK: Flexible plan: today

    /// Today on a flexible plan: done → the day's card; the runner's pick
    /// (locked) → "YOUR PICK" with Start and Change; else today's options.
    /// Today's big tile (`RunPlanFlexHero`) is on the page.
    private func flexHeroShown(_ current: RunPlanV2Current) -> Bool {
        guard current.plan.isFlexible else { return false }
        if let today = current.today, today.dayStatus.isComplete { return true }
        if current.today?.isFlexLocked == true { return true }
        return !RunPlanFlexTodayPicker.rows(date: todayKey).isEmpty
    }

    @ViewBuilder
    private func flexToday(_ current: RunPlanV2Current, ai: Bool) -> some View {
        let ask: (() -> Void)? = ai ? { showChat = true } : nil
        if let today = current.today, today.dayStatus.isComplete {
            let workout = today.isWalk ? nil : today.completed?.workout_ids.first
            RunPlanFlexDoneTodayCard(day: today, treadmill: treadmill, onAsk: ask,
                                     onSeeHow: workout.map { id in { openWorkout = id } })
                .rpv2Rise(0)
            let details = RPV2TodayCard(day: today, treadmill: treadmill, today: todayKey, detailsOnly: true)
            if details.hasDetails { details }
        } else if let today = current.today, today.isFlexLocked {
            RunPlanFlexLockedTodayCard(day: today,
                                       onAsk: ask,
                                       onStart: { showPreRun = true },
                                       onChange: { flexDay = RunPlanFlexDayTarget(date: todayKey) })
                .rpv2Rise(0)
            if today.isWalk {
                RunPlanWalkDayStepsCard()
            } else {
                // Today's steps (segment distances and paces / belt speeds).
                let details = RPV2TodayCard(day: today, treadmill: treadmill, today: todayKey, detailsOnly: true)
                if details.hasDetails { details }
            }
        } else {
            // Nothing to pick (or the read failed): the plain start path.
            let start: (() -> Void)? = current.today?.isWalk == true ? nil : { showPreRun = true }
            RunPlanFlexTodayPicker(date: todayKey, treadmill: treadmill, onAsk: ask, onStart: start)
                .rpv2Rise(0)
        }
    }

    /// The week card: one week at a time (all seven days), paged by its
    /// arrows or a sideways swipe within the plan's range. Days that can't
    /// be planned open below it; tapping the shown day again puts it away.
    private func flexWeek(_ plan: RunPlanV2Plan) -> some View {
        RunPlanFlexWeekCard(plan: plan,
                            week: shownWeek,
                            selected: selectedKey == todayKey ? nil : selectedKey,
                            forward: pageForward,
                            canPage: { delta in RunPlanV2Date.addingDays(7 * delta, to: weekKey).map(canShow) ?? false },
                            onPage: { page($0) },
                            onThisWeek: { MADHaptics.tap(); backToToday() },
                            onSelect: { flexDay = RunPlanFlexDayTarget(date: $0) },
                            onView: { key in select(selectedKey == key ? todayKey : key) })
    }

    // MARK: Week strip + selected day

    private var todayKey: String { RunPlanV2Date.todayKey() }
    private var thisWeek: String { RunPlanV2Store.weekStart(of: todayKey) }
    private var selectedKey: String { selectedDate ?? todayKey }
    private var weekKey: String { shownWeek ?? thisWeek }
    private var treadmill: Bool { (analyzer.profile?.treadmill_fraction ?? 0) >= 0.5 }

    /// The strip for `weekKey`: tap a day to show it below, swipe sideways
    /// for other weeks (VoiceOver: the cells' Previous / Next week actions).
    private func weekPager(_ plan: RunPlanV2Plan) -> some View {
        let week = weekKey
        return VStack(alignment: .leading, spacing: 6) {
            if week != thisWeek {
                Text(String(localized: "Week of \(RPV2Format.dayHeader(week))"))
                    .madFont(size: 12, weight: .heavy, design: .rounded, maxScale: 1.3)
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            ZStack {
                weekPage(week, plan: plan)
                    .id(week)
                    .transition(.asymmetric(
                        insertion: .move(edge: pageForward ? .trailing : .leading).combined(with: .opacity),
                        removal: .move(edge: pageForward ? .leading : .trailing).combined(with: .opacity)))
            }
            .clipped()
            .contentShape(Rectangle())
            // Simultaneous, horizontal only: the page's vertical scroll and
            // the cells' taps keep working.
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { value in
                        let dx = value.translation.width
                        guard abs(dx) > 50, abs(dx) > abs(value.translation.height) * 1.5 else { return }
                        page(dx < 0 ? 1 : -1)
                    }
            )
            // The week's miles, run vs planned (David, Dec 2 2026: the colour
            // legend that sat here was busy; the strip's colours carry it).
            if let days = store.days(weekOf: week), !days.isEmpty {
                RPV2WeekMiles(days: days, week: week, thisWeek: thisWeek)
            }
        }
        // Reloads when the store drops its other weeks (a fresh plan landed).
        .task(id: "\(week)|\(store.days(weekOf: week) == nil)") { await store.loadWeek(week) }
        // The selected day's own week, when the strip paged away from it.
        .task(id: "\(selectedKey)|\(store.days(weekOf: RunPlanV2Store.weekStart(of: selectedKey)) == nil)") {
            await store.loadWeek(RunPlanV2Store.weekStart(of: selectedKey))
        }
    }

    @ViewBuilder
    private func weekPage(_ week: String, plan: RunPlanV2Plan) -> some View {
        if let days = store.days(weekOf: week), !days.isEmpty {
            RPV2WeekStrip(days: days, today: todayKey, flagged: flaggedDates, selected: selectedKey,
                          onSelect: { select($0) }, onPage: { page($0) })
        } else if store.failedWeeks.contains(week) {
            RPV2WeekPlaceholder(monday: week, message: String(localized: "Couldn't load this week. Tap to try again."),
                                onRetry: { Task { await store.loadWeek(week) } }, onPage: { page($0) })
        } else if store.days(weekOf: week) != nil {
            RPV2WeekPlaceholder(monday: week, message: emptyWeekMessage(week, plan: plan), onPage: { page($0) })
        } else {
            RPV2WeekPlaceholder(monday: week, onPage: { page($0) })
        }
    }

    private func emptyWeekMessage(_ week: String, plan: RunPlanV2Plan) -> String {
        if let start = plan.start_date, let sunday = RunPlanV2Date.addingDays(6, to: week), sunday < start {
            return String(localized: "Your plan hadn't started yet.")
        }
        return week < thisWeek ? String(localized: "No plan days this week.") : String(localized: "Not planned yet.")
    }

    /// Weeks the strip may show: from the plan's first week to as far ahead
    /// as the server plans.
    private func canShow(_ week: String) -> Bool {
        if let start = current?.plan.start_date, week < RunPlanV2Store.weekStart(of: start) { return false }
        if let last = RunPlanV2Date.addingDays(7 * RunPlanV2Store.weeksAhead, to: thisWeek), week > last { return false }
        return true
    }

    private var current: RunPlanV2Current? { store.current }

    private func page(_ delta: Int) {
        guard let target = RunPlanV2Date.addingDays(7 * delta, to: weekKey), canShow(target) else { return }
        MADHaptics.tap()
        // The direction lands first, so the outgoing week slides the right way.
        pageForward = delta > 0
        DispatchQueue.main.async {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                shownWeek = target == thisWeek ? nil : target
            }
        }
    }

    private func select(_ key: String) {
        selectedDate = key == todayKey ? nil : key
    }

    private func backToToday() {
        selectedDate = nil
        guard shownWeek != nil else { return }
        pageForward = weekKey < thisWeek
        DispatchQueue.main.async {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { shownWeek = nil }
        }
    }

    /// A day other than today: its card (no Start), how it went when it
    /// was run, and the way back to today (flexible plans keep today on the
    /// page, so there it only puts the day away).
    @ViewBuilder
    private func otherDay(_ key: String, flexible: Bool = false) -> some View {
        let week = store.days(weekOf: RunPlanV2Store.weekStart(of: key))
        if let day = week?.first(where: { $0.dateKey == key }) {
            RPV2TodayCard(day: day, treadmill: treadmill, today: todayKey)
            if let id = day.completed?.workout_ids.first, key < todayKey {
                seeHowItWent(id)
            }
        } else if week != nil {
            RPV2Notice(icon: "calendar", text: String(localized: "Nothing planned for \(RPV2Format.dayHeader(key))."))
        } else {
            RPV2Card(radius: 24, padding: 16) {
                ProgressView().tint(.white).frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        Button { MADHaptics.tap(); if flexible { selectedDate = nil } else { backToToday() } } label: {
            RPV2SecondaryButtonLabel(title: flexible ? String(localized: "Hide this day") : String(localized: "Back to today"))
        }
        .buttonStyle(.plain)
    }

    private func seeHowItWent(_ workoutId: String) -> some View {
        NavigationLink { RunPlanPostRunView(workoutId: workoutId) } label: {
            RPV2SecondaryButtonLabel(title: String(localized: "See how it went"))
        }
        .buttonStyle(.plain)
    }

    private func header(_ plan: RunPlanV2Plan, ai: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                RPV2Eyebrow(text: eyebrow(plan))
                Spacer(minLength: 4)
                RPV2TierBadge(ai: ai)
            }
            // A flexible plan with a goal draws the second goal on the road.
            let road = plan.isFlexible && plan.primaryGoal != nil
            RunPlanGoalsHeader(plan: plan, showsSecondary: !road)
            if road {
                RunPlanRoadStrip(plan: plan).padding(.top, 8)
            }
        }
    }

    /// "Week 3 · 22 mi this week" (the phase when there's no week target).
    private func eyebrow(_ plan: RunPlanV2Plan) -> String {
        let week = String(localized: "Week \(plan.weekNumber)")
        if let w = plan.weekly_target_mi, w > 0 {
            return String(localized: "\(week) · \(RPV2Format.distance(w)) this week")
        }
        return "\(week) · \(RPV2Format.phaseLabel(plan))"
    }

    private var flaggedDates: Set<String> {
        Set((store.pendingProposals + store.suggestions).flatMap { $0.changes.compactMap(\.local_date) })
    }

    private func nextRun(_ day: RunPlanV2Day) -> some View {
        RPV2Card {
            RPV2Eyebrow(text: String(localized: "Next run · \(RPV2Format.dayHeader(day.dateKey))"))
            Text(RPV2Format.title(day))
                .madFont(size: 24, weight: .black, design: .rounded, maxScale: 1.4)
                .padding(.top, 4)
            if let note = day.note, !note.isEmpty {
                FlameyNote(text: note, tag: FlameyNote.tag(for: day.note_source)).padding(.top, 10)
            }
        }
    }

    private func coachNotice(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            RPV2Notice(icon: "sparkles", text: text, tint: .white.opacity(0.75), fill: RPV2Colors.orange.opacity(0.10))
            HStack(spacing: 14) {
                if AppleCoach.shared.canSuggestMoreAllowance {
                    Button(String(localized: "More with iCloud+")) { AppleCoach.shared.showMoreAllowance() }
                }
                Button(String(localized: "OK")) { store.acknowledgeCoachNotice() }
            }
            .madFont(size: 13, weight: .black, design: .rounded)
            .foregroundStyle(RPV2Colors.orange)
            .padding(.leading, 4)
        }
    }

    private var askBar: some View {
        HStack(alignment: .bottom, spacing: 4) {
            // The whole Flamey, standing beside the bar.
            FlameyPosedFigure(look: FlameyFacts.planLook(detail: .compact), pose: FlameyPose(), size: 54, animated: false)
                .frame(width: 48, height: 54)
                .padding(.top, 16)
                .accessibilityHidden(true)
            askField
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Ask Flamey about your plan"))
        .accessibilityAddTraits(.isButton)
    }

    private var askField: some View {
        HStack(spacing: 8) {
            Text(String(localized: "Ask Flamey about your plan…"))
                .madFont(size: 14, weight: .semibold, design: .rounded)
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Circle().fill(Color.white.opacity(0.1)).frame(width: 32, height: 32)
                .overlay(Image(systemName: "arrow.up").font(.system(size: 13, weight: .black)).foregroundStyle(.white))
                .accessibilityHidden(true)
        }
        .padding(.leading, 16)
        .padding(.trailing, 7)
        .padding(.vertical, 7)
        .background(Capsule().fill(RPV2Colors.card))
    }

    private var formulaNote: String {
        var text = String(localized: "Your plan adjusts with set rules after each run, and asks before it changes anything.")
        if store.ai.effectiveProvider == .apple, !AppleCoach.isAvailable {
            text += " " + AppleCoach.unavailableReason
        }
        return text
    }

    private var historyLink: some View {
        NavigationLink { RunPlanHistoryView() } label: {
            HStack(spacing: 5) {
                Image(systemName: "clock.arrow.circlepath").accessibilityHidden(true)
                Text(String(localized: "Plan history"))
            }
            .madFont(size: 13, weight: .black, design: .rounded)
            .foregroundStyle(RPV2Colors.orange)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
        }
        .buttonStyle(.plain)
    }

    private func openFirst(_ pending: [RunPlanV2Proposal]) {
        let today = RunPlanV2Date.todayKey()
        openProposal = pending.first { $0.touches(today) } ?? pending.sorted { ($0.first_date ?? "") < ($1.first_date ?? "") }.first
    }

    private func decide(_ p: RunPlanV2Proposal, apply: Bool) async {
        busyId = p.id
        error = nil
        defer { busyId = nil }
        do {
            if apply { try await store.apply(p) } else { try await store.decline(p) }
            MADHaptics.success()
        } catch let e as RunPlanV2Error {
            error = e.message
            if e == .staleProposal { await store.refresh() }
        } catch {
            self.error = RunPlanV2Error.offline.message
        }
    }
}

/// A secondary capsule as a label (for NavigationLinks).
struct RPV2SecondaryButtonLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .madFont(size: 15, weight: .black, design: .rounded)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Capsule().fill(Color.white.opacity(0.1)))
    }
}

/// No plan yet: what it is. The way in is `RunPlanHomeView`'s pinned button.
struct RunPlanEmptyState: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(spacing: 10) {
                FlameyPosedFigure(look: FlameyFacts.planLook(mood: .ready), pose: .wave, mood: .ready, size: 170)
                    .frame(height: 170)
                Text(String(localized: "A plan that fits your runs"))
                    .madFont(size: 28, weight: .black, design: .rounded, maxScale: 1.4)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            .frame(maxWidth: .infinity)
            // Room for a hat under the navigation title.
            .padding(.top, 44)
            RPV2Card(padding: 6) {
                point(icon: "target", tint: RPV2Colors.orange, title: String(localized: "Tell me what you're training for"),
                      text: String(localized: "A distance, a time, or just getting better."))
                divider
                point(icon: "chart.line.uptrend.xyaxis", tint: RPV2Colors.green, title: String(localized: "I read your runs and build your week"),
                      text: String(localized: "Runs sized to you, and I suggest changes as you go."))
                divider
                point(icon: "figure.walk", tint: RPV2Colors.walk, title: String(localized: "Walk days keep your streak"),
                      text: String(localized: "1 mile or 10k steps still counts."))
                divider
                point(icon: "hand.thumbsup.fill", tint: RPV2Colors.gold, title: String(localized: "Nothing changes without your yes"),
                      text: String(localized: "Every change is a suggestion you accept or skip."))
            }
            .rpv2Rise(1)
        }
    }

    private var divider: some View {
        Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1).padding(.leading, 54)
    }

    private func point(icon: String, tint: Color, title: String, text: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .madFont(size: 15, weight: .bold, maxScale: 1.15)
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(Circle().fill(tint.opacity(0.14)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .madFont(size: 15, weight: .black, design: .rounded)
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                Text(text)
                    .madFont(size: 13, weight: .semibold, design: .rounded)
                    .foregroundStyle(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Walk-day suggestions (screen 11)

/// "You've earned a walk day" (green) / "You're overdoing it" (orange).
struct RunPlanWalkSuggestionCard: View {
    let proposal: RunPlanV2Proposal
    var busy = false
    let onDecide: (Bool) -> Void

    private var earned: Bool { proposal.proposalKind == .walkDayEarned }
    private var tint: Color { earned ? RPV2Colors.walk : RPV2Colors.orange }

    var body: some View {
        RPV2Card(stroke: tint, radius: 20, padding: 16) {
            HStack(alignment: .center, spacing: 8) {
                FlameyPosedFigure(look: FlameyFacts.planLook(mood: earned ? .done : .groggy),
                                  pose: earned ? .cheer : .tired, mood: earned ? nil : .groggy, size: 64)
                    .frame(width: 58, height: 64)
                    .padding(.leading, 14)
                Text(proposal.title ?? (earned ? String(localized: "You've earned a walk day") : String(localized: "You're overdoing it")))
                    .madFont(size: 17, weight: .black, design: .rounded)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let reason = proposal.reason {
                Text(reason)
                    .madFont(size: 13, design: .rounded)
                    .foregroundStyle(.white.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            HStack(spacing: 8) {
                RPV2Button(title: earned ? String(localized: "Take it today") : String(localized: "Apply"),
                           fill: earned ? RPV2Colors.walk : RPV2Colors.red, text: .white,
                           isBusy: busy) { onDecide(true) }
                RPV2SecondaryButton(title: earned ? String(localized: "Keep running") : String(localized: "Keep")) { onDecide(false) }
            }
            .padding(.top, 12)
        }
    }
}

/// On a walk day: today's steps toward 10k (the streak's other door).
struct RunPlanWalkDayStepsCard: View {
    @ObservedObject private var health = HealthKitManager.shared

    var body: some View {
        let steps = health.todaysSteps
        let goal = 10_000
        let frac = min(Double(steps) / Double(goal), 1)
        return RPV2Card(radius: 20, padding: 16) {
            HStack {
                Label(String(localized: "Streak today"), systemImage: "figure.walk")
                    .foregroundStyle(.white)
                Spacer(minLength: 6)
                Text(String(localized: "\(steps.formatted()) / \(goal.formatted()) steps"))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .madFont(size: 12, weight: .heavy, design: .rounded)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(RPV2Colors.walk).frame(width: g.size.width * frac)
                }
            }
            .frame(height: 6)
            .padding(.top, 8)
            Text(String(localized: "Walk days still keep your streak: 1 mile or 10k steps."))
                .madFont(size: 11, design: .rounded)
                .foregroundStyle(.white.opacity(0.5))
                .padding(.top, 8)
        }
    }
}
