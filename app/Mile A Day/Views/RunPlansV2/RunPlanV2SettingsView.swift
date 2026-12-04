import SwiftUI

/// Plan settings: goals, schedule (fixed / flexible, busy days) + effort +
/// walk days, saved patterns and day notes (with delete), notes for the coach
/// (AI tiers), the AI Coach switch, end plan. The user's own edits apply
/// directly (`PATCH /run-plans/current`, recorded as source `user`).
/// Reached from plan home's toolbar and Settings › Workouts › Run plan.
struct RunPlanV2SettingsView: View {
    @ObservedObject private var store = RunPlanV2Store.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmEnd = false
    @State private var busy = false
    @State private var error: String?
    @State private var coachOn = true
    /// The pattern / day note being deleted.
    @State private var deletingId: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let plan = store.plan {
                    planSection(plan)
                    if plan.isFlexible || !plan.patterns.isEmpty { patternsSection(plan) }
                    if !plan.day_notes.isEmpty { dayNotesSection(plan) }
                    if store.ai.mode != .off, store.ai.global_enabled != false { coachSection }
                    endSection
                } else {
                    Text(String(localized: "You don't have a run plan yet."))
                        .madFont(size: 15, design: .rounded)
                        .foregroundStyle(.secondary)
                }
                if let error {
                    RPV2Notice(icon: "exclamationmark.triangle.fill", text: error, tint: RPV2Colors.orange)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(String(localized: "Plan settings"))
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(.dark)
        .onAppear { coachOn = !store.ai.optedOut }
        .confirmationDialog(String(localized: "End this plan?"), isPresented: $confirmEnd, titleVisibility: .visible) {
            Button(String(localized: "End plan"), role: .destructive) { Task { await endPlan() } }
        } message: {
            Text(String(localized: "Your streak and runs stay. The plan and its history are kept, and you can start a new one any time."))
        }
    }

    private func planSection(_ plan: RunPlanV2Plan) -> some View {
        SettingsSection("Your plan") {
            // Why the plan is sized as it is (served by v3 servers).
            if let level = plan.experience, !level.isEmpty {
                SettingsRow(icon: "chart.bar.fill", title: levelTitle(level),
                            subtitle: levelReason(plan), tint: RPV2Colors.green, accessory: .none)
                    .accessibilityElement(children: .combine)
                SettingsDivider()
            }
            NavigationLink { RunPlanEditView(part: .goals) } label: {
                SettingsRow(icon: "target", title: String(localized: "Goals"),
                            subtitle: RPV2Format.goalsLine(plan.goals), tint: RPV2Colors.orange)
            }
            .buttonStyle(.plain)
            SettingsDivider()
            NavigationLink { RunPlanEditView(part: .effort) } label: {
                SettingsRow(icon: "figure.run", title: String(localized: "Schedule and effort"),
                            subtitle: effortSummary(plan), tint: RPV2Colors.red)
            }
            .buttonStyle(.plain)
            if store.coachTier.isAI {
                SettingsDivider()
                NavigationLink { RunPlanEditView(part: .notes) } label: {
                    SettingsRow(icon: "lock.fill", title: String(localized: "Notes for the coach"),
                                subtitle: (plan.coach_notes ?? "").isEmpty ? String(localized: "Only the coach reads them")
                                                                           : String((plan.coach_notes ?? "").prefix(60)),
                                tint: RPV2Colors.gold)
                }
                .buttonStyle(.plain)
            }
            SettingsDivider()
            NavigationLink { RunPlanHistoryView() } label: {
                SettingsRow(icon: "clock.arrow.circlepath", title: String(localized: "Plan history"),
                            subtitle: String(localized: "Every suggestion and what you decided"), tint: .secondary)
            }
            .buttonStyle(.plain)
        }
    }

    /// "Level: Intermediate".
    private func levelTitle(_ level: String) -> String {
        let name: String
        switch level {
        case "new": name = String(localized: "New runner")
        case "novice": name = String(localized: "Novice")
        case "intermediate": name = String(localized: "Intermediate")
        case "experienced": name = String(localized: "Experienced")
        default: name = level.capitalized
        }
        return String(localized: "Level: \(name)")
    }

    /// The server's reason without its leading "intermediate: " label
    /// (the title already says it): "3.5 years running, 563 lifetime mi".
    private func levelReason(_ plan: RunPlanV2Plan) -> String? {
        guard var reason = plan.experience_reason?.trimmingCharacters(in: .whitespaces), !reason.isEmpty else { return nil }
        if let level = plan.experience, reason.lowercased().hasPrefix(level.lowercased() + ":") {
            reason = String(reason.dropFirst(level.count + 1)).trimmingCharacters(in: .whitespaces)
        }
        return reason.isEmpty ? nil : reason
    }

    private func effortSummary(_ plan: RunPlanV2Plan) -> String {
        let runs = plan.runs_per_week ?? 0
        let mode: String
        if plan.isFlexible {
            mode = String(localized: "flexible, picked each day")
        } else {
            switch plan.walkMode {
            case .builtIn: mode = String(localized: "walk days built in")
            case .fixed: mode = String(localized: "fixed walk days")
            case .flexible: mode = String(localized: "flexible walk days")
            }
        }
        var line = String(localized: "\(runs) runs a week · \(RPV2Format.difficultyLabel(plan.difficultyLevel)) · \(mode)")
        if !plan.isFlexible, !plan.busy_days.isEmpty {
            let names = plan.busy_days.sorted().filter { (0..<7).contains($0) }
                .map { RunPlanEffortStep.weekdayNames[$0] }
            line += " · " + String(localized: "busy \(names.joined(separator: ", "))")
        }
        return line
    }

    // MARK: Patterns and day notes (flexible plan contract §5)

    private func patternsSection(_ plan: RunPlanV2Plan) -> some View {
        SettingsSection(String(localized: "Your regular days"),
                        footer: String(localized: "The coach plans around these. It only saves one when you say yes.")) {
            if plan.patterns.isEmpty {
                Text(String(localized: "Tell the coach about a regular commitment, like busy Thursday nights, and it can save it here."))
                    .madFont(size: 13, design: .rounded)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 6)
            } else {
                let sorted = plan.patterns.sorted { ($0.weekday ?? 7) < ($1.weekday ?? 7) }
                ForEach(Array(sorted.enumerated()), id: \.element.id) { index, pattern in
                    if index > 0 { SettingsDivider() }
                    RunPlanScheduleRuleRow(title: RunPlanFlexCopy.weekdayName(pattern.weekday),
                                           kind: pattern.ruleKind, note: pattern.note,
                                           busy: deletingId == pattern.id) {
                        Task { await deletePattern(pattern.id) }
                    }
                }
            }
        }
    }

    private func dayNotesSection(_ plan: RunPlanV2Plan) -> some View {
        SettingsSection(String(localized: "Coming up")) {
            let sorted = plan.day_notes.sorted { ($0.local_date ?? "") < ($1.local_date ?? "") }
            ForEach(Array(sorted.enumerated()), id: \.element.id) { index, note in
                if index > 0 { SettingsDivider() }
                RunPlanScheduleRuleRow(title: note.local_date.map(RPV2Format.dayHeader) ?? String(localized: "A day"),
                                       kind: note.ruleKind, note: note.note,
                                       busy: deletingId == note.id) {
                    if let date = note.local_date { Task { await deleteDayNote(date, id: note.id) } }
                }
            }
        }
    }

    private func deletePattern(_ id: String) async {
        deletingId = id
        error = nil
        defer { deletingId = nil }
        do {
            try await store.deletePattern(id: id)
            MADHaptics.success()
        } catch let e as RunPlanV2Error {
            error = e.message
        } catch {
            self.error = RunPlanV2Error.offline.message
        }
    }

    private func deleteDayNote(_ date: String, id: String) async {
        deletingId = id
        error = nil
        defer { deletingId = nil }
        do {
            try await store.deleteDayNote(date: date)
            MADHaptics.success()
        } catch let e as RunPlanV2Error {
            error = e.message
        } catch {
            self.error = RunPlanV2Error.offline.message
        }
    }

    private var coachSection: some View {
        SettingsSection("AI Coach", footer: coachFooter) {
            SettingsToggleRow(icon: "sparkles", title: String(localized: "AI Coach"),
                              subtitle: coachOn ? String(localized: "Flamey designs and adjusts your plan")
                                                : String(localized: "Off. Your plan follows set rules"),
                              tint: RPV2Colors.orange, isOn: $coachOn)
                .disabled(busy)
                .onChange(of: coachOn) { _, on in
                    guard on == store.ai.optedOut else { return }
                    Task { await setCoach(on) }
                }
        }
    }

    private var coachFooter: String? {
        switch store.ai.mode {
        case .anthropic:
            return String(localized: "Your coach runs on Claude by Anthropic, who receive your plan, check-ins and a fitness summary.")
        case .apple:
            return AppleCoach.isAvailable ? String(localized: "Runs on Apple Intelligence. Nothing is stored by Apple.")
                                          : AppleCoach.unavailableReason
        case .off:
            return nil
        }
    }

    private var endSection: some View {
        SettingsSection {
            Button { confirmEnd = true } label: {
                SettingsRow(icon: "xmark.circle", title: String(localized: "End plan"), tint: .red,
                            titleColor: .red, accessory: .none)
            }
            .buttonStyle(.plain)
            .disabled(busy)
        }
    }

    private func setCoach(_ on: Bool) async {
        busy = true
        defer { busy = false }
        do {
            try await store.setCoachOptOut(!on)
        } catch let e as RunPlanV2Error {
            error = e.message
            coachOn = !store.ai.optedOut
        } catch {
            coachOn = !store.ai.optedOut
        }
    }

    private func endPlan() async {
        busy = true
        defer { busy = false }
        do {
            try await store.endPlan()
            dismiss()
        } catch let e as RunPlanV2Error {
            error = e.message
        } catch {
            self.error = RunPlanV2Error.offline.message
        }
    }
}

/// Edits one part of the live plan with the setup step views.
struct RunPlanEditView: View {
    enum Part { case goals, effort, notes }
    let part: Part

    @ObservedObject private var store = RunPlanV2Store.shared
    @ObservedObject private var analyzer = RunFitnessAnalyzer.shared
    @Environment(\.dismiss) private var dismiss
    @State private var model: RunPlanSetupModel?
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let model {
                    editor(model)
                    if part == .goals || part == .effort {
                        Text(String(localized: "Saving rebuilds your plan from tomorrow. Today stays as it is."))
                            .madFont(size: 12, design: .rounded)
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    if let error { RPV2Notice(icon: "exclamationmark.triangle.fill", text: error, tint: RPV2Colors.orange) }
                    RPV2Button(title: String(localized: "Save"), isBusy: saving) { Task { await save(model) } }
                        .disabled(!valid(model))
                        .opacity(valid(model) ? 1 : 0.45)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(.dark)
        .onAppear {
            if model == nil, let plan = store.plan { model = RunPlanSetupModel(plan: plan) }
        }
    }

    private var title: String {
        switch part {
        case .goals: return String(localized: "Goals")
        case .effort: return String(localized: "Schedule and effort")
        case .notes: return String(localized: "Notes for the coach")
        }
    }

    @ViewBuilder
    private func editor(_ model: RunPlanSetupModel) -> some View {
        switch part {
        case .goals: RunPlanGoalsStep(model: model, profile: analyzer.profile, showsHeader: false)
        case .effort: RunPlanEffortStep(model: model, profile: analyzer.profile, showsHeader: false)
        case .notes: RunPlanCoachNotesEditor(text: Binding(get: { model.coachNotes }, set: { model.coachNotes = $0 }))
        }
    }

    private func valid(_ m: RunPlanSetupModel) -> Bool {
        switch part {
        case .goals: return m.goalsValid
        case .effort: return m.effortValid
        default: return true
        }
    }

    private func save(_ m: RunPlanSetupModel) async {
        saving = true
        error = nil
        defer { saving = false }
        let full = m.patch()
        var p = RunPlanV2PlanPatch()
        switch part {
        case .goals:
            p.goals = full.goals
            p.target_date = full.target_date
        case .effort:
            p.runs_per_week = full.runs_per_week
            p.difficulty = full.difficulty
            p.walk_mode = full.walk_mode
            p.fixed_walk_days = full.fixed_walk_days
            p.schedule_mode = full.schedule_mode
            p.busy_days = full.busy_days
        case .notes:
            p.coach_notes = full.coach_notes ?? ""
        }
        do {
            try await store.update(p)
            MADHaptics.success()
            dismiss()
        } catch let e as RunPlanV2Error {
            error = e.message
        } catch {
            self.error = RunPlanV2Error.offline.message
        }
    }
}

/// Settings › Workouts › Run plan: plan home (its toolbar holds the plan
/// settings). Always the same view, so `hasPlan` flipping mid-setup never
/// tears down the setup cover it presents.
struct RunPlanSettingsEntry: View {
    var body: some View { RunPlanHomeView() }
}
