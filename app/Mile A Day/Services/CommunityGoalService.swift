import Foundation
import Observation

/// `GET /users/:id/community-goal`. `goal` is nil between goals.
struct CommunityGoalResponse: Codable {
    let goal: CommunityGoal?
    let my_miles: Double
    let my_days: Int
}

struct CommunityGoal: Codable {
    let goal_id: String
    let title: String
    let description: String
    let target_miles: Double
    let starts_on: String
    let ends_on: String
    let days_left: Int
    /// `upcoming`, `active`, `counting` or `ended`. A plain string so a future
    /// state can't fail the decode; `phase` reads anything unknown as ended.
    let state: String
    let total_miles: Double
    let walkers: Int
    /// People who added miles on their own today. Optional: older servers
    /// don't send it, and it's null outside an active goal.
    let walkers_today: Int?
    let percent: Int
    let checkpoints: [Checkpoint]
    let rewards: [Reward]
    let pace: Pace?
    /// Day by day, oldest first. Optional: older servers don't send it.
    let daily: [Day]?

    /// One goal day: what was added, the running total at its end, and
    /// where a steady pace would have had the total by then.
    struct Day: Codable, Identifiable {
        let day: String
        let miles: Double
        let total: Double
        let on_pace: Double

        var id: String { day }
        /// Ahead (+) or behind (−) of a steady pace at the day's end.
        var gap: Double { total - on_pace }
    }

    struct Checkpoint: Codable, Identifiable {
        let percent: Int
        let name: String
        let fact: String
        let reached: Bool

        var id: Int { percent }
    }

    struct Reward: Codable, Identifiable {
        let days: Int
        let badge_id: String
        let item_id: String?
        let name: String
        let earned: Bool
        var rarity: String? = nil
        /// What this tier asked for at launch, when it has since been made
        /// easier. Display only: `days` is what counts.
        var was_days: Int? = nil

        var id: String { badge_id }

        /// The launch requirement, only when it was higher than today's.
        var easedFrom: Int? {
            guard let was_days, was_days > days else { return nil }
            return was_days
        }

        /// "1 day", "15 days".
        static func dayCount(_ n: Int) -> String {
            n == 1 ? String(localized: "1 day") : String(localized: "\(n) days")
        }
    }

    /// Nil unless the goal is running.
    struct Pace: Codable {
        let status: String
        let miles_per_day_needed: Int
        let needs_more_walkers: Bool
        /// Where today's rate ends up. Nil in the first days of a goal.
        let projected_miles: Int?
        /// "2026-12-26", when the rate reaches the target.
        let projected_finish: String?
        /// More people at the average rate who would close the gap.
        let walkers_needed: Int?
    }

    enum Phase { case upcoming, active, counting, ended }

    var phase: Phase {
        switch state {
        case "upcoming": return .upcoming
        case "active": return .active
        case "counting": return .counting
        default: return .ended
        }
    }

    private static let dayParser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let dayLabel: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()

    /// "Dec 1"
    var startLabel: String {
        Self.dayParser.date(from: starts_on).map(Self.dayLabel.string(from:)) ?? starts_on
    }

    var reachedTarget: Bool { percent >= 100 }

    /// The one line every surface uses for where the goal stands.
    var statusLine: String {
        switch phase {
        case .upcoming: return "Starts \(startLabel)"
        case .active: return days_left == 1 ? "Last day" : "\(days_left) days left"
        case .counting: return "Final count in progress"
        case .ended: return reachedTarget ? "We made it" : "We got \(percent)% of the way"
        }
    }

    var needsMoreWalkers: Bool { pace?.needs_more_walkers == true }

    /// The estimate when there is one (it judges against the end date),
    /// else the server's projection.
    var onPace: Bool { onPace(now: Date()) }

    func onPace(now: Date) -> Bool {
        if let finish = estimatedFinish(now: now), let end = localDay(ends_on) {
            return finish < end.addingTimeInterval(86_400)
        }
        return (pace?.projected_miles).map { Double($0) >= target_miles } ?? false
    }

    /// A goal day ("2026-12-01") as the start of that day on THIS phone, which
    /// is how the server counts it (each person's miles land on their local day).
    private func localDay(_ day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// When the group reaches the target at the rate it has kept since the
    /// start: total ÷ time elapsed, counted to the minute, so it moves with
    /// every refresh and through the day. Nil before a full day has passed
    /// (one person's walk swings the rate) or outside a running goal.
    func estimatedFinish(now: Date = Date()) -> Date? {
        guard phase == .active, !reachedTarget, total_miles > 0,
              let start = localDay(starts_on) else { return nil }
        let elapsedDays = now.timeIntervalSince(start) / 86_400
        guard elapsedDays >= 1 else { return nil }
        let perDay = total_miles / elapsedDays
        let daysToGo = (target_miles - total_miles) / perDay
        guard daysToGo.isFinite, daysToGo < 3_650 else { return nil }
        return now.addingTimeInterval(daysToGo * 86_400)
    }

    /// Where a steady pace puts the total right now: the target × the share of
    /// the goal's time gone by, counted to the minute on this phone's clock
    /// (the end is the close of `ends_on`), so the mark climbs through the
    /// day. Nil outside a running goal or once the target is reached.
    func onPaceMiles(now: Date = Date()) -> Double? {
        guard phase == .active, !reachedTarget,
              let start = localDay(starts_on),
              let lastDay = localDay(ends_on),
              let end = Calendar.current.date(byAdding: .day, value: 1, to: lastDay),
              end > start else { return nil }
        let share = min(1, max(0, now.timeIntervalSince(start) / end.timeIntervalSince(start)))
        return target_miles * share
    }

    /// What it takes to be on pace by midnight tonight (this phone's
    /// midnight, or the goal's end if sooner).
    func todayTargetLine(now: Date = Date()) -> String? {
        guard phase == .active, !reachedTarget,
              let start = localDay(starts_on),
              let lastDay = localDay(ends_on),
              let end = Calendar.current.date(byAdding: .day, value: 1, to: lastDay),
              let midnight = Calendar.current.date(byAdding: .day, value: 1,
                                                    to: Calendar.current.startOfDay(for: now)),
              end > start else { return nil }
        let share = min(1, max(0, min(midnight, end).timeIntervalSince(start) / end.timeIntervalSince(start)))
        let mark = target_miles * share
        let markText = CommunityGoalCopy.whole(mark)
        let needed = mark - total_miles
        guard needed > 0 else { return String(localized: "On pace by midnight: \(markText) (already there)") }
        return String(localized: "On pace by midnight: \(markText) (\(CommunityGoalCopy.wholeUp(needed)) more today)")
    }

    /// The days to list, newest first, up to this phone's today (someone
    /// ahead of UTC can already be on tomorrow).
    func pastDays(now: Date = Date()) -> [Day] {
        let today = Self.localToday(now)
        return (daily ?? []).filter { $0.day <= today }.reversed()
    }

    /// This phone's date as a goal day string ("2026-12-03").
    static func localToday(_ now: Date = Date()) -> String {
        dayParser.string(from: localMidnightAsUTC(now))
    }

    /// This phone's calendar date, expressed for the UTC `dayParser`.
    private static func localMidnightAsUTC(_ date: Date) -> Date {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        return utc.date(from: c) ?? date
    }

    /// "Dec 3" for a goal day string.
    func dayLabel(_ day: String) -> String {
        Self.dayParser.date(from: day).map(Self.dayLabel.string(from:)) ?? day
    }

    /// RIGHT NOW: "On pace right now: 172 mi (we're 6 mi behind)". Paired
    /// with `todayTargetLine` (BY MIDNIGHT), so each line names its moment;
    /// unlabelled, "5 behind" beside "13 more today" read as a contradiction.
    func onPaceLine(now: Date = Date()) -> String? {
        guard let mark = onPaceMiles(now: now) else { return nil }
        let markText = CommunityGoalCopy.whole(mark)
        let gap = total_miles - mark
        if abs(gap) < 1 { return String(localized: "On pace right now: \(markText) (we're right on it)") }
        return gap < 0
            ? String(localized: "On pace right now: \(markText) (we're \(CommunityGoalCopy.wholeUp(-gap)) behind)")
            : String(localized: "On pace right now: \(markText) (we're \(CommunityGoalCopy.whole(gap)) ahead)")
    }

    /// "Dec 26" — local, unlike `dayLabel` (goal days are calendar strings).
    private static let estimateLabel: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()

    /// The estimated finish, and whether that beats the end. Nil when it's
    /// too early to say.
    var paceLine: String? { paceLine(now: Date()) }

    func paceLine(now: Date) -> String? {
        if let finish = estimatedFinish(now: now) {
            let day = Self.estimateLabel.string(from: finish)
            if onPace(now: now) { return String(localized: "Estimated finish: \(day)") }
            let end = localDay(ends_on).map(Self.estimateLabel.string(from:)) ?? ends_on
            return String(localized: "Estimated finish: \(day) (goal ends \(end))")
        }
        guard phase == .active, !reachedTarget, let projected = pace?.projected_miles else { return nil }
        if onPace {
            let day = pace?.projected_finish.flatMap(Self.dayParser.date(from:)).map(Self.dayLabel.string(from:))
            return day.map { "On pace to finish by \($0)" } ?? "On pace to finish"
        }
        let short = target_miles - Double(projected)
        return "At this pace: \(CommunityGoalCopy.whole(Double(projected))), \(CommunityGoalCopy.whole(short)) short"
    }

    /// Fewer than this reads as an empty room, so the line waits.
    static let walkingTodayMinimum = 3

    /// "214 walked or ran today". Nil until enough people have, so it never looks quiet.
    var walkingTodayLine: String? {
        guard phase == .active, let n = walkers_today, n >= Self.walkingTodayMinimum else { return nil }
        return "\(n.formatted()) walked or ran today"
    }

    /// How many more people, each adding what the average walker does,
    /// would close the gap to the target: from the same live rate as
    /// `estimatedFinish` (the server's count judged a part-day as whole,
    /// which read "33 more people" when about 3 would do). Nil when on time
    /// or too early to say.
    func walkersNeeded(now: Date = Date()) -> Int? {
        guard estimatedFinish(now: now) != nil, !onPace(now: now), walkers > 0,
              let start = localDay(starts_on),
              let lastDay = localDay(ends_on),
              let end = Calendar.current.date(byAdding: .day, value: 1, to: lastDay) else { return nil }
        let perDay = total_miles / (now.timeIntervalSince(start) / 86_400)
        let daysLeft = end.timeIntervalSince(now) / 86_400
        guard daysLeft > 0, perDay > 0 else { return nil }
        let short = (target_miles - total_miles) / daysLeft - perDay
        guard short > 0 else { return nil }
        return max(1, Int((short / (perDay / Double(walkers))).rounded(.up)))
    }

    /// How to get there sooner. Nil once it's no longer in anyone's hands.
    var inviteLine: String? {
        switch phase {
        case .upcoming: return "More people, more miles. Bring a friend."
        case .active where !reachedTarget:
            if !onPace, let needed = walkersNeeded() ?? pace?.walkers_needed {
                return needed == 1 ? "1 more person gets us there" : "\(needed) more people get us there"
            }
            return "Every friend who joins gets us there sooner"
        default: return nil
        }
    }

    /// The next tier still ahead of someone with this many days.
    func nextReward(days: Int) -> Reward? { rewards.first { !$0.earned && days < $0.days } }

    /// Some tier asks for fewer days than it did at launch.
    var rewardsEased: Bool { rewards.contains { $0.easedFrom != nil } }

    /// The next checkpoint ahead, or nil once they've all been reached.
    var nextCheckpoint: Checkpoint? { checkpoints.first { !$0.reached } }
}

/// Loads and caches the community goal. Snapshotted per user, so its card has
/// real content on a cold launch instead of popping in a second later.
@MainActor
@Observable
final class CommunityGoalService {
    static let shared = CommunityGoalService()

    private(set) var current: CommunityGoalResponse?

    @ObservationIgnored private let snapshotKey = "communityGoalSnapshotV1"
    @ObservationIgnored private let snapshotUserKey = "communityGoalSnapshotUserV1"
    @ObservationIgnored private var lastLoadedAt: Date?
    @ObservationIgnored private var isLoading = false

    private var userId: String? { UserDefaults.standard.string(forKey: "backendUserId") }

    private init() {
        let defaults = UserDefaults.standard
        guard let userId, defaults.string(forKey: snapshotUserKey) == userId,
              let data = defaults.data(forKey: snapshotKey) else { return }
        current = try? JSONDecoder().decode(CommunityGoalResponse.self, from: data)
    }

    /// Safe to call from every appearance: totals only change every 10 minutes.
    func refreshIfStale(maxAge: TimeInterval = 300) async {
        if let lastLoadedAt, Date().timeIntervalSince(lastLoadedAt) < maxAge { return }
        await refresh()
    }

    func refresh() async {
        guard !isLoading, let userId, !userId.isEmpty, TokenStore.hasTokens else { return }
        isLoading = true
        defer { isLoading = false }
        // A failed read keeps what's on screen: the goal is never urgent.
        guard let response: CommunityGoalResponse = try? await APIClient.fancyFetch(
            endpoint: "/users/\(userId)/community-goal",
            responseType: CommunityGoalResponse.self
        ) else { return }
        current = response
        lastLoadedAt = Date()
        if let data = try? JSONEncoder().encode(response) {
            UserDefaults.standard.set(data, forKey: snapshotKey)
            UserDefaults.standard.set(userId, forKey: snapshotUserKey)
        }
    }
}
