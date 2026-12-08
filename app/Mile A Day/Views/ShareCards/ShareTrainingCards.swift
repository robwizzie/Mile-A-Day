import SwiftUI

// Share cards for training moments: a HIIT session (with a louder line on the
// 1st, 5th, 10th, 25th and 50th), a plan week with every run done, a plan goal
// reached. Baked by `ImageRenderer` like every card here: fixed type, nothing
// asynchronous. Copy states what was done, never a health outcome (1.4.1).

/// A training moment with its own card. Its presence on `MADStoryContent`
/// adds the TRAINING family to the studio.
enum ShareTraining: Equatable {
    case hiit(TrainingStickerFacts.HIIT)
    /// Every planned run of the plan's current week is done.
    case planWeek(TrainingStickerFacts.Plan)
    /// The plan's goal was reached, in its Nth week.
    case planGoal(goal: String, week: Int)

    var template: ShareTemplate {
        switch self {
        case .hiit: return .trainingHIIT
        case .planWeek: return .trainingWeek
        case .planGoal: return .trainingGoal
        }
    }

    /// The moments worth a card after a plan run: the goal first, then a week
    /// with every run done (two or more, so one run is not a "perfect week").
    @MainActor
    static func planMoment(workoutId: String) -> ShareTraining? {
        guard let plan = RunPlanV2Store.shared.plan,
              let goal = plan.primaryGoal ?? plan.goals.first else { return nil }
        if goal.estimate?.achieved == true, goal.estimate?.achieved_by?.workout_id == workoutId {
            return .planGoal(goal: RPV2Format.goalTitle(goal), week: plan.weekNumber)
        }
        guard let facts = TrainingStickerFacts.load(workoutId: workoutId, start: nil, end: nil,
                                                    durationSeconds: nil).plan,
              facts.sessionTitle != nil, facts.weekRunsPlanned >= 2,
              facts.weekRunsDone >= facts.weekRunsPlanned else { return nil }
        return .planWeek(facts)
    }
}

enum ShareTrainingStyle {
    static let hiit = Color.orange
    static let plan = Color(red: 0.25, green: 0.6, blue: 0.95)
    static let gold = Color(red: 1.0, green: 0.78, blue: 0.25)

    /// Session counts that get their own line.
    static func hiitMilestoneLine(_ number: Int) -> String? {
        switch number {
        case 1: return String(localized: "First one done.")
        case 5: return String(localized: "Five sessions in.")
        case 10: return String(localized: "Ten sessions in.")
        case 25: return String(localized: "Twenty-five sessions in.")
        case 50: return String(localized: "Fifty sessions in.")
        default: return nil
        }
    }
}

struct TrainingShareCard: View {
    let training: ShareTraining
    var format: MADStoryFormat = .story

    var body: some View {
        switch training {
        case .hiit(let hiit):
            if format == .story { hiitStory(hiit) } else { hiitSticker(hiit) }
        case .planWeek(let plan):
            weekStory(plan)
        case .planGoal(let goal, let week):
            goalStory(goal: goal, week: week)
        }
    }

    private func frame<Content: View>(glow: Color, @ViewBuilder _ content: () -> Content) -> some View {
        ZStack {
            ShareGround(glow: glow, center: UnitPoint(x: 0.85, y: 0.08), strength: 0.42)
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(28)
        }
        .frame(width: 360, height: 640)
        .clipped()
    }

    private func header(_ kicker: String, icon: String, tint: Color) -> some View {
        HStack(alignment: .top) {
            ShareCopy.kickerText(kicker, color: tint)
            Spacer(minLength: 0)
            Image(systemName: icon)
                .font(.system(size: 30, weight: .bold))
                .foregroundColor(tint)
                .accessibilityHidden(true)
        }
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 22, weight: .black, design: .rounded))
            .foregroundColor(.white.opacity(0.6))
            .lineLimit(2)
            .minimumScaleFactor(0.6)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: HIIT

    private func hiitStory(_ hiit: TrainingStickerFacts.HIIT) -> some View {
        let milestone = ShareTrainingStyle.hiitMilestoneLine(hiit.number)
        let tint = ShareTrainingStyle.hiit
        return frame(glow: tint) {
            header(String(localized: "HIIT SESSION"), icon: "bolt.fill", tint: tint)
            Spacer(minLength: 0)
            Text(verbatim: "#\(hiit.number)")
                .font(.system(size: 150, weight: .black, design: .rounded))
                .monospacedDigit()
                .tracking(-4)
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
            line(milestone ?? String(localized: "Intervals done."))
                .padding(.top, -6)
            Spacer(minLength: 0)
            HIITIntervalBars(hiit: hiit, width: 304, height: 72, tint: tint)
            Text("The session, to scale")
                .font(.system(size: 11, weight: .heavy, design: .rounded))
                .tracking(0.4)
                .foregroundColor(.white.opacity(0.5))
                .padding(.top, 8)
                .padding(.bottom, 18)
            ShareStatRail(stats: [
                MADStoryStat(value: hiit.repsText, label: String(localized: "HARD RUNS")),
                MADStoryStat(value: "\(hiit.minutes)", label: String(localized: "MINUTES")),
                MADStoryStat(value: "\(hiit.thisWeek)", label: String(localized: "THIS WEEK")),
            ])
            ShareLockup()
        }
    }

    private func hiitSticker(_ hiit: TrainingStickerFacts.HIIT) -> some View {
        VStack(spacing: 2) {
            Text("HIIT SESSION")
                .font(.system(size: 13, weight: .black, design: .rounded))
                .tracking(2)
                .foregroundColor(.white.opacity(0.92))
            Text(verbatim: "#\(hiit.number)")
                .font(.system(size: 96, weight: .black, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white)
                .minimumScaleFactor(0.5)
            HIITIntervalBars(hiit: hiit, width: 236, height: 44, tint: .white)
                .padding(.vertical, 6)
            Text(verbatim: "\(hiit.repsText.uppercased()) · \(hiit.minutes) MIN")
                .font(.system(size: 16, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white.opacity(0.92))
            ShareLockup(format: .sticker, showsURL: false)
                .fixedSize()
                .padding(.top, 2)
        }
        .lineLimit(1)
        .shadow(color: .black.opacity(0.55), radius: 8, x: 0, y: 2)
        .padding(22)
        .frame(width: 320, height: 400)
    }

    // MARK: Run plan

    private func weekStory(_ plan: TrainingStickerFacts.Plan) -> some View {
        let tint = ShareTrainingStyle.plan
        let runs = min(max(plan.weekRunsPlanned, 1), 7)
        return frame(glow: tint) {
            header(String(localized: "RUN PLAN · WEEK \(plan.week)"), icon: "calendar", tint: tint)
            Spacer(minLength: 0)
            Text(verbatim: "\(plan.weekRunsDone)/\(plan.weekRunsPlanned)")
                .font(.system(size: 150, weight: .black, design: .rounded))
                .monospacedDigit()
                .tracking(-4)
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
            line((plan.perfectWeekStreak ?? 0) >= 2
                 ? String(localized: "\(plan.perfectWeekStreak ?? 0) perfect weeks in a row.")
                 : String(localized: "Every run this week. Done."))
                .padding(.top, -6)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                ForEach(0..<runs, id: \.self) { _ in
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint)
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .black))
                            .foregroundColor(.white)
                    }
                    .frame(height: 40)
                }
            }
            .frame(width: 304)
            .accessibilityHidden(true)
            .padding(.bottom, 20)
            ShareStatRail(stats: weekRail(plan))
            ShareLockup()
        }
    }

    private func weekRail(_ plan: TrainingStickerFacts.Plan) -> [MADStoryStat] {
        var out = [MADStoryStat(value: plan.totalWeeks.map { "\(plan.week)/\($0)" } ?? "\(plan.week)",
                                label: String(localized: "WEEK"))]
        if let streak = plan.perfectWeekStreak, streak >= 2 {
            out.append(MADStoryStat(value: "\(streak)", label: String(localized: "WEEKS IN A ROW")))
        }
        if let days = plan.daysToGoal {
            out.append(MADStoryStat(value: "\(days)", label: String(localized: "DAYS TO GO")))
        }
        return out
    }

    private func goalStory(goal: String, week: Int) -> some View {
        let tint = ShareTrainingStyle.gold
        return frame(glow: tint) {
            header(String(localized: "RUN PLAN"), icon: "flag.checkered", tint: tint)
            Spacer(minLength: 0)
            Text("Goal reached.")
                .font(.system(size: 24, weight: .black, design: .rounded))
                .foregroundColor(tint)
                .lineLimit(1)
            Text(goal)
                .font(.system(size: 64, weight: .black, design: .rounded))
                .monospacedDigit()
                .tracking(-1.5)
                .foregroundColor(.white)
                .lineLimit(3)
                .minimumScaleFactor(0.5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            line(String(localized: "Trusted the plan. It worked."))
                .padding(.top, 8)
            Spacer(minLength: 0)
            ShareStatRail(stats: [
                MADStoryStat(value: "\(week)", label: week == 1 ? String(localized: "WEEK") : String(localized: "WEEKS")),
            ])
            ShareLockup()
        }
    }
}

/// "Share it" under a plan run's grade, when that run made a moment
/// (`ShareTraining.planMoment`). Hosts its own studio sheet.
struct PlanMomentShareCard: View {
    let moment: ShareTraining
    @State private var share: MADStoryContent?

    private var title: String {
        switch moment {
        case .planGoal: return String(localized: "Goal reached")
        case .planWeek, .hiit: return String(localized: "Every run this week, done")
        }
    }

    private var detail: String {
        switch moment {
        case .planGoal(let goal, _): return goal
        case .planWeek(let plan): return String(localized: "Week \(plan.week) · \(plan.weekRunsDone) of \(plan.weekRunsPlanned) runs")
        case .hiit: return ""
        }
    }

    var body: some View {
        RPV2Card(stroke: ShareTrainingStyle.gold) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .madFont(size: 20, weight: .bold, maxScale: 1.15)
                    .foregroundColor(ShareTrainingStyle.gold)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .madFont(size: 16, weight: .heavy, design: .rounded)
                        .foregroundColor(.white)
                    Text(detail)
                        .madFont(size: 13, weight: .medium, design: .rounded)
                        .foregroundColor(.white.opacity(0.6))
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            RPV2SecondaryButton(title: String(localized: "Share it")) {
                TelemetryService.record(ShareTelemetry.opened)
                share = MADStoryContent(training: moment)
            }
            .padding(.top, 12)
        }
        .sheet(item: $share) { content in
            ShareStudioView(content: content, initialTemplate: moment.template)
        }
    }
}
