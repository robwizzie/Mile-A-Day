import Foundation
import os
#if canImport(FoundationModels)
import FoundationModels
#endif

// Run Plans v2 — the AI Coach on Apple's models (build spec §1).
//
// Apple's cloud model (Private Cloud Compute, iOS 27) makes plan decisions
// (plan build, adjust, weekly review, chat); the on-device
// `SystemLanguageModel` writes short check-in replies, and stands in for the
// cloud model when the cloud one can't be used. The model DECIDES; code
// MEASURES AND CHECKS: every number comes from a server tool
// (`/coach/options`, `/coach/build-day`, `/coach/validate`, `/coach/estimate`)
// and every proposal goes to `POST /proposals`, which validates it. Each call
// is logged to `POST /coach/calls` for the overseer.
//
// API names verified against Apple's FoundationModels docs (Nov 25 2026):
// `PrivateCloudComputeLanguageModel` (iOS 27, `quotaUsage`,
// `Error.quotaLimitReached`), `LanguageModelSession(model:tools:instructions:)`,
// `respond(to:generating:)`, `Tool` (`Output: PromptRepresentable`),
// `@Generable` / `@Guide`. The PCC pieces sit behind `compiler(>=6.4)` so an
// older Xcode still type-checks (they compile to nothing there).

@MainActor
final class AppleCoach {
    static let shared = AppleCoach()

    /// The PCC model needs Apple's MANAGED entitlement
    /// `com.apple.developer.private-cloud-compute` (requested at
    /// developer.apple.com/private-cloud-compute). Without it `availability`
    /// still says `.available` and the first prompt is a FATAL ERROR, so it
    /// stays off until the entitlement is on the App ID and in
    /// `Mile A Day.entitlements`. Off = the on-device model does every job.
    /// On (Nov 29 2026) with the capability in `Mile A Day.entitlements`
    /// (`com.apple.developer.private-cloud-compute`). Before this, every call
    /// logged `apple-on-device`: the key had never been committed. Keep the
    /// two together. The cloud model also needs iOS 27 and an Xcode whose
    /// Swift is 6.4+ (`compiler(>=6.4)`); `coach_ai_calls.model` says
    /// "apple-pcc" when it ran.
    static let privateCloudComputeEntitled = true

    private var running = false
    private var lastPass: [String: Date] = [:]
    private let limitDayKey = "runPlanV2AppleLimitDay"
    private let limitToldKey = "runPlanV2AppleLimitToldDay"
    private let reviewFailedToldKey = "runPlanV2AppleReviewFailedToldDay"
    private let weeklyReviewWeekKey = "runPlanV2AppleWeeklyReviewWeek"

    // MARK: Availability

    /// True when this phone can run Apple's model right now (either one).
    static var isAvailable: Bool { cloudAvailable || onDeviceAvailable }

    static var onDeviceAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    static var cloudAvailable: Bool {
        guard privateCloudComputeEntitled else { return false }
        #if canImport(FoundationModels) && compiler(>=6.4)
        if #available(iOS 27.0, *) {
            return AppleCloudModel.shared.isAvailable
        }
        #endif
        return false
    }

    /// Why the AI Coach can't run here, for the formula-tier card.
    static var unavailableReason: String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return String(localized: "AI Coach is ready.")
            case .unavailable(.appleIntelligenceNotEnabled):
                return String(localized: "Turn on Apple Intelligence in Settings to use the AI Coach.")
            case .unavailable(.modelNotReady):
                return String(localized: "Apple Intelligence is still getting ready on this iPhone. Check back later.")
            default:
                return String(localized: "AI Coach needs an iPhone with Apple Intelligence.")
            }
        }
        #endif
        return String(localized: "AI Coach needs an iPhone with Apple Intelligence.")
    }

    /// Apple's daily allowance ran out today: plan-level jobs follow the
    /// formula until tomorrow.
    var dailyLimitHitToday: Bool {
        UserDefaults.standard.string(forKey: limitDayKey) == RunPlanV2Date.todayKey()
    }

    /// Offers Apple's iCloud+ upgrade when the allowance can grow.
    var canSuggestMoreAllowance: Bool {
        #if canImport(FoundationModels) && compiler(>=6.4)
        if #available(iOS 27.0, *), Self.privateCloudComputeEntitled {
            return AppleCloudModel.shared.limitIncreaseAvailable
        }
        #endif
        return false
    }

    func showMoreAllowance() {
        #if canImport(FoundationModels) && compiler(>=6.4)
        if #available(iOS 27.0, *), Self.privateCloudComputeEntitled {
            AppleCloudModel.shared.showLimitIncrease()
        }
        #endif
    }

    // MARK: Jobs

    /// After a run / first open / nightly: read the plan, propose changes.
    /// Monday's first open is the weekly review.
    func runAdjustPass(trigger: RunPlanV2AICallTrigger) async {
        let store = RunPlanV2Store.shared
        guard store.coachTier == .apple, store.hasPlan, !dailyLimitHitToday, !running else { return }
        let key = "\(trigger.rawValue)|\(RunPlanV2Date.todayKey())"
        if let last = lastPass[key], Date().timeIntervalSince(last) < (trigger == .afterRun ? 600 : 6 * 3600) { return }
        lastPass[key] = Date()
        running = true
        defer { running = false }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            // The weekly review is the first open of each new week, whatever
            // the day (it used to need the first open to fall on a Monday,
            // so a week that started on a Tuesday open had none).
            let week = RunPlanV2Store.weekStart(of: RunPlanV2Date.todayKey())
            let reviewDue = trigger == .firstOpen && UserDefaults.standard.string(forKey: weeklyReviewWeekKey) != week
            if reviewDue { UserDefaults.standard.set(week, forKey: weeklyReviewWeekKey) }
            await AppleCoachEngine().adjust(kind: reviewDue ? .weeklyReview : .adjust, trigger: trigger)
        }
        #endif
    }

    /// Check-in before the run: a tailored proposal for today (or nil to
    /// keep the formula's) and Flamey's one-line reply.
    func checkIn(_ checkin: RunPlanV2CheckinRequest, checkinId: String?,
                 formulaProposal: RunPlanV2Proposal?) async -> (proposal: RunPlanV2Proposal?, reply: String?) {
        guard Self.isAvailable else { return (nil, nil) }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return await AppleCoachEngine().checkIn(checkin, formulaProposal: formulaProposal)
        }
        #endif
        return (nil, nil)
    }

    /// Patterns and day notes Flamey suggested (flexible plans, contract
    /// §7). Nothing is saved: the chat shows each as a card and only the
    /// runner's Save writes it (`RunPlanCoach.save`).
    private(set) var pendingSuggestions: [RunPlanCoachSuggestion] = []

    func collect(_ suggestions: [RunPlanCoachSuggestion]) {
        for s in suggestions where !pendingSuggestions.contains(where: { $0.id == s.id }) {
            pendingSuggestions.append(s)
        }
    }

    /// Hands the waiting suggestions to the chat (once).
    func takeSuggestions() -> [RunPlanCoachSuggestion] {
        defer { pendingSuggestions = [] }
        return pendingSuggestions
    }

    /// Ask Flamey (plan home chat). Returns Flamey's reply and the proposals
    /// he made this turn (also in the store as pending); suggestions land in
    /// `pendingSuggestions`.
    func ask(_ message: String, history: [RunPlanChatMessage]) async -> (reply: String, proposals: [RunPlanV2Proposal])? {
        guard Self.isAvailable else { return nil }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return await AppleCoachEngine().chat(message, history: history)
        }
        #endif
        return nil
    }

    /// Plan build at setup: the formula draft, reviewed and adjusted for the
    /// first two weeks, one week per step (fits the 32K context). Nil = use
    /// the formula draft as it is.
    func buildInitialDays(request: RunPlanV2CreateRequest, preview: RunPlanV2PlanWithDays,
                          profile: RunPlanV2FitnessProfile?) async -> [RunPlanV2InitialDay]? {
        guard Self.isAvailable, !dailyLimitHitToday else {
            noteBuildFallback()
            return nil
        }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return await AppleCoachEngine().buildPlan(request: request, preview: preview, profile: profile)
        }
        #endif
        return nil
    }

    /// Flamey's post-run summary in his own words (replaces a template one).
    func writePostRunSummary(day: RunPlanV2Day, grade: RunPlanV2Grade) async -> String? {
        guard Self.isAvailable, !dailyLimitHitToday else { return nil }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return await AppleCoachEngine().postRunSummary(day: day, grade: grade)
        }
        #endif
        return nil
    }

    /// Flamey's one-line "why" for the effort guess, phrased from the
    /// computed features (the numbers stay the code's). Nil = use the
    /// server's template reason.
    func phraseEffortReason(_ effort: RunPlanV2Effort, day: RunPlanV2Day?) async -> String? {
        guard Self.isAvailable, !dailyLimitHitToday, effort.features != nil else { return nil }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return await AppleCoachEngine().effortReason(effort, day: day)
        }
        #endif
        return nil
    }

    // MARK: Notices

    /// The AI didn't shape the new plan (no model, an error, or the server
    /// refused its days): the runner learns their plan is the formula's.
    func noteBuildFallback() {
        RunPlanV2Store.shared.noteCoachFallback(String(localized:
            "AI Coach couldn't shape your plan; this is the formula plan."))
    }

    /// A plan review (after a run, first open, weekly) failed for a reason
    /// other than the allowance: said once a day, never silently.
    func noteReviewFailedToday() {
        let today = RunPlanV2Date.todayKey()
        guard UserDefaults.standard.string(forKey: reviewFailedToldKey) != today else { return }
        UserDefaults.standard.set(today, forKey: reviewFailedToldKey)
        RunPlanV2Store.shared.noteCoachFallback(String(localized:
            "Flamey couldn't review your plan just now, so it follows its rules until the next check."))
    }

    // MARK: Quota

    func noteDailyLimitHit() {
        let today = RunPlanV2Date.todayKey()
        UserDefaults.standard.set(today, forKey: limitDayKey)
        guard UserDefaults.standard.string(forKey: limitToldKey) != today else { return }
        UserDefaults.standard.set(today, forKey: limitToldKey)
        RunPlanV2Store.shared.noteCoachFallback(String(localized:
            "You've used today's Apple Intelligence allowance, so your plan follows the formula until tomorrow."))
    }
}

/// A pattern or a one-off day note the coach suggested (flexible plans).
/// Never saved by the coach: the runner taps Save in the chat.
enum RunPlanCoachSuggestion: Hashable, Identifiable {
    case pattern(RunPlanV2PatternSuggestion)
    case dayNote(RunPlanV2DayNoteSuggestion)

    var id: String {
        switch self {
        case .pattern(let p): return "pattern|\(p.weekday)|\(p.kind)"
        case .dayNote(let n): return "note|\(n.local_date)|\(n.kind)"
        }
    }
}

/// Flexible plans: the phone's half of planning the day with the coach
/// (contract §4, §5, §7). Dates and weekdays are worked out here, never by
/// the model; the options are the server's.
enum RunPlanFlex {
    static let kinds = ["rest", "busy", "no_hard"]
    /// Index = the contract's weekday (0 = Monday … 6 = Sunday).
    static let weekdays = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]

    /// 0 = Monday … 6 = Sunday for a "YYYY-MM-DD" key.
    static func weekdayIndex(of key: String) -> Int? {
        guard let d = RunPlanV2Date.date(from: key) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        return (cal.component(.weekday, from: d) + 5) % 7
    }

    /// "today" / "tomorrow" / a weekday name → its next date (today
    /// counts); `nextWeek` = the one after that.
    static func dateKey(for day: String, nextWeek: Bool = false,
                        today: String = RunPlanV2Date.todayKey()) -> String? {
        let d = day.lowercased()
        var offset: Int
        if d == "today" {
            offset = 0
        } else if d == "tomorrow" {
            offset = 1
        } else if let target = weekdays.firstIndex(of: d), let now = weekdayIndex(of: today) {
            offset = (target - now + 7) % 7
        } else {
            return nil
        }
        if nextWeek { offset += 7 }
        return RunPlanV2Date.addingDays(offset, to: today)
    }

    static func cleanNote(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : String(t.prefix(120))
    }

    /// "Today is Wednesday 2026-12-02." (the model maps "Friday" to a day
    /// name; the code maps the name to a date).
    static func todayLine(_ today: String = RunPlanV2Date.todayKey()) -> String {
        let name = weekdayIndex(of: today).map { weekdays[$0].capitalized } ?? ""
        return "Today is \(name) \(today)."
    }

    static func optionIds(_ r: RunPlanV2FlexOptions) -> Set<String> {
        Set(r.options.map(\.id))
    }

    /// `/flex/options` as compact lines for the model, ids first.
    static func describe(_ r: RunPlanV2FlexOptions, wide: Bool) -> String {
        var out: [String] = []
        if let t = r.rest_bank?.text, !t.isEmpty { out.append("Rest bank: \(t)") }
        for o in r.options.prefix(wide ? 8 : 5) {
            var s = "id=\(o.id) \"\((o.label ?? "option").prefix(60))\""
            if o.isRecommended { s += " [recommended]" }
            if let day = o.day { s += " | " + AppleCoachPrompt.line(day) }
            if let why = o.reason, !why.isEmpty { s += " | why: \(why.prefix(wide ? 300 : 140))" }
            let moved: [String] = o.changes.compactMap { (c: RunPlanV2FlexChange) -> String? in
                guard let d = c.local_date else { return nil }
                return d + ((c.after?.title).map { " becomes \($0)" } ?? "")
            }
            if !moved.isEmpty { s += " | moves: " + moved.prefix(3).joined(separator: ", ") }
            let dropped: [String] = o.dropped.compactMap { (d: RunPlanV2FlexDropped) -> String? in d.title }
            if !dropped.isEmpty { s += " | drops: " + dropped.prefix(3).joined(separator: ", ") }
            if !o.warnings.isEmpty { s += " | warning: " + o.warnings.prefix(2).joined(separator: "; ") }
            out.append(s)
        }
        return out.joined(separator: "\n")
    }
}

/// One line of the plan home chat.
struct RunPlanChatMessage: Identifiable, Equatable, Sendable {
    enum Role: String, Sendable { case user, flamey }
    let id = UUID()
    let role: Role
    let text: String
}

// MARK: - Call log

/// Collects what one model call did, then uploads it (`POST /coach/calls`).
final class AppleCoachCallRecorder: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var tools: [RunPlanV2ToolCallLog] = []
    private var toolText: [String] = []
    let id = UUID().uuidString.lowercased()
    let started = Date()

    func tool(_ name: String, ok: Bool, summary: String) {
        lock.lock(); defer { lock.unlock() }
        tools.append(RunPlanV2ToolCallLog(name: name, ok: ok))
        toolText.append("[\(name)] \(summary.prefix(600))")
    }

    var toolCalls: [RunPlanV2ToolCallLog] { lock.lock(); defer { lock.unlock() }; return tools }
    var toolTranscript: String { lock.lock(); defer { lock.unlock() }; return toolText.joined(separator: "\n") }

    func upload(kind: RunPlanV2AICallKind, trigger: RunPlanV2AICallTrigger, model: String, input: String,
                output: String, error: String?, dailyLimitHit: Bool, proposalIds: [String],
                tokensIn: Int? = nil, tokensOut: Int? = nil) async {
        let trimmedOutput = toolTranscript.isEmpty ? output : output + "\n--- tools ---\n" + toolTranscript
        let call = RunPlanV2AICallLog(
            client_call_id: id, provider: "apple", kind: kind.rawValue, trigger: trigger.rawValue,
            model: model, started_at: RunPlanV2Date.timestamp(started),
            latency_ms: Int(Date().timeIntervalSince(started) * 1000),
            input: String(input.prefix(60_000)), output: String(trimmedOutput.prefix(60_000)),
            tool_calls: toolCalls, tokens_in: tokensIn, tokens_out: tokensOut, error: error,
            daily_limit_hit: dailyLimitHit, proposal_ids: proposalIds)
        _ = try? await RunPlanV2Service.uploadCalls([call])
    }
}

// MARK: - Prompt text (shared, no FoundationModels types)

enum AppleCoachPrompt {
    static let instructions = """
    You are Flamey, the friendly flame who coaches runners in the Mile A Day app. You design and adjust one \
    runner's training plan. Mile A Day users keep a daily streak: every day needs 1 mile or 10,000 steps, \
    so a "walk day" is a day without a run, not a day off.

    How you work:
    - You decide; the app's tools compute. Never state a pace, distance, heart rate or time you did not read \
    in the context or get back from a tool. Use get_options, build_day and validate_changes for numbers.
    - Every change is a proposal the runner approves. Only propose when it clearly helps; otherwise propose \
    nothing.
    - Changes to today stay small (about 10% distance or pace). Bigger changes go on later days.
    - Hard rules (never break): no run more than 10% longer than the longest run of the past 30 days \
    (spike limit by date in the context); never two hard days in a row.
    - Conventions you may break only with a one-sentence deviation_reason: weekly miles up at most 10% or \
    2 mi, a cutback week every 4th week, about 80% of running easy.
    - Missed easy run: drop it. Missed key session: move it only with an easy day on each side, else drop it.
    - The app sizes the week from the runner's level, recent weekly miles and effort level (context: \
    "Runner level", "Hard sessions/week come from"). You may propose a different number of hard sessions \
    or a different volume when the evidence in the context supports it; give the deviation_reason and \
    name the numbers you used.
    - The primary goal shapes the plan (volume, long run, phases). The secondary goal gets at most one \
    session a week, inside the hard-session count (for_goal "secondary"). Goal estimates are the app's; \
    quote them, never compute your own.
    - Effort ratings: the runner rates each run 1-10 after the guess. Rated much harder than guessed = \
    fatigue (consider a lighter next hard day); repeatedly easier = progression. Ratings never change a grade.
    - Never give medical, injury, illness, medication or diet advice. Pain and illness are the runner's call.
    - Write like a coach texting a friend: short, plain, warm, one sentence of reason. No emoji, no hashtags.

    """ + rulesDigest

    /// The training science every decision rests on, sent with every call
    /// (about 400 tokens). The server's validator enforces the hard limits;
    /// this is why the plan looks the way it does.
    static let rulesDigest = """
    Training rules (cite them in your reason when you use one):
    R1 Intensity: about 80% of running time easy (Seiler 2010; Esteve-Lanao 2007).
    R2 Quality days by level: new 0 (strides only), novice 1, intermediate 2, experienced 2-3; never two \
    hard days in a row; under about 20 mi/week at most 2 quality days plus the long run.
    R3 Intervals (VO2max) are the main 5K stimulus: reps of 2-5 min at interval pace, total at most about \
    8% of weekly miles, recovery about as long as the rep (Daniels). Threshold work at most about 10%.
    R4 Strides: 4-8 x 20-30 s near mile pace, relaxed, full recovery; on a treadmill 30 s so the belt \
    reaches speed. Too easy for 2 sessions (effort rated 2+ under target, or faster than target) = faster.
    R5 Long run about 25-33% of the week and never more than 10% over the longest run of the past 30 days \
    (Frandsen 2025). It is the key half-marathon session.
    R6 Volume: start from what the runner has been doing (chronic load), not below it; grow about 10%/week \
    (up to about 15% at the top effort level), cut back about 25% every 4th week (Gabbett 2016; Nielsen 2014).
    R7 Easy days are run by heart rate: stay inside zone 2 (floor and ceiling); the pace slows to hold it. \
    A recovery day after a hard day has no floor. Easy runs at least 1.5 mi or 20 min.
    R8 Durability: long-run decoupling (speed per heartbeat, first vs second half) over 10% = hold the long \
    run; zone-2 speed rising across runs = aerobic fitness rising (Friel; Maunder 2021).
    R9 Effort: target RPE easy 3, long 4, recovery 2, tempo 7, intervals 8. Rated 2+ over target twice = \
    lighter next hard day; 2+ under target = progress (Foster 2001).
    R10 Readiness: resting HR 7+ bpm over baseline on 2 of 3 days, or HRV well under baseline = swap the \
    next hard day for easy (Plews 2013).
    """

    /// The on-device model's version (about 150 tokens): its whole window
    /// is 4,096, shared with the tools and the reply.
    static let rulesDigestCompact = """
    Training rules: R1 about 80% easy. R2 quality days: novice 1, intermediate 2, experienced 2-3, never \
    back to back. R3 intervals 2-5 min reps, at most 8% of the week. R5 long run 25-33% of the week, \
    at most 10% over the 30-day longest. R6 start from recent volume, about 10%/week, cutback every 4th. \
    R7 easy = zone 2 by heart rate. R8 long-run decoupling over 10% = hold. R9 target RPE easy 3, long 4, \
    tempo 7, intervals 8. R10 resting HR up 7+ on 2 of 3 days = easy instead of hard.
    """

    /// Added on flexible plans (about 140 tokens).
    static let flexInstructions = """
    Flexible plan: the runner picks each day's run with you.
    - Before suggesting today's or tomorrow's run, call day_options. Choose only an id it returned (never invent \
    a run, distance or option) and put it to the runner with propose_option.
    - Look at the rest of the week: each option's reason says what it does to the week's key sessions.
    - Something that repeats ("every Thursday") = call suggest_pattern. A one-off ("dinner Friday") = call \
    suggest_day_note. Both only ask: nothing is saved until the runner taps Save, so ask if they want it saved.

    """

    /// What the on-device model gets instead of `instructions`.
    static var onDeviceInstructions: String {
        instructions.replacingOccurrences(of: rulesDigest, with: rulesDigestCompact)
    }

    /// `text` cut from the end, line by line, until it fits `budget` tokens.
    static func trimmed(_ text: String, budget: Int) -> String {
        guard tokens(text) > budget else { return text }
        var lines = text.components(separatedBy: "\n")
        while lines.count > 1, tokens(lines.joined(separator: "\n")) > budget { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    static let kinds = ["easy", "long", "tempo", "intervals", "race", "calibration", "walk"]

    /// One compact line per day: date, weekday, kind, miles, title, flags, status.
    /// Every number in `text` (1.26, 7:10, 80) appears in `facts`. The guard
    /// on coach prose: the on-device model makes numbers up.
    static func numbersAreGrounded(_ text: String, in facts: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: "\\d+(?:[.:]\\d+)?") else { return true }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard let r = Range(match.range, in: text) else { continue }
            if !facts.contains(String(text[r])) { return false }
        }
        return true
    }

    static func line(_ d: RunPlanV2Day) -> String {
        var parts = [d.local_date ?? "?", d.date.map { $0.formatted(.dateTime.weekday(.abbreviated)) } ?? "",
                     d.dayKind.rawValue]
        if !d.isWalk { parts.append(String(format: "%.2f mi", d.miles)) }
        if let t = d.title, !t.isEmpty { parts.append("\"\(t)\"") }
        var flags: [String] = []
        if d.isHard { flags.append("hard") }
        if d.isKey { flags.append("key") }
        if d.isFlex { flags.append("flex") }
        if !flags.isEmpty { parts.append("[\(flags.joined(separator: ","))]") }
        if let s = d.status { parts.append("status=\(s)") }
        if let c = d.completed, let mi = c.distance_mi {
            var done = String(format: "ran %.2f mi", mi)
            if let p = c.avg_pace_s { done += " at \(pace(p))/mi" }
            parts.append(done)
        }
        if let g = d.grade?.score { parts.append("grade \(g)") }
        if let w = d.workSegments.first {
            var seg = "work:"
            if let r = w.reps { seg += " \(r)x" }
            if let mi = w.distance_mi { seg += String(format: " %.2f mi", mi) }
            if let s = w.duration_s { seg += " \(s)s" }
            if let p = w.target_pace_s { seg += " at \(pace(p))/mi" }
            if let lo = w.hr_low, let hi = w.hr_high { seg += " HR \(lo)-\(hi)" }
            parts.append(seg)
        }
        return parts.joined(separator: " ")
    }

    static func pace(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }

    /// The compact context the model reads. `wide` = the cloud model's 32K;
    /// otherwise the on-device model's few thousand tokens.
    static func context(_ c: RunPlanV2CoachContext, wide: Bool) -> String {
        var out: [String] = []
        out.append("Today: \(c.today ?? RunPlanV2Date.todayKey())")
        if let p = c.plan {
            let served = c.goals.isEmpty ? p.goals : c.goals
            let goals = RPV2Format.orderedGoals(served).map { goalLine($0, wide: wide) }
            out.append("Goals:\n" + goals.joined(separator: "\n"))
            var line = "Plan: week \(p.weekNumber), phase \(p.phase ?? "?"), \(p.runs_per_week ?? 0) runs/week, "
            line += "difficulty \(p.difficulty ?? 2)/4 (volume only), walk days \(p.walk_mode ?? "built_in"), "
            line += "week target \(String(format: "%.1f", p.weekly_target_mi ?? 0)) mi, "
            line += "hard sessions/week \(p.hard_sessions_per_week ?? 0)"
            if let td = p.target_date { line += ", race date \(td)" }
            out.append(line)
            if let notes = p.coach_notes, !notes.isEmpty {
                out.append("Runner's notes for the coach: \(notes.prefix(wide ? 2000 : 400))")
            }
        }
        if let f = c.fitness_profile {
            var s = "Fitness:"
            if let v = f.vdot { s += " VDOT \(v)" }
            if let e = f.easy_pace_s { s += ", easy pace \(pace(e))/mi" }
            if let z = f.zone2_pace_s, let h = f.zone2_hr { s += ", zone 2 \(pace(z))/mi at \(h) bpm" }
            if let w = f.weekly_miles_4w { s += ", \(w) mi/week lately" }
            if let l = f.longest_run_30d_mi { s += ", longest run 30d \(l) mi" }
            if let t = f.treadmill_fraction { s += ", treadmill share \(Int(t * 100))%" }
            if f.hasHeartRate == false { s += ", no heart rate (describe effort, not zones)" }
            out.append(s)
        }
        out.append(contentsOf: levelLines(c, wide: wide))
        if let pc = c.paces {
            var s = "Paces (s/mi):"
            if let e = pc.easy_s, e.count == 2 { s += " easy \(pace(e[0]))-\(pace(e[1]))" }
            if let t = pc.threshold_s { s += ", threshold \(pace(t))" }
            if let i = pc.interval_s { s += ", interval \(pace(i))" }
            out.append(s)
        }
        if let ceiling = c.hr?.easy_ceiling { out.append("Easy HR ceiling: \(ceiling) bpm") }
        if let l = c.limits {
            var s = "Limits:"
            if let w = l.week_cap_mi { s += " week cap \(w) mi" }
            if let spikes = l.spike_limit_mi_by_date {
                let next = spikes.sorted { $0.key < $1.key }.prefix(wide ? 14 : 7)
                s += ", spike limit " + next.map { "\($0.key)≤\(String(format: "%.1f", $0.value))" }.joined(separator: " ")
            }
            out.append(s)
        }
        if let sig = c.signals {
            var s: [String] = []
            if let d = sig.days_since_last_run { s.append("days since last run \(d)") }
            if !sig.missed_key_sessions.isEmpty { s.append("missed key sessions \(sig.missed_key_sessions.joined(separator: ","))") }
            if sig.fatigue_flag == true { s.append("FATIGUE FLAG") }
            if let r = sig.resting_hr_delta { s.append("resting HR delta \(r)") }
            if sig.hrv_below_baseline == true { s.append("HRV below baseline") }
            if let a = sig.acwr { s.append("ACWR \(a)") }
            if let h = sig.hard_efforts_last_6d { s.append("hard efforts last 6d \(h)") }
            if let e = sig.low_energy_streak, e > 0 { s.append("low-energy check-ins in a row \(e)") }
            if sig.walk_day_earned == true { s.append("walk day earned") }
            if sig.overdoing_it == true { s.append("overdoing it") }
            if !s.isEmpty { out.append("Signals: " + s.joined(separator: "; ")) }
        }
        let past = wide ? c.past : Array(c.past.suffix(5))
        if !past.isEmpty { out.append("Recent days:\n" + past.map(line).joined(separator: "\n")) }
        let ahead = wide ? c.ahead : Array(c.ahead.prefix(8))
        if !ahead.isEmpty { out.append("Coming days:\n" + ahead.map(line).joined(separator: "\n")) }
        if !c.checkins.isEmpty {
            let cs = c.checkins.suffix(wide ? 7 : 2).map { ci in
                "\(ci.local_date ?? "?"): energy \(ci.energy.map(String.init) ?? "-")/10, soreness \(ci.soreness.map(String.init) ?? "-")/10"
                    + (ci.text.map { " \"\($0.prefix(200))\"" } ?? "")
            }
            out.append("Check-ins:\n" + cs.joined(separator: "\n"))
        }
        let pending = c.pending_proposals + c.formula_proposals
        if !pending.isEmpty {
            out.append("Already proposed (waiting for the runner; don't repeat):\n"
                       + pending.prefix(5).map { "\($0.title ?? $0.kind ?? "change"): \($0.reason ?? "")" }.joined(separator: "\n"))
        }
        if let e = c.effort, let text = effortLines(e, wide: wide) { out.append(text) }
        let declined = c.recent_decisions.filter { $0.status == "declined" }
        if !declined.isEmpty {
            out.append("Recently declined by the runner: " + declined.prefix(5).compactMap(\.kind).joined(separator: ", "))
        }
        let runs = runLines(c, wide: wide)
        if !runs.isEmpty { out.append("Recent runs, heart rate vs speed:\n" + runs.joined(separator: "\n")) }
        if wide, let rules = c.rules, !rules.isEmpty { out.append("Training rules:\n\(rules.prefix(6000))") }
        return out.joined(separator: "\n")
    }

    /// Who the plan is sized for and why, the zones, best efforts and
    /// resting/max HR (v3 context; falls back to the profile and HR guide).
    static func levelLines(_ c: RunPlanV2CoachContext, wide: Bool) -> [String] {
        var out: [String] = []
        let f = c.fitness_profile
        if let level = c.experience ?? c.plan?.experience ?? f?.experience {
            var s = "Runner level: \(level)"
            if let r = c.experience_reason ?? c.plan?.experience_reason, !r.isEmpty { s += " (\(r.prefix(wide ? 300 : 120)))" }
            out.append(s)
        }
        if let h = c.hard_cap_reason, !h.isEmpty { out.append("Hard sessions/week come from: \(h.prefix(wide ? 300 : 120))") }
        let zones = !c.zones.isEmpty ? c.zones : (!(c.hr?.zones ?? []).isEmpty ? (c.hr?.zones ?? []) : (f?.zones ?? []))
        let zoneText = zones.compactMap { z -> String? in
            guard let n = z.zone, let lo = z.low, let hi = z.high else { return nil }
            return "Z\(n) \(lo)-\(hi)"
        }
        var hr: [String] = []
        if !zoneText.isEmpty { hr.append("HR zones " + zoneText.joined(separator: ", ")) }
        if let r = c.resting_hr ?? f?.resting_hr { hr.append("resting \(r)") }
        if let m = c.max_hr ?? f?.max_hr { hr.append("max \(m)") }
        if !hr.isEmpty { out.append(hr.joined(separator: "; ")) }
        var efforts: [String] = c.best_efforts.compactMap { e -> String? in
            guard let d = e.distance, let t = e.seconds else { return nil }
            var s = "\(d) \(clock(t))"
            var tags: [String] = []
            if let day = e.date { tags.append(day) }
            if e.indoor == true { tags.append("indoor") }
            if e.all_out == true { tags.append("all-out test") }
            if !tags.isEmpty { s += " (\(tags.joined(separator: ", ")))" }
            return s
        }
        if efforts.isEmpty, let f {
            efforts = f.best_efforts.compactMap { e -> String? in
                guard let d = e.distance, let t = e.seconds else { return nil }
                return "\(d) \(clock(t))" + (e.date.map { " (\($0))" } ?? "")
            }
        }
        if !efforts.isEmpty { out.append("Best efforts: " + efforts.prefix(wide ? 6 : 3).joined(separator: "; ")) }
        return out
    }

    /// One line per recent run from its per-run summary (v3 `derived`).
    static func runLines(_ c: RunPlanV2CoachContext, wide: Bool) -> [String] {
        c.recent_runs.prefix(wide ? 10 : 3).compactMap { r -> String? in
            var parts: [String] = []
            if let d = r.decoupling { parts.append(String(format: "decoupling %.1f%%", d)) }
            if let v = r.z2SpeedMps { parts.append(String(format: "zone-2 speed %.1f mph", v * 2.23694)) }
            if let h = r.hrSettled { parts.append("HR settled \(Int(h.rounded()))") }
            if let sd = r.strideDelta { parts.append(String(format: "strides %+.0f%% vs target", sd * 100)) }
            if let e = r.effortRating {
                var t = "RPE \(Int(e.rounded()))"
                if let g = r.effortTarget { t += " vs target \(Int(g.rounded()))" }
                parts.append(t)
            }
            guard !parts.isEmpty else { return nil }
            return "\(r.day ?? "?") \(r.kind ?? "run"): " + parts.joined(separator: ", ")
        }
    }

    /// Token estimate for a prompt (about 3.5 characters a token for this
    /// mix of words and numbers; deliberately pessimistic). The exact
    /// `tokenCount(for:)` API isn't relied on: its availability and shape
    /// differ across the SDKs this file builds with.
    static func tokens(_ text: String) -> Int { Int((Double(text.count) / 3.5).rounded(.up)) }

    /// Adds `optional` sections in order while the whole stays inside
    /// `budget` tokens; `required` always goes in (after them).
    static func fit(required: [String], optional: [String], budget: Int) -> String {
        var used = required.reduce(0) { $0 + tokens($1) + 1 }
        var kept: [String] = []
        for section in optional where !section.isEmpty {
            let t = tokens(section) + 1
            guard used + t <= budget else { continue }
            kept.append(section)
            used += t
        }
        return (kept + required).joined(separator: "\n\n")
    }

    /// Why a model call failed, as a short class for the call log and the
    /// notice: context_overflow | guardrail | assets_unavailable |
    /// unsupported_language | rate_limited | decoding | cancelled | other.
    /// Read from the error's description, so no SDK-specific case names.
    static func failureClass(_ error: Error) -> String {
        let d = String(describing: error)
        if d.contains("exceededContextWindowSize") { return "context_overflow" }
        if d.contains("guardrailViolation") || d.contains("refusal") { return "guardrail" }
        if d.contains("assetsUnavailable") { return "assets_unavailable" }
        if d.contains("unsupportedLanguageOrLocale") { return "unsupported_language" }
        if d.contains("rateLimited") || d.contains("concurrentRequests") { return "rate_limited" }
        if d.contains("decodingFailure") || d.contains("unsupportedGuide") { return "decoding" }
        if error is CancellationError || d.contains("CancellationError") { return "cancelled" }
        return "other"
    }

    /// "- primary: half target 2:37:19 (now ~2:00:30), as soon as possible;
    /// estimate ~2027-01-06 (5-7 weeks), limiter endurance, checkpoints …".
    static func goalLine(_ g: RunPlanV2Goal, wide: Bool) -> String {
        var s = "- \(g.role ?? "goal"): "
        switch g.goalType {
        case .distanceTime:
            s += g.distance == "custom" ? String(format: "%.2f mi", g.distance_mi ?? 0) : (g.distance ?? "race")
            if let t = g.target_s { s += " target \(clock(t))" }
            if let n = g.current_s { s += " (now ~\(clock(n)))" }
        case .justImprove: s += "just improve"
        case .burnCalories: s += "burn calories (\(g.weekly_minutes ?? 150) min/week)"
        }
        s += g.target_date.map { ", by \($0)" } ?? ", as soon as possible"
        guard let e = g.estimate else { return s }
        if e.isAchieved { return s + "; ACHIEVED" + (e.achieved_by?.local_date.map { " on \($0)" } ?? "") }
        if let d = e.projected_date {
            s += "; estimate ~\(d)"
            if e.weeks.count == 2 { s += " (\(e.weeks[0])-\(e.weeks[1]) weeks)" }
        }
        if let l = e.limiter { s += ", limiter \(l)" }
        if let f = e.feasibility { s += ", \(f)" }
        let cps = e.checkpoints.compactMap(\.label)
        if !cps.isEmpty { s += ", checkpoints " + cps.joined(separator: " > ") }
        if wide, let t = e.text, !t.isEmpty { s += ". \(t.prefix(300))" }
        return s
    }

    /// Recent effort guesses vs the runner's ratings, calibration, signals.
    static func effortLines(_ e: RunPlanV2CoachEffort, wide: Bool) -> String? {
        var out: [String] = []
        let recent = e.recent.prefix(wide ? 10 : 4).map { r -> String in
            var s = "\(r.local_date ?? "?") \(r.run_type ?? "?"): guessed \(r.guess.map(String.init) ?? "-")/10"
            s += ", rated " + (r.user_rating.map { "\($0)/10" } ?? "not yet")
            if let f = r.features, wide {
                if let z = f.avg_hr_zone { s += ", avg zone \(z)" }
                if let p = f.pace_vs_predicted_pct { s += ", pace \(p)% vs predicted" }
                if let d = f.hr_drift_pct { s += ", drift \(d)%" }
            }
            // The runner's own words (Dec 6 2026): soreness, energy, why they stopped.
            if let n = r.note, !n.isEmpty { s += ". Runner wrote: \"\(String(n.prefix(wide ? 300 : 140)))\"" }
            return s
        }
        if !recent.isEmpty { out.append("Effort (newest first):\n" + recent.joined(separator: "\n")) }
        let cal = e.calibration.compactMap { c -> String? in
            guard let t = c.effort_type else { return nil }
            let off = String(format: "%+.1f", c.offset ?? 0)
            return "\(t) \(off) (\(c.samples ?? 0) ratings\(c.isApplied ? ", applied" : ""))"
        }
        if !cal.isEmpty { out.append("Effort calibration (rating minus guess): " + cal.joined(separator: "; ")) }
        if let sig = e.signals {
            if sig.fatigue == true { out.append("Effort signal: FATIGUE (last run rated 2+ harder than guessed)") }
            if let p = sig.progression { out.append("Effort signal: PROGRESSION on \(p) runs (rated 2+ easier, 3 of last 4)") }
        }
        return out.isEmpty ? nil : out.joined(separator: "\n")
    }

    static func clock(_ s: Int) -> String {
        s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : pace(s)
    }

    static func violations(_ e: RunPlanV2Error) -> String? {
        switch e {
        case .hardRuleViolation(let v):
            return "The app rejected that change (hard rule): " + v.map { "\($0.local_date ?? "") \($0.rule ?? ""): \($0.message ?? "")" }.joined(separator: "; ")
                + ". Pick something inside the limits, or propose nothing."
        case .deviationReasonRequired(let d):
            return "That change breaks a convention: " + d.map { "\($0.rule ?? ""): \($0.message ?? "")" }.joined(separator: "; ")
                + ". Give a one-sentence deviation_reason, or change it to fit."
        default:
            return nil
        }
    }
}

#if canImport(FoundationModels)

// MARK: - Structured output

@available(iOS 26.0, *)
@Generable
struct CoachDaySpec {
    @Guide(description: "YYYY-MM-DD, today or later")
    var local_date: String
    @Guide(description: "Run kind", .anyOf(["easy", "long", "tempo", "intervals", "race", "calibration", "walk"]))
    var kind: String
    @Guide(description: "Total miles for easy, long, tempo, race and calibration days; 0 for intervals and walk")
    var distance_mi: Double
    @Guide(description: "Tempo only: miles at tempo pace; else 0")
    var work_mi: Double
    @Guide(description: "Intervals only: number of reps; else 0")
    var reps: Int
    @Guide(description: "Intervals only: miles per rep (0.25 = 400m); 0 if reps are timed")
    var rep_mi: Double
    @Guide(description: "Intervals only: seconds per rep when timed; else 0")
    var rep_s: Int
    @Guide(description: "Intervals only: recovery jog seconds; else 0")
    var recover_s: Int
    @Guide(description: "1.0 keeps the plan's paces; up to 1.15 slower, down to 0.85 faster")
    var pace_factor: Double

    var change: RunPlanV2DayChange {
        RunPlanV2DayChange(local_date: local_date, after: RunPlanV2DaySpec(
            kind: RunPlanV2DayKind(raw: kind),
            distanceMi: distance_mi > 0 ? distance_mi : nil,
            workMi: work_mi > 0 ? work_mi : nil,
            reps: reps > 0 ? reps : nil,
            repMi: rep_mi > 0 ? rep_mi : nil,
            repSeconds: rep_s > 0 ? rep_s : nil,
            recoverSeconds: recover_s > 0 ? recover_s : nil,
            paceFactor: (pace_factor > 0 && abs(pace_factor - 1) > 0.005) ? min(max(pace_factor, 0.85), 1.15) : nil))
    }
}

@available(iOS 26.0, *)
@Generable
struct CoachDayNote {
    @Guide(description: "YYYY-MM-DD, today or later")
    var local_date: String
    @Guide(description: "Flamey's note for that day, at most two short sentences, no numbers you didn't read")
    var note: String
}

@available(iOS 26.0, *)
@Generable
struct CoachDecision {
    @Guide(description: "true only if a change clearly helps the runner")
    var propose: Bool
    @Guide(description: "Short title, e.g. Easier Thursday")
    var title: String
    @Guide(description: "Why, one plain sentence the runner reads")
    var reason: String
    @Guide(description: "Proposal kind", .anyOf(["adjust", "missed_run", "return_from_break", "pace_update",
                                                  "walk_day_earned", "walk_day_needed", "weekly_review"]))
    var kind: String
    @Guide(description: "The changed days (empty when propose is false)", .maximumCount(7))
    var changes: [CoachDaySpec]
    @Guide(description: "Only if a convention is broken: one sentence why; else empty")
    var deviation_reason: String
    @Guide(description: "Notes for upcoming days (optional)", .maximumCount(3))
    var notes: [CoachDayNote]
}

@available(iOS 26.0, *)
@Generable
struct CheckinDecision {
    @Guide(description: "Flamey's reply to the runner, one or two short sentences")
    var reply: String
    @Guide(description: "true to suggest a different version of today's run")
    var propose: Bool
    @Guide(description: "Short question-style title, e.g. Make it 6 mi, keep the last 2 easy?")
    var title: String
    @Guide(description: "Why, one plain sentence")
    var reason: String
    @Guide(description: "Today's new run (when propose is true)")
    var today: CoachDaySpec
    @Guide(description: "Only if a convention is broken: one sentence why; else empty")
    var deviation_reason: String
}

@available(iOS 26.0, *)
@Generable
struct PlanWeekDecision {
    @Guide(description: "Days of this week to change from the draft (empty = keep the draft)", .maximumCount(7))
    var changes: [CoachDaySpec]
    @Guide(description: "Notes for this week's runs", .maximumCount(7))
    var notes: [CoachDayNote]
}

// MARK: - Tools (numbers come from the server)

@available(iOS 26.0, *)
struct GetOptionsTool: Tool {
    let recorder: AppleCoachCallRecorder
    let name = "get_options"
    let description = "Get computed, rule-checked options for one day: easier, shorter, longer, harder, swap_walk, move_key (needs to_date) or fit_time (needs minutes)."

    @Generable
    struct Arguments {
        @Guide(description: "YYYY-MM-DD")
        var local_date: String
        @Guide(description: "What to change", .anyOf(["easier", "shorter", "longer", "harder", "swap_walk", "move_key", "fit_time"]))
        var intent: String
        @Guide(description: "fit_time only: minutes available; else 0")
        var minutes: Int
        @Guide(description: "move_key only: YYYY-MM-DD to move to; else empty")
        var to_date: String
    }

    func call(arguments: Arguments) async throws -> String {
        let req = RunPlanV2OptionsRequest(
            today: RunPlanV2Date.todayKey(), local_date: arguments.local_date, intent: arguments.intent,
            minutes: arguments.minutes > 0 ? arguments.minutes : nil,
            to_date: arguments.to_date.isEmpty ? nil : arguments.to_date)
        do {
            let result = try await RunPlanV2Service.coachOptions(req)
            var lines: [String] = []
            for (i, o) in result.options.enumerated() {
                lines.append(Self.describe(index: i, option: o))
            }
            let text = lines.joined(separator: "\n")
            recorder.tool(name, ok: true, summary: text)
            return text.isEmpty ? "No options for that day." : text
        } catch {
            recorder.tool(name, ok: false, summary: "\(error)")
            return "No options available (\((error as? RunPlanV2Error)?.message ?? "error"))."
        }
    }

    private static func describe(change c: RunPlanV2DayChange) -> String {
        if let day = c.day { return AppleCoachPrompt.line(day) }
        var parts: [String] = [c.local_date, c.after.kind]
        if let mi = c.after.distance_mi { parts.append(String(format: "%.2f mi", mi)) }
        if let reps = c.after.reps { parts.append("\(reps) reps") }
        return parts.joined(separator: " ")
    }

    private static func describe(index: Int, option o: RunPlanV2Option) -> String {
        let changes: [String] = o.changes.map { (c: RunPlanV2DayChange) -> String in describe(change: c) }
        var s = "\(index + 1). \(o.label ?? "option"): "
        s += changes.joined(separator: "; ")
        if let t = o.checks?.text { s += " (\(t))" }
        if !o.deviations.isEmpty {
            let msgs: [String] = o.deviations.compactMap { (d: RunPlanV2Deviation) -> String? in d.message }
            s += " [needs a deviation_reason: \(msgs.joined(separator: "; "))]"
        }
        return s
    }
}

@available(iOS 26.0, *)
struct BuildDayTool: Tool {
    let recorder: AppleCoachCallRecorder
    /// Set during setup: build from the preview (`/draft/build-day`), not the
    /// current plan. Falls back to the plan-bound tool on an older server.
    var draft: RunPlanV2CreateRequest? = nil
    let name = "build_day"
    let description = "Compute a day from a spec: returns its segments, paces, heart-rate bands and any rule problems. Nothing is saved."

    @Generable
    struct Arguments {
        var day: CoachDaySpec
    }

    func call(arguments: Arguments) async throws -> String {
        let change = arguments.day.change
        do {
            let r: RunPlanV2BuildDayResult
            if let draft {
                do {
                    r = try await RunPlanV2Service.draftBuildDay(request: draft, localDate: change.local_date, spec: change.after)
                } catch let error where RunPlanV2Service.isMissingEndpoint(error) {
                    r = try await RunPlanV2Service.buildDay(localDate: change.local_date, day: change.after)
                }
            } else {
                r = try await RunPlanV2Service.buildDay(localDate: change.local_date, day: change.after)
            }
            var text = r.day.map(AppleCoachPrompt.line) ?? "Built."
            if !r.violations.isEmpty { text += "\nHard rule problems: " + r.violations.compactMap(\.message).joined(separator: "; ") }
            if !r.deviations.isEmpty { text += "\nConvention deviations: " + r.deviations.compactMap(\.message).joined(separator: "; ") }
            recorder.tool(name, ok: r.violations.isEmpty, summary: text)
            return text
        } catch {
            recorder.tool(name, ok: false, summary: "\(error)")
            return "Couldn't build that day (\((error as? RunPlanV2Error)?.message ?? "error"))."
        }
    }
}

@available(iOS 26.0, *)
struct ValidateTool: Tool {
    let recorder: AppleCoachCallRecorder
    /// Set during setup: validate against the preview (`/draft/validate`).
    var draft: RunPlanV2CreateRequest? = nil
    let name = "validate_changes"
    let description = "Dry-run a set of day changes against the safety rules before proposing them."

    @Generable
    struct Arguments {
        @Guide(description: "The changed days", .maximumCount(7))
        var changes: [CoachDaySpec]
    }

    func call(arguments: Arguments) async throws -> String {
        do {
            let changes = arguments.changes.map(\.change)
            let r: RunPlanV2ValidateResult
            if let draft {
                do {
                    r = try await RunPlanV2Service.draftValidate(request: draft, changes: changes)
                } catch let error where RunPlanV2Service.isMissingEndpoint(error) {
                    r = try await RunPlanV2Service.validate(changes)
                }
            } else {
                r = try await RunPlanV2Service.validate(changes)
            }
            var text = (r.ok ?? false) ? "OK." : "Not OK."
            if let t = r.checks?.text { text += " \(t)" }
            if !r.violations.isEmpty { text += "\nHard rule problems: " + r.violations.compactMap(\.message).joined(separator: "; ") }
            if !r.deviations.isEmpty { text += "\nConvention deviations (need a reason): " + r.deviations.compactMap(\.message).joined(separator: "; ") }
            recorder.tool(name, ok: r.ok ?? false, summary: text)
            return text
        } catch {
            recorder.tool(name, ok: false, summary: "\(error)")
            return "Couldn't validate (\((error as? RunPlanV2Error)?.message ?? "error"))."
        }
    }
}

@available(iOS 26.0, *)
struct EstimateTool: Tool {
    let recorder: AppleCoachCallRecorder
    let name = "race_estimate"
    let description = "The runner's current estimated race time for a distance, computed from their runs."

    @Generable
    struct Arguments {
        @Guide(description: "Distance", .anyOf(["mile", "5k", "10k", "half", "marathon"]))
        var distance: String
    }

    func call(arguments: Arguments) async throws -> String {
        do {
            let r = try await RunPlanV2Service.estimate(distance: arguments.distance)
            let text = r.estimate_s.map { "\(arguments.distance): about \(AppleCoachPrompt.clock($0)) (\(r.method ?? "estimate"))" }
                ?? "No estimate yet."
            recorder.tool(name, ok: r.estimate_s != nil, summary: text)
            return text
        } catch {
            recorder.tool(name, ok: false, summary: "\(error)")
            return "No estimate available."
        }
    }
}

/// Chat only: lets Flamey put a change in front of the runner. The server
/// validates it; the runner still decides.
@available(iOS 26.0, *)
struct ProposeChangeTool: Tool {
    let recorder: AppleCoachCallRecorder
    let proposals: ProposalBox
    let name = "propose_change"
    let description = "Suggest a plan change to the runner (they approve or decline it). Use only after the runner asks for a change."

    @Generable
    struct Arguments {
        @Guide(description: "Short title")
        var title: String
        @Guide(description: "Why, one plain sentence")
        var reason: String
        @Guide(description: "The changed days", .maximumCount(7))
        var changes: [CoachDaySpec]
        @Guide(description: "Only if a convention is broken: one sentence why; else empty")
        var deviation_reason: String
    }

    func call(arguments: Arguments) async throws -> String {
        let req = RunPlanV2ProposalRequest(
            today: RunPlanV2Date.todayKey(), source: "apple", kind: "adjust",
            title: String(arguments.title.prefix(80)), reason: String(arguments.reason.prefix(300)),
            goal_impact: nil, changes: arguments.changes.map(\.change),
            deviation_reason: arguments.deviation_reason.isEmpty ? nil : arguments.deviation_reason, ai_call_id: nil)
        do {
            let p = try await RunPlanV2Service.submitProposal(req)
            proposals.add(p)
            recorder.tool(name, ok: true, summary: p.title ?? "proposed")
            return "Proposed. The runner sees it on their plan and decides."
        } catch let e as RunPlanV2Error {
            recorder.tool(name, ok: false, summary: e.message)
            return AppleCoachPrompt.violations(e) ?? "Couldn't propose that (\(e.message))."
        } catch {
            recorder.tool(name, ok: false, summary: "\(error)")
            return "Couldn't propose that right now."
        }
    }
}

final class ProposalBox: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var items: [RunPlanV2Proposal] = []
    func add(_ p: RunPlanV2Proposal) { lock.lock(); items.append(p); lock.unlock() }
    var all: [RunPlanV2Proposal] { lock.lock(); defer { lock.unlock() }; return items }
}

/// One turn's flexible-plan state: the option ids `day_options` returned
/// (so `propose_option` can only pick one the code computed) and the
/// suggestions made (shown in the chat, saved only on the runner's Save).
final class FlexTurnBox: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var ids: [String: Set<String>] = [:]
    private var items: [RunPlanCoachSuggestion] = []

    func setOptions(_ optionIds: Set<String>, date: String) {
        lock.lock(); ids[date] = optionIds; lock.unlock()
    }

    /// Nil = `day_options` wasn't called for that date this turn.
    func knows(_ id: String, date: String) -> Bool? {
        lock.lock(); defer { lock.unlock() }
        return ids[date].map { $0.contains(id) }
    }

    /// False when it's a repeat or the turn already has three.
    func add(_ s: RunPlanCoachSuggestion) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard items.count < 3, !items.contains(where: { $0.id == s.id }) else { return false }
        items.append(s)
        return true
    }

    var suggestions: [RunPlanCoachSuggestion] { lock.lock(); defer { lock.unlock() }; return items }

    /// For the call log.
    var summary: String {
        suggestions.map(\.id).joined(separator: ", ")
    }
}

// MARK: - Flexible-plan tools (contract §7)

@available(iOS 26.0, *)
struct DayOptionsTool: Tool {
    let recorder: AppleCoachCallRecorder
    let turn: FlexTurnBox
    let wide: Bool
    let name = "day_options"
    let description = "Flexible plan: the app's computed, rule-checked run choices for a day, each with an id. Call before suggesting a run."

    @Generable
    struct Arguments {
        @Guide(description: "Which day", .anyOf(["today", "tomorrow"]))
        var day: String
    }

    func call(arguments: Arguments) async throws -> String {
        guard let date = RunPlanFlex.dateKey(for: arguments.day == "tomorrow" ? "tomorrow" : "today") else {
            return "No options for that day."
        }
        do {
            let result = try await RunPlanV2Service.flexOptions(date: date)
            turn.setOptions(RunPlanFlex.optionIds(result), date: date)
            let text = RunPlanFlex.describe(result, wide: wide)
            recorder.tool(name, ok: true, summary: text)
            return text.isEmpty ? "No options for that day." : "Options for \(date):\n" + text
        } catch {
            recorder.tool(name, ok: false, summary: "\(error)")
            return "No options available (\((error as? RunPlanV2Error)?.message ?? "error"))."
        }
    }
}

/// Puts one computed option in front of the runner as a PENDING
/// `flex_pick` proposal (`POST /flex/propose`); the chat card applies it.
@available(iOS 26.0, *)
struct ProposeOptionTool: Tool {
    let recorder: AppleCoachCallRecorder
    let turn: FlexTurnBox
    let proposals: ProposalBox
    let name = "propose_option"
    let description = "Flexible plan: suggest one option from day_options to the runner (they apply it or keep their plan)."

    @Generable
    struct Arguments {
        @Guide(description: "The same day you asked day_options for", .anyOf(["today", "tomorrow"]))
        var day: String
        @Guide(description: "An id exactly as day_options returned it")
        var option_id: String
    }

    func call(arguments: Arguments) async throws -> String {
        guard let date = RunPlanFlex.dateKey(for: arguments.day == "tomorrow" ? "tomorrow" : "today") else {
            return "Couldn't propose that right now."
        }
        let id = arguments.option_id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard turn.knows(id, date: date) == true else {
            recorder.tool(name, ok: false, summary: "unknown option \(id) for \(date)")
            return "That isn't an id day_options returned for \(date). Call day_options and pick one of its ids."
        }
        do {
            let p = try await RunPlanV2Service.flexPropose(date: date, optionId: id, source: "apple")
            proposals.add(p)
            recorder.tool(name, ok: true, summary: "\(id): \(p.title ?? "proposed")")
            return "Proposed. The runner sees it under your reply and decides."
        } catch let e as RunPlanV2Error {
            recorder.tool(name, ok: false, summary: e.message)
            if case .invalid(let code) = e, code == "option_gone" {
                return "That option is gone (the plan changed). Call day_options again."
            }
            return AppleCoachPrompt.violations(e) ?? "Couldn't propose that (\(e.message))."
        } catch {
            recorder.tool(name, ok: false, summary: "\(error)")
            return "Couldn't propose that right now."
        }
    }
}

/// Writes NOTHING: the suggestion shows in the chat with a Save button.
@available(iOS 26.0, *)
struct SuggestPatternTool: Tool {
    let recorder: AppleCoachCallRecorder
    let turn: FlexTurnBox
    let name = "suggest_pattern"
    let description = "Flexible plan: offer to remember a weekly pattern the runner mentioned. Saved only if they tap Save."

    @Generable
    struct Arguments {
        @Guide(description: "The weekday it repeats on", .anyOf(["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]))
        var weekday: String
        @Guide(description: "rest = no run; busy = short easy run only; no_hard = no hard or long run", .anyOf(["rest", "busy", "no_hard"]))
        var kind: String
        @Guide(description: "The runner's reason in a few words, e.g. Thursday nights out")
        var note: String
    }

    func call(arguments: Arguments) async throws -> String {
        guard let weekday = RunPlanFlex.weekdays.firstIndex(of: arguments.weekday.lowercased()),
              RunPlanFlex.kinds.contains(arguments.kind) else {
            recorder.tool(name, ok: false, summary: "bad args \(arguments.weekday) \(arguments.kind)")
            return "Use a weekday name and one of rest, busy, no_hard."
        }
        let s = RunPlanV2PatternSuggestion(weekday: weekday, kind: arguments.kind,
                                           note: RunPlanFlex.cleanNote(arguments.note))
        let added = turn.add(.pattern(s))
        recorder.tool(name, ok: added, summary: "\(arguments.weekday) \(arguments.kind): \(arguments.note.prefix(120))")
        return added
            ? "Offered. The runner sees a Save button; nothing is saved unless they tap it."
            : "Already offered."
    }
}

/// Writes NOTHING: the suggestion shows in the chat with a Save button.
@available(iOS 26.0, *)
struct SuggestDayNoteTool: Tool {
    let recorder: AppleCoachCallRecorder
    let turn: FlexTurnBox
    let name = "suggest_day_note"
    let description = "Flexible plan: offer to note a one-off day (a dinner, travel). Saved only if they tap Save."

    @Generable
    struct Arguments {
        @Guide(description: "The day", .anyOf(["today", "tomorrow", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]))
        var day: String
        @Guide(description: "true only when the runner means that weekday a week later than its next one")
        var next_week: Bool
        @Guide(description: "rest = no run; busy = short easy run only; no_hard = no hard or long run", .anyOf(["rest", "busy", "no_hard"]))
        var kind: String
        @Guide(description: "The runner's reason in a few words, e.g. Dinner out")
        var note: String
    }

    func call(arguments: Arguments) async throws -> String {
        guard RunPlanFlex.kinds.contains(arguments.kind),
              let date = RunPlanFlex.dateKey(for: arguments.day, nextWeek: arguments.next_week) else {
            recorder.tool(name, ok: false, summary: "bad args \(arguments.day) \(arguments.kind)")
            return "Use today, tomorrow or a weekday name, and one of rest, busy, no_hard."
        }
        let s = RunPlanV2DayNoteSuggestion(local_date: date, kind: arguments.kind,
                                           note: RunPlanFlex.cleanNote(arguments.note))
        let added = turn.add(.dayNote(s))
        recorder.tool(name, ok: added, summary: "\(date) \(arguments.kind): \(arguments.note.prefix(120))")
        return added
            ? "Offered for \(date). The runner sees a Save button; nothing is saved unless they tap it."
            : "Already offered."
    }
}

// MARK: - The engine

@available(iOS 26.0, *)
@MainActor
struct AppleCoachEngine {
    enum Size { case big, small }

    private struct Model {
        let session: LanguageModelSession
        let name: String
        let wide: Bool
    }

    /// The cloud model for big jobs when it's usable; the on-device model
    /// otherwise (and for small jobs).
    private func session(_ size: Size, tools: [any Tool], instructions: String) -> Model? {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *), size == .big, AppleCoach.cloudAvailable, !AppleCoach.shared.dailyLimitHitToday {
            let s = LanguageModelSession(model: AppleCloudModel.shared.model, tools: tools, instructions: instructions)
            return Model(session: s, name: "apple-pcc", wide: true)
        }
        #endif
        guard AppleCoach.onDeviceAvailable else { return nil }
        // The full rules digest doesn't fit the on-device window with tools
        // and a reply: it gets the compact one.
        let compact = instructions.replacingOccurrences(of: AppleCoachPrompt.rulesDigest,
                                                        with: AppleCoachPrompt.rulesDigestCompact)
        let s = LanguageModelSession(model: SystemLanguageModel.default, tools: tools, instructions: compact)
        return Model(session: s, name: "apple-on-device", wide: false)
    }

    /// Whether `session(size, …)` will get the cloud model (same test),
    /// so a job can pick its tools before the session exists.
    private func isWide(_ size: Size) -> Bool {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *), size == .big, AppleCoach.cloudAvailable, !AppleCoach.shared.dailyLimitHitToday {
            return true
        }
        #endif
        return false
    }

    /// The four flexible-plan tools (contract §7). On-device they replace
    /// the plan-edit tools: the window can't hold both.
    private func flexTools(_ recorder: AppleCoachCallRecorder, turn: FlexTurnBox, proposals: ProposalBox,
                           wide: Bool) -> [any Tool] {
        [DayOptionsTool(recorder: recorder, turn: turn, wide: wide),
         ProposeOptionTool(recorder: recorder, turn: turn, proposals: proposals),
         SuggestPatternTool(recorder: recorder, turn: turn),
         SuggestDayNoteTool(recorder: recorder, turn: turn)]
    }

    /// The cloud model's daily allowance ran out.
    private func isQuotaError(_ error: Error) -> Bool {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *), let e = error as? PrivateCloudComputeLanguageModel.Error,
           case .quotaLimitReached = e {
            return true
        }
        #endif
        return false
    }

    private func tokens(_ response: Any) -> (Int?, Int?) {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            if let r = response as? LanguageModelSession.Response<CoachDecision> {
                return (r.usage.input.totalTokenCount, r.usage.output.totalTokenCount)
            }
            if let r = response as? LanguageModelSession.Response<String> {
                return (r.usage.input.totalTokenCount, r.usage.output.totalTokenCount)
            }
            if let r = response as? LanguageModelSession.Response<PlanWeekDecision> {
                return (r.usage.input.totalTokenCount, r.usage.output.totalTokenCount)
            }
            if let r = response as? LanguageModelSession.Response<CheckinDecision> {
                return (r.usage.input.totalTokenCount, r.usage.output.totalTokenCount)
            }
        }
        #endif
        return (nil, nil)
    }

    private func handleFailure(_ error: Error, recorder: AppleCoachCallRecorder, kind: RunPlanV2AICallKind,
                               trigger: RunPlanV2AICallTrigger, model: String, input: String) async {
        let quota = isQuotaError(error)
        if quota { AppleCoach.shared.noteDailyLimitHit() }
        let cls = quota ? "daily_limit" : AppleCoachPrompt.failureClass(error)
        await recorder.upload(kind: kind, trigger: trigger, model: model, input: input, output: "",
                              error: quota ? "daily_limit" : "[\(cls)] " + String(describing: error).prefix(480),
                              dailyLimitHit: quota, proposalIds: [])
        // A plan review that failed used to be silent: say so, once a day.
        if !quota, cls != "cancelled", kind == .adjust || kind == .weeklyReview {
            AppleCoach.shared.noteReviewFailedToday()
        }
    }

    // MARK: Adjust / weekly review

    func adjust(kind: RunPlanV2AICallKind, trigger: RunPlanV2AICallTrigger) async {
        guard let fetched = try? await RunPlanV2Service.coachContext() else { return }
        let ctx = fetched.0
        let recorder = AppleCoachCallRecorder()
        let tools: [any Tool] = [GetOptionsTool(recorder: recorder), BuildDayTool(recorder: recorder),
                                 ValidateTool(recorder: recorder), EstimateTool(recorder: recorder)]
        guard let m = session(.big, tools: tools, instructions: AppleCoachPrompt.instructions) else { return }
        let ask: String
        switch kind {
        case .weeklyReview:
            ask = "It's the start of a new week. Review last week against the plan and decide whether this week needs a change. Also write a short note for the next run."
        default:
            ask = trigger == .afterRun
                ? "A run just synced. Look at how it went against the plan and decide whether the coming days need a change. Write a note for the next run."
                : "Look at the plan as it stands this morning (missed runs, fatigue, how the runner is doing) and decide whether the coming days need a change."
        }
        let context = AppleCoachPrompt.context(ctx, wide: m.wide)
        let room = promptBudget(wide: m.wide, toolCount: tools.count) - AppleCoachPrompt.tokens(ask) - 2
        let prompt = AppleCoachPrompt.trimmed(context, budget: room) + "\n\n" + ask
        do {
            var response = try await m.session.respond(to: prompt, generating: CoachDecision.self)
            var decision = response.content
            var proposalIds: [String] = []
            var lastError: String?
            if decision.propose, !decision.changes.isEmpty {
                for attempt in 0..<2 {
                    do {
                        let p = try await submit(decision, kind: kind)
                        proposalIds.append(p.id)
                        RunPlanV2Store.shared.absorb(p)
                        break
                    } catch let e as RunPlanV2Error {
                        lastError = e.message
                        guard attempt == 0, let fix = AppleCoachPrompt.violations(e) else { break }
                        response = try await m.session.respond(to: fix, generating: CoachDecision.self)
                        decision = response.content
                        if !decision.propose || decision.changes.isEmpty { break }
                    }
                }
            }
            await putNotes(decision.notes)
            let (ti, to) = tokens(response)
            await recorder.upload(kind: kind, trigger: trigger, model: m.name, input: prompt,
                                  output: describe(decision), error: proposalIds.isEmpty ? lastError : nil,
                                  dailyLimitHit: false, proposalIds: proposalIds, tokensIn: ti, tokensOut: to)
        } catch {
            await handleFailure(error, recorder: recorder, kind: kind, trigger: trigger, model: m.name, input: prompt)
        }
    }

    private func submit(_ d: CoachDecision, kind: RunPlanV2AICallKind) async throws -> RunPlanV2Proposal {
        let pk = RunPlanV2ProposalKind(raw: d.kind)
        let req = RunPlanV2ProposalRequest(
            today: RunPlanV2Date.todayKey(), source: "apple",
            kind: kind == .weeklyReview && pk == .adjust ? "weekly_review" : pk.rawValue,
            title: String(d.title.prefix(80)), reason: String(d.reason.prefix(300)), goal_impact: nil,
            changes: d.changes.map(\.change),
            deviation_reason: d.deviation_reason.isEmpty ? nil : d.deviation_reason, ai_call_id: nil)
        return try await RunPlanV2Service.submitProposal(req)
    }

    private func putNotes(_ notes: [CoachDayNote]) async {
        let today = RunPlanV2Date.todayKey()
        let items = notes.filter { $0.local_date >= today && !$0.note.isEmpty }
            .map { RunPlanV2NoteItem(local_date: $0.local_date, note: String($0.note.prefix(600))) }
        guard !items.isEmpty else { return }
        _ = try? await RunPlanV2Service.putNotes(RunPlanV2NotesRequest(today: today, source: "apple", notes: items, grade_summaries: []))
    }

    private func describe(_ d: CoachDecision) -> String {
        var s = "propose=\(d.propose) kind=\(d.kind) title=\(d.title)\nreason=\(d.reason)"
        for c in d.changes {
            s += "\n\(c.local_date) \(c.kind) \(c.distance_mi) mi work \(c.work_mi) reps \(c.reps)x\(c.rep_mi)mi/\(c.rep_s)s rec \(c.recover_s)s pf \(c.pace_factor)"
        }
        if !d.deviation_reason.isEmpty { s += "\ndeviation: \(d.deviation_reason)" }
        for n in d.notes { s += "\nnote \(n.local_date): \(n.note)" }
        return s
    }

    // MARK: Check-in

    func checkIn(_ c: RunPlanV2CheckinRequest, formulaProposal: RunPlanV2Proposal?) async -> (RunPlanV2Proposal?, String?) {
        let store = RunPlanV2Store.shared
        guard let today = store.today else { return (nil, nil) }
        let recorder = AppleCoachCallRecorder()
        // A flexible plan picks today from the server's options (contract
        // §7), so its check-in gets the flex tools instead of free edits.
        let flexible = RunPlanCoach.isFlexiblePlan
        let turn = FlexTurnBox()
        let box = ProposalBox()
        let tools: [any Tool]
        var instructions = AppleCoachPrompt.instructions
        if flexible {
            tools = flexTools(recorder, turn: turn, proposals: box, wide: isWide(.small))
            instructions += "\n" + AppleCoachPrompt.flexInstructions
        } else {
            tools = [GetOptionsTool(recorder: recorder), ValidateTool(recorder: recorder)]
        }
        // Short job: the on-device model unless the cloud one is clearly better here.
        guard let m = session(.small, tools: tools, instructions: instructions) else { return (nil, nil) }
        var lines = ["Today: \(AppleCoachPrompt.line(today))"]
        if flexible { lines.append(RunPlanFlex.todayLine()) }
        if let limit = (try? await RunPlanV2Service.coachContext(daysBack: 3, daysAhead: 3))?.0 {
            let flexCost = flexible ? AppleCoachPrompt.tokens(AppleCoachPrompt.flexInstructions) : 0
            let room = promptBudget(wide: m.wide, toolCount: tools.count) - 400 - flexCost
            lines.append(AppleCoachPrompt.trimmed(AppleCoachPrompt.context(limit, wide: false), budget: room))
        }
        var checkin = "Before-the-run check-in:"
        if let t = c.time_available_min { checkin += " time available \(t >= 240 ? "60+" : String(t)) min;" }
        if let e = c.energy { checkin += " energy \(e)/10 (0 drained, 10 energized);" }
        if let s = c.soreness { checkin += " soreness \(s)/10;" }
        if let g = c.go_further_mi { checkin += String(format: " wants to go further: %.1f mi;", g) }
        if let t = c.text, !t.isEmpty { checkin += " says: \"\(t.prefix(1000))\"" }
        lines.append(checkin)
        if let f = formulaProposal {
            lines.append("The app's rule-based suggestion: \(f.title ?? "") — \(f.reason ?? "")")
        }
        if flexible {
            lines.append("Reply to the runner. Call day_options for today and use propose_option for the option that fits how they feel and the rest of the week; set propose to false (the option is the change).")
        } else {
            lines.append("Reply to the runner, and if today's run should change, propose today's new version (use get_options for numbers). Keep it within about 10% unless they asked to go further.")
        }
        let prompt = lines.joined(separator: "\n")
        do {
            let response = try await m.session.respond(to: prompt, generating: CheckinDecision.self)
            let d = response.content
            var proposal: RunPlanV2Proposal?
            var err: String?
            // Flexible: only a computed option may change the day.
            let picked = box.all
            picked.forEach { store.absorb($0) }
            proposal = picked.first(where: { $0.touches(today.dateKey) }) ?? picked.first
            AppleCoach.shared.collect(turn.suggestions)
            if d.propose, !flexible {
                var spec = d.today
                spec.local_date = today.dateKey
                let req = RunPlanV2ProposalRequest(
                    today: RunPlanV2Date.todayKey(), source: "apple", kind: "checkin",
                    title: String(d.title.prefix(80)), reason: String(d.reason.prefix(300)), goal_impact: nil,
                    changes: [spec.change], deviation_reason: d.deviation_reason.isEmpty ? nil : d.deviation_reason,
                    ai_call_id: nil)
                do {
                    proposal = try await RunPlanV2Service.submitProposal(req)
                    if let proposal { store.absorb(proposal) }
                } catch let e as RunPlanV2Error {
                    err = e.message
                } catch {
                    err = "\(error)"
                }
            }
            var output = "reply=\(d.reply)\npropose=\(d.propose) \(d.title): \(d.reason)"
            if !turn.suggestions.isEmpty { output += "\nsuggested: \(turn.summary)" }
            let ids = Array(Set(picked.map(\.id) + (proposal.map { [$0.id] } ?? [])))
            await recorder.upload(kind: .checkin, trigger: .checkin, model: m.name, input: prompt,
                                  output: output, error: err, dailyLimitHit: false, proposalIds: ids)
            return (proposal, d.reply.isEmpty ? nil : d.reply)
        } catch {
            await handleFailure(error, recorder: recorder, kind: .checkin, trigger: .checkin, model: m.name, input: prompt)
            return (nil, nil)
        }
    }

    // MARK: Chat

    func chat(_ message: String, history: [RunPlanChatMessage]) async -> (reply: String, proposals: [RunPlanV2Proposal])? {
        let recorder = AppleCoachCallRecorder()
        let box = ProposalBox()
        let turn = FlexTurnBox()
        let flexible = RunPlanCoach.isFlexiblePlan
        let wide = isWide(.big)
        var tools: [any Tool] = []
        // On-device a flexible plan gets only the four flex tools: nine tool
        // schemas would fill the 4,096-token window on their own.
        if !flexible || wide {
            tools = [GetOptionsTool(recorder: recorder), BuildDayTool(recorder: recorder),
                     ValidateTool(recorder: recorder), EstimateTool(recorder: recorder),
                     ProposeChangeTool(recorder: recorder, proposals: box)]
        }
        if flexible { tools += flexTools(recorder, turn: turn, proposals: box, wide: wide) }
        var instructions = AppleCoachPrompt.instructions
        if flexible { instructions += "\n" + AppleCoachPrompt.flexInstructions }
        instructions += "\nAnswer questions about the plan in two or three short sentences."
        guard let m = session(.big, tools: tools, instructions: instructions) else { return nil }
        var prompt = ""
        if let ctx = (try? await RunPlanV2Service.coachContext())?.0 {
            let flexCost = flexible ? AppleCoachPrompt.tokens(AppleCoachPrompt.flexInstructions) : 0
            let room = promptBudget(wide: m.wide, toolCount: tools.count) - 400 - flexCost
            prompt = AppleCoachPrompt.trimmed(AppleCoachPrompt.context(ctx, wide: m.wide), budget: room) + "\n\n"
        }
        if flexible { prompt += RunPlanFlex.todayLine() + "\n\n" }
        let recent = history.suffix(8).map { "\($0.role == .user ? "Runner" : "Flamey"): \($0.text)" }.joined(separator: "\n")
        if !recent.isEmpty { prompt += "Conversation so far:\n\(recent)\n\n" }
        prompt += "Runner: \(message.prefix(1000))"
        do {
            let response = try await m.session.respond(to: prompt)
            let reply = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            let made = box.all
            made.forEach { RunPlanV2Store.shared.absorb($0) }
            AppleCoach.shared.collect(turn.suggestions)
            let (ti, to) = tokens(response)
            let output = turn.suggestions.isEmpty ? reply : reply + "\nsuggested: \(turn.summary)"
            await recorder.upload(kind: .chat, trigger: .chat, model: m.name, input: prompt, output: output,
                                  error: nil, dailyLimitHit: false, proposalIds: made.map(\.id), tokensIn: ti, tokensOut: to)
            return (reply, made)
        } catch {
            await handleFailure(error, recorder: recorder, kind: .chat, trigger: .chat, model: m.name, input: prompt)
            return nil
        }
    }

    // MARK: Plan build (setup)

    /// Total context of the on-device model (prompt + instructions + tool
    /// schemas + reply), tokens. The cloud model's is far larger.
    private static let onDeviceContext = 4096
    private static let cloudPromptBudget = 20_000

    /// Prompt tokens a session may spend: the model's context minus the
    /// instructions, the tool schemas (about 350 tokens each) and room for
    /// the reply (a week of changes and notes, about 700).
    private func promptBudget(wide: Bool, toolCount: Int) -> Int {
        if wide { return Self.cloudPromptBudget }
        let fixed = AppleCoachPrompt.tokens(AppleCoachPrompt.onDeviceInstructions) + toolCount * 350 + 700
        return max(600, Self.onDeviceContext - fixed)
    }

    /// The setup plan build (W-23): one fresh session per week (a session's
    /// transcript grows with every turn, which is what overflowed the
    /// on-device window on Nov 26), a prompt sized to the model, one compact
    /// retry on a context overflow, then one fix-up pass for anything the
    /// server's validator rejects. Nil = keep the formula draft; when that is
    /// because the AI failed (not because it chose no changes) the runner is
    /// told, and the call log says why.
    func buildPlan(request: RunPlanV2CreateRequest, preview: RunPlanV2PlanWithDays,
                   profile: RunPlanV2FitnessProfile?) async -> [RunPlanV2InitialDay]? {
        let recorder = AppleCoachCallRecorder()
        var ctx = RunPlanV2CoachContext()
        ctx.today = request.today
        ctx.plan = preview.plan
        ctx.fitness_profile = profile
        let days = preview.days.sorted { ($0.local_date ?? "") < ($1.local_date ?? "") }
        let weeks = [Array(days.prefix(7)), Array(days.dropFirst(7).prefix(7))].filter { !$0.isEmpty }
        var initial: [String: RunPlanV2DaySpec] = [:]
        var notes: [RunPlanV2NoteItem] = []
        var transcript: [String] = []
        var modelName = "none"
        var inputs: [String] = []

        // On-device there's no room for tool schemas and their replies: the
        // code validates the result instead (below).
        let wide = session(.big, tools: [], instructions: AppleCoachPrompt.instructions)?.wide ?? false
        let tools: [any Tool] = wide
            ? [BuildDayTool(recorder: recorder, draft: request), ValidateTool(recorder: recorder, draft: request),
               EstimateTool(recorder: recorder)]
            : []
        let budget = promptBudget(wide: wide, toolCount: tools.count)

        /// The prompt for one week. `compact` = the smallest one.
        func prompt(_ i: Int, _ week: [RunPlanV2Day], compact: Bool, fix: String?) -> String {
            let weekLines = "Draft week \(i + 1) from the app's formula:\n"
                + week.map(AppleCoachPrompt.line).joined(separator: "\n")
            let from = week.first?.local_date ?? ""
            let to = week.last?.local_date ?? ""
            let check: String = wide ? "; check numbers with build_day and validate_changes. " : ". "
            var ask: String
            if let fix {
                ask = fix
            } else {
                ask = "Shape week \(i + 1) (\(from) to \(to)) for this runner. "
                ask += "Change a day only when the runner's level, goals, notes or fitness call for it" + check
                ask += "Write a short note for each run day."
            }
            if !transcript.isEmpty, fix == nil { ask = "Earlier: " + transcript.joined(separator: "; ") + ".\n" + ask }
            var optional: [String] = []
            let full = AppleCoachPrompt.context(ctx, wide: wide)
            if compact {
                optional.append(full.components(separatedBy: "\n").prefix(4).joined(separator: "\n"))
            } else {
                optional.append(full)
                if wide, i == 0 {
                    optional.append("Outline of weeks 3-4 (for context, not to change now):\n"
                                    + days.dropFirst(14).prefix(14).map(AppleCoachPrompt.line).joined(separator: "\n"))
                }
            }
            return AppleCoachPrompt.fit(required: [weekLines, ask], optional: optional,
                                        budget: compact ? budget / 2 : budget)
        }

        /// One week in a FRESH session; nil when no model is usable.
        func shape(_ i: Int, _ week: [RunPlanV2Day], compact: Bool, fix: String? = nil) async throws -> PlanWeekDecision? {
            guard let m = session(.big, tools: tools, instructions: AppleCoachPrompt.instructions) else { return nil }
            modelName = m.name
            let text = prompt(i, week, compact: compact, fix: fix)
            inputs.append(text)
            let response = try await m.session.respond(to: text, generating: PlanWeekDecision.self)
            return response.content
        }

        func absorb(_ d: PlanWeekDecision, week: [RunPlanV2Day], index i: Int) {
            let dates = Set(week.compactMap(\.local_date))
            var changed = 0
            for c in d.changes where dates.contains(c.local_date) {
                var after = c.change.after
                // The model's day carries no strides / recovery / test flags:
                // a changed day of the same kind keeps the formula day's, so
                // a tweaked distance doesn't silently drop its strides.
                if let draft = week.first(where: { $0.local_date == c.local_date }).map(RunPlanV2DaySpec.init(day:)),
                   draft.kind == after.kind {
                    after.strides = after.strides ?? draft.strides
                    after.stride_reps = after.stride_reps ?? draft.stride_reps
                    after.stride_pace_factor = after.stride_pace_factor ?? draft.stride_pace_factor
                    after.recovery = after.recovery ?? draft.recovery
                    after.test = after.test ?? draft.test
                }
                initial[c.local_date] = after
                changed += 1
            }
            for n in d.notes where !n.note.isEmpty && dates.contains(n.local_date) {
                notes.removeAll { $0.local_date == n.local_date }
                notes.append(RunPlanV2NoteItem(local_date: n.local_date, note: String(n.note.prefix(600))))
            }
            transcript.append("week \(i + 1): \(changed) changes")
        }

        // Shape each week; a context overflow gets one compact retry.
        for (i, week) in weeks.enumerated() {
            do {
                guard let d = try await shape(i, week, compact: false) else {
                    return await buildFallback(recorder, model: modelName, inputs: inputs, reason: "no_model")
                }
                absorb(d, week: week, index: i)
            } catch {
                if isQuotaError(error) { AppleCoach.shared.noteDailyLimitHit() }
                let cls = isQuotaError(error) ? "daily_limit" : AppleCoachPrompt.failureClass(error)
                guard cls == "context_overflow" else {
                    return await buildFallback(recorder, model: modelName, inputs: inputs,
                                               reason: "\(cls): \(String(describing: error).prefix(300))")
                }
                do {
                    if let d = try await shape(i, week, compact: true) { absorb(d, week: week, index: i) }
                } catch {
                    return await buildFallback(recorder, model: modelName, inputs: inputs,
                                               reason: "context_overflow_after_compact_retry")
                }
            }
        }

        // The server's checks, once, with one fix-up turn for what fails.
        var fixNote = ""
        if !initial.isEmpty, let problems = await rejected(initial, request: request) {
            fixNote = "validator: " + String(problems.text.prefix(300))
            for (i, week) in weeks.enumerated() {
                let dates = Set(week.compactMap(\.local_date))
                guard !problems.dates.isDisjoint(with: dates) else { continue }
                let ask = "The app rejected these changes: \(problems.text.prefix(600)). "
                    + "Re-shape week \(i + 1) (\(week.first?.local_date ?? "") to \(week.last?.local_date ?? "")) inside the limits, "
                    + "or keep the draft days. Write a short note for each run day."
                for d in dates { initial[d] = nil }
                if let d = try? await shape(i, week, compact: false, fix: ask) { absorb(d, week: week, index: i) }
            }
            // Whatever still fails goes back to the formula's day.
            if !initial.isEmpty, let still = await rejected(initial, request: request) {
                for d in still.dates { initial[d] = nil }
                fixNote += " | dropped after fix-up: " + still.dates.sorted().joined(separator: ",")
            }
        }

        let covered = weeks.flatMap { $0 }
        let result = covered.compactMap { d -> RunPlanV2InitialDay? in
            guard let key = d.local_date else { return nil }
            return RunPlanV2InitialDay(local_date: key, day: initial[key] ?? RunPlanV2DaySpec(day: d))
        }
        AppleCoachEngine.pendingSetupNotes = notes
        var summary = "model=\(modelName) sessions=\(inputs.count) " + transcript.joined(separator: "; ")
        if !fixNote.isEmpty { summary += "\n" + fixNote }
        let dayLines: [String] = result.map { "\($0.local_date) \($0.day.kind) \($0.day.distance_mi ?? 0)" }
        summary += "\n" + dayLines.joined(separator: "\n")
        await recorder.upload(kind: .planBuild, trigger: .setup, model: modelName,
                              input: inputs.joined(separator: "\n\n=== next session ===\n\n"),
                              output: summary, error: fixNote.isEmpty ? nil : fixNote,
                              dailyLimitHit: false, proposalIds: [])
        // Notes alone still go in (flushed once the plan exists); with no day
        // changes the formula draft is sent as-is.
        if initial.isEmpty && notes.isEmpty { return nil }
        return result
    }

    /// The draft validator's verdict on the AI's days: nil = all fine (or
    /// the server can't check a draft yet), else the failing dates and why.
    private func rejected(_ initial: [String: RunPlanV2DaySpec],
                          request: RunPlanV2CreateRequest) async -> (dates: Set<String>, text: String)? {
        let changes = initial.sorted { $0.key < $1.key }.map { RunPlanV2DayChange(local_date: $0.key, after: $0.value) }
        guard let r = try? await RunPlanV2Service.draftValidate(request: request, changes: changes) else { return nil }
        var dated: [String] = []
        var texts: [String] = []
        var undated = false
        for v in r.violations {
            texts.append(v.message ?? v.rule ?? "hard rule")
            if let d = v.local_date { dated.append(d) } else { undated = true }
        }
        for v in r.deviations {
            texts.append(v.message ?? v.rule ?? "convention")
            if let d = v.local_date { dated.append(d) } else { undated = true }
        }
        guard !texts.isEmpty || r.ok == false else { return nil }
        var dates = Set(dated)
        // A problem naming no date is about the set as a whole: all of it.
        if dates.isEmpty || undated { dates.formUnion(initial.keys) }
        return (dates, texts.joined(separator: "; "))
    }

    /// The AI couldn't shape the plan: log why, tell the runner, keep the
    /// formula draft.
    private func buildFallback(_ recorder: AppleCoachCallRecorder, model: String, inputs: [String],
                               reason: String) async -> [RunPlanV2InitialDay]? {
        AppleCoachEngine.pendingSetupNotes = []
        await recorder.upload(kind: .planBuild, trigger: .setup, model: model,
                              input: inputs.joined(separator: "\n\n=== next session ===\n\n"),
                              output: "", error: "fallback: \(reason)", dailyLimitHit: false, proposalIds: [])
        AppleCoach.shared.noteBuildFallback()
        return nil
    }

    /// Notes written during the plan build, saved once the plan exists.
    static var pendingSetupNotes: [RunPlanV2NoteItem] = []

    static func flushSetupNotes() async {
        let notes = pendingSetupNotes
        pendingSetupNotes = []
        let today = RunPlanV2Date.todayKey()
        let items = notes.filter { $0.local_date >= today }
        guard !items.isEmpty else { return }
        _ = try? await RunPlanV2Service.putNotes(RunPlanV2NotesRequest(today: today, source: "apple", notes: items, grade_summaries: []))
    }

    // MARK: Effort reason

    func effortReason(_ effort: RunPlanV2Effort, day: RunPlanV2Day?) async -> String? {
        guard let f = effort.features, let g = effort.guess else { return nil }
        let recorder = AppleCoachCallRecorder()
        guard let m = session(.small, tools: [], instructions: AppleCoachPrompt.instructions) else { return nil }
        var facts: [String] = []
        if f.hasHeartRate {
            if let z = f.avg_hr_zone { facts.append("average heart-rate zone \(z)") }
            if let p = f.peak_hr_zone { facts.append("peak zone \(p)") }
            if let d = f.hr_drift_pct { facts.append("heart-rate drift \(d)%") }
        } else {
            facts.append("no heart rate (judge from pace and time)")
        }
        if let p = f.pace_vs_predicted_pct { facts.append("pace \(abs(p))% \(p < 0 ? "faster" : "slower") than fitness predicts") }
        if let d = f.duration_s { facts.append("\(d / 60) minutes") }
        if let w = f.walk_fraction, w > 0.02 { facts.append("\(Int((w * 100).rounded()))% walking") }
        let prompt = """
        The runner just finished: \(day.map(AppleCoachPrompt.line) ?? effort.run_type ?? "a run").
        The app guessed it felt like \(g)/10 (\(effort.guess_label ?? "")) from: \(facts.joined(separator: ", ")).
        The app's reason: \(effort.reason ?? "none").
        Write ONE short sentence (under 20 words) saying why it likely felt that way. Use only the facts above. \
        No numbers that aren't above, no advice, no emoji.
        """
        do {
            let response = try await m.session.respond(to: prompt)
            let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            await recorder.upload(kind: .postRun, trigger: .afterRun, model: m.name, input: prompt, output: text,
                                  error: nil, dailyLimitHit: false, proposalIds: [])
            guard !text.isEmpty, text.count <= 180, !text.contains("\n") else { return nil }
            return text
        } catch {
            await handleFailure(error, recorder: recorder, kind: .postRun, trigger: .afterRun, model: m.name, input: prompt)
            return nil
        }
    }

    // MARK: Post-run summary

    func postRunSummary(day: RunPlanV2Day, grade: RunPlanV2Grade) async -> String? {
        let recorder = AppleCoachCallRecorder()
        guard let m = session(.small, tools: [], instructions: AppleCoachPrompt.instructions) else { return nil }
        // Each part is a 0-100 score, never a percent of the distance; a part
        // that wasn't scored is said so (it used to read as 0, and the model
        // turned completion 80 into "20% of today's goal").
        func part(_ v: Int?) -> String { v.map { "\($0) out of 100" } ?? "not scored" }
        let prompt = """
        The runner just finished: \(AppleCoachPrompt.line(day))
        Overall grade \(grade.score.map { "\($0) out of 100" } ?? "not graded"). Parts: completion \(part(grade.completion)) \
        (full marks = within a fifth of the planned distance, longer or shorter), on target \(part(grade.on_target)), \
        consistency \(part(grade.consistency)). The app's summary: \(grade.summary ?? "none").
        Write Flamey's two-sentence summary of how the run went against the plan. \
        Use only numbers that appear above, copied exactly; never work out new ones.
        """
        do {
            let response = try await m.session.respond(to: prompt)
            var text = String(response.content.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600))
            // A number the facts don't contain is invented ("2.00 mi" for a
            // 1.26 mi run): keep the app's template summary instead.
            if !AppleCoachPrompt.numbersAreGrounded(text, in: prompt) { text = "" }
            if let key = day.local_date, !text.isEmpty {
                _ = try? await RunPlanV2Service.putNotes(RunPlanV2NotesRequest(
                    today: RunPlanV2Date.todayKey(), source: "apple", notes: [],
                    grade_summaries: [RunPlanV2SummaryItem(local_date: key, summary: text)]))
            }
            await recorder.upload(kind: .postRun, trigger: .afterRun, model: m.name, input: prompt, output: text,
                                  error: nil, dailyLimitHit: false, proposalIds: [])
            return text.isEmpty ? nil : text
        } catch {
            await handleFailure(error, recorder: recorder, kind: .postRun, trigger: .afterRun, model: m.name, input: prompt)
            return nil
        }
    }
}

// MARK: - The cloud model (iOS 27)

#if compiler(>=6.4)
/// One shared `PrivateCloudComputeLanguageModel` (Apple: create once and
/// share; creating it runs an authentication check).
@available(iOS 27.0, *)
@MainActor
final class AppleCloudModel {
    static let shared = AppleCloudModel()
    let model = PrivateCloudComputeLanguageModel()

    var isAvailable: Bool {
        if case .available = model.availability { return !model.quotaUsage.isLimitReached }
        return false
    }

    var limitIncreaseAvailable: Bool { model.quotaUsage.limitIncreaseSuggestion != nil }

    func showLimitIncrease() { model.quotaUsage.limitIncreaseSuggestion?.show() }
}
#endif

#endif
