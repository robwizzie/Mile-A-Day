import SwiftUI

// HIIT's three screens: the card on the start wizard's mode step, the sheet
// that explains the session and arms it, and the live page that takes the
// tracker's middle while `HIITCoach` is running.

private enum HIITText {
    static func clock(_ seconds: Int) -> String {
        String(format: "%d:%02d", max(0, seconds) / 60, max(0, seconds) % 60)
    }

    static func speed(_ mph: Double) -> String { PlanRunLines.speedText(mph) }

    static func tint(_ phase: HIITPhase) -> Color {
        switch phase {
        case .work: return PlanRunPalette.gold
        case .recover, .done: return PlanRunPalette.green
        case .warmWalk, .warmJog, .cooldown: return PlanRunPalette.blue
        }
    }

    static func name(_ phase: HIITPhase) -> String {
        switch phase {
        case .warmWalk, .warmJog: return String(localized: "WARM UP")
        case .work: return String(localized: "RUN")
        case .recover: return String(localized: "WALK")
        case .cooldown: return String(localized: "COOL DOWN")
        case .done: return String(localized: "DONE")
        }
    }
}

// MARK: - Mode step card

/// The start wizard's HIIT card (running only). Opens the pre-start sheet;
/// `onStart` fires once a session is armed.
struct HIITModeOption: View {
    let isRunning: Bool
    let onStart: () -> Void

    @State private var showSheet = false
    @AppStorage("MAD_HIITStartedOnce") private var startedOnce = false

    var body: some View {
        if isRunning {
            WizardOptionCard(
                leading: { WizardOptionGlyph(icon: "bolt.heart.fill", width: 46) },
                title: "HIIT",
                subtitle: String(localized: "Guided run and walk intervals. Best on a treadmill."),
                badge: startedOnce ? nil : "NEW",
                accessory: { WizardOptionChevron() }
            ) {
                MADHaptics.tap()
                showSheet = true
            }
            .sheet(isPresented: $showSheet) {
                HIITPreStartSheet {
                    startedOnce = true
                    showSheet = false
                    onStart()
                }
                .presentationDragIndicator(.visible)
                .madTypeCap(.madCardCap)
            }
        }
    }
}

// MARK: - Pre-start sheet

/// What HIIT is, today's session with its speeds, the notice when it's
/// been a lot of hard days, and Start.
struct HIITPreStartSheet: View {
    let onStart: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var profile = HIITStore.load()
    @State private var plan: HIITPlan?
    @AppStorage(RunPlanCoachMode.key) private var coachMode = true

    private var inputs: HIITInputs {
        let fitness = RunFitnessAnalyzer.shared.profile
        return HIITInputs(
            maxHR: fitness?.max_hr,
            age: fitness?.age.map(Double.init),
            criticalSpeedMps: fitness?.critical_speed_mps,
            easyPaceSecondsPerMile: fitness?.easy_pace_s)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    intro
                    if let caution = Self.caution(profile) {
                        RPV2Notice(icon: "exclamationmark.circle.fill", text: caution,
                                   tint: RPV2Colors.orange, fill: RPV2Colors.orange.opacity(0.12))
                    }
                    if profile.unratedSession != nil { feelCard }
                    if let plan {
                        sessionCard(plan)
                        learningCard(plan)
                    }
                    settingsCard
                    Text("Hard effort. Skip it if you're ill or injured, and stop if you feel dizzy, faint or have chest pain. If you have a heart condition, check with a doctor before interval training.")
                        .madFont(size: 12, design: .rounded, maxScale: 1.4)
                        .foregroundStyle(.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
            }
            .safeAreaInset(edge: .bottom) {
                RPV2Button(title: String(localized: "Start HIIT"), icon: "bolt.fill") { start() }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.black)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(Text("HIIT"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { rebuild() }
    }

    private func rebuild() {
        plan = HIITPlanner.plan(profile: profile, inputs: inputs)
    }

    private func start() {
        guard let plan else { return }
        // Speeds changed here are the runner's own call: remembered.
        profile.runMph = plan.runMph
        profile.walkMph = plan.walkMph
        HIITStore.save(profile)
        HIITCoach.shared.arm(plan)
        onStart()
    }

    /// The clean caution: more hard days than help, or two back to back.
    /// Never blocks Start.
    static func caution(_ profile: HIITProfile, now: Date = Date()) -> String? {
        let week = profile.sessions(inLast: 7, now: now).count
        if week >= 3 {
            return String(localized: "That's \(week) HIIT sessions in the last 7 days. Two or three a week is plenty. Past that, extra hard days mostly add fatigue, and an easy run or walk does more for you today. You can still start.")
        }
        guard let last = profile.sessions.last?.date else { return nil }
        if Calendar.current.isDateInToday(last) {
            return String(localized: "You already did HIIT today. Hard sessions work best with a rest or easy day between. You can still start.")
        }
        if Calendar.current.isDateInYesterday(last) {
            return String(localized: "Your last HIIT was yesterday. Hard sessions work best with a rest or easy day between. You can still start.")
        }
        return nil
    }

    // MARK: Cards

    private var intro: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Short hard runs, walks between")
                .madFont(size: 22, weight: .black, design: .rounded, maxScale: 1.3)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Text("The coach tells you when to run, when to walk and what speed to set. It packs a lot of work into under half an hour and builds fitness quickly. For burning fat it does about as well as longer steady runs, in less time.")
                .madFont(size: 14, design: .rounded, maxScale: 1.4)
                .foregroundStyle(.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sessionCard(_ plan: HIITPlan) -> some View {
        RPV2Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Today's session")
                        .madFont(size: 15, weight: .black, design: .rounded, maxScale: 1.4)
                        .foregroundStyle(.white)
                    Spacer(minLength: 6)
                    Text("About \(plan.estimatedMinutes) min")
                        .madFont(size: 13, weight: .bold, design: .rounded, maxScale: 1.3)
                        .foregroundStyle(PlanRunPalette.gold)
                }
                step(PlanRunPalette.blue, String(localized: "Warm up"),
                     String(localized: "\((plan.warmWalkSeconds + plan.warmJogSeconds) / 60) min: walk, then an easy jog"))
                step(PlanRunPalette.gold, String(localized: "\(plan.reps) hard runs"),
                     plan.workLow.flatMap { low in plan.workHigh.map { high in
                         String(localized: "1 min each, aiming for \(low) to \(high) bpm")
                     } } ?? String(localized: "1 min each: hard, but a pace you could hold a little longer"))
                speedRow(String(localized: "Run speed"), value: plan.runMph, range: HIITPlanner.runRange) { self.plan?.runMph = $0 }
                step(PlanRunPalette.green, String(localized: "Walk between"),
                     plan.recoverBelow.map {
                         String(localized: "With a heart rate sensor: until you're under \($0) bpm (usually 1 to 3 min). Without: \(plan.recoverTimedSeconds) seconds.")
                     } ?? String(localized: "\(plan.recoverTimedSeconds) seconds each. With a heart rate sensor the walks end when your heart rate has come down."))
                speedRow(String(localized: "Walk speed"), value: plan.walkMph, range: HIITPlanner.walkRange) { self.plan?.walkMph = $0 }
                step(PlanRunPalette.blue, String(localized: "Cool down"),
                     String(localized: "\(plan.cooldownSeconds / 60) min walk"))
            }
        }
    }

    private func step(_ tint: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(tint).frame(width: 9, height: 9).padding(.top, 5).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .madFont(size: 14, weight: .bold, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white)
                Text(detail)
                    .madFont(size: 12, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func speedRow(_ title: String, value: Double, range: ClosedRange<Double>,
                          set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .madFont(size: 13, weight: .bold, design: .rounded, maxScale: 1.3)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            stepButton("minus", String(localized: "Slower")) {
                set(max(range.lowerBound, ((value - 0.1) * 10).rounded() / 10))
            }
            Text(verbatim: HIITText.speed(value))
                .madFont(size: 17, weight: .black, design: .rounded, maxScale: 1.2)
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: 84)
            stepButton("plus", String(localized: "Faster")) {
                set(min(range.upperBound, ((value + 0.1) * 10).rounded() / 10))
            }
        }
        .padding(.leading, 19)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(title))
    }

    private func stepButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button {
            MADHaptics.tap()
            action()
        } label: {
            Image(systemName: icon)
                .madFont(size: 14, weight: .black, maxScale: 1.15)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.white.opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    private func learningCard(_ plan: HIITPlan) -> some View {
        RPV2Card {
            VStack(alignment: .leading, spacing: 6) {
                Label(String(localized: "Tunes itself to you"), systemImage: "chart.line.uptrend.xyaxis")
                    .madFont(size: 14, weight: .black, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white)
                Text(learningText(plan))
                    .madFont(size: 13, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                if let predicted = HIITPlanner.predictedPeak(at: plan.runMph, profile: profile) {
                    Text("From your runs so far, \(HIITText.speed(plan.runMph)) takes you to about \(predicted) bpm.")
                        .madFont(size: 13, weight: .bold, design: .rounded, maxScale: 1.4)
                        .foregroundStyle(PlanRunPalette.gold)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func learningText(_ plan: HIITPlan) -> String {
        let count = profile.sessions.count
        guard count > 0 else {
            return String(localized: "First session: these speeds are a starting guess. Set the run speed to something hard but doable for a minute. After each session the app adjusts the speed and the number of runs from your heart rate and how quickly you recovered.")
        }
        switch profile.lastAdjustment {
        case .faster:
            return String(localized: "Session \(count + 1). Last time left room, so the runs are a little faster today.")
        case .slower:
            return String(localized: "Session \(count + 1). Last time was a lot, so the runs are a little easier today.")
        case .moreReps:
            return String(localized: "Session \(count + 1). You finished every run in the zone last time, so there's one more today.")
        case .first, .hold, .none:
            return String(localized: "Session \(count + 1). Same session as last time: it moves on once this one is comfortably done.")
        }
    }

    private var feelCard: some View {
        RPV2Card(stroke: PlanRunPalette.gold) {
            VStack(alignment: .leading, spacing: 10) {
                Text("How did your last HIIT feel?")
                    .madFont(size: 15, weight: .black, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white)
                Text("There was no heart rate to go on, so your answer sets today's session.")
                    .madFont(size: 12, design: .rounded, maxScale: 1.4)
                    .foregroundStyle(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    feelButton(String(localized: "Too easy"), -1)
                    feelButton(String(localized: "About right"), 0)
                    feelButton(String(localized: "Too hard"), 1)
                }
            }
        }
    }

    private func feelButton(_ title: String, _ feel: Int) -> some View {
        Button {
            MADHaptics.tap()
            HIITPlanner.rate(feel: feel, profile: &profile)
            HIITStore.save(profile)
            rebuild()
        } label: {
            Text(title)
                .madFont(size: 13, weight: .bold, design: .rounded, maxScale: 1.2)
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }

    private var settingsCard: some View {
        RPV2Card {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: $coachMode) {
                    HStack(spacing: 12) {
                        Image(systemName: "speaker.wave.2.fill").madFont(size: 16, maxScale: 1.15)
                            .foregroundStyle(RPV2Colors.orange).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Voice cues").madFont(size: 14, weight: .bold, design: .rounded)
                                .foregroundStyle(.white)
                            Text("Calls every run, walk and speed out loud")
                                .madFont(size: 11, design: .rounded).foregroundStyle(.white.opacity(0.5))
                        }
                    }
                }
                .tint(RPV2Colors.green)
                HeartRateSensorRow()
            }
        }
    }
}

// MARK: - Live page

/// The tracker's middle during a HIIT session: one fixed page, nothing to
/// scroll. Phase and rep, the clock, the speed to set, heart rate against
/// its target, and what's next.
struct HIITLivePage: View {
    /// The workout's distance (miles) and clock, from the tracker.
    let miles: Double
    let time: String
    let paused: Bool

    private let coach = HIITCoach.shared
    @AppStorage(RunPlanCoachMode.key) private var coachMode = true

    var body: some View {
        GeometryReader { box in
            if let live = coach.live {
                page(live, width: box.size.width, height: box.size.height)
            }
        }
        .padding(.horizontal, 16)
    }

    private func page(_ live: HIITLive, width w: CGFloat, height h: CGFloat) -> some View {
        let heartRow = live.bpm != nil
        let rows: CGFloat = heartRow ? 2 : 1
        let noteHeight: CGFloat = heartRow ? 0 : 38
        let lineHeight: CGFloat = coachMode ? 0 : 44
        // Header 44, caption 22, footer 24, gaps of 10.
        let chrome: CGFloat = 44 + 22 + 24 + noteHeight + lineHeight + 10 * (rows + 4)
        let free: CGFloat = h - chrome
        let fitted: CGFloat = (free * 0.62 / rows - 40) / 1.2
        let number: CGFloat = max(28, min(w * 0.16, min(58, fitted)))
        let rowHeight: CGFloat = number * 1.2 + 40
        let heroRoom: CGFloat = (free - rowHeight * rows) * 0.8
        let hero: CGFloat = max(34, min(w * 0.34, heroRoom))
        let tint = HIITText.tint(live.phase)

        return VStack(spacing: 10) {
            header(live, tint: tint)
            VStack(spacing: 0) {
                Text(verbatim: HIITText.clock(live.remaining ?? live.elapsedInPhase))
                    .font(.system(size: hero, weight: .black, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: w * 0.8)
                    .contentTransition(.numericText())
                Text(caption(live))
                    .madFont(size: 14, weight: .bold, design: .rounded, maxScale: 1.2)
                    .foregroundColor(.white.opacity(0.75))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(height: 22)
            }
            .accessibilityElement(children: .combine)
            PlanRunTargetRowView(row: speedRow(live), width: w, number: number)
            if heartRow {
                PlanRunTargetRowView(row: heartRateRow(live), width: w, number: number)
            } else {
                RPV2Notice(icon: "heart.slash", text: String(localized: "No heart rate, so the walks are timed."))
                    .frame(height: noteHeight)
            }
            if !coachMode { voiceOffRow }
            footer(live)
        }
        .frame(width: w, height: h, alignment: .top)
    }

    private func header(_ live: HIITLive, tint: Color) -> some View {
        HStack(spacing: 10) {
            Text(verbatim: paused ? String(localized: "PAUSED") : HIITText.name(live.phase))
                .madFont(size: 15, weight: .black, design: .rounded, maxScale: 1.2)
                .tracking(1)
                .foregroundColor(.black)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Capsule().fill(tint))
            Text(repText(live))
                .madFont(size: 15, weight: .bold, design: .rounded, maxScale: 1.2)
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            Button {
                MADHaptics.tap()
                coachMode.toggle()
            } label: {
                Image(systemName: coachMode ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .madFont(size: 15, weight: .bold, maxScale: 1.15)
                    .foregroundColor(coachMode ? .white : .black)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(coachMode ? Color.white.opacity(0.12) : Color.orange))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(coachMode ? String(localized: "Voice cues on") : String(localized: "Voice cues off")))
        }
        .frame(height: 44)
    }

    private func repText(_ live: HIITLive) -> String {
        switch live.phase {
        case .work:
            return String(localized: "Run \(live.rep) of \(live.reps)")
        case .warmWalk, .warmJog:
            return String(localized: "\(live.reps) runs to come")
        case .recover, .cooldown, .done:
            return String(localized: "\(live.completedReps) of \(live.reps) runs done")
        }
    }

    private func caption(_ live: HIITLive) -> String {
        switch live.phase {
        case .warmWalk: return String(localized: "Walk to warm up")
        case .warmJog: return String(localized: "Easy jog, then the first run")
        case .work: return String(localized: "Hard run")
        case .recover:
            if live.heartRateLed, let below = live.hrHigh {
                return String(localized: "Walking until heart rate is under \(below)")
            }
            return String(localized: "Next run starts in")
        case .cooldown:
            return live.stoppedEarly
                ? String(localized: "Hard work done early. Easy walk")
                : String(localized: "Easy walk to finish")
        case .done:
            if let peak = live.sessionPeakHR {
                return String(localized: "Session complete. Peak \(peak) bpm")
            }
            return String(localized: "Session complete")
        }
    }

    private func speedRow(_ live: HIITLive) -> PlanRunTargetRow {
        let unit = PlanRunLines.speedUnit
        let target = PlanRunLines.speedNumber(live.targetMph)
        guard let belt = live.beltMph else {
            return PlanRunTargetRow(
                id: "speed", title: String(localized: "SET THE BELT TO"), target: target, targetUnit: unit,
                you: "--", youUnit: "", call: String(localized: "Belt"), tone: .neutral)
        }
        let gap = belt - live.targetMph
        let call: String
        let tone: PlanRunTargetRow.Tone
        if abs(gap) <= 0.15 {
            call = String(localized: "On speed"); tone = .good
        } else if gap < 0 {
            call = String(localized: "Speed up"); tone = live.phase == .work ? .off : .close
        } else {
            call = String(localized: "Slow down"); tone = live.phase == .work ? .close : .off
        }
        return PlanRunTargetRow(
            id: "speed", title: String(localized: "BELT SPEED TARGET"), target: target, targetUnit: unit,
            you: PlanRunLines.speedNumber(belt), youUnit: unit, call: call, tone: tone)
    }

    private func heartRateRow(_ live: HIITLive) -> PlanRunTargetRow {
        let bpm = live.bpm ?? 0
        let you = live.bpm.map(String.init) ?? "--"
        switch live.phase {
        case .work:
            guard let low = live.hrLow, let high = live.hrHigh else { break }
            let call: String
            let tone: PlanRunTargetRow.Tone
            if bpm > high {
                call = String(localized: "Ease off"); tone = .off
            } else if bpm >= low {
                call = String(localized: "In zone"); tone = .good
            } else {
                call = String(localized: "Building"); tone = .close
            }
            return PlanRunTargetRow(
                id: "hr", title: String(localized: "HR TARGET · BPM"), target: "\(low)–\(high)", targetUnit: "",
                you: you, youUnit: "", call: call, tone: tone)
        case .recover:
            guard let below = live.hrHigh else { break }
            let ready = bpm < below
            return PlanRunTargetRow(
                id: "hr", title: String(localized: "WALK UNTIL UNDER"), target: "\(below)", targetUnit: "bpm",
                you: you, youUnit: "bpm",
                call: ready ? String(localized: "Ready") : String(localized: "Coming down"),
                tone: ready ? .good : .close)
        default:
            break
        }
        return PlanRunTargetRow(
            id: "hr", title: String(localized: "HEART RATE NOW"), target: you, targetUnit: "bpm",
            you: live.sessionPeakHR.map(String.init) ?? "--", youUnit: "bpm",
            call: String(localized: "Peak"), tone: .neutral)
    }

    /// Voice off: the cue the coach would have spoken, and the way back.
    private var voiceOffRow: some View {
        Button {
            MADHaptics.tap()
            coachMode = true
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                if let line = coach.line {
                    Text(line)
                        .madFont(size: 14, weight: .bold, design: .rounded, maxScale: 1.3)
                        .foregroundColor(.white.opacity(0.92))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Text("Voice off. Tap to turn on")
                    .madFont(size: 11, weight: .bold, design: .rounded, maxScale: 1.3)
                    .foregroundColor(.orange)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func footer(_ live: HIITLive) -> some View {
        HStack(spacing: 8) {
            if let next = live.nextPhase {
                Text(nextText(next, mph: live.nextMph))
                    .madFont(size: 14, weight: .bold, design: .rounded, maxScale: 1.2)
                    .foregroundColor(HIITText.tint(next))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            Spacer(minLength: 4)
            Text(verbatim: "\(miles.distanceFormatted) · \(time)")
                .madFont(size: 14, weight: .bold, design: .rounded, maxScale: 1.2)
                .monospacedDigit()
                .foregroundColor(.white.opacity(0.7))
                .lineLimit(1)
                .fixedSize()
        }
        .frame(height: 24)
    }

    private func nextText(_ phase: HIITPhase, mph: Double?) -> String {
        let speed = mph.map(HIITText.speed) ?? ""
        switch phase {
        case .work: return String(localized: "Next: run \(speed)")
        case .recover: return String(localized: "Next: walk \(speed)")
        case .warmJog: return String(localized: "Next: easy jog \(speed)")
        case .cooldown: return String(localized: "Next: cool down \(speed)")
        case .warmWalk, .done: return String(localized: "Next: done")
        }
    }
}
