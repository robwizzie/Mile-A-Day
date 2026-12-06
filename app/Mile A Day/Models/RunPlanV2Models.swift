import Foundation
import os

// Run Plans v2 (Mile A Day+) — the wire types for `/run-plans/*`.
//
// Contract: plan server `mad-run-plans-api` (v1.0, Nov 25 2026). Keys are the
// server's snake_case, like every other DTO here. Decoding is deliberately
// lenient: every field is optional or defaulted, numbers also decode from
// numeric strings (node-pg sends `numeric` as "2.50"), and enums are carried
// as raw strings with a typed accessor that maps unknown values to the
// contract's fallback (unknown day kind = easy, unknown proposal kind =
// adjust). A field the server adds or reshapes later degrades one row
// instead of failing the screen.
//
// These names are shared with the live run coach and the Watch work: add
// fields and types, never rename.

// MARK: - Lenient scalars

/// A Double that also decodes from a numeric string and treats a missing key
/// or null as nil. Encodes nil as `null` (the contract's "always present").
@propertyWrapper
struct RunPlanV2Number: Codable, Equatable, Hashable, Sendable {
    var wrappedValue: Double?

    init(wrappedValue: Double?) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            wrappedValue = nil
        } else if let d = try? c.decode(Double.self) {
            wrappedValue = d.isFinite ? d : nil
        } else if let s = try? c.decode(String.self) {
            wrappedValue = Double(s.trimmingCharacters(in: .whitespaces))
        } else {
            wrappedValue = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if let wrappedValue, wrappedValue.isFinite { try c.encode(wrappedValue) } else { try c.encodeNil() }
    }
}

/// An Int that also decodes from a Double (rounded) or a numeric string.
@propertyWrapper
struct RunPlanV2Int: Codable, Equatable, Hashable, Sendable {
    var wrappedValue: Int?

    init(wrappedValue: Int?) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            wrappedValue = nil
        } else if let i = try? c.decode(Int.self) {
            wrappedValue = i
        } else if let d = try? c.decode(Double.self), d.isFinite, abs(d) < 1e12 {
            wrappedValue = Int(d.rounded())
        } else if let s = try? c.decode(String.self), let d = Double(s.trimmingCharacters(in: .whitespaces)),
                  d.isFinite, abs(d) < 1e12 {
            wrappedValue = Int(d.rounded())
        } else {
            wrappedValue = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if let wrappedValue { try c.encode(wrappedValue) } else { try c.encodeNil() }
    }
}

/// A Bool that tolerates 0/1 and "true"/"false"; missing = nil.
@propertyWrapper
struct RunPlanV2Bool: Codable, Equatable, Hashable, Sendable {
    var wrappedValue: Bool?

    init(wrappedValue: Bool?) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            wrappedValue = nil
        } else if let b = try? c.decode(Bool.self) {
            wrappedValue = b
        } else if let i = try? c.decode(Int.self) {
            wrappedValue = i != 0
        } else if let s = try? c.decode(String.self) {
            wrappedValue = ["true", "1", "yes"].contains(s.lowercased())
        } else {
            wrappedValue = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if let wrappedValue { try c.encode(wrappedValue) } else { try c.encodeNil() }
    }
}

/// An array that decodes a missing key, null, or a malformed value as `[]`,
/// and skips elements that fail to decode instead of failing the whole list.
@propertyWrapper
struct RunPlanV2List<Element: Codable & Equatable & Hashable & Sendable>: Codable, Equatable, Hashable, Sendable {
    var wrappedValue: [Element] = []

    init(wrappedValue: [Element]) { self.wrappedValue = wrappedValue }

    private struct Skip: Decodable {}

    init(from decoder: Decoder) throws {
        guard var list = try? decoder.unkeyedContainer() else {
            wrappedValue = []
            return
        }
        var out: [Element] = []
        while !list.isAtEnd {
            if let item = try? list.decode(Element.self) {
                out.append(item)
            } else if (try? list.decode(Skip.self)) == nil {
                // Neither decoded: the container can't advance. Stop rather than loop.
                break
            }
        }
        wrappedValue = out
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(wrappedValue)
    }
}

extension KeyedDecodingContainer {
    /// A missing key is nil, not a `keyNotFound`.
    func decode(_ type: RunPlanV2Number.Type, forKey key: Key) throws -> RunPlanV2Number {
        (try? decodeIfPresent(type, forKey: key)) ?? RunPlanV2Number(wrappedValue: nil)
    }

    func decode(_ type: RunPlanV2Int.Type, forKey key: Key) throws -> RunPlanV2Int {
        (try? decodeIfPresent(type, forKey: key)) ?? RunPlanV2Int(wrappedValue: nil)
    }

    func decode(_ type: RunPlanV2Bool.Type, forKey key: Key) throws -> RunPlanV2Bool {
        (try? decodeIfPresent(type, forKey: key)) ?? RunPlanV2Bool(wrappedValue: nil)
    }

    func decode<E>(_ type: RunPlanV2List<E>.Type, forKey key: Key) throws -> RunPlanV2List<E> {
        (try? decodeIfPresent(type, forKey: key)) ?? RunPlanV2List(wrappedValue: [])
    }
}

// MARK: - Dates

/// The phone's local calendar day as the contract's `"YYYY-MM-DD"`. Always
/// Gregorian + POSIX so a Buddhist/Japanese calendar setting can't send a
/// year the server rejects as `invalid_today`.
enum RunPlanV2Date {
    private static let lock = OSAllocatedUnfairLock()
    private static var cached: (DateFormatter, String)?

    private static func formatter() -> DateFormatter {
        let tz = TimeZone.current
        lock.lock(); defer { lock.unlock() }
        if let (f, id) = cached, id == tz.identifier { return f }
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd"
        cached = (f, tz.identifier)
        return f
    }

    static func todayKey(_ now: Date = Date()) -> String { formatter().string(from: now) }
    static func key(for date: Date) -> String { formatter().string(from: date) }
    /// Local midnight of the key's day.
    static func date(from key: String) -> Date? { formatter().date(from: key) }

    static func addingDays(_ days: Int, to key: String) -> String? {
        guard let d = date(from: key) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        return cal.date(byAdding: .day, value: days, to: d).map(self.key(for:))
    }

    /// ISO-8601 UTC with milliseconds, like the server's timestamps.
    static func timestamp(_ date: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: date)
    }

    static func parseTimestamp(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

// MARK: - Enums (typed views over raw strings)

enum RunPlanV2GoalType: String, Codable, CaseIterable, Sendable {
    case distanceTime = "distance_time"
    case justImprove = "just_improve"
    case burnCalories = "burn_calories"
}

enum RunPlanV2GoalDistance: String, Codable, CaseIterable, Sendable {
    case mile, fiveK = "5k", tenK = "10k", half, marathon, custom

    /// Race distance in miles (custom: nil, the goal carries `distance_mi`).
    var miles: Double? {
        switch self {
        case .mile: return 1.0
        case .fiveK: return 3.11
        case .tenK: return 6.21
        case .half: return 13.11
        case .marathon: return 26.22
        case .custom: return nil
        }
    }
}

/// 1 Easy does it · 2 Steady · 3 Push · 4 All in.
enum RunPlanV2Difficulty: Int, Codable, CaseIterable, Sendable {
    case easy = 1, steady = 2, push = 3, allIn = 4
}

enum RunPlanV2WalkMode: String, Codable, CaseIterable, Sendable {
    case builtIn = "built_in"
    case fixed
    case flexible
}

enum RunPlanV2DayKind: String, Codable, CaseIterable, Sendable {
    case easy, long, tempo, intervals, race, calibration, walk

    /// Contract: unknown day kinds are treated as `easy`.
    init(raw: String?) { self = raw.flatMap(RunPlanV2DayKind.init(rawValue:)) ?? .easy }

    var isRun: Bool { self != .walk }
    /// The shoe slot this kind draws from (`shoe_assignments` key). Walk
    /// days have none (contract, Nov 25 evening: walk days never get a shoe).
    var shoeRunType: RunPlanV2ShoeRunType? {
        switch self {
        case .easy, .calibration: return .easy
        case .long: return .long
        case .tempo: return .tempo
        case .intervals: return .intervals
        case .race: return .race
        case .walk: return nil
        }
    }
}

enum RunPlanV2SegmentKind: String, Codable, CaseIterable, Sendable {
    case warmup, steady, work, recover, cooldown, walk

    init(raw: String?) { self = raw.flatMap(RunPlanV2SegmentKind.init(rawValue:)) ?? .steady }
}

enum RunPlanV2Phase: String, Codable, CaseIterable, Sendable {
    case base, build, peak, taper, race, rolling, cutback
    case returning = "return"
}

enum RunPlanV2DayStatus: String, Codable, CaseIterable, Sendable {
    case planned, today, done, partial, missed
    case walkDone = "walk_done"

    init(raw: String?) { self = raw.flatMap(RunPlanV2DayStatus.init(rawValue:)) ?? .planned }

    var isComplete: Bool { self == .done || self == .walkDone }
}

enum RunPlanV2ProposalSource: String, Codable, CaseIterable, Sendable {
    case formula, apple, anthropic, overseer
    case userClaude = "user_claude"
    case user
}

enum RunPlanV2ProposalStatus: String, Codable, CaseIterable, Sendable {
    case pending
    /// "Apply after today's run".
    case scheduled
    case applied, declined, superseded, undone, expired

    init(raw: String?) { self = raw.flatMap(RunPlanV2ProposalStatus.init(rawValue:)) ?? .pending }
}

enum RunPlanV2ProposalKind: String, Codable, CaseIterable, Sendable {
    case adjust
    case missedRun = "missed_run"
    case returnFromBreak = "return_from_break"
    case paceUpdate = "pace_update"
    case checkin
    case walkDayEarned = "walk_day_earned"
    case walkDayNeeded = "walk_day_needed"
    case postRun = "post_run"
    case weeklyReview = "weekly_review"
    case planBuild = "plan_build"
    /// The primary goal was reached: make the secondary the primary
    /// (`plan_patch.goals`).
    case goalPromotion = "goal_promotion"
    /// A run rated much harder than guessed: a lighter next hard day.
    case effortFatigue = "effort_fatigue"
    /// Runs keep feeling easier than guessed: paces 3% faster.
    case effortProgression = "effort_progression"
    /// Flexible plan: the runner picked one of today's options (applied at
    /// once), or the coach suggested one (pending).
    case flexPick = "flex_pick"

    /// Contract: unknown proposal kinds are treated as `adjust`.
    init(raw: String?) { self = raw.flatMap(RunPlanV2ProposalKind.init(rawValue:)) ?? .adjust }
}

enum RunPlanV2AIMode: String, Codable, CaseIterable, Sendable {
    case off, apple, anthropic
}

/// `ai.effective`: the provider the app must use now.
enum RunPlanV2Effective: String, Codable, CaseIterable, Sendable {
    /// Use Apple's model if this phone supports it, else the formula plan.
    case apple
    /// The server runs Claude; just call `/coach/anthropic`.
    case anthropic
    case formula
}

enum RunPlanV2AICallKind: String, Codable, CaseIterable, Sendable {
    case planBuild = "plan_build"
    case adjust, checkin, chat, notes
    case postRun = "post_run"
    case weeklyReview = "weekly_review"
}

enum RunPlanV2AICallTrigger: String, Codable, CaseIterable, Sendable {
    case afterRun = "after_run"
    case firstOpen = "first_open"
    case nightly, checkin, chat, setup
}

enum RunPlanV2ShoeRunType: String, Codable, CaseIterable, Sendable {
    /// `walk` is kept only so old cached plans decode: the server ignores a
    /// sent `walk` key and always serves it as null. Never assign or send it.
    case easy, long, tempo, intervals, race, walk

    /// The run types a shoe can be assigned to (everything but `walk`).
    static let runTypes: [RunPlanV2ShoeRunType] = [.easy, .long, .tempo, .intervals, .race]
}

/// `goal.role`.
enum RunPlanV2GoalRole: String, Codable, CaseIterable, Sendable {
    case primary, secondary
}

/// `estimate.limiter`: what stands between now and the goal.
enum RunPlanV2Limiter: String, Codable, CaseIterable, Sendable {
    case speed, endurance
}

/// `estimate.feasibility` (dated goals only).
enum RunPlanV2Feasibility: String, Codable, CaseIterable, Sendable {
    case onTrack = "on_track"
    case stretch, unlikely, achieved
}

/// `effort_type`: the calibration bucket of a run type.
enum RunPlanV2EffortType: String, Codable, CaseIterable, Sendable {
    case easy, long, quality

    init(kind: RunPlanV2DayKind) {
        switch kind {
        case .long: self = .long
        case .tempo, .intervals, .race, .calibration: self = .quality
        case .easy, .walk: self = .easy
        }
    }
}

enum RunPlanV2ScoreBy: String, Codable, CaseIterable, Sendable {
    case pace, hr
    case paceAndHR = "pace_and_hr"
    case effort

    init(raw: String?) { self = raw.flatMap(RunPlanV2ScoreBy.init(rawValue:)) ?? .effort }
}

// MARK: - Status / AI settings (§1)

struct RunPlanV2AI: Codable, Equatable, Hashable, Sendable {
    var ai_mode: String?
    @RunPlanV2Bool var global_enabled: Bool? = nil
    var effective: String?
    /// global_off | user_opt_out | anthropic_not_configured | anthropic_budget_exhausted
    /// | anthropic_consent_required | not_plus
    var reason: String?
    var anthropic_consent_at: String?
    @RunPlanV2Bool var user_opt_out: Bool? = nil

    var mode: RunPlanV2AIMode { ai_mode.flatMap(RunPlanV2AIMode.init(rawValue:)) ?? .apple }
    var effectiveProvider: RunPlanV2Effective {
        effective.flatMap(RunPlanV2Effective.init(rawValue:)) ?? .formula
    }
    var optedOut: Bool { user_opt_out ?? false }
    var hasAnthropicConsent: Bool { !(anthropic_consent_at ?? "").isEmpty }
    var needsAnthropicConsent: Bool {
        mode == .anthropic && reason == "anthropic_consent_required"
    }

    static let formulaOnly = RunPlanV2AI(ai_mode: "off", global_enabled: false, effective: "formula",
                                         reason: nil, anthropic_consent_at: nil, user_opt_out: false)
}

struct RunPlanV2Status: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Bool var plus: Bool? = nil
    @RunPlanV2Bool var has_plan: Bool? = nil
    var plan_id: String?
    var ai: RunPlanV2AI?
    var fitness_profile_at: String?
    @RunPlanV2Int var pending_proposals: Int? = nil

    var isPlus: Bool { plus ?? false }
    var hasPlan: Bool { has_plan ?? false }
}

// MARK: - Fitness profile (§2)

struct RunPlanV2Zone: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Int var zone: Int? = nil
    @RunPlanV2Int var low: Int? = nil
    @RunPlanV2Int var high: Int? = nil

    init(zone: Int, low: Int, high: Int) {
        self.zone = zone
        self.low = low
        self.high = high
    }
}

struct RunPlanV2BestEffort: Codable, Equatable, Hashable, Sendable {
    /// mile | 5k | 10k | half | marathon (goal distance keys)
    var distance: String?
    @RunPlanV2Int var seconds: Int? = nil
    var date: String?
    @RunPlanV2Bool var indoor: Bool? = nil
    /// A near-maximal test (contract v3 §1): real fast efforts are sent and
    /// flagged, never dropped as implausible; the server weights them.
    @RunPlanV2Bool var all_out: Bool? = nil

    init(distance: String, seconds: Int, date: String?, indoor: Bool?, allOut: Bool? = nil) {
        self.distance = distance
        self.seconds = seconds
        self.date = date
        self.indoor = indoor
        self.all_out = allOut
    }
}

/// A 60-day baseline (contract v3 §1): mean and standard deviation.
struct RunPlanV2Baseline: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Number var mean: Double? = nil
    @RunPlanV2Number var sd: Double? = nil

    init(mean: Double, sd: Double) {
        self.mean = mean
        self.sd = sd
    }
}

struct RunPlanV2RaceEstimates: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Int var mile_s: Int? = nil
    @RunPlanV2Int var five_k_s: Int? = nil
    @RunPlanV2Int var ten_k_s: Int? = nil
    @RunPlanV2Int var half_s: Int? = nil
    @RunPlanV2Int var marathon_s: Int? = nil

    enum CodingKeys: String, CodingKey {
        case mile_s
        case five_k_s = "5k_s"
        case ten_k_s = "10k_s"
        case half_s, marathon_s
    }

    init(mile_s: Int? = nil, five_k_s: Int? = nil, ten_k_s: Int? = nil, half_s: Int? = nil, marathon_s: Int? = nil) {
        self.mile_s = mile_s
        self.five_k_s = five_k_s
        self.ten_k_s = ten_k_s
        self.half_s = half_s
        self.marathon_s = marathon_s
    }

    func seconds(for distance: RunPlanV2GoalDistance) -> Int? {
        switch distance {
        case .mile: return mile_s
        case .fiveK: return five_k_s
        case .tenK: return ten_k_s
        case .half: return half_s
        case .marathon: return marathon_s
        case .custom: return nil
        }
    }
}

struct RunPlanV2SteadySegments: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Int var count: Int? = nil
    @RunPlanV2Int var minutes: Int? = nil
    @RunPlanV2Int var median_pace_s: Int? = nil
    @RunPlanV2Int var median_hr: Int? = nil
    @RunPlanV2Number var cardiac_drift_pct: Double? = nil
    @RunPlanV2Int var longest_steady_min: Int? = nil

    init(count: Int?, minutes: Int?, median_pace_s: Int?, median_hr: Int?,
         cardiac_drift_pct: Double?, longest_steady_min: Int?) {
        self.count = count
        self.minutes = minutes
        self.median_pace_s = median_pace_s
        self.median_hr = median_hr
        self.cardiac_drift_pct = cardiac_drift_pct
        self.longest_steady_min = longest_steady_min
    }
}

struct RunPlanV2RunWalk: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Number var walk_break_runs_fraction: Double? = nil
    @RunPlanV2Int var typical_run_s: Int? = nil
    @RunPlanV2Int var typical_walk_s: Int? = nil

    init(walk_break_runs_fraction: Double?, typical_run_s: Int?, typical_walk_s: Int?) {
        self.walk_break_runs_fraction = walk_break_runs_fraction
        self.typical_run_s = typical_run_s
        self.typical_walk_s = typical_walk_s
    }
}

/// The compact profile the phone computes from the last 100 runs
/// (`RunFitnessAnalyzer`). Raw samples never leave the phone.
struct RunPlanV2FitnessProfile: Codable, Equatable, Hashable, Sendable {
    var today: String?
    var computed_at: String?
    @RunPlanV2Int var runs_analyzed: Int? = nil
    var first_run_date: String?
    @RunPlanV2Number var total_miles: Double? = nil
    @RunPlanV2Number var weekly_miles_4w: Double? = nil
    @RunPlanV2List var weekly_miles_by_week: [Double] = []
    @RunPlanV2Number var longest_run_30d_mi: Double? = nil
    @RunPlanV2Number var longest_run_mi: Double? = nil
    @RunPlanV2Number var treadmill_fraction: Double? = nil
    @RunPlanV2Bool var has_hr: Bool? = nil
    @RunPlanV2Int var max_hr: Int? = nil
    /// observed | tanaka
    var max_hr_source: String?
    @RunPlanV2Int var resting_hr: Int? = nil
    /// Oldest first; null entries are days with no reading.
    var resting_hr_7d: [Int?]?
    var hrv_7d_ms: [Int?]?
    @RunPlanV2Int var hrv_baseline_ms: Int? = nil
    @RunPlanV2Int var lthr: Int? = nil
    @RunPlanV2List var zones: [RunPlanV2Zone] = []
    /// lthr | hrr | hrmax | nil (no HR: effort cues only)
    var zone_method: String?
    @RunPlanV2Number var vdot: Double? = nil
    @RunPlanV2Number var critical_speed_mps: Double? = nil
    @RunPlanV2Int var zone2_pace_s: Int? = nil
    @RunPlanV2Int var zone2_hr: Int? = nil
    @RunPlanV2Int var easy_pace_s: Int? = nil
    @RunPlanV2List var best_efforts: [RunPlanV2BestEffort] = []
    var race_estimates: RunPlanV2RaceEstimates?
    var steady_segments: RunPlanV2SteadySegments?
    var run_walk: RunPlanV2RunWalk?
    @RunPlanV2Int var typical_run_hour: Int? = nil
    @RunPlanV2Int var age: Int? = nil
    /// new | novice | intermediate | experienced (the server re-derives it)
    var experience: String?
    @RunPlanV2Bool var calibration_needed: Bool? = nil
    /// mile_tt_talk_test | 3k | 5k | lthr_30min
    var calibration_kind: String?

    // Contract v3 §1 (Nov 29 2026). All optional; older servers ignore them.
    /// Every running workout ever (the all-history totals pass).
    @RunPlanV2Number var lifetime_miles: Double? = nil
    @RunPlanV2Int var lifetime_runs: Int? = nil
    /// What `total_miles` always was: the analysed window's sum.
    @RunPlanV2Number var runs_window_miles: Double? = nil
    /// max(4-week mean, 4-week median, mean of the best 3 of the last 6 weeks).
    @RunPlanV2Number var chronic_weekly_mi: Double? = nil
    /// Last six 7-day weeks ending today, oldest first.
    var weekly_miles_6w: [Double]? = nil
    @RunPlanV2Number var vo2max: Double? = nil
    var vo2max_date: String? = nil
    var resting_hr_60d: RunPlanV2Baseline? = nil
    var hrv_60d: RunPlanV2Baseline? = nil
    @RunPlanV2Int var lthr_estimate: Int? = nil
    @RunPlanV2Int var cadence_running_spm: Int? = nil
    /// Median speed with HR in zone 2, minutes 10-30 of a run.
    @RunPlanV2Number var zone2_speed_mps: Double? = nil
    /// Running speed in the FIRST MILE of a zone-2 run (minutes 3–15, HR not
    /// over zone 2, upper quartile over easy runs): seeds the plan run's
    /// start (`PlanRunClimb`). Phone-side.
    @RunPlanV2Number var zone2_start_speed_mps: Double? = nil
    /// Oldest first, one per night (nil = no data).
    var sleep_7d_h: [Double?]? = nil
    var respiratory_rate_7d: [Double?]? = nil
    /// °C against the 60-day baseline.
    var wrist_temp_delta_7d: [Double?]? = nil
    /// The HealthKit read-ask version the user has answered.
    @RunPlanV2Int var hk_access_version: Int? = nil

    init() {
        weekly_miles_by_week = []
        zones = []
        best_efforts = []
    }

    var hasHeartRate: Bool { has_hr ?? false }
    var needsCalibration: Bool { calibration_needed ?? false }
}

struct RunPlanV2FitnessProfileEnvelope: Codable, Equatable, Sendable {
    var profile: RunPlanV2FitnessProfile?
    var updated_at: String?
    /// PUT only: a new VDOT may produce a `pace_update` proposal.
    @RunPlanV2List var proposals: [RunPlanV2Proposal] = []
}

// MARK: - Plan (§3)

struct RunPlanV2Goal: Codable, Equatable, Hashable, Sendable {
    var type: String
    /// mile | 5k | 10k | half | marathon | custom (distance_time only)
    var distance: String?
    @RunPlanV2Number var distance_mi: Double? = nil
    @RunPlanV2Int var target_s: Int? = nil
    /// The server's estimate from the fitness profile (response only).
    @RunPlanV2Int var current_s: Int? = nil
    /// burn_calories only.
    @RunPlanV2Int var weekly_minutes: Int? = nil
    /// primary | secondary (nil on legacy extra goals: ignored).
    var role: String? = nil
    /// This goal's date; nil = as soon as possible.
    var target_date: String? = nil
    /// The server's estimate (response only, never sent).
    var estimate: RunPlanV2GoalEstimate? = nil

    init(type: RunPlanV2GoalType, distance: RunPlanV2GoalDistance? = nil, distanceMi: Double? = nil,
         targetSeconds: Int? = nil, weeklyMinutes: Int? = nil, role: RunPlanV2GoalRole? = nil,
         targetDate: String? = nil) {
        self.type = type.rawValue
        self.distance = distance?.rawValue
        self.distance_mi = distanceMi
        self.target_s = targetSeconds
        self.current_s = nil
        self.weekly_minutes = weeklyMinutes
        self.role = role?.rawValue
        self.target_date = targetDate
        self.estimate = nil
    }

    enum CodingKeys: String, CodingKey {
        case type, distance, distance_mi, target_s, current_s, weekly_minutes, role, target_date, estimate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? c.decodeIfPresent(String.self, forKey: .type)) ?? RunPlanV2GoalType.justImprove.rawValue
        distance = try? c.decodeIfPresent(String.self, forKey: .distance)
        _distance_mi = try c.decode(RunPlanV2Number.self, forKey: .distance_mi)
        _target_s = try c.decode(RunPlanV2Int.self, forKey: .target_s)
        _current_s = try c.decode(RunPlanV2Int.self, forKey: .current_s)
        _weekly_minutes = try c.decode(RunPlanV2Int.self, forKey: .weekly_minutes)
        role = try? c.decodeIfPresent(String.self, forKey: .role)
        target_date = try? c.decodeIfPresent(String.self, forKey: .target_date)
        estimate = try? c.decodeIfPresent(RunPlanV2GoalEstimate.self, forKey: .estimate)
    }

    /// Request bodies send only what the goal uses (no nulls for unused keys).
    /// A goal with a role always sends `target_date` (null = as soon as
    /// possible). The estimate is the server's and is never sent; the
    /// offline cache keeps it via `RunPlanV2GoalCache`.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(distance, forKey: .distance)
        try c.encodeIfPresent(distance_mi, forKey: .distance_mi)
        try c.encodeIfPresent(target_s, forKey: .target_s)
        try c.encodeIfPresent(current_s, forKey: .current_s)
        try c.encodeIfPresent(weekly_minutes, forKey: .weekly_minutes)
        if let role {
            try c.encode(role, forKey: .role)
            try c.encode(target_date, forKey: .target_date)
        }
        if encoder.userInfo[RunPlanV2GoalCache.key] as? Bool == true {
            try c.encodeIfPresent(estimate, forKey: .estimate)
        }
    }

    var goalType: RunPlanV2GoalType { RunPlanV2GoalType(rawValue: type) ?? .justImprove }
    var goalDistance: RunPlanV2GoalDistance? { distance.flatMap(RunPlanV2GoalDistance.init(rawValue:)) }
    var miles: Double? { distance_mi ?? goalDistance?.miles }
    var goalRole: RunPlanV2GoalRole? { role.flatMap(RunPlanV2GoalRole.init(rawValue:)) }
}

/// Encoder flag: the plan cache keeps the server's goal estimates (request
/// bodies never carry them).
enum RunPlanV2GoalCache {
    static let key = CodingUserInfoKey(rawValue: "runPlanV2KeepEstimates")!

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.userInfo[key] = true
        return e
    }
}

/// One checkpoint inside a goal's estimate.
struct RunPlanV2EstimateCheckpoint: Codable, Equatable, Hashable, Sendable {
    var label: String?
    @RunPlanV2Int var target_s: Int? = nil
    @RunPlanV2Int var eta_week: Int? = nil
    var eta_date: String?
}

/// `estimate.achieved_by`.
struct RunPlanV2AchievedBy: Codable, Equatable, Hashable, Sendable {
    var workout_id: String?
    var local_date: String?
    @RunPlanV2Int var seconds: Int? = nil
}

/// The server's estimate on every served goal (§3 Estimate object). Computed
/// by code from the fitness profile, never by a model.
struct RunPlanV2GoalEstimate: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Int var goal_index: Int? = nil
    var role: String?
    @RunPlanV2Int var now_s: Int? = nil
    /// e.g. "5K 26:00 ≈ half 2:00:30".
    var now_label: String?
    @RunPlanV2Int var target_s: Int? = nil
    /// speed | endurance | null
    var limiter: String?
    @RunPlanV2List var speed_weeks: [Int] = []
    @RunPlanV2List var endurance_weeks: [Int] = []
    /// [low, high] of the limiter.
    @RunPlanV2List var weeks: [Int] = []
    var projected_date: String?
    @RunPlanV2List var projected_date_range: [String] = []
    /// on_track | stretch | unlikely | achieved | null (ASAP)
    var feasibility: String?
    @RunPlanV2Int var weeks_available: Int? = nil
    @RunPlanV2Number var vdot_now: Double? = nil
    @RunPlanV2Number var vdot_needed: Double? = nil
    @RunPlanV2Number var longest_run_mi: Double? = nil
    @RunPlanV2Number var long_run_needed_mi: Double? = nil
    @RunPlanV2List var checkpoints: [RunPlanV2EstimateCheckpoint] = []
    @RunPlanV2Bool var achieved: Bool? = nil
    var achieved_at: String?
    var achieved_by: RunPlanV2AchievedBy?
    /// The server's one-paragraph explanation.
    var text: String?

    var limiterKind: RunPlanV2Limiter? { limiter.flatMap(RunPlanV2Limiter.init(rawValue:)) }
    var feasibilityKind: RunPlanV2Feasibility? { feasibility.flatMap(RunPlanV2Feasibility.init(rawValue:)) }
    var isAchieved: Bool { (achieved ?? false) || feasibilityKind == .achieved }
    /// The first checkpoint still ahead (the list is in order).
    var nextCheckpoint: RunPlanV2EstimateCheckpoint? { checkpoints.first }
}

/// `plan.volume` (read-only): what the current difficulty means for this
/// plan right now. Difficulty scales volume only, never hard days.
struct RunPlanV2Volume: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Int var difficulty: Int? = nil
    var label: String?
    @RunPlanV2Number var weekly_growth_pct: Double? = nil
    @RunPlanV2Number var long_run_target_mi: Double? = nil
    /// [min, max] this week.
    @RunPlanV2List var easy_day_mi: [Double] = []
    @RunPlanV2Int var interval_reps: Int? = nil
    @RunPlanV2Number var tempo_work_mi: Double? = nil
    /// The server's one-line description (miles in the text).
    var text: String?
}

struct RunPlanV2Checkpoint: Codable, Equatable, Hashable, Sendable {
    var label: String?
    @RunPlanV2Int var goal_index: Int? = nil
    @RunPlanV2Int var target_s: Int? = nil
    @RunPlanV2Int var eta_week: Int? = nil
}

/// `shoe_assignments`: run type → shoe id (null = none).
typealias RunPlanV2ShoeAssignments = [String: String?]

struct RunPlanV2Plan: Codable, Equatable, Hashable, Sendable, Identifiable {
    var plan_id: String
    var status: String?
    @RunPlanV2List var goals: [RunPlanV2Goal] = []
    var target_date: String?
    @RunPlanV2Int var runs_per_week: Int? = nil
    @RunPlanV2Int var difficulty: Int? = nil
    var walk_mode: String?
    @RunPlanV2List var fixed_walk_days: [Int] = []
    var coach_notes: String?
    var shoe_assignments: RunPlanV2ShoeAssignments?
    @RunPlanV2Int var hard_sessions_per_week: Int? = nil
    /// What the difficulty means right now (Nov 25 evening).
    var volume: RunPlanV2Volume? = nil
    var start_date: String?
    @RunPlanV2Int var week_index: Int? = nil
    var phase: String?
    @RunPlanV2Number var weekly_target_mi: Double? = nil
    @RunPlanV2List var checkpoints: [RunPlanV2Checkpoint] = []
    var created_at: String?
    var updated_at: String?
    /// The level the server sized the plan for (`experienceFor`): new |
    /// novice | intermediate | experienced, and why in words ("intermediate:
    /// 3.5 years running, 563 lifetime mi, 12.1 mi/week"). Optional (v3,
    /// Nov 29 2026): older servers send neither.
    var experience: String? = nil
    var experience_reason: String? = nil
    // Flexible plan (contract `mad-run-plans-flex-contract`, Dec 2 2026).
    // Older servers send none of these: the plan reads as fixed.
    /// fixed | flexible
    var schedule_mode: String? = nil
    /// 0 = Monday … 6 = Sunday. Fixed plans only.
    @RunPlanV2List var busy_days: [Int] = []
    @RunPlanV2List var patterns: [RunPlanV2Pattern] = []
    /// Today onward.
    @RunPlanV2List var day_notes: [RunPlanV2DayNote] = []
    /// nil on fixed plans.
    var rest_bank: RunPlanV2RestBank? = nil
    var zone2: RunPlanV2Zone2? = nil
    /// nil on fixed plans.
    var week_budget: RunPlanV2WeekBudget? = nil

    enum CodingKeys: String, CodingKey {
        case plan_id, status, goals, target_date, runs_per_week, difficulty, walk_mode, fixed_walk_days,
             coach_notes, shoe_assignments, hard_sessions_per_week, start_date, week_index, phase,
             weekly_target_mi, checkpoints, created_at, updated_at
        case volume
        case experience, experience_reason
        case schedule_mode, busy_days, patterns, day_notes, rest_bank, zone2, week_budget
        case id
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plan_id = (try? c.decodeIfPresent(String.self, forKey: .plan_id))
            ?? (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        status = try? c.decodeIfPresent(String.self, forKey: .status)
        _goals = try c.decode(RunPlanV2List<RunPlanV2Goal>.self, forKey: .goals)
        target_date = try? c.decodeIfPresent(String.self, forKey: .target_date)
        _runs_per_week = try c.decode(RunPlanV2Int.self, forKey: .runs_per_week)
        _difficulty = try c.decode(RunPlanV2Int.self, forKey: .difficulty)
        walk_mode = try? c.decodeIfPresent(String.self, forKey: .walk_mode)
        _fixed_walk_days = try c.decode(RunPlanV2List<Int>.self, forKey: .fixed_walk_days)
        coach_notes = try? c.decodeIfPresent(String.self, forKey: .coach_notes)
        shoe_assignments = try? c.decodeIfPresent(RunPlanV2ShoeAssignments.self, forKey: .shoe_assignments)
        _hard_sessions_per_week = try c.decode(RunPlanV2Int.self, forKey: .hard_sessions_per_week)
        volume = try? c.decodeIfPresent(RunPlanV2Volume.self, forKey: .volume)
        start_date = try? c.decodeIfPresent(String.self, forKey: .start_date)
        _week_index = try c.decode(RunPlanV2Int.self, forKey: .week_index)
        phase = try? c.decodeIfPresent(String.self, forKey: .phase)
        _weekly_target_mi = try c.decode(RunPlanV2Number.self, forKey: .weekly_target_mi)
        _checkpoints = try c.decode(RunPlanV2List<RunPlanV2Checkpoint>.self, forKey: .checkpoints)
        created_at = try? c.decodeIfPresent(String.self, forKey: .created_at)
        updated_at = try? c.decodeIfPresent(String.self, forKey: .updated_at)
        experience = try? c.decodeIfPresent(String.self, forKey: .experience)
        experience_reason = try? c.decodeIfPresent(String.self, forKey: .experience_reason)
        schedule_mode = try? c.decodeIfPresent(String.self, forKey: .schedule_mode)
        _busy_days = try c.decode(RunPlanV2List<Int>.self, forKey: .busy_days)
        _patterns = try c.decode(RunPlanV2List<RunPlanV2Pattern>.self, forKey: .patterns)
        _day_notes = try c.decode(RunPlanV2List<RunPlanV2DayNote>.self, forKey: .day_notes)
        rest_bank = try? c.decodeIfPresent(RunPlanV2RestBank.self, forKey: .rest_bank)
        zone2 = try? c.decodeIfPresent(RunPlanV2Zone2.self, forKey: .zone2)
        week_budget = try? c.decodeIfPresent(RunPlanV2WeekBudget.self, forKey: .week_budget)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(plan_id, forKey: .plan_id)
        try c.encodeIfPresent(status, forKey: .status)
        try c.encode(goals, forKey: .goals)
        try c.encodeIfPresent(target_date, forKey: .target_date)
        try c.encodeIfPresent(runs_per_week, forKey: .runs_per_week)
        try c.encodeIfPresent(difficulty, forKey: .difficulty)
        try c.encodeIfPresent(walk_mode, forKey: .walk_mode)
        try c.encode(fixed_walk_days, forKey: .fixed_walk_days)
        try c.encodeIfPresent(coach_notes, forKey: .coach_notes)
        try c.encodeIfPresent(shoe_assignments, forKey: .shoe_assignments)
        try c.encodeIfPresent(hard_sessions_per_week, forKey: .hard_sessions_per_week)
        try c.encodeIfPresent(volume, forKey: .volume)
        try c.encodeIfPresent(start_date, forKey: .start_date)
        try c.encodeIfPresent(week_index, forKey: .week_index)
        try c.encodeIfPresent(phase, forKey: .phase)
        try c.encodeIfPresent(weekly_target_mi, forKey: .weekly_target_mi)
        try c.encode(checkpoints, forKey: .checkpoints)
        try c.encodeIfPresent(created_at, forKey: .created_at)
        try c.encodeIfPresent(updated_at, forKey: .updated_at)
        try c.encodeIfPresent(experience, forKey: .experience)
        try c.encodeIfPresent(experience_reason, forKey: .experience_reason)
        try c.encodeIfPresent(schedule_mode, forKey: .schedule_mode)
        try c.encode(busy_days, forKey: .busy_days)
        try c.encode(patterns, forKey: .patterns)
        try c.encode(day_notes, forKey: .day_notes)
        try c.encodeIfPresent(rest_bank, forKey: .rest_bank)
        try c.encodeIfPresent(zone2, forKey: .zone2)
        try c.encodeIfPresent(week_budget, forKey: .week_budget)
    }

    var id: String { plan_id }
    var scheduleMode: RunPlanV2ScheduleMode { RunPlanV2ScheduleMode(raw: schedule_mode) }
    var isFlexible: Bool { scheduleMode == .flexible }
    /// The week to SHOW: the server's `week_index` counts from 0 (the plan's
    /// first week is 0), people count from 1.
    var weekNumber: Int { max(week_index ?? 0, 0) + 1 }
    var walkMode: RunPlanV2WalkMode { walk_mode.flatMap(RunPlanV2WalkMode.init(rawValue:)) ?? .builtIn }
    var difficultyLevel: RunPlanV2Difficulty {
        difficulty.flatMap(RunPlanV2Difficulty.init(rawValue:)) ?? .steady
    }
    var phaseKind: RunPlanV2Phase? { phase.flatMap(RunPlanV2Phase.init(rawValue:)) }
    func shoeId(for type: RunPlanV2ShoeRunType) -> String? {
        guard type != .walk else { return nil }
        return shoe_assignments?[type.rawValue] ?? nil
    }

    /// The goal that shapes the plan: `role: "primary"`, else the first goal
    /// (a cache from before roles).
    var primaryGoal: RunPlanV2Goal? {
        goals.first { $0.goalRole == .primary } ?? goals.first { $0.role == nil }
    }

    /// The optional second goal (one speed session a week).
    var secondaryGoal: RunPlanV2Goal? {
        if let s = goals.first(where: { $0.goalRole == .secondary }) { return s }
        guard !goals.contains(where: { $0.role != nil }), goals.count > 1 else { return nil }
        return goals[1]
    }
}

// MARK: - Day, segment, grade

struct RunPlanV2Segment: Codable, Equatable, Hashable, Sendable {
    /// warmup | steady | work | recover | cooldown | walk
    var kind: String?
    /// Exactly one of `distance_mi` / `duration_s` is set.
    @RunPlanV2Number var distance_mi: Double? = nil
    @RunPlanV2Int var duration_s: Int? = nil
    /// 1-based rep number within `reps` (work/recover only).
    @RunPlanV2Int var rep: Int? = nil
    @RunPlanV2Int var reps: Int? = nil
    /// Seconds per mile.
    @RunPlanV2Int var target_pace_s: Int? = nil
    /// Fastest allowed (seconds per mile).
    @RunPlanV2Int var pace_low_s: Int? = nil
    /// Slowest allowed (seconds per mile).
    @RunPlanV2Int var pace_high_s: Int? = nil
    /// 3600 / target_pace_s, 0.1 mph (treadmill cue).
    @RunPlanV2Number var speed_mph: Double? = nil
    @RunPlanV2Int var hr_low: Int? = nil
    @RunPlanV2Int var hr_high: Int? = nil
    @RunPlanV2Int var zone: Int? = nil
    /// pace | hr | pace_and_hr | effort
    var score_by: String?
    /// For no-watch users: how it should feel.
    var feel: String?

    var segmentKind: RunPlanV2SegmentKind { RunPlanV2SegmentKind(raw: kind) }
    var scoreBy: RunPlanV2ScoreBy { RunPlanV2ScoreBy(raw: score_by) }
    var isWork: Bool { segmentKind == .work }
    var hasPaceBand: Bool { pace_low_s != nil && pace_high_s != nil }
    var hasHRBand: Bool { hr_low != nil && hr_high != nil }
}

struct RunPlanV2DayShoe: Codable, Equatable, Hashable, Sendable {
    var shoe_id: String?
    var name: String?
    var brand: String?
}

struct RunPlanV2Completed: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2List var workout_ids: [String] = []
    @RunPlanV2Number var distance_mi: Double? = nil
    @RunPlanV2Int var duration_s: Int? = nil
    @RunPlanV2Int var avg_pace_s: Int? = nil
}

struct RunPlanV2Grade: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Int var score: Int? = nil
    @RunPlanV2Int var completion: Int? = nil
    @RunPlanV2Int var on_target: Int? = nil
    @RunPlanV2Int var consistency: Int? = nil
    /// phone | server
    var source: String?
    var summary: String?
    /// template | apple | anthropic | …
    var summary_source: String?
    var workout_id: String?
    var graded_at: String?
}

/// A plan day. Also the shape of a served proposal's `before`/`after`
/// ("a full Day minus status fields"), so status-ish fields are optional.
struct RunPlanV2Day: Codable, Equatable, Hashable, Sendable, Identifiable {
    var local_date: String?
    /// 0 = Monday … 6 = Sunday.
    @RunPlanV2Int var weekday: Int? = nil
    var kind: String?
    var title: String?
    var subtitle: String?
    @RunPlanV2Number var distance_mi: Double? = nil
    @RunPlanV2Int var est_duration_s: Int? = nil
    @RunPlanV2Bool var is_hard: Bool? = nil
    @RunPlanV2Bool var is_key: Bool? = nil
    /// Flexible walk mode: this run may become a walk day.
    @RunPlanV2Bool var flex: Bool? = nil
    var phase: String?
    @RunPlanV2Int var week_index: Int? = nil
    @RunPlanV2List var segments: [RunPlanV2Segment] = []
    var note: String?
    /// template | apple | anthropic | overseer | user_claude
    var note_source: String?
    var shoe: RunPlanV2DayShoe?
    var status: String?
    var completed: RunPlanV2Completed?
    var grade: RunPlanV2Grade?
    @RunPlanV2List var pending_proposal_ids: [String] = []
    @RunPlanV2Int var version: Int? = nil
    /// The DaySpec this day was built from (contract change, Nov 25): send it
    /// back, edited, as a proposal's `after`.
    var spec: RunPlanV2DaySpec? = nil
    /// Days dated today or later (flexible-plan contract §6): what a mid-run
    /// change may do today.
    var limits: RunPlanV2DayLimits? = nil
    /// "Your own run" on a flexible plan (also in `spec.own_run`).
    @RunPlanV2Bool var own_run: Bool? = nil
    /// Flexible plan (contract §9): the runner picked this day; later picks
    /// never move it. Every option's `day` carries it (except `auto`).
    @RunPlanV2Bool var flex_locked: Bool? = nil

    var id: String { local_date ?? "\(kind ?? "day")-\(title ?? "")" }
    var dateKey: String { local_date ?? "" }
    var date: Date? { local_date.flatMap(RunPlanV2Date.date(from:)) }
    var dayKind: RunPlanV2DayKind { RunPlanV2DayKind(raw: kind) }
    var dayStatus: RunPlanV2DayStatus { RunPlanV2DayStatus(raw: status) }
    var isWalk: Bool { dayKind == .walk }
    var isHard: Bool { is_hard ?? false }
    var isKey: Bool { is_key ?? false }
    var isFlex: Bool { flex ?? false }
    var miles: Double { max(distance_mi ?? 0, 0) }
    var workSegments: [RunPlanV2Segment] { segments.filter(\.isWork) }
    var hasPendingProposal: Bool { !pending_proposal_ids.isEmpty }
    /// Note written by a model (Flamey's own words) rather than a template.
    var noteIsAI: Bool { ["apple", "anthropic", "overseer", "user_claude"].contains(note_source ?? "") }
    /// The day's shoe, never on a walk day (people walk in other shoes).
    var runShoe: RunPlanV2DayShoe? { isWalk ? nil : shoe }
    /// primary | secondary | nil: which goal this session is for.
    var forGoal: RunPlanV2GoalRole? { spec?.for_goal.flatMap(RunPlanV2GoalRole.init(rawValue:)) }
    var isOwnRun: Bool { own_run ?? spec?.own_run ?? false }
    /// The runner's pick (flexible plans): shown with a lock.
    var isFlexLocked: Bool { flex_locked ?? false }
}

// MARK: - DaySpec (§5: what the model / user sends; the server computes the rest)

struct RunPlanV2DaySpec: Codable, Equatable, Hashable, Sendable {
    var kind: String
    var distance_mi: Double?
    var work_mi: Double?
    var reps: Int?
    var rep_mi: Double?
    var rep_s: Int?
    var recover_s: Int?
    /// 0.85–1.15 scales computed paces (>1 slower). nil = 1.0.
    var pace_factor: Double?
    /// primary | secondary | nil (informational: marks the secondary's session).
    var for_goal: String?
    var note: String?
    // Newer server fields (contract v3). Kept so a day the app sends back
    // (the AI build's `initial_days`, a proposal's `after`) keeps them: the
    // Nov 30 2026 rebuild lost every stride and recovery day because this
    // struct didn't carry them. Sent only when set.
    var strides: Bool? = nil
    var stride_reps: Int? = nil
    var stride_pace_factor: Double? = nil
    var recovery: Bool? = nil
    var test: Bool? = nil
    /// Flexible plan: "Your own run" (any distance ≥ 1 mi, easy effort).
    var own_run: Bool? = nil

    init(kind: RunPlanV2DayKind, distanceMi: Double? = nil, workMi: Double? = nil, reps: Int? = nil,
         repMi: Double? = nil, repSeconds: Int? = nil, recoverSeconds: Int? = nil,
         paceFactor: Double? = nil, forGoal: String? = nil, note: String? = nil) {
        self.kind = kind.rawValue
        self.distance_mi = distanceMi
        self.work_mi = workMi
        self.reps = reps
        self.rep_mi = repMi
        self.rep_s = repSeconds
        self.recover_s = recoverSeconds
        self.pace_factor = paceFactor
        self.for_goal = forGoal
        self.note = note
    }

    enum CodingKeys: String, CodingKey {
        case kind, distance_mi, work_mi, reps, rep_mi, rep_s, recover_s, pace_factor, for_goal, note
        case strides, stride_reps, stride_pace_factor, recovery, test
        case own_run
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? RunPlanV2DayKind.easy.rawValue
        distance_mi = (try c.decode(RunPlanV2Number.self, forKey: .distance_mi)).wrappedValue
        work_mi = (try c.decode(RunPlanV2Number.self, forKey: .work_mi)).wrappedValue
        reps = (try c.decode(RunPlanV2Int.self, forKey: .reps)).wrappedValue
        rep_mi = (try c.decode(RunPlanV2Number.self, forKey: .rep_mi)).wrappedValue
        rep_s = (try c.decode(RunPlanV2Int.self, forKey: .rep_s)).wrappedValue
        recover_s = (try c.decode(RunPlanV2Int.self, forKey: .recover_s)).wrappedValue
        pace_factor = (try c.decode(RunPlanV2Number.self, forKey: .pace_factor)).wrappedValue
        for_goal = try? c.decodeIfPresent(String.self, forKey: .for_goal)
        note = try? c.decodeIfPresent(String.self, forKey: .note)
        strides = try? c.decodeIfPresent(Bool.self, forKey: .strides)
        stride_reps = (try? c.decode(RunPlanV2Int.self, forKey: .stride_reps))?.wrappedValue
        stride_pace_factor = (try? c.decode(RunPlanV2Number.self, forKey: .stride_pace_factor))?.wrappedValue
        recovery = try? c.decodeIfPresent(Bool.self, forKey: .recovery)
        test = try? c.decodeIfPresent(Bool.self, forKey: .test)
        own_run = try? c.decodeIfPresent(Bool.self, forKey: .own_run)
    }

    /// Nulls are sent explicitly, like the contract's example.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(distance_mi, forKey: .distance_mi)
        try c.encode(work_mi, forKey: .work_mi)
        try c.encode(reps, forKey: .reps)
        try c.encode(rep_mi, forKey: .rep_mi)
        try c.encode(rep_s, forKey: .rep_s)
        try c.encode(recover_s, forKey: .recover_s)
        try c.encode(pace_factor, forKey: .pace_factor)
        try c.encode(for_goal, forKey: .for_goal)
        try c.encode(note, forKey: .note)
        try c.encodeIfPresent(strides, forKey: .strides)
        try c.encodeIfPresent(stride_reps, forKey: .stride_reps)
        try c.encodeIfPresent(stride_pace_factor, forKey: .stride_pace_factor)
        try c.encodeIfPresent(recovery, forKey: .recovery)
        try c.encodeIfPresent(test, forKey: .test)
        try c.encodeIfPresent(own_run, forKey: .own_run)
    }

    var dayKind: RunPlanV2DayKind { RunPlanV2DayKind(raw: kind) }

    /// The spec that reproduces a served day (for "keep this day, tweak one
    /// thing"): the server's own `spec` when it sent one, else rebuilt.
    init(day: RunPlanV2Day) {
        if let spec = day.spec {
            self = spec
            return
        }
        let kind = day.dayKind
        self.kind = kind.rawValue
        self.note = nil
        self.pace_factor = nil
        self.for_goal = nil
        switch kind {
        case .walk:
            distance_mi = nil; work_mi = nil; reps = nil; rep_mi = nil; rep_s = nil; recover_s = nil
        case .intervals:
            let work = day.workSegments
            distance_mi = nil
            work_mi = nil
            reps = work.first?.reps ?? (work.isEmpty ? nil : work.count)
            rep_mi = work.first?.distance_mi
            rep_s = work.first?.distance_mi == nil ? work.first?.duration_s : nil
            recover_s = day.segments.first(where: { $0.segmentKind == .recover })?.duration_s
        case .tempo:
            distance_mi = day.distance_mi
            let w = day.workSegments.compactMap(\.distance_mi).reduce(0, +)
            work_mi = w > 0 ? w : nil
            reps = nil; rep_mi = nil; rep_s = nil; recover_s = nil
        default:
            distance_mi = day.distance_mi
            work_mi = nil; reps = nil; rep_mi = nil; rep_s = nil; recover_s = nil
        }
    }
}

struct RunPlanV2DayChange: Codable, Equatable, Hashable, Sendable {
    var local_date: String
    var after: RunPlanV2DaySpec
    /// `/coach/options` only: the day those numbers compute to (not sent).
    var day: RunPlanV2Day? = nil

    enum CodingKeys: String, CodingKey { case local_date, after, day }

    /// Requests carry only the date and the spec.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(local_date, forKey: .local_date)
        try c.encode(after, forKey: .after)
    }
}

struct RunPlanV2InitialDay: Codable, Equatable, Hashable, Sendable {
    var local_date: String
    var day: RunPlanV2DaySpec
}

// MARK: - Proposals (§4)

struct RunPlanV2GoalImpact: Codable, Equatable, Hashable, Sendable {
    var label: String?
    @RunPlanV2Int var before_s: Int? = nil
    @RunPlanV2Int var after_s: Int? = nil
}

struct RunPlanV2ProposalChange: Codable, Equatable, Hashable, Sendable {
    var local_date: String?
    var before: RunPlanV2Day?
    var after: RunPlanV2Day?
    @RunPlanV2Int var before_version: Int? = nil
}

struct RunPlanV2Deviation: Codable, Equatable, Hashable, Sendable {
    var rule: String?
    var message: String?
    var local_date: String?
}

struct RunPlanV2Violation: Codable, Equatable, Hashable, Sendable {
    var rule: String?
    var local_date: String?
    var message: String?
    @RunPlanV2Number var limit_mi: Double? = nil
}

struct RunPlanV2Checks: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Number var week_mi_before: Double? = nil
    @RunPlanV2Number var week_mi_after: Double? = nil
    @RunPlanV2List var hard_rules_passed: [String] = []
    @RunPlanV2List var deviations: [RunPlanV2Deviation] = []
    var deviation_reason: String?
    /// Server-written one-liner ("Checked: week goes 18 → 18.5 mi …").
    var text: String?
}

struct RunPlanV2Proposal: Codable, Equatable, Hashable, Sendable, Identifiable {
    var id: String
    var plan_id: String?
    var source: String?
    var kind: String?
    var status: String?
    var title: String?
    var reason: String?
    var goal_impact: RunPlanV2GoalImpact?
    @RunPlanV2List var changes: [RunPlanV2ProposalChange] = []
    var checks: RunPlanV2Checks?
    @RunPlanV2Bool var affects_next_run: Bool? = nil
    /// A pace update also moves the plan's paces for days generated later.
    var plan_patch: RunPlanV2ProposalPlanPatch?
    var first_date: String?
    var created_at: String?
    var decided_at: String?
    var applied_at: String?
    var undo_until: String?
    var apply_after_date: String?
    /// The research rules the change rests on, and the numbers it read
    /// (v3, Nov 29 2026; empty from older servers).
    @RunPlanV2List var rule_ids: [String] = []
    @RunPlanV2List var evidence: [RunPlanV2Evidence] = []

    var proposalKind: RunPlanV2ProposalKind { RunPlanV2ProposalKind(raw: kind) }
    var proposalStatus: RunPlanV2ProposalStatus { RunPlanV2ProposalStatus(raw: status) }
    var proposalSource: RunPlanV2ProposalSource? { source.flatMap(RunPlanV2ProposalSource.init(rawValue:)) }
    var isPending: Bool { proposalStatus == .pending }
    var isScheduled: Bool { proposalStatus == .scheduled }
    var isWalkSuggestion: Bool { proposalKind == .walkDayEarned || proposalKind == .walkDayNeeded }
    /// Undo is offered while `undo_until` is in the future.
    func canUndo(now: Date = Date()) -> Bool {
        guard proposalStatus == .applied, let until = RunPlanV2Date.parseTimestamp(undo_until) else { return false }
        return until > now
    }
    func touches(_ localDate: String) -> Bool { changes.contains { $0.local_date == localDate } }
}

/// One number a proposal rests on: `{metric, value, from}`. `value` arrives
/// as a number or a string; it's kept as display text.
struct RunPlanV2Evidence: Codable, Equatable, Hashable, Sendable {
    var metric: String?
    var value: String?
    var from: String?

    enum CodingKeys: String, CodingKey { case metric, value, from }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        metric = try? c.decodeIfPresent(String.self, forKey: .metric)
        from = try? c.decodeIfPresent(String.self, forKey: .from)
        value = c.rpv2LooseText(forKey: .value)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(metric, forKey: .metric)
        try c.encodeIfPresent(value, forKey: .value)
        try c.encodeIfPresent(from, forKey: .from)
    }
}

extension KeyedDecodingContainer {
    /// A value the server may send as a string, an integer, a number or a
    /// bool, as display text; nil when missing or null.
    func rpv2LooseText(forKey key: Key) -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return String(i) }
        if let d = try? decodeIfPresent(Double.self, forKey: key) {
            var t = String(format: "%.2f", d)
            while t.contains("."), t.hasSuffix("0") { t.removeLast() }
            if t.hasSuffix(".") { t.removeLast() }
            return t
        }
        if let b = try? decodeIfPresent(Bool.self, forKey: key) { return b ? "yes" : "no" }
        return nil
    }
}

/// `proposal.plan_patch`: `{"pace_factor"?, "vdot"?}` or null.
struct RunPlanV2ProposalPlanPatch: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Number var pace_factor: Double? = nil
    @RunPlanV2Number var vdot: Double? = nil
    /// `goal_promotion`: the new goal list (the secondary now primary).
    @RunPlanV2List var goals: [RunPlanV2Goal] = []
    var target_date: String? = nil
}

struct RunPlanV2ProposalRequest: Codable, Equatable, Sendable {
    var today: String
    /// apple | user (other sources are server-side only)
    var source: String
    var kind: String
    var title: String
    var reason: String
    var goal_impact: RunPlanV2GoalImpact?
    var changes: [RunPlanV2DayChange] = []
    var deviation_reason: String?
    var ai_call_id: String?
}

struct RunPlanV2HistoryEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    var id: String
    var at: String?
    /// plan_created | settings_changed | proposal_created | proposal_applied | proposal_scheduled
    /// | proposal_declined | proposal_superseded | proposal_undone | proposal_expired
    /// | overseer_set_plan | plan_archived
    var event: String?
    var source: String?
    var proposal_id: String?
    var summary: String?
    @RunPlanV2List var dates: [String] = []
}

// MARK: - Current (§3 GET /current)

struct RunPlanV2Current: Codable, Equatable, Sendable {
    var plan: RunPlanV2Plan
    var today: RunPlanV2Day?
    @RunPlanV2List var week: [RunPlanV2Day] = []
    var next_run: RunPlanV2Day?
    @RunPlanV2List var pending_proposals: [RunPlanV2Proposal] = []
    @RunPlanV2List var suggestions: [RunPlanV2Proposal] = []
    var fitness_profile_at: String?
    var ai: RunPlanV2AI?
}

/// `POST /run-plans` and `POST /preview` responses.
struct RunPlanV2PlanWithDays: Codable, Equatable, Sendable {
    var plan: RunPlanV2Plan
    @RunPlanV2List var days: [RunPlanV2Day] = []
    @RunPlanV2List var warnings: [String] = []
}

struct RunPlanV2CreateRequest: Codable, Equatable, Sendable {
    var today: String
    var goals: [RunPlanV2Goal] = []
    var target_date: String?
    var runs_per_week: Int
    var difficulty: Int
    var walk_mode: String
    var fixed_walk_days: [Int] = []
    var coach_notes: String
    var shoe_assignments: RunPlanV2ShoeAssignments?
    var start_date: String?
    var initial_days: [RunPlanV2InitialDay]?
    /// formula | apple | anthropic
    var source: String
    /// fixed (default) | flexible. Omitted when nil (older servers).
    var schedule_mode: String? = nil
    /// Fixed plans: 0 = Monday … 6 = Sunday, ≤ 5. Omitted when nil.
    var busy_days: [Int]? = nil

    enum CodingKeys: String, CodingKey {
        case today, goals, target_date, runs_per_week, difficulty, walk_mode, fixed_walk_days,
             coach_notes, shoe_assignments, start_date, initial_days, source
        case schedule_mode, busy_days
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(today, forKey: .today)
        try c.encode(goals, forKey: .goals)
        try c.encode(target_date, forKey: .target_date)
        try c.encode(runs_per_week, forKey: .runs_per_week)
        try c.encode(difficulty, forKey: .difficulty)
        try c.encode(walk_mode, forKey: .walk_mode)
        try c.encode(fixed_walk_days, forKey: .fixed_walk_days)
        try c.encode(coach_notes, forKey: .coach_notes)
        // Omitted = the server picks from the user's shoes.
        try c.encodeIfPresent(shoe_assignments, forKey: .shoe_assignments)
        try c.encodeIfPresent(start_date, forKey: .start_date)
        try c.encode(initial_days, forKey: .initial_days)
        try c.encode(source, forKey: .source)
        try c.encodeIfPresent(schedule_mode, forKey: .schedule_mode)
        try c.encodeIfPresent(busy_days, forKey: .busy_days)
    }
}

/// `PATCH /run-plans/current`: only the fields set are sent.
struct RunPlanV2PlanPatch: Encodable, Equatable, Sendable {
    var today: String = RunPlanV2Date.todayKey()
    var goals: [RunPlanV2Goal]?
    /// `.some(nil)` sends `"target_date": null` (clear the date).
    var target_date: String??
    var runs_per_week: Int?
    var difficulty: Int?
    var walk_mode: String?
    var fixed_walk_days: [Int]?
    var coach_notes: String?
    var shoe_assignments: RunPlanV2ShoeAssignments?
    /// fixed | flexible.
    var schedule_mode: String?
    /// Fixed plans only (flexible stores []).
    var busy_days: [Int]?

    enum CodingKeys: String, CodingKey {
        case today, goals, target_date, runs_per_week, difficulty, walk_mode, fixed_walk_days,
             coach_notes, shoe_assignments
        case schedule_mode, busy_days
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(today, forKey: .today)
        try c.encodeIfPresent(goals, forKey: .goals)
        if let target_date { try c.encode(target_date, forKey: .target_date) }
        try c.encodeIfPresent(runs_per_week, forKey: .runs_per_week)
        try c.encodeIfPresent(difficulty, forKey: .difficulty)
        try c.encodeIfPresent(walk_mode, forKey: .walk_mode)
        try c.encodeIfPresent(fixed_walk_days, forKey: .fixed_walk_days)
        try c.encodeIfPresent(coach_notes, forKey: .coach_notes)
        try c.encodeIfPresent(shoe_assignments, forKey: .shoe_assignments)
        try c.encodeIfPresent(schedule_mode, forKey: .schedule_mode)
        try c.encodeIfPresent(busy_days, forKey: .busy_days)
    }

    var isEmpty: Bool {
        goals == nil && target_date == nil && runs_per_week == nil && difficulty == nil && walk_mode == nil
            && fixed_walk_days == nil && coach_notes == nil && shoe_assignments == nil
            && schedule_mode == nil && busy_days == nil
    }
}

// MARK: - Check-ins (§7)

struct RunPlanV2CheckinRequest: Codable, Equatable, Sendable {
    var today: String = RunPlanV2Date.todayKey()
    var local_date: String = RunPlanV2Date.todayKey()
    /// 10–240 (60+ = 240).
    var time_available_min: Int?
    /// 0 drained … 10 energized.
    var energy: Int?
    /// 0 none … 10 very sore.
    var soreness: Int?
    /// ≤ 2× planned.
    var go_further_mi: Double?
    /// ≤ 1,000 chars, coach model only.
    var text: String?
    var coach_mode: Bool?
}

struct RunPlanV2Checkin: Codable, Equatable, Hashable, Sendable, Identifiable {
    var id: String
    var created_at: String?
    var proposal_id: String?
    var local_date: String?
    @RunPlanV2Int var time_available_min: Int? = nil
    @RunPlanV2Int var energy: Int? = nil
    @RunPlanV2Int var soreness: Int? = nil
    @RunPlanV2Number var go_further_mi: Double? = nil
    var text: String?
    @RunPlanV2Bool var coach_mode: Bool? = nil
}

struct RunPlanV2CheckinResult: Codable, Equatable, Sendable {
    var checkin: RunPlanV2Checkin?
    var proposal: RunPlanV2Proposal?
}

// MARK: - Grades (§7)

struct RunPlanV2SegmentStat: Codable, Equatable, Hashable, Sendable {
    /// Index into the day's `segments`.
    var index: Int
    /// Seconds scored (already excludes rule-16 time).
    var scored_s: Int
    var in_band_s: Int
    var too_fast_s: Int
    var too_slow_s: Int
    var avg_pace_s: Int?
    var avg_hr: Int?
}

struct RunPlanV2GradeUpload: Codable, Equatable, Sendable {
    var today: String
    var local_date: String
    var workout_id: String
    var actual_distance_mi: Double
    var segments: [RunPlanV2SegmentStat] = []
    var rep_paces_s: [Int] = []
    var easy_hr_drift_pct: Double?
    var avg_hr: Int?
    /// The phone's effort guess for this run (= `POST /run-plans/effort`).
    var effort: RunPlanV2GradeEffort? = nil
    /// Where the distance came from: "treadmill" | "gps" | "watch_motion" |
    /// "phone_motion". The plan learns paces only from sure distances
    /// (a phone-only indoor run's pace isn't trusted).
    var distance_source: String? = nil
    /// The plan day's `version` the run was coached from.
    var prescription_version: Int? = nil
    /// The run's 15 s series and what it shows (contract §2); additive.
    var series: PlanRunSeries? = nil
    var derived: PlanRunDerived? = nil
    /// Mid-run changes (flexible-plan contract §6, ≤ 10) and the run's final
    /// prescription in run order; both nil (omitted) when nothing changed.
    var audibles: [PlanRunAudible]? = nil
    var segments_override: [RunPlanV2OverrideSegment]? = nil
}

struct RunPlanV2GradeResult: Codable, Equatable, Sendable {
    var grade: RunPlanV2Grade?
    @RunPlanV2List var proposals: [RunPlanV2Proposal] = []
    var effort: RunPlanV2Effort? = nil
}

// MARK: - Effort guess (RPE) (§7b)

/// What the phone measured in one run (HR samples never leave the phone).
/// Every field nullable; no Watch = `has_hr: false`, HR fields null.
struct RunPlanV2EffortFeatures: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Bool var has_hr: Bool? = nil
    @RunPlanV2Int var avg_hr: Int? = nil
    @RunPlanV2Int var peak_hr: Int? = nil
    /// Time-weighted mean zone, fractional (3.4 = 40% into zone 3's band).
    @RunPlanV2Number var avg_hr_zone: Double? = nil
    @RunPlanV2Int var peak_hr_zone: Int? = nil
    /// Seconds in zones 1–5, or nil.
    var time_in_zones_s: [Int]? = nil
    @RunPlanV2Int var avg_pace_s: Int? = nil
    @RunPlanV2Int var predicted_pace_s: Int? = nil
    /// (actual / predicted − 1) × 100; negative = faster.
    @RunPlanV2Number var pace_vs_predicted_pct: Double? = nil
    @RunPlanV2Number var hr_drift_pct: Double? = nil
    @RunPlanV2Int var duration_s: Int? = nil
    /// 0–1.
    @RunPlanV2Number var walk_fraction: Double? = nil

    enum CodingKeys: String, CodingKey {
        case has_hr, avg_hr, peak_hr, avg_hr_zone, peak_hr_zone, time_in_zones_s, avg_pace_s,
             predicted_pace_s, pace_vs_predicted_pct, hr_drift_pct, duration_s, walk_fraction
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _has_hr = try c.decode(RunPlanV2Bool.self, forKey: .has_hr)
        _avg_hr = try c.decode(RunPlanV2Int.self, forKey: .avg_hr)
        _peak_hr = try c.decode(RunPlanV2Int.self, forKey: .peak_hr)
        _avg_hr_zone = try c.decode(RunPlanV2Number.self, forKey: .avg_hr_zone)
        _peak_hr_zone = try c.decode(RunPlanV2Int.self, forKey: .peak_hr_zone)
        time_in_zones_s = try? c.decodeIfPresent([Int].self, forKey: .time_in_zones_s)
        _avg_pace_s = try c.decode(RunPlanV2Int.self, forKey: .avg_pace_s)
        _predicted_pace_s = try c.decode(RunPlanV2Int.self, forKey: .predicted_pace_s)
        _pace_vs_predicted_pct = try c.decode(RunPlanV2Number.self, forKey: .pace_vs_predicted_pct)
        _hr_drift_pct = try c.decode(RunPlanV2Number.self, forKey: .hr_drift_pct)
        _duration_s = try c.decode(RunPlanV2Int.self, forKey: .duration_s)
        _walk_fraction = try c.decode(RunPlanV2Number.self, forKey: .walk_fraction)
    }

    /// Nulls are sent explicitly.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(_has_hr, forKey: .has_hr)
        try c.encode(_avg_hr, forKey: .avg_hr)
        try c.encode(_peak_hr, forKey: .peak_hr)
        try c.encode(_avg_hr_zone, forKey: .avg_hr_zone)
        try c.encode(_peak_hr_zone, forKey: .peak_hr_zone)
        try c.encode(time_in_zones_s, forKey: .time_in_zones_s)
        try c.encode(_avg_pace_s, forKey: .avg_pace_s)
        try c.encode(_predicted_pace_s, forKey: .predicted_pace_s)
        try c.encode(_pace_vs_predicted_pct, forKey: .pace_vs_predicted_pct)
        try c.encode(_hr_drift_pct, forKey: .hr_drift_pct)
        try c.encode(_duration_s, forKey: .duration_s)
        try c.encode(_walk_fraction, forKey: .walk_fraction)
    }

    var hasHeartRate: Bool { has_hr ?? false }
}

/// `"effort"` inside `POST /run-plans/grades`.
struct RunPlanV2GradeEffort: Codable, Equatable, Sendable {
    /// Omitted = the plan day's kind.
    var run_type: String?
    var raw_guess: Double
    var features: RunPlanV2EffortFeatures
}

/// `POST /run-plans/effort`.
struct RunPlanV2EffortUpload: Codable, Equatable, Sendable {
    var today: String
    var local_date: String
    var workout_id: String
    var run_type: String?
    /// 1–10, one decimal.
    var raw_guess: Double
    var features: RunPlanV2EffortFeatures
}

/// A stored effort: the phone's raw guess + the user's calibration = `guess`.
struct RunPlanV2Effort: Codable, Equatable, Hashable, Sendable {
    var workout_id: String?
    var local_date: String?
    var run_type: String?
    /// easy | long | quality
    var effort_type: String?
    @RunPlanV2Number var raw_guess: Double? = nil
    @RunPlanV2Number var offset: Double? = nil
    /// round(raw + offset), 1–10.
    @RunPlanV2Int var guess: Int? = nil
    /// very easy | easy | moderate | hard | very hard | max
    var guess_label: String?
    /// Template from the features (code, not a model).
    var reason: String?
    @RunPlanV2Int var user_rating: Int? = nil
    var rated_at: String?
    /// The runner's own words about the run (Dec 6 2026); nil = none.
    var note: String?
    var noted_at: String?
    /// user_rating − guess.
    @RunPlanV2Int var delta: Int? = nil
    var features: RunPlanV2EffortFeatures?
    var created_at: String?
    var updated_at: String?

    var effortType: RunPlanV2EffortType? { effort_type.flatMap(RunPlanV2EffortType.init(rawValue:)) }
    var isRated: Bool { user_rating != nil }
}

/// Per-type calibration: EWMA of rating − raw guess; applied once samples ≥ 3.
struct RunPlanV2Calibration: Codable, Equatable, Hashable, Sendable {
    var effort_type: String?
    @RunPlanV2Number var offset: Double? = nil
    @RunPlanV2Int var samples: Int? = nil
    @RunPlanV2Bool var applied: Bool? = nil

    var isApplied: Bool { applied ?? false }
}

/// `POST /effort`, `GET /effort/:workoutId`.
struct RunPlanV2EffortResult: Codable, Equatable, Sendable {
    var effort: RunPlanV2Effort?
    @RunPlanV2List var calibration: [RunPlanV2Calibration] = []
}

/// `POST /effort/:workoutId/rating`.
struct RunPlanV2RatingResult: Codable, Equatable, Sendable {
    var effort: RunPlanV2Effort?
    @RunPlanV2List var calibration: [RunPlanV2Calibration] = []
    @RunPlanV2List var proposals: [RunPlanV2Proposal] = []
}

/// `POST /effort/:workoutId/note` (Dec 6 2026): the saved note, Flamey's
/// reply, and any proposal it made (pending: the runner decides).
struct RunPlanV2NoteResult: Codable, Equatable, Sendable {
    var effort: RunPlanV2Effort?
    var reply: String?
    @RunPlanV2List var proposals: [RunPlanV2Proposal] = []
}

/// `GET /effort?from=&to=`.
struct RunPlanV2EffortList: Codable, Equatable, Sendable {
    @RunPlanV2List var efforts: [RunPlanV2Effort] = []
    @RunPlanV2List var calibration: [RunPlanV2Calibration] = []
}

struct RunPlanV2EffortSignals: Codable, Equatable, Hashable, Sendable {
    /// The latest rating was ≥ 2 above its guess.
    @RunPlanV2Bool var fatigue: Bool? = nil
    /// The effort_type with 3 of its last 4 rated ≥ 2 below the guess.
    var progression: String?
}

/// `/coach/context` `effort`.
struct RunPlanV2CoachEffort: Codable, Equatable, Sendable {
    @RunPlanV2List var recent: [RunPlanV2Effort] = []
    @RunPlanV2List var calibration: [RunPlanV2Calibration] = []
    var signals: RunPlanV2EffortSignals?
}

// MARK: - Triggers (§6)

struct RunPlanV2OpenResult: Codable, Equatable, Sendable {
    @RunPlanV2Bool var ran: Bool? = nil
    @RunPlanV2List var new_proposals: [RunPlanV2Proposal] = []
    @RunPlanV2List var pending_proposals: [RunPlanV2Proposal] = []
    var ai: RunPlanV2AI?
}

// MARK: - Coach tools (§5)

struct RunPlanV2Paces: Codable, Equatable, Hashable, Sendable {
    var easy_s: [Int]?
    var long_s: [Int]?
    @RunPlanV2Int var marathon_s: Int? = nil
    @RunPlanV2Int var threshold_s: Int? = nil
    @RunPlanV2Int var interval_s: Int? = nil
    @RunPlanV2Int var rep_s: Int? = nil
    @RunPlanV2Number var vdot: Double? = nil
    var source: String?
}

struct RunPlanV2HRGuide: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Int var easy_ceiling: Int? = nil
    @RunPlanV2List var zones: [RunPlanV2Zone] = []
}

struct RunPlanV2Limits: Codable, Equatable, Hashable, Sendable {
    var spike_limit_mi_by_date: [String: Double]?
    @RunPlanV2Number var longest_run_30d_mi: Double? = nil
    @RunPlanV2Number var week_cap_mi: Double? = nil
    @RunPlanV2Int var hard_sessions_per_week: Int? = nil
}

struct RunPlanV2Signals: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Int var days_since_last_run: Int? = nil
    @RunPlanV2List var missed_key_sessions: [String] = []
    @RunPlanV2Bool var fatigue_flag: Bool? = nil
    @RunPlanV2Int var resting_hr_delta: Int? = nil
    @RunPlanV2Bool var hrv_below_baseline: Bool? = nil
    @RunPlanV2Number var acwr: Double? = nil
    @RunPlanV2Int var hard_efforts_last_6d: Int? = nil
    @RunPlanV2Int var low_energy_streak: Int? = nil
    @RunPlanV2Bool var walk_day_earned: Bool? = nil
    @RunPlanV2Bool var overdoing_it: Bool? = nil
}

struct RunPlanV2RecentDecision: Codable, Equatable, Hashable, Sendable {
    var proposal_id: String?
    var kind: String?
    var status: String?
    var decided_at: String?
}

struct RunPlanV2CoachContext: Codable, Equatable, Sendable {
    var today: String?
    var plan: RunPlanV2Plan?
    var fitness_profile: RunPlanV2FitnessProfile?
    var paces: RunPlanV2Paces?
    var hr: RunPlanV2HRGuide?
    var limits: RunPlanV2Limits?
    @RunPlanV2List var past: [RunPlanV2Day] = []
    @RunPlanV2List var ahead: [RunPlanV2Day] = []
    @RunPlanV2List var checkins: [RunPlanV2Checkin] = []
    @RunPlanV2List var pending_proposals: [RunPlanV2Proposal] = []
    @RunPlanV2List var recent_decisions: [RunPlanV2RecentDecision] = []
    var signals: RunPlanV2Signals?
    /// The research rules as compact text.
    var rules: String?
    @RunPlanV2List var formula_proposals: [RunPlanV2Proposal] = []
    /// Goals with their estimates (Nov 25 evening).
    @RunPlanV2List var goals: [RunPlanV2Goal] = []
    /// Recent effort guesses, ratings and calibration.
    var effort: RunPlanV2CoachEffort?
    // v3 (Nov 29 2026), all optional: who the plan is sized for and why,
    // the zones, best efforts, resting/max HR, where the hard-session count
    // comes from, and each recent run's HR-vs-speed summary.
    var experience: String? = nil
    var experience_reason: String? = nil
    @RunPlanV2List var zones: [RunPlanV2Zone] = []
    @RunPlanV2List var best_efforts: [RunPlanV2CoachBestEffort] = []
    @RunPlanV2Int var resting_hr: Int? = nil
    @RunPlanV2Int var max_hr: Int? = nil
    var hard_cap_reason: String? = nil
    @RunPlanV2List var recent_runs: [RunPlanV2RecentRun] = []
}

/// A best effort as the coach context serves it (with `all_out`: a
/// near-maximal test, RPE 9+).
struct RunPlanV2CoachBestEffort: Codable, Equatable, Hashable, Sendable {
    var distance: String?
    @RunPlanV2Int var seconds: Int? = nil
    var date: String?
    @RunPlanV2Bool var indoor: Bool? = nil
    @RunPlanV2Bool var all_out: Bool? = nil
}

/// The per-run summary numbers the coach reads (contract v3 §2 `derived`,
/// compact subset).
struct RunPlanV2RunDerived: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Number var decoupling_pct: Double? = nil
    @RunPlanV2Number var z2_speed_settled_mps: Double? = nil
    @RunPlanV2Number var avg_hr_settled: Double? = nil
    @RunPlanV2Number var stride_delta: Double? = nil
    @RunPlanV2Number var rpe: Double? = nil
    @RunPlanV2Number var target_rpe: Double? = nil
}

/// One recent run in the coach context: `{local_date|date, kind, derived}`
/// or the same numbers flat on the row.
struct RunPlanV2RecentRun: Codable, Equatable, Hashable, Sendable {
    var local_date: String?
    var date: String?
    var kind: String?
    var derived: RunPlanV2RunDerived?
    @RunPlanV2Number var decoupling_pct: Double? = nil
    @RunPlanV2Number var z2_speed_settled_mps: Double? = nil
    @RunPlanV2Number var avg_hr_settled: Double? = nil
    @RunPlanV2Number var stride_delta: Double? = nil
    @RunPlanV2Number var rpe: Double? = nil
    @RunPlanV2Number var target_rpe: Double? = nil

    var day: String? { local_date ?? date }
    var decoupling: Double? { derived?.decoupling_pct ?? decoupling_pct }
    var z2SpeedMps: Double? { derived?.z2_speed_settled_mps ?? z2_speed_settled_mps }
    var hrSettled: Double? { derived?.avg_hr_settled ?? avg_hr_settled }
    var strideDelta: Double? { derived?.stride_delta ?? stride_delta }
    var effortRating: Double? { derived?.rpe ?? rpe }
    var effortTarget: Double? { derived?.target_rpe ?? target_rpe }
}

/// `GET /run-plans/weekly-report?week=` (contract v3 §4).
struct RunPlanV2WeeklyReport: Codable, Equatable, Sendable {
    var week: String?
    var summary: String?
    var metrics: RunPlanV2WeeklyMetrics?
    @RunPlanV2List var decisions: [RunPlanV2WeeklyDecision] = []

    var isEmpty: Bool {
        (summary ?? "").isEmpty && decisions.isEmpty && (metrics?.isEmpty ?? true)
    }
}

/// Every metric is display text: the server may send numbers or words.
struct RunPlanV2WeeklyMetrics: Codable, Equatable, Sendable {
    var miles: String?
    var easy_share_pct: String?
    var decoupling_trend: String?
    var z2_speed_trend: String?
    var rpe_vs_target: String?
    var readiness: String?

    enum CodingKeys: String, CodingKey {
        case miles, easy_share_pct, decoupling_trend, z2_speed_trend, rpe_vs_target, readiness
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        miles = c.rpv2LooseText(forKey: .miles)
        easy_share_pct = c.rpv2LooseText(forKey: .easy_share_pct)
        decoupling_trend = c.rpv2LooseText(forKey: .decoupling_trend)
        z2_speed_trend = c.rpv2LooseText(forKey: .z2_speed_trend)
        rpe_vs_target = c.rpv2LooseText(forKey: .rpe_vs_target)
        readiness = c.rpv2LooseText(forKey: .readiness)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(miles, forKey: .miles)
        try c.encodeIfPresent(easy_share_pct, forKey: .easy_share_pct)
        try c.encodeIfPresent(decoupling_trend, forKey: .decoupling_trend)
        try c.encodeIfPresent(z2_speed_trend, forKey: .z2_speed_trend)
        try c.encodeIfPresent(rpe_vs_target, forKey: .rpe_vs_target)
        try c.encodeIfPresent(readiness, forKey: .readiness)
    }

    var isEmpty: Bool {
        [miles, easy_share_pct, decoupling_trend, z2_speed_trend, rpe_vs_target, readiness]
            .allSatisfy { ($0 ?? "").isEmpty }
    }
}

struct RunPlanV2WeeklyDecision: Codable, Equatable, Hashable, Sendable {
    var rule_id: String?
    var text: String?
}

enum RunPlanV2OptionIntent: String, Codable, CaseIterable, Sendable {
    case easier, shorter, longer, harder
    case swapWalk = "swap_walk"
    case moveKey = "move_key"
    case fitTime = "fit_time"
}

struct RunPlanV2OptionsRequest: Codable, Equatable, Sendable {
    var today: String
    var local_date: String
    var intent: String
    /// fit_time only.
    var minutes: Int?
    /// move_key only.
    var to_date: String?
}

struct RunPlanV2Option: Codable, Equatable, Hashable, Sendable {
    var label: String?
    @RunPlanV2List var changes: [RunPlanV2DayChange] = []
    var checks: RunPlanV2Checks?
    @RunPlanV2List var deviations: [RunPlanV2Deviation] = []
}

struct RunPlanV2OptionsResult: Codable, Equatable, Sendable {
    @RunPlanV2List var options: [RunPlanV2Option] = []
}

struct RunPlanV2BuildDayResult: Codable, Equatable, Sendable {
    var day: RunPlanV2Day?
    @RunPlanV2List var violations: [RunPlanV2Violation] = []
    @RunPlanV2List var deviations: [RunPlanV2Deviation] = []
}

struct RunPlanV2ValidateResult: Codable, Equatable, Sendable {
    @RunPlanV2Bool var ok: Bool? = nil
    @RunPlanV2List var violations: [RunPlanV2Violation] = []
    @RunPlanV2List var deviations: [RunPlanV2Deviation] = []
    var checks: RunPlanV2Checks?
    @RunPlanV2List var days: [RunPlanV2Day] = []
}

struct RunPlanV2Estimate: Codable, Equatable, Sendable {
    @RunPlanV2Number var distance_mi: Double? = nil
    @RunPlanV2Int var estimate_s: Int? = nil
    var method: String?
}

struct RunPlanV2NoteItem: Codable, Equatable, Hashable, Sendable {
    var local_date: String
    var note: String
}

struct RunPlanV2SummaryItem: Codable, Equatable, Hashable, Sendable {
    var local_date: String
    var summary: String
}

struct RunPlanV2NotesRequest: Codable, Equatable, Sendable {
    var today: String
    var source: String
    var notes: [RunPlanV2NoteItem] = []
    var grade_summaries: [RunPlanV2SummaryItem] = []
}

struct RunPlanV2ToolCallLog: Codable, Equatable, Hashable, Sendable {
    var name: String
    var ok: Bool
}

/// One Apple model call, uploaded to `POST /coach/calls` for the overseer.
struct RunPlanV2AICallLog: Codable, Equatable, Sendable, Identifiable {
    var client_call_id: String
    var provider: String
    var kind: String
    var trigger: String
    /// e.g. apple-pcc / apple-on-device
    var model: String
    var started_at: String
    var latency_ms: Int
    var input: String
    var output: String
    var tool_calls: [RunPlanV2ToolCallLog] = []
    var tokens_in: Int?
    var tokens_out: Int?
    var error: String?
    var daily_limit_hit: Bool
    var proposal_ids: [String] = []

    var id: String { client_call_id }

    enum CodingKeys: String, CodingKey {
        case client_call_id, provider, kind, trigger, model, started_at, latency_ms, input, output,
             tool_calls, tokens_in, tokens_out, error, daily_limit_hit, proposal_ids
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(client_call_id, forKey: .client_call_id)
        try c.encode(provider, forKey: .provider)
        try c.encode(kind, forKey: .kind)
        try c.encode(trigger, forKey: .trigger)
        try c.encode(model, forKey: .model)
        try c.encode(started_at, forKey: .started_at)
        try c.encode(latency_ms, forKey: .latency_ms)
        try c.encode(input, forKey: .input)
        try c.encode(output, forKey: .output)
        try c.encode(tool_calls, forKey: .tool_calls)
        try c.encode(tokens_in, forKey: .tokens_in)
        try c.encode(tokens_out, forKey: .tokens_out)
        try c.encode(error, forKey: .error)
        try c.encode(daily_limit_hit, forKey: .daily_limit_hit)
        try c.encode(proposal_ids, forKey: .proposal_ids)
    }
}

struct RunPlanV2CallsAccepted: Codable, Equatable, Sendable {
    @RunPlanV2Int var accepted: Int? = nil
    @RunPlanV2List var ids: [String] = []
}

// MARK: - Anthropic (§9)

struct RunPlanV2AnthropicRequest: Codable, Equatable, Sendable {
    var today: String
    /// chat | checkin | adjust | plan_build | weekly_review | post_run
    var kind: String
    var message: String?
    var checkin_id: String?
}

struct RunPlanV2AnthropicReply: Codable, Equatable, Sendable {
    var reply: String?
    @RunPlanV2List var proposals: [RunPlanV2Proposal] = []
    @RunPlanV2Int var notes_updated: Int? = nil
    var call_id: String?
    /// Flexible plans (contract §7): offers only, nothing saved. The chat
    /// shows each with Save, which calls `addPattern` / `addDayNote`.
    /// Lenient lists: one malformed suggestion is skipped, never the reply.
    @RunPlanV2List var pattern_suggestions: [RunPlanV2PatternSuggestion] = []
    @RunPlanV2List var day_note_suggestions: [RunPlanV2DayNoteSuggestion] = []
}

// MARK: - Flexible plan (contract `mad-run-plans-flex-contract`, Dec 2 2026)

/// `plan.schedule_mode`. Missing / unknown = fixed (every plan before Dec 2).
enum RunPlanV2ScheduleMode: String, Codable, CaseIterable, Sendable {
    case fixed, flexible

    init(raw: String?) { self = raw.flatMap(RunPlanV2ScheduleMode.init(rawValue:)) ?? .fixed }
}

/// A pattern's / day note's `kind`.
enum RunPlanV2DayRuleKind: String, Codable, CaseIterable, Sendable {
    /// No run that day.
    case rest
    /// Easy only, at most 30 min.
    case busy
    /// No hard session and no long run.
    case noHard = "no_hard"
}

/// A recurring weekday rule (`plan.patterns`), written only after the user
/// taps Save (`POST /run-plans/patterns`).
struct RunPlanV2Pattern: Codable, Equatable, Hashable, Sendable, Identifiable {
    var id: String
    /// 0 = Monday … 6 = Sunday.
    @RunPlanV2Int var weekday: Int? = nil
    /// rest | busy | no_hard
    var kind: String?
    var note: String?
    /// user | coach
    var source: String?
    var created_at: String?

    var ruleKind: RunPlanV2DayRuleKind? { kind.flatMap(RunPlanV2DayRuleKind.init(rawValue:)) }
}

/// A one-off rule for one date (`plan.day_notes`).
struct RunPlanV2DayNote: Codable, Equatable, Hashable, Sendable, Identifiable {
    var local_date: String?
    var kind: String?
    var note: String?

    var id: String { "\(local_date ?? "")|\(kind ?? "")" }
    var ruleKind: RunPlanV2DayRuleKind? { kind.flatMap(RunPlanV2DayRuleKind.init(rawValue:)) }
}

/// The rest bank (flexible plans; derived by the server at read).
struct RunPlanV2RestBank: Codable, Equatable, Hashable, Sendable {
    /// Whole rest days available now.
    @RunPlanV2Int var days: Int? = nil
    /// 0…1 toward the next one.
    @RunPlanV2Number var progress: Double? = nil
    @RunPlanV2Int var cap: Int? = nil
    @RunPlanV2Number var earn_per_run: Double? = nil
    @RunPlanV2Int var rest_days_per_week: Int? = nil
    @RunPlanV2Int var used_this_week: Int? = nil
    /// "2 rest days banked (up to 3). You earn 1 every 6 run days."
    var text: String?
}

/// The 28-day zone 2 balance (both modes).
struct RunPlanV2Zone2: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Int var window_days: Int? = nil
    @RunPlanV2Int var planned_min: Int? = nil
    @RunPlanV2Int var done_min: Int? = nil
    @RunPlanV2Int var short_min: Int? = nil
    @RunPlanV2Number var short_mi: Double? = nil
    /// This week's (Mon–Sun) zone 2 minutes, planned and done (the flexible
    /// page's header line).
    @RunPlanV2Int var week_planned_min: Int? = nil
    @RunPlanV2Int var week_done_min: Int? = nil
    /// "Zone 2 this month: 410 of 480 min."
    var text: String?
}

/// One session of the week's budget.
struct RunPlanV2WeekBudgetItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    var local_date: String?
    var kind: String?
    var title: String?
    @RunPlanV2Number var distance_mi: Double? = nil
    @RunPlanV2Bool var is_key: Bool? = nil
    /// left | done | dropped | rest
    var status: String?

    var id: String { "\(local_date ?? "")|\(kind ?? "")|\(title ?? "")" }
    var dayKind: RunPlanV2DayKind { RunPlanV2DayKind(raw: kind) }
    var isKey: Bool { is_key ?? false }
    var budgetStatus: Status { Status(rawValue: status ?? "") ?? .left }

    enum Status: String, Sendable { case left, done, dropped, rest }
}

/// What this week needs (flexible plans): `plan.week_budget`.
struct RunPlanV2WeekBudget: Codable, Equatable, Hashable, Sendable {
    var monday: String?
    @RunPlanV2List var items: [RunPlanV2WeekBudgetItem] = []
    @RunPlanV2Number var miles_planned: Double? = nil
    @RunPlanV2Number var miles_done: Double? = nil
    /// "This week: 15.2 mi · long 6 mi · 1 tempo · 1 intervals · 2 strides days."
    var text: String?
}

/// `ServedDay.limits` (days dated today or later): what a mid-run change may do.
struct RunPlanV2DayLimits: Codable, Equatable, Hashable, Sendable {
    /// The date's spike limit.
    @RunPlanV2Number var max_mi: Double? = nil
    /// Yesterday and tomorrow are not hard.
    @RunPlanV2Bool var hard_finish_ok: Bool? = nil
    /// `hard_finish_ok`, or the day is easy.
    @RunPlanV2Bool var strides_ok: Bool? = nil
}

/// The readiness today's options were ranked by.
struct RunPlanV2FlexReadiness: Codable, Equatable, Hashable, Sendable {
    @RunPlanV2Int var energy: Int? = nil
    @RunPlanV2Int var soreness: Int? = nil
    @RunPlanV2Int var time_available_min: Int? = nil
    @RunPlanV2Bool var fatigue: Bool? = nil
    @RunPlanV2Bool var from_checkin: Bool? = nil
}

/// A later day an option moves.
struct RunPlanV2FlexChange: Codable, Equatable, Hashable, Sendable {
    var local_date: String?
    var before_title: String?
    var after: RunPlanV2Day?
    /// Why this day changes, in plain words (server, Dec 5 2026); nil from an
    /// older server.
    var why: String?
}

/// A week an option touches: its planned miles before and after (server,
/// Dec 5 2026).
struct RunPlanV2FlexWeek: Codable, Equatable, Hashable, Sendable {
    var monday: String?
    @RunPlanV2Number var before_mi: Double? = nil
    @RunPlanV2Number var after_mi: Double? = nil
}

/// A session an option leaves out of the week.
struct RunPlanV2FlexDropped: Codable, Equatable, Hashable, Sendable {
    var local_date: String?
    var title: String?
    @RunPlanV2Number var distance_mi: Double? = nil
    var why: String?
}

/// One of today's options (`GET /run-plans/flex/options`).
struct RunPlanV2FlexOption: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// Stable: "session:<date>", "rest", "own", "extra", "makeup:<date>", "auto".
    var id: String
    /// session | rest | own | extra | auto
    var kind: String?
    var label: String?
    var reason: String?
    /// The full day today becomes.
    var day: RunPlanV2Day?
    @RunPlanV2List var changes: [RunPlanV2FlexChange] = []
    @RunPlanV2List var dropped: [RunPlanV2FlexDropped] = []
    @RunPlanV2List var weeks: [RunPlanV2FlexWeek] = []
    @RunPlanV2List var warnings: [String] = []
    @RunPlanV2Bool var recommended: Bool? = nil
    /// What today holds now (the runner's pick, or the plan's day). Server-told,
    /// so the check mark survives a reload and never sits on the wrong row.
    @RunPlanV2Bool var current: Bool? = nil
    /// The session's estimated minutes (0 for rest).
    @RunPlanV2Int var minutes: Int? = nil

    var isRecommended: Bool { recommended ?? false }
    var isCurrent: Bool { current ?? false }
    var isRest: Bool { kind == "rest" || id == "rest" }
    var isOwn: Bool { kind == "own" || id == "own" }
    /// "Let the plan decide" (contract §9): offered only for a locked date;
    /// picking it unlocks the day.
    var isAuto: Bool { kind == "auto" || id == "auto" }
}

struct RunPlanV2FlexOptions: Codable, Equatable, Sendable {
    var date: String?
    var readiness: RunPlanV2FlexReadiness?
    var rest_bank: RunPlanV2RestBank?
    @RunPlanV2List var options: [RunPlanV2FlexOption] = []

    /// The code's top pick (first `recommended`, else the first option).
    var recommended: RunPlanV2FlexOption? { options.first(where: \.isRecommended) ?? options.first }
    var alternatives: [RunPlanV2FlexOption] {
        let top = recommended?.id
        return options.filter { $0.id != top }
    }
}

/// `POST /run-plans/flex/pick`: the applied proposal and the days it changed.
struct RunPlanV2FlexPickResult: Codable, Equatable, Sendable {
    var proposal: RunPlanV2Proposal?
    @RunPlanV2List var days: [RunPlanV2Day] = []
}

/// `POST /run-plans/patterns`.
struct RunPlanV2PatternRequest: Codable, Equatable, Sendable {
    var today: String = RunPlanV2Date.todayKey()
    /// 0 = Monday … 6 = Sunday.
    var weekday: Int
    /// rest | busy | no_hard
    var kind: String
    /// ≤ 120 chars.
    var note: String?
    /// user | coach
    var source: String?
}

/// `POST /run-plans/day-notes` (today … +60).
struct RunPlanV2DayNoteRequest: Codable, Equatable, Sendable {
    var today: String = RunPlanV2Date.todayKey()
    var local_date: String
    /// rest | busy | no_hard
    var kind: String
    /// ≤ 120 chars.
    var note: String?
}

/// The coach's `suggest_pattern` (nothing is written until the user saves).
struct RunPlanV2PatternSuggestion: Codable, Equatable, Hashable, Sendable, Identifiable {
    var weekday: Int
    var kind: String
    var note: String?

    var id: String { "\(weekday)|\(kind)" }
    var request: RunPlanV2PatternRequest {
        RunPlanV2PatternRequest(weekday: weekday, kind: kind, note: note, source: "coach")
    }
}

/// The coach's `suggest_day_note` (nothing is written until the user saves).
struct RunPlanV2DayNoteSuggestion: Codable, Equatable, Hashable, Sendable, Identifiable {
    var local_date: String
    var kind: String
    var note: String?

    var id: String { "\(local_date)|\(kind)" }
    var request: RunPlanV2DayNoteRequest {
        RunPlanV2DayNoteRequest(local_date: local_date, kind: kind, note: note)
    }
}

// MARK: - Errors (§10)

/// Every `/run-plans/*` failure, mapped from the server's `{"error": code}`.
enum RunPlanV2Error: Error, Equatable {
    case plusRequired
    case noPlan
    case planExists
    case aiOff
    case aiModeMismatch
    case consentRequired
    /// 503 `ai_unavailable` (+ reason): show the formula plan.
    case aiUnavailable(reason: String?)
    case hardRuleViolation([RunPlanV2Violation])
    case deviationReasonRequired([RunPlanV2Deviation])
    case staleProposal
    case proposalNotPending(status: String?)
    case undoExpired
    case undoConflict
    /// 409 `stale_proposal` with `violations`: the plan changed since, and
    /// the change now breaks a HARD rule (the server marked it superseded).
    case proposalSuperseded([RunPlanV2Violation])
    /// 409 `proposal_not_pending` `{"status":"expired"}`: its days passed.
    case proposalExpired
    /// 409 `undo_conflicts_with_plan`: restoring the old days would break a
    /// HARD rule given later changes. Nothing was written.
    case undoConflictsWithPlan(localDate: String?, violations: [RunPlanV2Violation])
    case notFound(String)
    /// Any other 4xx code (e.g. `invalid_goals`, `past_date`).
    case invalid(String)
    case offline

    /// User-facing sentence. Never shows a raw code.
    var message: String {
        switch self {
        case .plusRequired: return String(localized: "Run plans are part of Mile A Day+.")
        case .noPlan: return String(localized: "You don't have a run plan yet.")
        case .planExists: return String(localized: "You already have a plan running.")
        case .aiOff, .aiModeMismatch, .aiUnavailable:
            return String(localized: "The AI Coach isn't available right now, so your plan follows the formula.")
        case .consentRequired: return String(localized: "Allow the AI Coach first.")
        case .hardRuleViolation:
            return String(localized: "That change would break a safety rule, so it wasn't made.")
        case .deviationReasonRequired:
            return String(localized: "That change needs a reason before it can go in.")
        case .staleProposal, .proposalSuperseded: return String(localized: "That change no longer fits your plan.")
        case .proposalNotPending: return String(localized: "That change was already handled.")
        case .proposalExpired: return String(localized: "That suggestion expired.")
        case .undoExpired: return String(localized: "Undo is only possible for 24 hours.")
        case .undoConflict: return String(localized: "A later change touched the same day, so this can't be undone.")
        case .undoConflictsWithPlan:
            return String(localized: "Can't undo that: it would break a safety rule in your plan, like two hard days in a row.")
        case .notFound: return String(localized: "That's no longer there.")
        case .invalid(let code): return RunPlanV2Error.friendly(code)
        case .offline: return String(localized: "Couldn't reach your plan right now. Try again in a moment.")
        }
    }

    /// The plan moved under the request: reload it so the stale card goes.
    var refreshesPlan: Bool {
        switch self {
        case .staleProposal, .proposalSuperseded, .proposalExpired, .proposalNotPending,
             .undoConflict, .undoConflictsWithPlan:
            return true
        default:
            return false
        }
    }

    private static func friendly(_ code: String) -> String {
        switch code {
        case "invalid_goals": return String(localized: "Those goals didn't work. Check the distances and times.")
        case "invalid_target_date":
            return String(localized: "Pick a date at least two weeks after the start and within a year.")
        case "fixed_walk_days_mismatch":
            return String(localized: "Pick one walk day for every day you don't run.")
        case "invalid_shoe": return String(localized: "One of those shoes is retired. Pick another.")
        case "invalid_effort": return String(localized: "Couldn't save how hard that run was. Try again in a moment.")
        case "past_date": return String(localized: "That day has already passed.")
        case "not_for_today": return String(localized: "This change isn't for today.")
        case "invalid_today": return String(localized: "Your phone's date looks off. Check Settings.")
        case "invalid_busy_days": return String(localized: "Pick up to 5 busy days.")
        case "not_flexible": return String(localized: "This plan has a fixed schedule.")
        case "option_gone": return String(localized: "That option no longer fits today. Here are the current ones.")
        case "pattern_exists": return String(localized: "That's already saved for that day.")
        default: return String(localized: "Couldn't update your plan right now. Try again in a moment.")
        }
    }
}
