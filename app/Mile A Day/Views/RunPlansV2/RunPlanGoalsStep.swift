import SwiftUI

// Setup step 1 (mockup screen 1): a primary goal that shapes the plan and an
// optional secondary that gets one speed session a week. Each card has its
// type, target, date (or as soon as possible) and the server's estimate
// (`POST /run-plans/preview` → `plan.goals[].estimate`: limiter, projected
// date, checkpoints). Also the Goals editor in plan settings.

struct RunPlanGoalsStep: View {
    @Bindable var model: RunPlanSetupModel
    let profile: RunPlanV2FitnessProfile?
    var showsHeader = true
    /// Setup's place in line: this step and how many there are.
    var step = 1
    var total = 3
    /// Setup asks the goal as two questions: what kind, then the target.
    /// nil (plan settings) is the whole editor on one page.
    var part: Part? = nil
    @State private var editing: RunPlanV2GoalRole?
    /// He acts out the goal that is picked, and moves into the next one when
    /// the pick changes (the figure blends between poses itself).
    private var kindPose: FlameyPose {
        switch model.primary.type {
        case .justImprove: return .cheer
        case .burnCalories: return .jacks
        default: return .run
        }
    }

    enum Part { case kind, target }

    var body: some View {
        switch part {
        case .kind: kindScreen
        case .target: targetScreen
        case nil: everything
        }
    }

    // MARK: Question 1: what kind of goal

    private var kindScreen: some View {
        VStack(alignment: .leading, spacing: 12) {
            RPV2StepHeader(step: step, total: total, title: String(localized: "What are you training for?"),
                           subtitle: String(localized: "Pick the one that matters most."),
                           pose: kindPose,
                           // Burning calories is a workout: jumping jacks and a sweat drop.
                           mood: model.primary.type == .burnCalories ? .nervous : .ready)
                .padding(.bottom, 6)
            kindRow(.distanceTime, icon: "target", title: String(localized: "A distance or a time"),
                    text: String(localized: "A mile, 5K, 10K, half, marathon or your own. A target time if you want one."))
                .rpv2Rise(1)
            kindRow(.justImprove, icon: "chart.line.uptrend.xyaxis", title: String(localized: "Just improve"),
                    text: String(localized: "4-week blocks that build, then a retest every 6 to 8 weeks."))
                .rpv2Rise(2)
            kindRow(.burnCalories, icon: "flame.fill", title: String(localized: "Burn more calories"),
                    text: String(localized: "Plans around time on your feet: 150 minutes a week. No diet advice."))
                .rpv2Rise(3)
        }
    }

    private func kindRow(_ type: RunPlanV2GoalType, icon: String, title: String, text: String) -> some View {
        RPV2ChoiceRow(title: title, text: text, icon: icon, on: model.primary.type == type) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { model.primary.type = type }
        }
    }

    // MARK: Question 2: the target

    private var targetScreen: some View {
        let goal = model.primary.goal(role: .primary)
        return VStack(alignment: .leading, spacing: 12) {
            RPV2StepHeader(step: step, total: total, title: targetTitle,
                           subtitle: String(localized: "You can change it any time in plan settings."),
                           pose: .pointRight, mood: .ready)
            RPV2BigAnswer(value: RPV2Format.goalTitle(goal), caption: RPV2Format.goalSubtitle(goal), tint: RPV2Colors.orange)
                .padding(.bottom, 4)
            RPV2Card(radius: 20, padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    RunPlanGoalEditor(draft: $model.primary, profile: profile, dateRange: model.targetDateRange,
                                      estimate: model.estimate(for: .primary),
                                      estimating: estimating && model.primary.isValid, showsType: false)
                    RunPlanGoalEstimateLine(estimate: model.estimate(for: .primary),
                                            estimating: estimating && model.primary.isValid)
                }
            }
            .rpv2Rise(1)
            secondaryCard
                .rpv2Rise(2)
            if let problem = model.secondaryProblem {
                RPV2Notice(icon: "exclamationmark.triangle.fill", text: problem, tint: RPV2Colors.orange)
            }
            goalsFootnote
        }
        .onAppear { model.refreshPreview() }
        .onChange(of: model.primary) { _, _ in model.refreshPreview() }
        .onChange(of: model.secondary) { _, _ in model.refreshPreview() }
    }

    private var targetTitle: String {
        switch model.primary.type {
        case .distanceTime: return String(localized: "What's your target?")
        case .justImprove, .burnCalories: return String(localized: "When do you want it by?")
        }
    }

    private var goalsFootnote: some View {
        Text(String(localized: "Your primary goal shapes the plan. Your secondary gets one speed session a week. When you hit the primary, the plan offers to swap."))
            .madFont(size: 12, weight: .semibold, design: .rounded)
            .foregroundStyle(.white.opacity(0.5))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }

    // MARK: Plan settings: both goals on one page

    private var everything: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsHeader {
                RPV2StepHeader(step: step, total: total, title: String(localized: "What are you training for?"),
                               subtitle: String(localized: "One primary goal. A secondary one if you want it."),
                               pose: .present, mood: .ready)
                    .padding(.bottom, 6)
            }
            RunPlanGoalCard(role: .primary, draft: $model.primary, estimate: model.estimate(for: .primary),
                            estimating: estimating, profile: profile, dateRange: model.targetDateRange,
                            editing: editingBinding(.primary))
                .rpv2Rise(showsHeader ? 1 : -1)
            secondaryCard
                .rpv2Rise(showsHeader ? 2 : -1)
            if let problem = model.secondaryProblem {
                RPV2Notice(icon: "exclamationmark.triangle.fill", text: problem, tint: RPV2Colors.orange)
            }
            goalsFootnote
        }
        .onAppear {
            if showsHeader, editing == nil, model.preview == nil { editing = .primary }
            model.refreshPreview()
        }
        .onChange(of: model.primary) { _, _ in model.refreshPreview() }
        .onChange(of: model.secondary) { _, _ in model.refreshPreview() }
    }

    /// A preview is on its way (the card shows "Estimating").
    private var estimating: Bool { model.isPreviewing }

    @ViewBuilder
    private var secondaryCard: some View {
        if model.secondary != nil {
            RunPlanGoalCard(role: .secondary, draft: secondaryBinding, estimate: model.estimate(for: .secondary),
                            estimating: estimating, profile: profile, dateRange: model.targetDateRange,
                            editing: editingBinding(.secondary)) {
                withAnimation { model.secondary = nil }
                editing = nil
            }
        } else {
            Button {
                MADHaptics.tap()
                withAnimation { model.addSecondary() }
                editing = .secondary
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "plus")
                        .madFont(size: 15, weight: .black, maxScale: 1.15)
                        .foregroundStyle(RPV2Colors.orange)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(RPV2Colors.orange.opacity(0.14)))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Add a secondary goal"))
                            .madFont(size: 16, weight: .black, design: .rounded)
                        Text(String(localized: "Optional. It gets one speed session a week."))
                            .madFont(size: 13, weight: .semibold, design: .rounded)
                            .foregroundStyle(.white.opacity(0.55))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(RPV2Colors.card))
                .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private var secondaryBinding: Binding<RunPlanSetupModel.GoalDraft> {
        Binding(get: { model.secondary ?? RunPlanSetupModel.GoalDraft() },
                set: { model.secondary = $0 })
    }

    private func editingBinding(_ role: RunPlanV2GoalRole) -> Binding<Bool> {
        Binding(get: { editing == role },
                set: { on in withAnimation { editing = on ? role : nil } })
    }
}

// MARK: - One goal card

struct RunPlanGoalCard: View {
    let role: RunPlanV2GoalRole
    @Binding var draft: RunPlanSetupModel.GoalDraft
    let estimate: RunPlanV2GoalEstimate?
    let estimating: Bool
    let profile: RunPlanV2FitnessProfile?
    let dateRange: ClosedRange<Date>
    @Binding var editing: Bool
    var onRemove: (() -> Void)? = nil

    private var prominent: Bool { role == .primary }
    private var goal: RunPlanV2Goal { draft.goal(role: role) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            titleRow
            if editing { RunPlanGoalEditor(draft: $draft, profile: profile, dateRange: dateRange, estimate: estimate, estimating: estimating && draft.isValid) }
            if !editing { dateSummary }
            RunPlanGoalEstimateLine(estimate: estimate, estimating: estimating && draft.isValid)
            if editing, let onRemove {
                Button { MADHaptics.tap(); onRemove() } label: {
                    Text(String(localized: "Remove secondary goal"))
                        .madFont(size: 13, weight: .black, design: .rounded)
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(background)
    }

    /// Plain card; the orange ring only while it's being edited.
    private var background: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(editing ? RPV2Colors.orange.opacity(0.08) : RPV2Colors.card)
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(editing ? RPV2Colors.orange : .clear, lineWidth: 2))
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            RPV2Eyebrow(text: prominent ? String(localized: "Primary goal") : String(localized: "Secondary goal · optional"),
                        color: prominent ? RPV2Colors.orange : .white.opacity(0.55))
            Spacer(minLength: 6)
            Button { MADHaptics.tap(); editing.toggle() } label: {
                Text(editing ? String(localized: "Done") : String(localized: "Edit"))
                    .madFont(size: 14, weight: .black, design: .rounded)
                    .foregroundStyle(RPV2Colors.orange)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(RPV2Colors.orange.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(editing ? String(localized: "Done editing goal") : String(localized: "Edit goal"))
        }
    }

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .madFont(size: 16, weight: .bold, maxScale: 1.15)
                .foregroundStyle(prominent ? RPV2Colors.orange : RPV2Colors.red)
                .frame(width: 36, height: 36)
                .background(Circle().fill((prominent ? RPV2Colors.orange : RPV2Colors.red).opacity(0.14)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(RPV2Format.goalTitle(goal))
                    .madFont(size: prominent ? 20 : 17, weight: .black, design: .rounded, maxScale: 1.4)
                    .fixedSize(horizontal: false, vertical: true)
                Text(RPV2Format.goalSubtitle(goal))
                    .madFont(size: 13, weight: .semibold, design: .rounded)
                    .foregroundStyle(.white.opacity(0.6))
                    .madBodyLines(2)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
    }

    private var icon: String {
        switch draft.type {
        case .distanceTime: return prominent ? "target" : "bolt.fill"
        case .justImprove: return "chart.line.uptrend.xyaxis"
        case .burnCalories: return "flame.fill"
        }
    }

    private var dateSummary: some View {
        HStack(spacing: 8) {
            Image(systemName: "calendar").madFont(size: 13, maxScale: 1.15)
                .foregroundStyle(.white.opacity(0.4)).accessibilityHidden(true)
            Text(String(localized: "Target date"))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 6)
            Text(draft.hasDate ? RPV2Format.dayHeader(RunPlanV2Date.key(for: draft.date)) : String(localized: "As soon as possible"))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .madFont(size: 13, weight: .heavy, design: .rounded)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.05)))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Editor (type, distance, target, date)

struct RunPlanGoalEditor: View {
    @Binding var draft: RunPlanSetupModel.GoalDraft
    let profile: RunPlanV2FitnessProfile?
    let dateRange: ClosedRange<Date>
    /// The server's estimate for this goal (the card's), nil until the preview answers.
    var estimate: RunPlanV2GoalEstimate? = nil
    /// A fresh estimate is on its way (the one held may be for the old draft).
    var estimating = false
    /// false when the kind of goal was already asked (setup's first question).
    var showsType = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsType {
                RunPlanChipFlow(items: typeItems) { raw in
                    if let t = RunPlanV2GoalType(rawValue: raw) { draft.type = t }
                }
            }
            switch draft.type {
            case .distanceTime: distanceEditor
            case .justImprove:
                if showsType { note(String(localized: "4-week blocks that build, then a retest every 6 to 8 weeks.")) }
            case .burnCalories:
                note(String(localized: "Plans around time on your feet: 150 min a week, stretch 225+. You can track your weight in the Health app. No diet advice."))
                Toggle(isOn: $draft.burnStretch) {
                    Text(String(localized: "Stretch goal: 225+ minutes a week"))
                        .madFont(size: 13, weight: .bold, design: .rounded)
                }
                .tint(RPV2Colors.green)
            }
            dateEditor
        }
    }

    private var typeItems: [(id: String, label: String, on: Bool)] {
        [(RunPlanV2GoalType.distanceTime.rawValue, String(localized: "Distance + time"), draft.type == .distanceTime),
         (RunPlanV2GoalType.justImprove.rawValue, String(localized: "Just improve"), draft.type == .justImprove),
         (RunPlanV2GoalType.burnCalories.rawValue, String(localized: "Burn more calories"), draft.type == .burnCalories)]
    }

    private var distanceItems: [(id: String, label: String, on: Bool)] {
        RunPlanV2GoalDistance.allCases.map { d -> (id: String, label: String, on: Bool) in
            (id: d.rawValue, label: RPV2Format.distanceName(d == .custom ? nil : d, miles: nil), on: draft.distance == d)
        }
    }

    private var distanceEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            RunPlanChipFlow(items: distanceItems) { raw in
                if let d = RunPlanV2GoalDistance(rawValue: raw) { draft.distance = d }
            }
            RunPlanGoalTargetRow(draft: $draft, now: now, best: best, loading: estimating)
        }
    }

    /// The server's estimate only (the same number as the line under the
    /// card): never the phone's own, which flashed "Now ~40:01" before the
    /// preview's 27:55 arrived (Nov 30 2026). While a fresh one is loading
    /// the row shows a spinner, not a number that's about to change.
    private var now: Int? { estimating ? nil : estimate?.now_s }
    private var best: RunPlanV2BestEffort? { profile?.best_efforts.first { $0.distance == draft.distance.rawValue } }

    private var dateEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Target date"))
                .madFont(size: 14, weight: .black, design: .rounded)
            dateOption(on: !draft.hasDate, title: String(localized: "As soon as possible")) { draft.hasDate = false }
            dateOption(on: draft.hasDate, title: String(localized: "By a date")) {
                draft.hasDate = true
                draft.date = min(max(draft.date, dateRange.lowerBound), dateRange.upperBound)
            }
            if draft.hasDate {
                DatePicker(String(localized: "Date"), selection: $draft.date, in: dateRange, displayedComponents: .date)
                    .madFont(size: 14, weight: .semibold, design: .rounded)
                    .tint(RPV2Colors.orange)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func dateOption(on: Bool, title: String, action: @escaping () -> Void) -> some View {
        Button(action: { MADHaptics.tap(); action() }) {
            HStack(spacing: 8) {
                Image(systemName: on ? "checkmark" : "calendar")
                    .madFont(size: 13, weight: .black, maxScale: 1.15)
                    .foregroundStyle(on ? RPV2Colors.orange : .white.opacity(0.4))
                    .accessibilityHidden(true)
                Text(title)
                    .madFont(size: 13, weight: .heavy, design: .rounded)
                    .foregroundStyle(.white)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(on ? RPV2Colors.orange.opacity(0.12) : Color.white.opacity(0.06)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .madFont(size: 12, design: .rounded)
            .foregroundStyle(.white.opacity(0.55))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One distance goal's target: "5K  Now ~26:00 → [19:59]".
struct RunPlanGoalTargetRow: View {
    @Binding var draft: RunPlanSetupModel.GoalDraft
    let now: Int?
    let best: RunPlanV2BestEffort?
    var loading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if loading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white.opacity(0.6))
                        .accessibilityLabel(String(localized: "Estimating"))
                    Image(systemName: "arrow.right").madFont(size: 12, maxScale: 1.15)
                        .foregroundStyle(.white.opacity(0.35)).accessibilityHidden(true)
                } else if let now {
                    Text(String(localized: "Now ~\(RPV2Format.clock(now))"))
                        .madFont(size: 13, weight: .bold, design: .rounded)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Image(systemName: "arrow.right").madFont(size: 12, maxScale: 1.15)
                        .foregroundStyle(.white.opacity(0.35)).accessibilityHidden(true)
                }
                TextField(String(localized: "Target"), text: $draft.targetText)
                    .keyboardType(.numbersAndPunctuation)
                    .madFont(size: 13, weight: .black, design: .rounded)
                    .multilineTextAlignment(.center)
                    .frame(minWidth: 64, maxWidth: 90)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.1)))
                    .accessibilityLabel(String(localized: "Target time"))
                Spacer(minLength: 0)
            }
            if draft.distance == .custom {
                Stepper(value: $draft.customMiles, in: 0.5...31.1, step: 0.5) {
                    Text(RPV2Format.distance(draft.customMiles))
                        .madFont(size: 12, weight: .bold, design: .rounded)
                }
            }
            Text(footnote)
                .madFont(size: 11, design: .rounded)
                .foregroundStyle(draft.isValid ? .white.opacity(0.5) : RPV2Colors.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
    }

    private var footnote: String {
        if !draft.isValid { return String(localized: "Type a time like 24:00 or 1:52:10.") }
        if let best, let s = best.seconds {
            return String(localized: "Your best is \(RPV2Format.clock(s)). Type a target like 6:45, or leave it empty.")
        }
        if now != nil { return String(localized: "Estimated from your runs. Type a target like 24:00, or leave it empty.") }
        return String(localized: "Type a target like 24:00, or leave it empty.")
    }
}

// MARK: - The server's estimate

/// "Your speed is already there … About 5–7 weeks." plus chips: what limits
/// it (speed / distance), the projected date, how it fits a set date, and
/// the checkpoints. Every number is the server's (code, never a model).
struct RunPlanGoalEstimateLine: View {
    let estimate: RunPlanV2GoalEstimate?
    var estimating = false

    var body: some View {
        if let e = estimate {
            VStack(alignment: .leading, spacing: 6) {
                if let text = e.text, !text.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "chart.line.uptrend.xyaxis")
                            .madFont(size: 13, weight: .bold, maxScale: 1.15)
                            .foregroundStyle(RPV2Colors.green)
                            .padding(.top, 1)
                            .accessibilityHidden(true)
                        Text(text)
                            .madFont(size: 12, design: .rounded)
                            .foregroundStyle(.white.opacity(0.72))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                RunPlanFlowLayout(spacing: 5) {
                    ForEach(Array(chips(e).enumerated()), id: \.offset) { _, c in
                        RPV2Chip(icon: c.icon, label: c.label, color: c.tint)
                    }
                }
                // The server's `text` already names the checkpoints and how the
                // date fits; spell them out only without it.
                if !hasText(e), let cp = RPV2Format.checkpointsLine(e) {
                    Text(cp)
                        .madFont(size: 11, weight: .heavy, design: .rounded)
                        .foregroundStyle(.white.opacity(0.5))
                        .madBodyLines(2)
                }
            }
        } else if estimating {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini).tint(.white.opacity(0.6))
                Text(String(localized: "Estimating from your runs…"))
                    .madFont(size: 11, weight: .bold, design: .rounded)
                    .foregroundStyle(.white.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func hasText(_ e: RunPlanV2GoalEstimate) -> Bool { !(e.text ?? "").isEmpty }

    private func chips(_ e: RunPlanV2GoalEstimate) -> [(icon: String, label: String, tint: Color)] {
        var out: [(icon: String, label: String, tint: Color)] = []
        if let c = RPV2Format.estimateChip(e) {
            out.append((e.isAchieved ? "checkmark.circle.fill" : "calendar", c.text, c.tint))
        }
        if !e.isAchieved, let l = e.limiterKind {
            out.append((l == .speed ? "bolt.fill" : "figure.run", RPV2Format.limiterLabel(l), .white.opacity(0.75)))
        }
        if !hasText(e), let f = e.feasibilityKind, f != .achieved {
            let tint: Color = f == .onTrack ? RPV2Colors.green : (f == .stretch ? RPV2Colors.gold : RPV2Colors.orange)
            out.append(("flag.fill", RPV2Format.feasibilityLabel(f), tint))
        }
        return out
    }
}

// MARK: - Plan home header (mockup screens 4 and 12)

/// Both goals with their estimate chips: the primary large with its
/// projected date, the secondary smaller with its date and next checkpoint.
struct RunPlanGoalsHeader: View {
    let plan: RunPlanV2Plan
    /// Off where the second goal is drawn elsewhere (`RunPlanRoadStrip`).
    var showsSecondary = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let p = plan.primaryGoal {
                primaryRow(p)
            } else {
                Text(RPV2Format.goalsLine(plan.goals))
                    .madFont(size: 21, weight: .black, design: .rounded, maxScale: 1.5)
            }
            if showsSecondary, let s = plan.secondaryGoal { secondaryRow(s) }
        }
        .foregroundStyle(.white)
    }

    private func primaryRow(_ g: RunPlanV2Goal) -> some View {
        let title = Text(RPV2Format.goalTitle(g))
            .madFont(size: 21, weight: .black, design: .rounded, maxScale: 1.5)
            .fixedSize(horizontal: false, vertical: true)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                title.lineLimit(1)
                chip(g.estimate, prominent: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                title
                chip(g.estimate, prominent: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibility(g, primary: true))
    }

    private func secondaryRow(_ g: RunPlanV2Goal) -> some View {
        let label = Text(String(localized: "Secondary"))
            .madFont(size: 12, weight: .heavy, design: .rounded)
            .foregroundStyle(.white.opacity(0.5))
            .lineLimit(1)
            .fixedSize()
        let name = Text(RPV2Format.goalTitle(g))
            .madFont(size: 13, weight: .heavy, design: .rounded)
            .foregroundStyle(.white.opacity(0.75))
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                label
                name.lineLimit(1)
                chip(g.estimate, prominent: false)
                nextCheckpoint(g.estimate)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) { label; name.lineLimit(2) }
                HStack(spacing: 6) { chip(g.estimate, prominent: false); nextCheckpoint(g.estimate) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibility(g, primary: false))
    }

    @ViewBuilder
    private func chip(_ e: RunPlanV2GoalEstimate?, prominent: Bool) -> some View {
        if let e, let c = RPV2Format.estimateChip(e) {
            Text(c.text)
                .madFont(size: prominent ? 12 : 11, weight: .black, design: .rounded)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(prominent ? c.tint : .white.opacity(0.6))
                .padding(.horizontal, prominent ? 8 : 7)
                .padding(.vertical, prominent ? 2 : 1)
                .background(Capsule().fill(prominent ? c.tint.opacity(0.14) : Color.white.opacity(0.07)))
        }
    }

    @ViewBuilder
    private func nextCheckpoint(_ e: RunPlanV2GoalEstimate?) -> some View {
        if let e, !e.isAchieved, let label = e.nextCheckpoint?.label, !label.isEmpty {
            Text(String(localized: "· next: \(label)"))
                .madFont(size: 12, weight: .bold, design: .rounded)
                .foregroundStyle(.white.opacity(0.4))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private func accessibility(_ g: RunPlanV2Goal, primary: Bool) -> String {
        var parts = [primary ? String(localized: "Primary goal") : String(localized: "Secondary goal"), RPV2Format.goalTitle(g)]
        if let e = g.estimate {
            if e.isAchieved {
                parts.append(String(localized: "reached"))
            } else if let d = e.projected_date {
                parts.append(String(localized: "estimated \(RPV2Format.projected(d))"))
            }
            if !e.isAchieved, let cp = e.nextCheckpoint?.label { parts.append(String(localized: "next checkpoint \(cp)")) }
        }
        return parts.joined(separator: ", ")
    }
}
