import SwiftUI

// Run Plans v2 setup (mockup screens 1–3): Goals → Effort + walk days →
// What I found (analysis, coach notes) → Build plan. The same step
// views edit a live plan from `RunPlanV2SettingsView`.

// MARK: - Model

@MainActor
@Observable
final class RunPlanSetupModel {
    /// One goal being edited (primary or secondary).
    struct GoalDraft: Equatable {
        var type: RunPlanV2GoalType = .distanceTime
        var distance: RunPlanV2GoalDistance = .fiveK
        /// Target time text "mm:ss" / "h:mm:ss" (empty = no target).
        var targetText: String = ""
        /// Custom distance only.
        var customMiles: Double = 2.0
        /// burn_calories: 225+ minutes a week instead of 150.
        var burnStretch = false
        /// false = as soon as possible.
        var hasDate = false
        var date: Date = Calendar.current.date(byAdding: .weekOfYear, value: 12, to: Date()) ?? Date()

        init(distance: RunPlanV2GoalDistance = .fiveK) { self.distance = distance }

        init(goal: RunPlanV2Goal) {
            type = goal.goalType
            distance = goal.goalDistance ?? (goal.goalType == .distanceTime ? .custom : .fiveK)
            targetText = goal.target_s.map(RPV2Format.clock) ?? ""
            customMiles = goal.distance_mi ?? 2
            burnStretch = (goal.weekly_minutes ?? 150) >= 225
            if let key = goal.target_date, let d = RunPlanV2Date.date(from: key) {
                hasDate = true
                date = d
            }
        }

        var targetSeconds: Int? { RunPlanSetupModel.parseClock(targetText) }
        var miles: Double? { distance == .custom ? customMiles : distance.miles }
        var dateKey: String? { hasDate ? RunPlanV2Date.key(for: date) : nil }
        var isValid: Bool { type != .distanceTime || targetText.isEmpty || targetSeconds != nil }

        func goal(role: RunPlanV2GoalRole) -> RunPlanV2Goal {
            switch type {
            case .distanceTime:
                return RunPlanV2Goal(type: .distanceTime, distance: distance, distanceMi: miles,
                                     targetSeconds: targetSeconds, role: role, targetDate: dateKey)
            case .justImprove:
                return RunPlanV2Goal(type: .justImprove, role: role, targetDate: dateKey)
            case .burnCalories:
                return RunPlanV2Goal(type: .burnCalories, weeklyMinutes: burnStretch ? 225 : 150,
                                     role: role, targetDate: dateKey)
            }
        }

        /// Same goal as a served one (to pick its estimate).
        func matches(_ g: RunPlanV2Goal) -> Bool {
            guard g.goalType == type else { return false }
            guard type == .distanceTime else { return true }
            guard g.goalDistance == distance, g.target_s == targetSeconds else { return false }
            guard distance == .custom else { return true }
            return abs((g.distance_mi ?? 0) - customMiles) < 0.05
        }
    }

    var primary = GoalDraft()
    var secondary: GoalDraft?
    var runsPerWeek = 4
    var difficulty: RunPlanV2Difficulty = .steady
    var walkMode: RunPlanV2WalkMode = .builtIn
    /// 0 = Monday … 6 = Sunday.
    var fixedWalkDays: Set<Int> = [3, 6]
    /// Fixed schedule, or a flexible week picked day by day with the coach.
    var scheduleMode: RunPlanV2ScheduleMode = .fixed
    /// Fixed plans: the days the runner is usually busy (0 = Monday, ≤ 5).
    var busyDays: Set<Int> = []
    static let maxBusyDays = 5
    var coachNotes = ""

    var preview: RunPlanV2PlanWithDays?
    var previewError: String?
    /// A preview request is on its way (the goal cards say "Estimating").
    var isPreviewing = false
    var isBuilding = false
    var error: String?
    /// Settings edit: the live plan's goals (their estimates until a preview lands).
    private(set) var liveGoals: [RunPlanV2Goal] = []

    init() {}

    /// Seeds from a live plan (settings edit).
    init(plan: RunPlanV2Plan) {
        liveGoals = plan.goals
        if let p = plan.primaryGoal {
            primary = GoalDraft(goal: p)
            // Old plans carry the date on the plan only.
            if p.target_date == nil, let td = plan.target_date, let d = RunPlanV2Date.date(from: td) {
                primary.hasDate = true
                primary.date = d
            }
        }
        if let s = plan.secondaryGoal { secondary = GoalDraft(goal: s) }
        runsPerWeek = plan.runs_per_week ?? 4
        difficulty = plan.difficultyLevel
        walkMode = plan.walkMode
        if !plan.fixed_walk_days.isEmpty { fixedWalkDays = Set(plan.fixed_walk_days) }
        scheduleMode = plan.scheduleMode
        busyDays = Set(plan.busy_days.filter { (0..<7).contains($0) })
        coachNotes = plan.coach_notes ?? ""
    }

    // MARK: Validation

    var walkDayCount: Int { 7 - runsPerWeek }

    var goals: [RunPlanV2Goal] {
        var out = [primary.goal(role: .primary)]
        if let secondary { out.append(secondary.goal(role: .secondary)) }
        return out
    }

    /// Why the secondary can't be saved as it is (nil = fine).
    var secondaryProblem: String? {
        guard let s = secondary else { return nil }
        if s.type == primary.type, s.type != .distanceTime {
            return String(localized: "Pick a different kind of goal for the secondary.")
        }
        if s.type == .distanceTime, primary.type == .distanceTime, s.distance == primary.distance, s.distance != .custom {
            return String(localized: "Pick a different distance for the secondary.")
        }
        return nil
    }

    var goalsValid: Bool {
        primary.isValid && (secondary?.isValid ?? true) && secondaryProblem == nil
    }

    var effortValid: Bool {
        // A flexible plan has no walk-day question (the rest bank replaces it).
        scheduleMode == .flexible || walkMode != .fixed || fixedWalkDays.count == walkDayCount
    }

    /// What is sent: flexible plans store `built_in` and no fixed walk days.
    var sentWalkMode: RunPlanV2WalkMode { scheduleMode == .flexible ? .builtIn : walkMode }
    var sentFixedWalkDays: [Int] { sentWalkMode == .fixed ? fixedWalkDays.sorted() : [] }
    var sentBusyDays: [Int] { scheduleMode == .fixed ? Array(busyDays.sorted().prefix(Self.maxBusyDays)) : [] }

    func toggleBusyDay(_ d: Int) {
        if busyDays.contains(d) {
            busyDays.remove(d)
        } else if busyDays.count < Self.maxBusyDays {
            busyDays.insert(d)
        }
    }

    /// The earliest/latest target date the server accepts.
    var targetDateRange: ClosedRange<Date> {
        let cal = Calendar.current
        let lo = cal.date(byAdding: .day, value: 14, to: Date()) ?? Date()
        let hi = cal.date(byAdding: .weekOfYear, value: 52, to: Date()) ?? Date()
        return lo...hi
    }

    /// The server's estimate for a draft: the latest preview's, else the
    /// live plan's while the goal is unchanged. Nil = not known yet.
    func estimate(for role: RunPlanV2GoalRole) -> RunPlanV2GoalEstimate? {
        guard let draft = role == .primary ? primary : secondary else { return nil }
        let served = preview?.plan.goals ?? []
        if let g = served.first(where: { $0.goalRole == role }), draft.matches(g) { return g.estimate }
        if let g = liveGoals.first(where: { $0.goalRole == role }), draft.matches(g) { return g.estimate }
        return nil
    }

    func addSecondary() {
        var d = GoalDraft(distance: primary.distance == .fiveK ? .tenK : .fiveK)
        if primary.type != .distanceTime { d.type = .distanceTime }
        secondary = d
    }

    func setRuns(_ n: Int) {
        runsPerWeek = n
        // Keep the fixed days the right length: drop from the end, add from Sunday back.
        while fixedWalkDays.count > walkDayCount, let last = fixedWalkDays.sorted().last { fixedWalkDays.remove(last) }
        var candidate = 6
        while fixedWalkDays.count < walkDayCount, candidate >= 0 {
            fixedWalkDays.insert(candidate)
            candidate -= 2
            if candidate < 0, fixedWalkDays.count < walkDayCount {
                for d in 0..<7 where fixedWalkDays.count < walkDayCount { fixedWalkDays.insert(d) }
            }
        }
    }

    // MARK: Requests

    func createRequest() -> RunPlanV2CreateRequest {
        RunPlanV2CreateRequest(
            today: RunPlanV2Date.todayKey(), goals: goals,
            // Plan-level date = the primary's (they must match).
            target_date: primary.dateKey,
            runs_per_week: runsPerWeek, difficulty: difficulty.rawValue, walk_mode: sentWalkMode.rawValue,
            fixed_walk_days: sentFixedWalkDays,
            // No plan shoes (Nov 30 2026): the runner picks shoes on each run.
            coach_notes: String(coachNotes.prefix(2000)), shoe_assignments: nil,
            start_date: nil, initial_days: nil, source: "formula",
            schedule_mode: scheduleMode.rawValue, busy_days: sentBusyDays)
    }

    func patch() -> RunPlanV2PlanPatch {
        var p = RunPlanV2PlanPatch()
        p.goals = goals
        p.target_date = .some(primary.dateKey)
        p.runs_per_week = runsPerWeek
        p.difficulty = difficulty.rawValue
        p.walk_mode = sentWalkMode.rawValue
        p.fixed_walk_days = sentFixedWalkDays
        p.schedule_mode = scheduleMode.rawValue
        p.busy_days = sentBusyDays
        p.coach_notes = String(coachNotes.prefix(2000))
        return p
    }

    private var previewTask: Task<Void, Never>?

    /// The formula draft for the current answers: goal estimates, the
    /// hard-session count and what the effort level means (`volume`).
    func refreshPreview() {
        previewTask?.cancel()
        guard goalsValid, effortValid else {
            isPreviewing = false
            return
        }
        let request = createRequest()
        isPreviewing = true
        previewTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            do {
                let fresh = try await RunPlanV2Store.shared.preview(request)
                guard !Task.isCancelled else { return }
                preview = fresh
                previewError = nil
            } catch let e as RunPlanV2Error {
                previewError = e.message
            } catch {
                previewError = nil
            }
            if !Task.isCancelled { isPreviewing = false }
        }
    }

    /// "6:47", "26:00", "1:52:10" → seconds.
    nonisolated static func parseClock(_ text: String) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":").map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        let n = parts.compactMap { $0 }
        let s: Int
        switch n.count {
        case 2: s = n[0] * 60 + n[1]
        case 3: s = n[0] * 3600 + n[1] * 60 + n[2]
        default: return nil
        }
        return s > 60 && s < 24 * 3600 ? s : nil
    }
}

// MARK: - Flow

/// Setup, presented full screen (from the dashboard card or plan entry).
struct RunPlanSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model = RunPlanSetupModel()
    @State private var step = 1
    /// The last move went forward (the next screen slides in from the right).
    @State private var forward = true
    @ObservedObject private var store = RunPlanV2Store.shared
    @ObservedObject private var analyzer = RunFitnessAnalyzer.shared
    @State private var showConsent = false
    /// The plan was just built: the finish moment, then the plan page.
    @State private var built = false

    var body: some View {
        ZStack {
            if built {
                RunPlanReadyView(day: store.current?.today ?? store.current?.next_run) { dismiss() }
                    .transition(.opacity)
            } else {
                setup
            }
        }
        .preferredColorScheme(.dark)
    }

    private var setup: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch screen {
                    case .goal:
                        RunPlanGoalsStep(model: model, profile: analyzer.profile, step: step, total: screens.count, part: .kind)
                    case .target:
                        RunPlanGoalsStep(model: model, profile: analyzer.profile, step: step, total: screens.count, part: .target)
                    case .runs: effortStep(.runs)
                    case .effort: effortStep(.effort)
                    case .schedule: effortStep(.schedule)
                    case .walkDays: effortStep(.walkDays)
                    case .review:
                        RunPlanFindingsStep(model: model, tier: store.coachTier, onEdit: { s in go(to: s) },
                                            step: step, total: screens.count)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            // The one action stays in reach under every question.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    if let error = model.error {
                        RPV2Notice(icon: "exclamationmark.triangle.fill", text: error, tint: RPV2Colors.orange)
                    }
                    actionButton
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 8)
                .background(Color.black.opacity(0.92))
            }
            // A fresh scroll view per step, so each opens at its top: the one
            // shared view kept step 1's offset (scrolled down to Next) and
            // showed step 2's walk-day options first, then jumped (Nov 30 2026).
            .id(step)
            .transition(.asymmetric(insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                                    removal: .opacity))
            .scrollDismissesKeyboard(.interactively)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(String(localized: "New plan"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(step == 1 ? String(localized: "Cancel") : String(localized: "Back")) {
                        if step == 1 { dismiss() } else { go(to: step - 1) }
                    }
                    .foregroundStyle(.white)
                }
            }
            .sheet(isPresented: $showConsent) {
                RunPlanAnthropicConsentView { accepted in
                    showConsent = false
                    if accepted { Task { await build() } }
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            // The goal rows' "Now" numbers come from the cached profile; refresh
            // quietly if there's none yet (no prompt: HR waits for step 3).
            if analyzer.profile == nil { await analyzer.analyze(upload: false) }
        }
    }

    /// One question per screen. A flexible plan has no walk-day question.
    private enum Screen { case goal, target, runs, effort, schedule, walkDays, review }

    private var screens: [Screen] {
        [.goal, .target, .runs, .effort, .schedule] + (model.scheduleMode == .fixed ? [.walkDays] : []) + [.review]
    }

    private var screen: Screen { screens[min(max(step, 1), screens.count) - 1] }

    private func effortStep(_ part: RunPlanEffortStep.Part) -> some View {
        RunPlanEffortStep(model: model, profile: analyzer.profile, part: part, step: step, total: screens.count)
    }

    private func go(to target: Int) {
        forward = target > step
        withAnimation(.spring(response: 0.42, dampingFraction: 0.9)) { step = min(max(target, 1), screens.count) }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch screen {
        case .goal:
            RPV2Button(title: String(localized: "Next")) { go(to: step + 1) }
        case .target:
            RPV2Button(title: String(localized: "Next")) { go(to: step + 1); model.refreshPreview() }
                .disabled(!model.goalsValid)
                .opacity(model.goalsValid ? 1 : 0.45)
        case .runs, .effort, .schedule:
            RPV2Button(title: String(localized: "Next")) { go(to: step + 1) }
        case .walkDays:
            RPV2Button(title: String(localized: "Next")) { go(to: step + 1) }
                .disabled(!model.effortValid)
                .opacity(model.effortValid ? 1 : 0.45)
        case .review:
            RPV2Button(title: String(localized: "Build plan"), icon: "sparkles", isBusy: model.isBuilding) {
                if store.ai.mode == .anthropic, !store.ai.hasAnthropicConsent {
                    showConsent = true
                } else {
                    Task { await build() }
                }
            }
            .disabled(analyzer.isAnalyzing)
        }
    }

    private func build() async {
        model.isBuilding = true
        model.error = nil
        defer { model.isBuilding = false }
        if let profile = analyzer.profile { await analyzer.uploadIfNeeded(profile, force: true) }
        do {
            try await RunPlanCoach.createPlan(model.createRequest(), profile: analyzer.profile)
            MADHaptics.success()
            withAnimation(.easeInOut(duration: 0.35)) { built = true }
        } catch let e as RunPlanV2Error {
            model.error = e.message
        } catch {
            model.error = RunPlanV2Error.offline.message
        }
    }
}

/// The finish moment after "Build plan": Flamey jumps, the plan is ready and
/// the first run is on the screen, then one button to the plan page.
struct RunPlanReadyView: View {
    let day: RunPlanV2Day?
    let onDone: () -> Void

    var body: some View {
        // Scrolls when it has to (a short phone, large text); the button
        // stays pinned either way.
        ScrollView { content }
        // His jump may pass the top edge; never cut it.
        .scrollClipDisabled()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            RPV2Button(title: String(localized: "See my plan"), action: onDone)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 8)
                .background(Color.black.opacity(0.92))
        }
        .background(Color.black.ignoresSafeArea())
    }

    var content: some View {
          VStack(spacing: 0) {
            FlameyPosedFigure(look: FlameyFacts.planLook(mood: .party), pose: .jump, mood: .party,
                              size: RPV2Layout.isShort ? 150 : 190)
                .frame(height: RPV2Layout.isShort ? 150 : 190)
                .rpv2Rise(0)
            Text(String(localized: "Your plan is ready"))
                .madFont(size: 34, weight: .black, design: .rounded, maxScale: 1.3)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 14)
                .rpv2Rise(1)
            Text(String(localized: "Built from your runs. I'll suggest changes as you go, and nothing changes without your yes."))
                .madFont(size: 15, weight: .semibold, design: .rounded)
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
                .rpv2Rise(2)
            if let day {
                RPV2Card(stroke: RPV2Colors.tint(day.dayKind), radius: 22, padding: 16) {
                    HStack(alignment: .center, spacing: 8) {
                        RPV2Eyebrow(text: day.dateKey == RunPlanV2Date.todayKey()
                                    ? String(localized: "First up · today")
                                    : String(localized: "First up · \(RPV2Format.dayHeader(day.dateKey))"))
                        Spacer(minLength: 4)
                        RPV2KindPill(kind: day.dayKind)
                    }
                    Text(RPV2Format.title(day))
                        .madFont(size: 30, weight: .black, design: .rounded, maxScale: 1.3)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .padding(.top, 4)
                    if let sub = day.subtitle, !sub.isEmpty {
                        Text(sub)
                            .madFont(size: 13, weight: .heavy, design: .rounded)
                            .foregroundStyle(.white.opacity(0.6))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                    }
                }
                .padding(.top, 22)
                .rpv2Rise(3)
            }
          }
          .padding(.horizontal, 16)
          // Room over his head for a party hat and the jump.
          .padding(.top, RPV2Layout.isShort ? 70 : 110)
          .padding(.bottom, 20)
          .frame(maxWidth: .infinity)
    }
}

/// Wrapping row of selectable chips.
struct RunPlanChipFlow: View {
    let items: [(id: String, label: String, on: Bool)]
    let onTap: (String) -> Void

    var body: some View {
        RunPlanFlowLayout(spacing: 5) {
            ForEach(items, id: \.id) { item in
                Button { MADHaptics.tap(); onTap(item.id) } label: {
                    Text(item.label)
                        .madFont(size: 14, weight: .heavy, design: .rounded)
                        .lineLimit(1)
                        .foregroundStyle(item.on ? .black : .white.opacity(0.8))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(item.on ? RPV2Colors.orange : Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(item.on ? .isSelected : [])
            }
        }
    }
}

/// Minimal wrapping layout (iOS 16 `Layout`).
struct RunPlanFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowH = max(rowH, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
    }
}

// MARK: - Step 2 · Effort + walk days

struct RunPlanEffortStep: View {
    @Bindable var model: RunPlanSetupModel
    let profile: RunPlanV2FitnessProfile?
    var showsHeader = true
    /// Setup asks one of these per screen; nil (plan settings) shows them all.
    var part: Part? = nil
    var step = 2
    var total = 3

    enum Part { case runs, effort, schedule, walkDays }

    var body: some View {
        Group {
            switch part {
            case .runs: runsScreen
            case .effort: effortScreen
            case .schedule: scheduleScreen
            case .walkDays: walkDaysScreen
            case nil: everything
            }
        }
        .onChange(of: model.runsPerWeek) { _, _ in model.refreshPreview() }
        .onChange(of: model.difficulty) { _, _ in model.refreshPreview() }
        .onChange(of: model.walkMode) { _, _ in model.refreshPreview() }
        .onChange(of: model.scheduleMode) { _, _ in model.refreshPreview() }
        .onChange(of: model.busyDays) { _, _ in model.refreshPreview() }
    }

    // MARK: One question per screen (setup)

    /// He stands for a light week, runs for a real one and jumps at seven.
    private var runsPose: FlameyPose {
        switch model.runsPerWeek {
        case ...2: return .rest
        case 7: return .jump
        default: return .run
        }
    }

    /// His effort matches the one picked.
    private var effortPose: FlameyPose {
        switch model.difficulty {
        case .easy: return .rest
        case .steady: return .present
        case .push: return .run
        case .allIn: return .champ
        }
    }

    private var runsScreen: some View {
        VStack(alignment: .leading, spacing: 14) {
            RPV2StepHeader(step: step, total: total, title: String(localized: "How many runs a week?"),
                           pose: runsPose, mood: .ready)
            RPV2BigAnswer(value: model.runsPerWeek == 1 ? String(localized: "1 run") : String(localized: "\(model.runsPerWeek) runs"),
                          caption: runsCaptionText, captionTint: RPV2Colors.walk)
                .padding(.vertical, 6)
                .rpv2Rise(1)
            runsPicker
                .rpv2Rise(2)
            hardSessionsLine
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(RPV2Colors.card))
                .rpv2Rise(3)
        }
    }

    private var effortScreen: some View {
        VStack(alignment: .leading, spacing: 14) {
            RPV2StepHeader(step: step, total: total, title: String(localized: "How big should each week be?"),
                           subtitle: String(localized: "Effort changes how much you run, not how many hard days."),
                           pose: effortPose, mood: .ready)
            RPV2BigAnswer(value: RPV2Format.difficultyLabel(model.difficulty), tint: RPV2Colors.orange)
                .padding(.vertical, 6)
                .rpv2Rise(1)
            RunPlanDifficultySlider(value: $model.difficulty)
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(RPV2Colors.card))
                .rpv2Rise(2)
            volumeLine
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(RPV2Colors.card))
                .rpv2Rise(3)
        }
    }

    private var scheduleScreen: some View {
        VStack(alignment: .leading, spacing: 12) {
            RPV2StepHeader(step: step, total: total, title: String(localized: "How should your plan work?"),
                           subtitle: String(localized: "You can change this later in plan settings."),
                           pose: .threeQuarterRight, mood: .ready)
                .padding(.bottom, 4)
            scheduleOption(.fixed, icon: "calendar", title: String(localized: "Fixed schedule"),
                           text: String(localized: "Set days for each run. Today's run is ready when you are."))
                .rpv2Rise(1)
            scheduleOption(.flexible, icon: "shuffle", title: String(localized: "Flexible"),
                           text: String(localized: "Pick each day's run with the coach, from what the week still needs."))
                .rpv2Rise(2)
        }
    }

    private var walkDaysScreen: some View {
        VStack(alignment: .leading, spacing: 12) {
            RPV2StepHeader(step: step, total: total, title: String(localized: "Walk days"),
                           subtitle: String(localized: "\"Walk it off\": the days you don't run."),
                           pose: .peek, mood: .ready)
                .padding(.bottom, 4)
            walkOptions
            walkNotice
                .rpv2Rise(4)
        }
    }

    @ViewBuilder
    private var walkOptions: some View {
        walkOption(.builtIn, icon: "sparkles", title: String(localized: "Built in"),
                   text: String(localized: "The coach places them around your hard runs."))
            .rpv2Rise(part == nil ? -1 : 1)
        walkOption(.fixed, icon: "calendar", title: String(localized: "Fixed days"), text: String(localized: "You pick the days."))
            .rpv2Rise(part == nil ? -1 : 2)
        walkOption(.flexible, icon: "figure.walk", title: String(localized: "Flexible"),
                   text: String(localized: "Walk when you want. I'll tell you when you've earned one, or when you need one."))
            .rpv2Rise(part == nil ? -1 : 3)
    }

    private var walkNotice: some View {
        RPV2Notice(icon: "figure.walk", text: String(localized: "Walk days still keep your streak: 1 mile or 10k steps."),
                   tint: RPV2Colors.walk, fill: RPV2Colors.walk.opacity(0.12))
    }

    // MARK: Everything on one page (plan settings)

    private var everything: some View {
        VStack(alignment: .leading, spacing: 12) {
            runsCard
            difficultyCard
            scheduleSection
                .padding(.top, 8)
            if model.scheduleMode == .fixed {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        RPV2SectionTitle(title: String(localized: "Walk days"))
                        Text(String(localized: "\"Walk it off\": the days you don't run."))
                            .madFont(size: 13, weight: .semibold, design: .rounded).foregroundStyle(.white.opacity(0.55))
                    }
                    walkOptions
                }
                .padding(.top, 8)
            }
            walkNotice
        }
    }

    // MARK: Schedule (fixed vs flexible)

    /// "How should your plan work?": a fixed schedule (with optional busy
    /// days), or a flexible week picked each day with the coach.
    private var scheduleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                RPV2SectionTitle(title: String(localized: "How should your plan work?"))
                Text(String(localized: "You can change this later in plan settings."))
                    .madFont(size: 13, weight: .semibold, design: .rounded).foregroundStyle(.white.opacity(0.55))
            }
            scheduleOption(.fixed, icon: "calendar", title: String(localized: "Fixed schedule"),
                           text: String(localized: "Set days for each run. Today's run is ready when you are."))
            scheduleOption(.flexible, icon: "shuffle", title: String(localized: "Flexible"),
                           text: String(localized: "Pick each day's run with the coach, from what the week still needs."))
        }
    }

    private func scheduleOption(_ mode: RunPlanV2ScheduleMode, icon: String, title: String, text: String) -> some View {
        RPV2ChoiceRow(title: title, text: text, icon: icon, on: model.scheduleMode == mode,
                      action: { model.scheduleMode = mode }) {
            if mode == .fixed { busyDaysPicker }
            if mode == .flexible {
                Text(RunPlanFlexCopy.restBankLine(runsPerWeek: model.runsPerWeek))
                    .madFont(size: 13, weight: .semibold, design: .rounded)
                    .foregroundStyle(.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Fixed plans: "Days you're usually busy" (optional, up to 5). No hard
    /// session or long run lands on them.
    private var busyDaysPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Days you're usually busy (optional)"))
                .madFont(size: 13, weight: .heavy, design: .rounded)
                .foregroundStyle(.white.opacity(0.8))
            HStack(spacing: 4) {
                ForEach(0..<7, id: \.self) { d in
                    let on = model.busyDays.contains(d)
                    let full = !on && model.busyDays.count >= RunPlanSetupModel.maxBusyDays
                    Button { MADHaptics.tap(); model.toggleBusyDay(d) } label: {
                        Text(Self.weekdayLetters[d])
                            .madFont(size: 13, weight: .black, design: .rounded, maxScale: 1.3)
                            .foregroundStyle(on ? .black : .white.opacity(0.7))
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(on ? RPV2Colors.orange : Color.white.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                    .disabled(full)
                    .opacity(full ? 0.4 : 1)
                    .accessibilityLabel(Self.weekdayNames[d])
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            Text(String(localized: "No hard runs or long runs on these days."))
                .madFont(size: 12, weight: .semibold, design: .rounded)
                .foregroundStyle(.white.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var runsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            RPV2SectionTitle(title: String(localized: "Runs per week"), trailing: runsCaptionText)
            runsPicker
            hardSessionsLine
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(RPV2Colors.card))
    }

    private var runsPicker: some View {
            HStack(spacing: 4) {
                ForEach(1...7, id: \.self) { n in
                    Button { MADHaptics.tap(); model.setRuns(n) } label: {
                        Text("\(n)")
                            .madFont(size: 17, weight: .black, design: .rounded, maxScale: 1.3)
                            .foregroundStyle(n == model.runsPerWeek ? .black : .white)
                            .frame(maxWidth: .infinity, minHeight: 42)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(n == model.runsPerWeek ? RPV2Colors.orange : Color.white.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "\(n) runs a week"))
                    .accessibilityAddTraits(n == model.runsPerWeek ? .isSelected : [])
                }
            }
    }

    private var runsCaptionText: String {
        model.walkDayCount == 1
            ? (model.scheduleMode == .flexible ? String(localized: "about 1 rest day") : String(localized: "1 walk day"))
            : (model.scheduleMode == .flexible ? String(localized: "about \(model.walkDayCount) rest days")
                                               : String(localized: "\(model.walkDayCount) walk days"))
    }

    /// "4 runs → 2 hard sessions a week. The rest stay easy (about 80% of
    /// your running)." Runs per week (plus experience) sets the hard days;
    /// effort never does.
    private var hardSessionsLine: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "bolt.fill").madFont(size: 13, weight: .bold, maxScale: 1.15)
                .foregroundStyle(RPV2Colors.red).padding(.top, 2).accessibilityHidden(true)
            (Text(hardSessionsBold).foregroundColor(.white).bold()
             + Text(" " + hardSessionsRest).foregroundColor(.white.opacity(0.65)))
                .madFont(size: 13, weight: .medium, design: .rounded)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 2)
    }

    private var hardSessions: Int {
        RunPlanEffortMapping.hardSessions(runs: model.runsPerWeek, preview: model.preview?.plan,
                                          experience: profile?.experience,
                                          calorieGoal: model.primary.type == .burnCalories)
    }

    private var hardSessionsBold: String {
        let n = model.runsPerWeek
        let runs = n == 1 ? String(localized: "1 run") : String(localized: "\(n) runs")
        switch hardSessions {
        case 0: return String(localized: "\(runs) → no hard sessions yet.")
        case 1: return String(localized: "\(runs) → 1 hard session a week.")
        default: return String(localized: "\(runs) → \(hardSessions) hard sessions a week.")
        }
    }

    private var hardSessionsRest: String {
        hardSessions == 0
            ? String(localized: "Easy running with a few strides while you build.")
            : String(localized: "The rest stay easy (about 80% of your running).")
    }

    private var difficultyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            RPV2SectionTitle(title: String(localized: "Effort"), trailing: String(localized: "how much, not how hard"))
            RunPlanDifficultySlider(value: $model.difficulty)
            volumeLine
                .padding(.top, 4)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(RPV2Colors.card))
    }

    private var volumeLine: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "waveform.path.ecg").madFont(size: 13, weight: .bold, maxScale: 1.15)
                .foregroundStyle(RPV2Colors.orange).padding(.top, 2).accessibilityHidden(true)
            (Text(volume.bold).foregroundColor(.white).bold()
             + Text(volume.rest.isEmpty ? "" : " " + volume.rest).foregroundColor(.white.opacity(0.7)))
                .madFont(size: 14, weight: .medium, design: .rounded)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// What this effort level means: the preview's `volume` when it is for
    /// this level, else the documented per-level description.
    private var volume: (bold: String, rest: String) {
        let level = model.difficulty
        let served = model.preview?.plan.volume
        let current = served?.difficulty == level.rawValue ? served : nil
        return (RunPlanEffortMapping.headline(level), RunPlanEffortMapping.detail(level, volume: current))
    }

    private func walkOption(_ mode: RunPlanV2WalkMode, icon: String, title: String, text: String) -> some View {
        RPV2ChoiceRow(title: title, text: text, icon: icon, on: model.walkMode == mode,
                      action: { model.walkMode = mode }) {
            if mode == .fixed { fixedDays }
        }
    }

    private var fixedDays: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                ForEach(0..<7, id: \.self) { d in
                    let on = model.fixedWalkDays.contains(d)
                    Button {
                        MADHaptics.tap()
                        if on { model.fixedWalkDays.remove(d) } else { model.fixedWalkDays.insert(d) }
                        model.refreshPreview()
                    } label: {
                        VStack(spacing: 3) {
                            Text(Self.weekdayLetters[d])
                                .madFont(size: 13, weight: .black, design: .rounded, maxScale: 1.3)
                            Image(systemName: on ? "figure.walk" : "figure.run")
                                .font(.system(size: 11, weight: .bold))
                                .accessibilityHidden(true)
                        }
                        .foregroundStyle(on ? Color.white : .white.opacity(0.45))
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(on ? RPV2Colors.walk : Color.white.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Self.weekdayNames[d])
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            if !model.effortValid {
                Text(model.walkDayCount == 1
                     ? String(localized: "Pick 1 walk day.")
                     : String(localized: "Pick \(model.walkDayCount) walk days."))
                    .madFont(size: 12, weight: .bold, design: .rounded)
                    .foregroundStyle(RPV2Colors.orange)
            }
        }
    }

    /// Monday-first, localized.
    static let weekdayLetters: [String] = {
        let s = Calendar.current.veryShortStandaloneWeekdaySymbols
        return (0..<7).map { s[($0 + 1) % 7] }
    }()

    static let weekdayNames: [String] = {
        let s = Calendar.current.standaloneWeekdaySymbols
        return (0..<7).map { s[($0 + 1) % 7] }
    }()
}

/// The four-stop difficulty slider (Easy does it · Steady · Push · All in).
struct RunPlanDifficultySlider: View {
    @Binding var value: RunPlanV2Difficulty

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let inset: CGFloat = 11
                let w = max(geo.size.width - inset * 2, 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(RPV2Colors.difficulty).frame(height: 5).padding(.horizontal, inset)
                    ForEach(RunPlanV2Difficulty.allCases, id: \.rawValue) { d in
                        let i = CGFloat(d.rawValue - 1)
                        let on = d == value
                        Circle()
                            .fill(on ? Color.white : Color(white: 0.1))
                            .overlay(Circle().strokeBorder(on ? Color.white : Color.white.opacity(0.3), lineWidth: 3))
                            .frame(width: on ? 23 : 15, height: on ? 23 : 15)
                            .position(x: inset + w * i / 3, y: 15)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    let i = Int(((g.location.x - inset) / w * 3).rounded())
                    if let d = RunPlanV2Difficulty(rawValue: min(max(i, 0), 3) + 1), d != value {
                        MADHaptics.tap()
                        value = d
                    }
                })
            }
            .frame(height: 30)
            HStack(spacing: 0) {
                ForEach(RunPlanV2Difficulty.allCases, id: \.rawValue) { d in
                    Text(RPV2Format.difficultyLabel(d))
                        .madFont(size: 12, weight: .black, design: .rounded, maxScale: 1.4)
                        .foregroundStyle(d == value ? RPV2Colors.orange : .white.opacity(0.5))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Effort"))
        .accessibilityValue(RPV2Format.difficultyLabel(value))
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: if let d = RunPlanV2Difficulty(rawValue: value.rawValue + 1) { value = d }
            case .decrement: if let d = RunPlanV2Difficulty(rawValue: value.rawValue - 1) { value = d }
            @unknown default: break
            }
        }
    }
}

/// Runs per week → hard sessions, and what each effort level means (contract
/// §3, Nov 25 evening). The server's numbers win; these are the documented
/// fallbacks while a preview is on its way.
enum RunPlanEffortMapping {
    /// 1–3 runs → 1, 4–5 → 2, 6–7 → 2 (3 when experienced); new → 0,
    /// novice → ≤ 1, a calorie primary → ≤ 1.
    static func hardSessions(runs: Int, preview: RunPlanV2Plan?, experience: String?, calorieGoal: Bool) -> Int {
        if let plan = preview, plan.runs_per_week == runs, let served = plan.hard_sessions_per_week { return served }
        var n: Int
        switch runs {
        case ...3: n = 1
        case 4...5: n = 2
        default: n = experience == "experienced" ? 3 : 2
        }
        if experience == "new" { n = 0 }
        if experience == "novice" || calorieGoal { n = min(n, 1) }
        return n
    }

    static func headline(_ level: RunPlanV2Difficulty) -> String {
        switch level {
        case .easy: return String(localized: "Easy does it: a smaller version of the same week.")
        case .steady: return String(localized: "Steady: the same week at a steady build.")
        case .push: return String(localized: "Push: a bigger version of the same week.")
        case .allIn: return String(localized: "All in: the biggest version of the same week.")
        }
    }

    /// From the served `volume` (distances in the display unit), else the
    /// documented growth step per level.
    static func detail(_ level: RunPlanV2Difficulty, volume: RunPlanV2Volume?) -> String {
        guard let v = volume else { return fallback(level) }
        var parts: [String] = []
        if let g = v.weekly_growth_pct {
            parts.append(String(localized: "Weekly distance grows up to ~\(percent(g)) a week"))
        }
        if let l = v.long_run_target_mi, l > 0 {
            parts.append(String(localized: "long run builds to \(RPV2Format.distance(l))"))
        }
        if v.easy_day_mi.count == 2 {
            let lo = RPV2Format.number(v.easy_day_mi[0]), hi = RPV2Format.distance(v.easy_day_mi[1])
            parts.append(String(localized: "easy days \(lo)–\(hi)"))
        }
        if let r = v.interval_reps, r > 0 {
            parts.append(String(localized: "\(r) reps on interval days"))
        } else if let t = v.tempo_work_mi, t > 0 {
            parts.append(String(localized: "\(RPV2Format.distance(t)) of tempo work"))
        }
        if parts.isEmpty { return v.text ?? fallback(level) }
        return parts.joined(separator: ", ") + "."
    }

    private static func fallback(_ level: RunPlanV2Difficulty) -> String {
        switch level {
        case .easy: return String(localized: "Weekly distance grows up to ~5% a week, with shorter long runs and fewer reps.")
        case .steady: return String(localized: "Weekly distance grows up to ~7.5% a week.")
        case .push: return String(localized: "Weekly distance grows up to ~10% a week, with a longer long run and more reps.")
        case .allIn: return String(localized: "Weekly distance grows up to ~10% a week, with the longest long run and the most reps.")
        }
    }

    private static func percent(_ x: Double) -> String {
        abs(x - x.rounded()) < 0.05 ? "\(Int(x.rounded()))%" : String(format: "%.1f%%", x)
    }
}

// MARK: - Step 3 · What I found

struct RunPlanFindingsStep: View {
    @Bindable var model: RunPlanSetupModel
    let tier: RunPlanV2CoachTier
    /// Jump back to a step (1 goal, 2 week) from "Your plan at a glance".
    var onEdit: ((Int) -> Void)? = nil
    var step = 3
    var total = 3
    @ObservedObject private var analyzer = RunFitnessAnalyzer.shared
    @State private var started = false

    private var reading: Bool { analyzer.profile == nil && (analyzer.isAnalyzing || !started) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RPV2StepHeader(step: step, total: total, title: String(localized: "What I found"),
                           pose: reading ? .think : .cheer, mood: .ready)
                .padding(.bottom, 4)
            RunPlanGlanceCard(model: model, onEdit: onEdit)
                .rpv2Rise(1)
            if reading {
                analyzing
            } else if let p = analyzer.profile {
                RunPlanFindingsCard(profile: p)
                calibration(p)
            } else {
                RPV2Notice(icon: "heart.text.square", text: String(localized: "I couldn't read your runs from Apple Health. Your plan starts from a short test run instead."))
            }
            if tier.isAI { notesCard }
        }
        .task {
            guard !started else { return }
            if !analyzer.hasAskedForAccess { await analyzer.requestAccess() }
            started = true
            await analyzer.analyze(upload: false)
        }
    }

    private var analyzing: some View {
        RPV2Card {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Reading your last 100 runs…"))
                        .madFont(size: 15, weight: .black, design: .rounded)
                    Text(String(localized: "Only steady running counts, not walk breaks. Your runs stay on this iPhone."))
                        .madFont(size: 12, design: .rounded).foregroundStyle(.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                ProgressView().tint(.white)
            }
        }
    }

    @ViewBuilder
    private func calibration(_ p: RunPlanV2FitnessProfile) -> some View {
        if p.needsCalibration {
            RPV2Notice(icon: "timer", text: calibrationText(p.calibration_kind), tint: .white.opacity(0.75),
                       fill: RPV2Colors.orange.opacity(0.10))
        } else {
            RPV2Notice(icon: "checkmark.circle.fill", text: String(localized: "No calibration runs needed"),
                       tint: RPV2Colors.green, fill: RPV2Colors.green.opacity(0.12))
        }
    }

    private func calibrationText(_ kind: String?) -> String {
        switch kind {
        case "mile_tt_talk_test":
            return String(localized: "Need 2 calibration runs: a 1-mile time trial and an easy run where you can still talk. They're the first runs in your plan.")
        case "3k":
            return String(localized: "Need 1 calibration run: a 3K at a hard, even effort. It's the first run in your plan.")
        case "lthr_30min":
            return String(localized: "Need 1 calibration run: 30 minutes at a hard, even effort with your Apple Watch. It's the first run in your plan.")
        default:
            return String(localized: "Need 1 calibration run: a 5K at a hard, even effort. It's the first run in your plan.")
        }
    }

    // MARK: Coach notes (AI only)

    private var notesCard: some View {
        RunPlanCoachNotesEditor(text: $model.coachNotes)
    }
}

/// "Notes for the coach" (AI tiers only; read by the coach model only).
struct RunPlanCoachNotesEditor: View {
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(String(localized: "Notes for the coach"))
                    .madFont(size: 13, weight: .bold, design: .rounded)
                    .frame(maxWidth: .infinity, alignment: .leading)
                RPV2TierBadge(ai: true)
            }
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text(String(localized: "Anything the coach should know (health, schedule, preferences)…"))
                        .madFont(size: 13, design: .rounded)
                        .foregroundStyle(.white.opacity(0.35))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
                TextField("", text: $text, axis: .vertical)
                    .madFont(size: 13, design: .rounded)
                    .lineLimit(3...8)
                    .padding(10)
                    .onChange(of: text) { _, new in if new.count > 2000 { text = String(new.prefix(2000)) } }
                    .accessibilityLabel(String(localized: "Notes for the coach"))
            }
            .frame(minHeight: 64, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.04))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
            )
            HStack(spacing: 6) {
                Image(systemName: "lock.fill").madFont(size: 10, maxScale: 1.15).accessibilityHidden(true)
                Text(String(localized: "Only the coach reads this."))
                    .madFont(size: 11, design: .rounded)
            }
            .foregroundStyle(.white.opacity(0.5))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(RPV2Colors.card))
    }
}

/// "I read your last 100 runs" + the six numbers + treadmill / steady lines.
struct RunPlanFindingsCard: View {
    let profile: RunPlanV2FitnessProfile

    var body: some View {
        RPV2Card {
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.runs_analyzed == 1
                     ? String(localized: "I read your last run")
                     : String(localized: "I read your last \(profile.runs_analyzed ?? 0) runs"))
                    .madFont(size: 17, weight: .black, design: .rounded)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .madFont(size: 13, weight: .semibold, design: .rounded).foregroundStyle(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(Array(tiles.enumerated()), id: \.offset) { _, t in
                    tile(t.label, t.value, t.sub)
                }
            }
            .padding(.top, 12)
            VStack(alignment: .leading, spacing: 8) {
                if let t = profile.treadmill_fraction, t >= 0.3, let n = profile.runs_analyzed, n > 0 {
                    line(icon: "figure.run.treadmill", tint: RPV2Colors.green,
                         bold: String(localized: "\(Int((t * Double(n)).rounded())) of your \(n) runs were on the treadmill."),
                         rest: String(localized: "I'll give those targets as belt speeds."))
                }
                line(icon: "figure.walk", tint: RPV2Colors.orange, bold: nil,
                     rest: String(localized: "I only used steady running, not walk breaks."))
                if !profile.hasHeartRate {
                    line(icon: "heart.slash", tint: .white.opacity(0.6), bold: nil,
                         rest: String(localized: "No heart rate in your runs, so I'll describe how each run should feel instead of zones."))
                }
            }
            .padding(.top, 12)
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let d = profile.first_run_date { parts.append(String(localized: "Since \(RPV2Format.dayHeader(d))")) }
        if let m = profile.total_miles { parts.append(RPV2Format.distance(m)) }
        if let w = profile.weekly_miles_4w { parts.append(String(localized: "\(RPV2Format.distance(w))/week lately")) }
        return parts.joined(separator: " · ")
    }

    private var tiles: [(label: String, value: String, sub: String?)] {
        var out: [(label: String, value: String, sub: String?)] = []
        if let s = profile.race_estimates?.five_k_s { out.append((String(localized: "Est. 5K"), RPV2Format.clock(s), nil)) }
        if let mile = profile.best_efforts.first(where: { $0.distance == "mile" }), let s = mile.seconds {
            out.append((String(localized: "Best mile"), RPV2Format.clock(s), mile.date.map(RPV2Format.dayHeader)))
        }
        if let z2 = profile.zones.first(where: { $0.zone == 2 }), let lo = z2.low, let hi = z2.high {
            out.append((String(localized: "Zone 2"), "\(lo)–\(hi)",
                        profile.zone2_pace_s.map { String(localized: "bpm · about \(RPV2Format.pace($0))") } ?? String(localized: "bpm")))
        } else if let e = profile.easy_pace_s {
            out.append((String(localized: "Easy pace"), RPV2Format.pace(e), nil))
        }
        if let l = profile.longest_run_mi { out.append((String(localized: "Longest run"), RPV2Format.distance(l), nil)) }
        if let m = profile.max_hr {
            out.append((String(localized: "Max HR"), "\(m)",
                        profile.max_hr_source == "observed" ? String(localized: "observed") : String(localized: "estimated from age")))
        }
        if let r = profile.resting_hr { out.append((String(localized: "Resting HR"), "\(r)", String(localized: "from Health"))) }
        return out
    }

    private func tile(_ label: String, _ value: String, _ sub: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            RPV2Eyebrow(text: label, color: .white.opacity(0.5))
            Text(value)
                .madFont(size: 21, weight: .black, design: .rounded, maxScale: 1.5)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let sub {
                Text(sub).madFont(size: 11, weight: .semibold, design: .rounded).foregroundStyle(.white.opacity(0.55)).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.05)))
        .accessibilityElement(children: .combine)
    }

    private func line(icon: String, tint: Color, bold: String?, rest: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).madFont(size: 13, weight: .semibold, maxScale: 1.15)
                .foregroundStyle(tint).padding(.top, 1).accessibilityHidden(true)
            (Text(bold.map { $0 + " " } ?? "").foregroundColor(.white).bold() + Text(rest).foregroundColor(.white.opacity(0.7)))
                .madFont(size: 13, weight: .medium, design: .rounded)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Setup step 3's "Your plan at a glance": the answers from steps 1 and 2 in
/// plain words, each with Edit back to its step. Nothing new is asked here.
struct RunPlanGlanceCard: View {
    let model: RunPlanSetupModel
    var onEdit: ((Int) -> Void)? = nil

    var body: some View {
        RPV2Card(padding: 6) {
            Text(String(localized: "Your plan at a glance"))
                .madFont(size: 17, weight: .black, design: .rounded)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 4)
            row(icon: "target", title: goalLine, value: goalDate, step: 2)
            divider
            row(icon: "calendar", title: weekLine, value: scheduleLine, step: 3)
            divider
            row(icon: "waveform.path.ecg", title: String(localized: "Effort"),
                value: RPV2Format.difficultyLabel(model.difficulty), step: 4)
        }
    }

    private var divider: some View {
        Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1).padding(.leading, 50)
    }

    private var goalLine: String {
        var line = RPV2Format.goalTitle(model.primary.goal(role: .primary))
        if let s = model.secondary { line += " + " + RPV2Format.goalTitle(s.goal(role: .secondary)) }
        return line
    }

    private var goalDate: String {
        model.primary.hasDate ? RPV2Format.dayHeader(RunPlanV2Date.key(for: model.primary.date))
                              : String(localized: "As soon as possible")
    }

    private var weekLine: String {
        let n = model.runsPerWeek
        return n == 1 ? String(localized: "1 run a week") : String(localized: "\(n) runs a week")
    }

    private var scheduleLine: String {
        if model.scheduleMode == .flexible { return String(localized: "Flexible: pick each day's run") }
        switch model.walkMode {
        case .builtIn: return String(localized: "Fixed schedule · walk days built in")
        case .fixed: return String(localized: "Fixed schedule · walk days you picked")
        case .flexible: return String(localized: "Fixed schedule · walk when you want")
        }
    }

    @ViewBuilder
    private func row(icon: String, title: String, value: String, step: Int) -> some View {
        let content = HStack(spacing: 12) {
            Image(systemName: icon)
                .madFont(size: 14, weight: .bold, maxScale: 1.15)
                .foregroundStyle(RPV2Colors.orange)
                .frame(width: 28, height: 28)
                .background(Circle().fill(RPV2Colors.orange.opacity(0.14)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .madFont(size: 15, weight: .black, design: .rounded)
                    .foregroundStyle(.white)
                    .madBodyLines(2)
                Text(value)
                    .madFont(size: 13, weight: .semibold, design: .rounded)
                    .foregroundStyle(.white.opacity(0.6))
                    .madBodyLines(2)
            }
            Spacer(minLength: 4)
            if onEdit != nil {
                Text(String(localized: "Edit"))
                    .madFont(size: 14, weight: .black, design: .rounded)
                    .foregroundStyle(RPV2Colors.orange)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        if let onEdit {
            Button { MADHaptics.tap(); onEdit(step) } label: { content }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint(String(localized: "Edit"))
        } else {
            content.accessibilityElement(children: .combine)
        }
    }
}
