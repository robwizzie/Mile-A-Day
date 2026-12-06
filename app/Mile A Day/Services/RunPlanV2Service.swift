import Combine
import Foundation

// MARK: - Endpoints

/// `/run-plans/*` (contract `mad-run-plans-api` v1.0). Stateless; the store
/// below holds what the screens show. Every read sends the phone's local day
/// (`?today=`), every write sends `"today"` in the body.
enum RunPlanV2Service {
    private struct Ignored: Decodable {}
    private struct ErrorBody: Decodable {
        let error: String?
        let reason: String?
        let status: String?
        /// `undo_conflicts_with_plan`: the day the undo would break.
        let local_date: String?
        @RunPlanV2List var violations: [RunPlanV2Violation] = []
        @RunPlanV2List var deviations: [RunPlanV2Deviation] = []
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        try JSONEncoder().encode(value)
    }

    private static func q(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
    }

    /// Runs one request and maps every failure to `RunPlanV2Error`, reading
    /// the full error body through `APIErrorBodySink`.
    private static func run<T: Decodable>(_ endpoint: String, method: HTTPMethod = .GET, body: Data? = nil,
                                          as type: T.Type) async throws -> T {
        let sink = APIErrorBodySink()
        do {
            return try await APIErrorBodySink.$current.withValue(sink) {
                try await APIClient.fancyFetch(endpoint: endpoint, method: method, body: body, responseType: type)
            }
        } catch {
            throw map(error, sink: sink)
        }
    }

    private static func map(_ error: Error, sink: APIErrorBodySink) -> RunPlanV2Error {
        if let mine = error as? RunPlanV2Error { return mine }
        let parsed = sink.body.flatMap { try? JSONDecoder().decode(ErrorBody.self, from: $0) }
        let code = parsed?.error ?? ""
        switch code {
        case "": break
        case "plus_required": return .plusRequired
        case "no_plan": return .noPlan
        case "plan_exists": return .planExists
        case "ai_off": return .aiOff
        case "ai_mode_mismatch": return .aiModeMismatch
        case "consent_required": return .consentRequired
        case "ai_unavailable": return .aiUnavailable(reason: parsed?.reason)
        case "hard_rule_violation": return .hardRuleViolation(parsed?.violations ?? [])
        case "deviation_reason_required": return .deviationReasonRequired(parsed?.deviations ?? [])
        case "stale_proposal":
            // With `violations`: the plan changed and the HARD rules now fail
            // (the server marked it superseded).
            let violations = parsed?.violations ?? []
            return violations.isEmpty ? .staleProposal : .proposalSuperseded(violations)
        case "proposal_not_pending":
            if parsed?.status == "expired" { return .proposalExpired }
            return .proposalNotPending(status: parsed?.status)
        case "undo_expired": return .undoExpired
        case "undo_conflict": return .undoConflict
        case "undo_conflicts_with_plan":
            return .undoConflictsWithPlan(localDate: parsed?.local_date, violations: parsed?.violations ?? [])
        case "proposal_not_found", "day_not_found", "effort_not_found": return .notFound(code)
        default: return .invalid(code)
        }
        if let api = error as? APIError {
            switch api {
            case .notFound: return .notFound("not_found")
            case .apiError(let m) where m == "plus_required": return .plusRequired
            case .badRequest(let m), .conflict(let m), .apiError(let m): return .invalid(m)
            default: break
            }
        }
        return .offline
    }

    private struct TodayBody: Encodable { let today: String }
    private static func todayBody(_ today: String) throws -> Data { try encode(TodayBody(today: today)) }

    // MARK: §1 Status and settings

    static func status(today: String = RunPlanV2Date.todayKey()) async throws -> RunPlanV2Status {
        try await run("/run-plans/status?today=\(q(today))", as: RunPlanV2Status.self)
    }

    private struct OptOutBody: Encodable { let user_opt_out: Bool }
    static func setCoachOptOut(_ optOut: Bool) async throws -> RunPlanV2AI {
        try await run("/run-plans/coach/settings", method: .PATCH, body: try encode(OptOutBody(user_opt_out: optOut)),
                      as: RunPlanV2AI.self)
    }

    private struct ConsentBody: Encodable { let accepted: Bool }
    static func setAnthropicConsent(_ accepted: Bool) async throws -> RunPlanV2AI {
        try await run("/run-plans/coach/anthropic-consent", method: .POST,
                      body: try encode(ConsentBody(accepted: accepted)), as: RunPlanV2AI.self)
    }

    // MARK: §2 Fitness profile

    static func uploadFitnessProfile(_ profile: RunPlanV2FitnessProfile) async throws -> RunPlanV2FitnessProfileEnvelope {
        try await run("/run-plans/fitness-profile", method: .PUT, body: try encode(profile),
                      as: RunPlanV2FitnessProfileEnvelope.self)
    }

    static func fitnessProfile() async throws -> RunPlanV2FitnessProfileEnvelope {
        try await run("/run-plans/fitness-profile", as: RunPlanV2FitnessProfileEnvelope.self)
    }

    // MARK: §3 Plans

    static func preview(_ request: RunPlanV2CreateRequest) async throws -> RunPlanV2PlanWithDays {
        try await run("/run-plans/preview", method: .POST, body: try encode(request), as: RunPlanV2PlanWithDays.self)
    }

    static func create(_ request: RunPlanV2CreateRequest) async throws -> RunPlanV2PlanWithDays {
        try await run("/run-plans", method: .POST, body: try encode(request), as: RunPlanV2PlanWithDays.self)
    }

    static func current(today: String = RunPlanV2Date.todayKey()) async throws -> RunPlanV2Current {
        try await run("/run-plans/current?today=\(q(today))", as: RunPlanV2Current.self)
    }

    private struct DaysEnvelope: Decodable { @RunPlanV2List var days: [RunPlanV2Day] = [] }
    static func days(from: String, to: String, today: String = RunPlanV2Date.todayKey()) async throws -> [RunPlanV2Day] {
        try await run("/run-plans/days?from=\(q(from))&to=\(q(to))&today=\(q(today))", as: DaysEnvelope.self).days
    }

    static func updatePlan(_ patch: RunPlanV2PlanPatch) async throws -> RunPlanV2Current {
        try await run("/run-plans/current", method: .PATCH, body: try encode(patch), as: RunPlanV2Current.self)
    }

    static func endPlan() async throws {
        _ = try await run("/run-plans/current", method: .DELETE, as: Ignored.self)
    }

    private struct HistoryEnvelope: Decodable { @RunPlanV2List var entries: [RunPlanV2HistoryEntry] = [] }
    static func history(limit: Int = 50, before: String? = nil) async throws -> [RunPlanV2HistoryEntry] {
        var path = "/run-plans/history?limit=\(limit)"
        if let before { path += "&before=\(q(before))" }
        return try await run(path, as: HistoryEnvelope.self).entries
    }

    // MARK: §4 Proposals

    private struct ProposalsEnvelope: Decodable { @RunPlanV2List var proposals: [RunPlanV2Proposal] = [] }
    private struct ProposalEnvelope: Decodable { let proposal: RunPlanV2Proposal }

    /// `status`: pending | scheduled | all
    static func proposals(status: String = "pending", limit: Int = 50) async throws -> [RunPlanV2Proposal] {
        try await run("/run-plans/proposals?status=\(q(status))&limit=\(limit)", as: ProposalsEnvelope.self).proposals
    }

    static func proposal(id: String) async throws -> RunPlanV2Proposal {
        try await run("/run-plans/proposals/\(q(id))", as: ProposalEnvelope.self).proposal
    }

    static func submitProposal(_ request: RunPlanV2ProposalRequest) async throws -> RunPlanV2Proposal {
        try await run("/run-plans/proposals", method: .POST, body: try encode(request), as: ProposalEnvelope.self).proposal
    }

    struct DecisionResult: Decodable {
        let proposal: RunPlanV2Proposal?
        @RunPlanV2List var days: [RunPlanV2Day] = []
    }

    static func apply(proposalId: String, today: String = RunPlanV2Date.todayKey()) async throws -> DecisionResult {
        try await run("/run-plans/proposals/\(q(proposalId))/apply", method: .POST, body: try todayBody(today),
                      as: DecisionResult.self)
    }

    static func applyAfterRun(proposalId: String, today: String = RunPlanV2Date.todayKey()) async throws -> DecisionResult {
        try await run("/run-plans/proposals/\(q(proposalId))/apply-after-run", method: .POST, body: try todayBody(today),
                      as: DecisionResult.self)
    }

    static func decline(proposalId: String, today: String = RunPlanV2Date.todayKey()) async throws -> DecisionResult {
        try await run("/run-plans/proposals/\(q(proposalId))/decline", method: .POST, body: try todayBody(today),
                      as: DecisionResult.self)
    }

    static func undo(proposalId: String, today: String = RunPlanV2Date.todayKey()) async throws -> DecisionResult {
        try await run("/run-plans/proposals/\(q(proposalId))/undo", method: .POST, body: try todayBody(today),
                      as: DecisionResult.self)
    }

    // MARK: §5 Coach tools

    static func coachContext(today: String = RunPlanV2Date.todayKey(), daysBack: Int = 14,
                             daysAhead: Int = 14) async throws -> (RunPlanV2CoachContext, Data) {
        let raw = try await run("/run-plans/coach/context?today=\(q(today))&days_back=\(daysBack)&days_ahead=\(daysAhead)",
                                as: RunPlanV2RawJSON.self)
        let decoded = (try? JSONDecoder().decode(RunPlanV2CoachContext.self, from: raw.data)) ?? RunPlanV2CoachContext()
        return (decoded, raw.data)
    }

    static func coachOptions(_ request: RunPlanV2OptionsRequest) async throws -> RunPlanV2OptionsResult {
        try await run("/run-plans/coach/options", method: .POST, body: try encode(request), as: RunPlanV2OptionsResult.self)
    }

    private struct BuildDayBody: Encodable { let today: String; let local_date: String; let day: RunPlanV2DaySpec }
    static func buildDay(localDate: String, day: RunPlanV2DaySpec,
                         today: String = RunPlanV2Date.todayKey()) async throws -> RunPlanV2BuildDayResult {
        try await run("/run-plans/coach/build-day", method: .POST,
                      body: try encode(BuildDayBody(today: today, local_date: localDate, day: day)),
                      as: RunPlanV2BuildDayResult.self)
    }

    private struct ValidateBody: Encodable { let today: String; let changes: [RunPlanV2DayChange] }
    static func validate(_ changes: [RunPlanV2DayChange],
                         today: String = RunPlanV2Date.todayKey()) async throws -> RunPlanV2ValidateResult {
        try await run("/run-plans/coach/validate", method: .POST,
                      body: try encode(ValidateBody(today: today, changes: changes)), as: RunPlanV2ValidateResult.self)
    }

    // Draft tools for the plan build (contract v3 §3): built from the
    // preview context, so they work before a plan exists and never validate
    // against an OLD plan on a rebuild. An older server answers 404: callers
    // fall back to the plan-bound tools (`isMissingEndpoint`).

    private struct DraftBuildDayBody: Encodable {
        let request: RunPlanV2CreateRequest
        let local_date: String
        let spec: RunPlanV2DaySpec
    }
    static func draftBuildDay(request: RunPlanV2CreateRequest, localDate: String,
                              spec: RunPlanV2DaySpec) async throws -> RunPlanV2BuildDayResult {
        try await run("/run-plans/draft/build-day", method: .POST,
                      body: try encode(DraftBuildDayBody(request: request, local_date: localDate, spec: spec)),
                      as: RunPlanV2BuildDayResult.self)
    }

    private struct DraftValidateBody: Encodable {
        let request: RunPlanV2CreateRequest
        let changes: [RunPlanV2DayChange]
    }
    static func draftValidate(request: RunPlanV2CreateRequest,
                              changes: [RunPlanV2DayChange]) async throws -> RunPlanV2ValidateResult {
        try await run("/run-plans/draft/validate", method: .POST,
                      body: try encode(DraftValidateBody(request: request, changes: changes)),
                      as: RunPlanV2ValidateResult.self)
    }

    /// The endpoint isn't on this server yet (404 with or without a body).
    static func isMissingEndpoint(_ error: Error) -> Bool {
        switch error as? RunPlanV2Error {
        case .notFound(let code)?: return code == "not_found"
        case .invalid(let code)?: return code == "not_found" || code.hasPrefix("Cannot ")
        default: return false
        }
    }

    /// `week` = that week's Monday. 404 / empty → nil (the card hides).
    static func weeklyReport(week: String) async throws -> RunPlanV2WeeklyReport? {
        do {
            let r = try await run("/run-plans/weekly-report?week=\(q(week))", as: RunPlanV2WeeklyReport.self)
            return r.isEmpty ? nil : r
        } catch let e as RunPlanV2Error {
            if case .notFound = e { return nil }
            if isMissingEndpoint(e) { return nil }
            throw e
        }
    }

    /// `distance`: mile | 5k | 10k | half | marathon
    static func estimate(distance: String, today: String = RunPlanV2Date.todayKey()) async throws -> RunPlanV2Estimate {
        try await run("/run-plans/coach/estimate?distance=\(q(distance))&today=\(q(today))", as: RunPlanV2Estimate.self)
    }

    private struct NotesResult: Decodable { @RunPlanV2Int var updated: Int? = nil }
    @discardableResult
    static func putNotes(_ request: RunPlanV2NotesRequest) async throws -> Int {
        try await run("/run-plans/coach/notes", method: .PUT, body: try encode(request), as: NotesResult.self).updated ?? 0
    }

    private struct CallsBody: Encodable { let calls: [RunPlanV2AICallLog] }
    @discardableResult
    static func uploadCalls(_ calls: [RunPlanV2AICallLog]) async throws -> RunPlanV2CallsAccepted {
        try await run("/run-plans/coach/calls", method: .POST, body: try encode(CallsBody(calls: calls)),
                      as: RunPlanV2CallsAccepted.self)
    }

    // MARK: §6 Triggers

    static func open(today: String = RunPlanV2Date.todayKey()) async throws -> RunPlanV2OpenResult {
        try await run("/run-plans/open", method: .POST, body: try todayBody(today), as: RunPlanV2OpenResult.self)
    }

    // MARK: §7 Check-ins and grades

    static func checkIn(_ request: RunPlanV2CheckinRequest) async throws -> RunPlanV2CheckinResult {
        try await run("/run-plans/checkins", method: .POST, body: try encode(request), as: RunPlanV2CheckinResult.self)
    }

    private struct CheckinsEnvelope: Decodable { @RunPlanV2List var checkins: [RunPlanV2Checkin] = [] }
    static func checkins(from: String, to: String) async throws -> [RunPlanV2Checkin] {
        try await run("/run-plans/checkins?from=\(q(from))&to=\(q(to))", as: CheckinsEnvelope.self).checkins
    }

    static func uploadGrade(_ upload: RunPlanV2GradeUpload) async throws -> RunPlanV2GradeResult {
        try await run("/run-plans/grades", method: .POST, body: try encode(upload), as: RunPlanV2GradeResult.self)
    }

    // MARK: §7b Effort guess (RPE)

    private static func path(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? s
    }

    static func submitEffort(_ upload: RunPlanV2EffortUpload) async throws -> RunPlanV2EffortResult {
        try await run("/run-plans/effort", method: .POST, body: try encode(upload), as: RunPlanV2EffortResult.self)
    }

    /// `404 effort_not_found` → `RunPlanV2Error.notFound`.
    static func effort(workoutId: String) async throws -> RunPlanV2EffortResult {
        try await run("/run-plans/effort/\(path(workoutId))", as: RunPlanV2EffortResult.self)
    }

    static func efforts(from: String? = nil, to: String? = nil) async throws -> RunPlanV2EffortList {
        var endpoint = "/run-plans/effort"
        if let from, let to { endpoint += "?from=\(q(from))&to=\(q(to))" }
        return try await run(endpoint, as: RunPlanV2EffortList.self)
    }

    private struct NoteBody: Encodable {
        let today: String
        let note: String
    }

    /// The runner's note about the run; "" clears it.
    static func noteEffort(workoutId: String, note: String,
                           today: String = RunPlanV2Date.todayKey()) async throws -> RunPlanV2NoteResult {
        try await run("/run-plans/effort/\(path(workoutId))/note", method: .POST,
                      body: try encode(NoteBody(today: today, note: note)), as: RunPlanV2NoteResult.self)
    }

    /// `rating` nil clears it (sent as an explicit null).
    private struct RatingBody: Encodable {
        let today: String
        let rating: Int?
        enum CodingKeys: String, CodingKey { case today, rating }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(today, forKey: .today)
            try c.encode(rating, forKey: .rating)
        }
    }

    static func rateEffort(workoutId: String, rating: Int?,
                           today: String = RunPlanV2Date.todayKey()) async throws -> RunPlanV2RatingResult {
        try await run("/run-plans/effort/\(path(workoutId))/rating", method: .POST,
                      body: try encode(RatingBody(today: today, rating: rating)), as: RunPlanV2RatingResult.self)
    }

    // MARK: Flexible plan (contract `mad-run-plans-flex-contract` §4–5)

    /// `date` = today … today + 6 (contract §9; 400 `invalid_today` outside
    /// that). 409 `not_flexible` on a fixed plan.
    static func flexOptions(date: String, today: String = RunPlanV2Date.todayKey()) async throws -> RunPlanV2FlexOptions {
        try await run("/run-plans/flex/options?date=\(q(date))&today=\(q(today))", as: RunPlanV2FlexOptions.self)
    }

    private struct FlexPickBody: Encodable { let today: String; let date: String; let option_id: String }
    /// The tap is the decision: the server applies it at once. 409
    /// `option_gone` when the options moved since they were read.
    static func flexPick(date: String, optionId: String,
                         today: String = RunPlanV2Date.todayKey()) async throws -> RunPlanV2FlexPickResult {
        try await run("/run-plans/flex/pick", method: .POST,
                      body: try encode(FlexPickBody(today: today, date: date, option_id: optionId)),
                      as: RunPlanV2FlexPickResult.self)
    }

    private struct FlexProposeBody: Encodable {
        let today: String; let date: String; let option_id: String; let source: String
    }
    /// The coach's pick, left pending for the user. `source`: apple | anthropic.
    static func flexPropose(date: String, optionId: String, source: String,
                            today: String = RunPlanV2Date.todayKey()) async throws -> RunPlanV2Proposal {
        try await run("/run-plans/flex/propose", method: .POST,
                      body: try encode(FlexProposeBody(today: today, date: date, option_id: optionId, source: source)),
                      as: ProposalEnvelope.self).proposal
    }

    private struct PatternsEnvelope: Decodable { @RunPlanV2List var patterns: [RunPlanV2Pattern] = [] }
    private struct DayNotesEnvelope: Decodable { @RunPlanV2List var day_notes: [RunPlanV2DayNote] = [] }

    /// Only after the user taps Save. 409 `pattern_exists` (same weekday + kind).
    static func addPattern(_ request: RunPlanV2PatternRequest) async throws -> [RunPlanV2Pattern] {
        try await run("/run-plans/patterns", method: .POST, body: try encode(request), as: PatternsEnvelope.self).patterns
    }

    static func deletePattern(id: String) async throws -> [RunPlanV2Pattern] {
        try await run("/run-plans/patterns/\(path(id))", method: .DELETE, as: PatternsEnvelope.self).patterns
    }

    /// Only after the user taps Save.
    static func addDayNote(_ request: RunPlanV2DayNoteRequest) async throws -> [RunPlanV2DayNote] {
        try await run("/run-plans/day-notes", method: .POST, body: try encode(request), as: DayNotesEnvelope.self).day_notes
    }

    static func deleteDayNote(date: String) async throws -> [RunPlanV2DayNote] {
        try await run("/run-plans/day-notes/\(path(date))", method: .DELETE, as: DayNotesEnvelope.self).day_notes
    }

    // MARK: §9 Anthropic (server-side coach)

    static func anthropic(_ request: RunPlanV2AnthropicRequest) async throws -> RunPlanV2AnthropicReply {
        try await run("/run-plans/coach/anthropic", method: .POST, body: try encode(request),
                      as: RunPlanV2AnthropicReply.self)
    }
}

/// A response body kept undecoded (the coach context goes to the model as-is).
struct RunPlanV2RawJSON: Decodable {
    let data: Data

    init(from decoder: Decoder) throws {
        let value = try RunPlanV2AnyJSON(from: decoder)
        data = (try? JSONSerialization.data(withJSONObject: value.object, options: [.fragmentsAllowed])) ?? Data()
    }
}

/// Minimal JSON tree, so `RunPlanV2RawJSON` can re-serialize what it was handed.
enum RunPlanV2AnyJSON: Decodable {
    case null, bool(Bool), number(Double), string(String), array([RunPlanV2AnyJSON]), object([String: RunPlanV2AnyJSON])

    init(from decoder: Decoder) throws {
        if let keyed = try? decoder.container(keyedBy: AnyKey.self) {
            var dict: [String: RunPlanV2AnyJSON] = [:]
            for key in keyed.allKeys { dict[key.stringValue] = try keyed.decode(RunPlanV2AnyJSON.self, forKey: key) }
            self = .object(dict)
            return
        }
        if var list = try? decoder.unkeyedContainer() {
            var items: [RunPlanV2AnyJSON] = []
            while !list.isAtEnd { items.append(try list.decode(RunPlanV2AnyJSON.self)) }
            self = .array(items)
            return
        }
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else { self = .string(try c.decode(String.self)) }
    }

    var object: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n): return n
        case .string(let s): return s
        case .array(let a): return a.map(\.object)
        case .object(let o): return o.mapValues(\.object)
        }
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
}

// MARK: - Store

/// The current plan, cached per account so the dashboard card paints on
/// launch. Refreshed on appear / foreground (throttled), on the first open
/// of the local day (`POST /open`), and after a workout syncs; replaced by
/// every mutation's response. The run-time coach and the Watch read
/// `today` / `current?.today?.segments` from here.
@MainActor
final class RunPlanV2Store: ObservableObject {
    static let shared = RunPlanV2Store()

    /// Server status (Plus, plan, AI routing). Works for non-members too.
    @Published private(set) var status: RunPlanV2Status?
    /// `GET /current`; nil without a plan.
    @Published private(set) var current: RunPlanV2Current?
    /// Pending proposals (excluding walk-day suggestions, which are `suggestions`).
    @Published private(set) var pendingProposals: [RunPlanV2Proposal] = []
    /// Walk-day suggestions (`walk_day_earned` / `walk_day_needed`).
    @Published private(set) var suggestions: [RunPlanV2Proposal] = []
    /// Proposals scheduled to apply after today's run.
    @Published private(set) var scheduledProposals: [RunPlanV2Proposal] = []
    /// A server answer (or this account's cache) is in hand.
    @Published private(set) var loaded = false
    @Published private(set) var isRefreshing = false
    /// The server said Plus is required.
    @Published private(set) var plusRequired = false
    /// Latest phone-computed fitness profile (local, not refetched).
    @Published private(set) var fitnessProfile: RunPlanV2FitnessProfile?
    /// Set once when the AI Coach falls back to the formula for the rest of
    /// the day (Apple's daily allowance used up, model unreachable). The plan
    /// home shows it once, then clears it via `acknowledgeCoachNotice()`.
    @Published var coachNotice: String?
    /// Proposal the user just applied, for the 24 h Undo toast.
    @Published private(set) var lastApplied: RunPlanV2Proposal?

    private var lastRefresh: Date?
    private var lastRefreshDay: String?
    private var syncTask: Task<Void, Never>?
    private var uploadObserver: NSObjectProtocol?
    private let cachePrefix = "runPlanV2Current|"
    private let openDayPrefix = "runPlanV2OpenDay|"
    /// Bumped by `reset()` (sign-out / account switch). A response started
    /// under an older generation, or for another user, is dropped.
    private var generation = 0

    /// Who a request was started for.
    private struct Session: Equatable {
        let generation: Int
        let userId: String?
    }

    private var session: Session { Session(generation: generation, userId: userId) }

    /// The request's account is still the signed-in one.
    private func isCurrent(_ s: Session) -> Bool { s == session && s.userId != nil }

    private init() {
        if let cached = loadCache() {
            adoptCurrent(cached, persist: false)
            loaded = true
        }
        // Posted by WorkoutSyncService after every successful upload.
        uploadObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("MAD_WorkoutsUploaded"), object: nil, queue: .main
        ) { _ in
            Task { @MainActor in RunPlanV2Store.shared.workoutDidSync() }
        }
    }

    // MARK: Derived

    var plan: RunPlanV2Plan? { current?.plan }
    var hasPlan: Bool { current != nil }
    var today: RunPlanV2Day? { current?.today }
    var nextRun: RunPlanV2Day? { current?.next_run }
    var week: [RunPlanV2Day] { current?.week ?? [] }
    var ai: RunPlanV2AI { current?.ai ?? status?.ai ?? .formulaOnly }
    var isPlus: Bool {
        if plusRequired { return false }
        return status?.isPlus ?? PlusStore.shared.isPlus
    }

    /// Which coach drives this phone right now.
    var coachTier: RunPlanV2CoachTier {
        switch ai.effectiveProvider {
        case .anthropic: return .anthropic
        case .apple: return AppleCoach.isAvailable ? .apple : .formula
        case .formula: return .formula
        }
    }

    // MARK: Other weeks (the plan home's swipeable week strip)

    /// Plan days of weeks other than the current one, keyed by the week's
    /// Monday. Dropped whenever a fresh plan lands (a change may move them).
    @Published private(set) var otherWeeks: [String: [RunPlanV2Day]] = [:]
    /// Weeks whose last read failed (the strip offers a retry).
    @Published private(set) var failedWeeks: Set<String> = []
    private var loadingWeeks: Set<String> = []
    /// Bumped when `otherWeeks` is dropped, so a read started before lands nowhere.
    private var weekEpoch = 0

    /// Furthest ahead the strip pages: the server serves up to 120 days out.
    nonisolated static let weeksAhead = 16

    /// Monday of `key`'s week (the server's `weekStart`: Monday … Sunday).
    nonisolated static func weekStart(of key: String) -> String {
        guard let d = RunPlanV2Date.date(from: key) else { return key }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let weekday = cal.component(.weekday, from: d) // 1 = Sunday … 7 = Saturday
        return RunPlanV2Date.addingDays(-((weekday + 5) % 7), to: key) ?? key
    }

    /// The days of the week starting `monday`: this week from `current`,
    /// others from the cache. nil = not loaded yet.
    func days(weekOf monday: String) -> [RunPlanV2Day]? {
        if monday == Self.weekStart(of: RunPlanV2Date.todayKey()) { return week }
        return otherWeeks[monday]
    }

    /// Reads one other week (`GET /days`) into `otherWeeks`. No-op when it's
    /// this week, already loading, or cached (unless `force`: a flex pick
    /// changed it; the cached days stay on screen until the read lands).
    func loadWeek(_ monday: String, force: Bool = false) async {
        guard monday != Self.weekStart(of: RunPlanV2Date.todayKey()),
              force || otherWeeks[monday] == nil, !loadingWeeks.contains(monday),
              let sunday = RunPlanV2Date.addingDays(6, to: monday) else { return }
        let started = session
        let epoch = weekEpoch
        loadingWeeks.insert(monday)
        failedWeeks.remove(monday)
        defer { loadingWeeks.remove(monday) }
        do {
            let days = try await RunPlanV2Service.days(from: monday, to: sunday)
            guard isCurrent(started), epoch == weekEpoch else { return }
            otherWeeks[monday] = days
                .filter { $0.dateKey >= monday && $0.dateKey <= sunday }
                .sorted { $0.dateKey < $1.dateKey }
        } catch {
            guard isCurrent(started), epoch == weekEpoch else { return }
            failedWeeks.insert(monday)
        }
    }

    private func dropOtherWeeks() {
        weekEpoch += 1
        if !otherWeeks.isEmpty { otherWeeks = [:] }
        if !failedWeeks.isEmpty { failedWeeks = [] }
    }

    /// The proposal for `localDate` that the user still has to decide.
    func pendingProposal(touching localDate: String) -> RunPlanV2Proposal? {
        (pendingProposals + suggestions).first { $0.touches(localDate) }
    }

    func proposal(id: String) -> RunPlanV2Proposal? {
        (pendingProposals + suggestions + scheduledProposals).first { $0.id == id }
    }

    private var userId: String? {
        guard let id = SessionIdentity.cachedUserId, !id.isEmpty else { return nil }
        return id
    }

    // MARK: Reads

    /// Cheap on every appear / foreground: skips if refreshed in the last
    /// minute on the same local day. Runs the first-open-of-day pass once.
    func refreshIfStale() async {
        let day = RunPlanV2Date.todayKey()
        if let lastRefresh, lastRefreshDay == day, Date().timeIntervalSince(lastRefresh) < 60 { return }
        await refresh()
    }

    func refresh() async {
        guard TokenStore.hasTokens, userId != nil, !isRefreshing else { return }
        let started = session
        isRefreshing = true
        defer { if started.generation == generation { isRefreshing = false } }
        let today = RunPlanV2Date.todayKey()
        do {
            let s = try await RunPlanV2Service.status(today: today)
            guard isCurrent(started) else { return }
            status = s
            plusRequired = !s.isPlus
            guard s.isPlus else {
                clearPlanState()
                loaded = true
                return
            }
            guard s.hasPlan else {
                clearPlanState()
                loaded = true
                lastRefresh = Date()
                lastRefreshDay = today
                return
            }
            await runFirstOpenIfNeeded(today: today)
            guard isCurrent(started) else { return }
            let fresh = try await RunPlanV2Service.current(today: today)
            guard isCurrent(started) else { return }
            adoptCurrent(fresh)
            loaded = true
            lastRefresh = Date()
            lastRefreshDay = today
            RunFitnessAnalyzer.shared.refreshIfStale()
        } catch RunPlanV2Error.plusRequired {
            guard isCurrent(started) else { return }
            plusRequired = true
            clearPlanState()
            loaded = true
        } catch RunPlanV2Error.noPlan {
            guard isCurrent(started) else { return }
            clearPlanState()
            loaded = true
        } catch {
            // Keep what we have; the next appear retries.
        }
    }

    /// First app open of the local day: the server's formula pass, then the
    /// phone's own model when Apple's coach is on. Idempotent per day.
    private func runFirstOpenIfNeeded(today: String) async {
        guard let userId else { return }
        let started = session
        let key = openDayPrefix + userId
        guard UserDefaults.standard.string(forKey: key) != today else { return }
        do {
            let result = try await RunPlanV2Service.open(today: today)
            guard isCurrent(started) else { return }
            UserDefaults.standard.set(today, forKey: key)
            if let ai = result.ai { status?.ai = ai }
            if coachTier.isAI {
                Task { await RunPlanCoach.runBackgroundPass(trigger: .firstOpen) }
            }
        } catch {
            // Not marked: the next refresh tries again.
        }
    }

    /// After a workout uploads: the server grades and runs its formula pass
    /// asynchronously, so wait a moment, refetch, then let Apple's coach look.
    func workoutDidSync() {
        guard TokenStore.hasTokens, hasPlan || status?.hasPlan == true else { return }
        // A history import posts one upload per batch: coalesce them.
        syncTask?.cancel()
        syncTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            lastRefresh = nil
            await refresh()
            RunFitnessAnalyzer.shared.invalidate()
            RunFitnessAnalyzer.shared.refreshIfStale()
            // The coach's after-run model pass waits until the runner has left
            // the grade screen (up to 10 minutes): it ran at the exact moment
            // that screen froze (Nov 28), and nothing on it needs the pass.
            var waited = 0
            while RunPlanPostRunView.openCount > 0, waited < 600, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                waited += 2
            }
            guard !Task.isCancelled else { return }
            if coachTier.isAI { await RunPlanCoach.runBackgroundPass(trigger: .afterRun) }
        }
    }

    /// Refetch `/current` without the status / open pass.
    func refreshQuietly() async {
        guard TokenStore.hasTokens, hasPlan else { return }
        let started = session
        if let fresh = try? await RunPlanV2Service.current(), isCurrent(started) { adoptCurrent(fresh) }
    }

    func loadScheduled() async {
        guard hasPlan else { return }
        let started = session
        if let list = try? await RunPlanV2Service.proposals(status: "scheduled"), isCurrent(started) {
            scheduledProposals = list
        }
    }

    /// Fetches a proposal not in hand (a push tap).
    func fetchProposal(id: String) async throws -> RunPlanV2Proposal {
        if let p = proposal(id: id) { return p }
        return try await RunPlanV2Service.proposal(id: id)
    }

    func history(limit: Int = 50, before: String? = nil) async throws -> [RunPlanV2HistoryEntry] {
        try await call { try await RunPlanV2Service.history(limit: limit, before: before) }
    }

    // MARK: Writes

    func preview(_ request: RunPlanV2CreateRequest) async throws -> RunPlanV2PlanWithDays {
        try await call { try await RunPlanV2Service.preview(request) }
    }

    func create(_ request: RunPlanV2CreateRequest) async throws {
        _ = try await call { try await RunPlanV2Service.create(request) }
        lastRefresh = nil
        await refresh()
    }

    func update(_ patch: RunPlanV2PlanPatch) async throws {
        let started = session
        let fresh = try await call { try await RunPlanV2Service.updatePlan(patch) }
        guard isCurrent(started) else { return }
        adoptCurrent(fresh)
    }

    func endPlan() async throws {
        let started = session
        try await call { try await RunPlanV2Service.endPlan() }
        guard isCurrent(started) else { return }
        clearPlanState()
        status?.has_plan = false
    }

    func apply(_ proposal: RunPlanV2Proposal) async throws {
        let started = session
        let result = try await call { try await RunPlanV2Service.apply(proposalId: proposal.id) }
        guard isCurrent(started) else { return }
        lastApplied = result.proposal ?? proposal
        await afterDecision()
    }

    func applyAfterRun(_ proposal: RunPlanV2Proposal) async throws {
        _ = try await call { try await RunPlanV2Service.applyAfterRun(proposalId: proposal.id) }
        await afterDecision()
        await loadScheduled()
    }

    func decline(_ proposal: RunPlanV2Proposal) async throws {
        let started = session
        _ = try await call { try await RunPlanV2Service.decline(proposalId: proposal.id) }
        guard isCurrent(started) else { return }
        pendingProposals.removeAll { $0.id == proposal.id }
        suggestions.removeAll { $0.id == proposal.id }
        await afterDecision()
    }

    func undo(_ proposal: RunPlanV2Proposal) async throws {
        let started = session
        _ = try await call { try await RunPlanV2Service.undo(proposalId: proposal.id) }
        guard isCurrent(started) else { return }
        if lastApplied?.id == proposal.id { lastApplied = nil }
        await afterDecision()
    }

    func clearLastApplied() { lastApplied = nil }

    /// Check-in before the run. Returns the formula's proposal; AI tiers then
    /// build their own (which supersedes it) — see `RunPlanPreRunModel`.
    func checkIn(_ request: RunPlanV2CheckinRequest) async throws -> RunPlanV2CheckinResult {
        let started = session
        let result = try await call { try await RunPlanV2Service.checkIn(request) }
        if let p = result.proposal, isCurrent(started) { absorb(p) }
        return result
    }

    /// The phone's grade inputs after a run (live coach calls this).
    func uploadGrade(_ upload: RunPlanV2GradeUpload) async throws -> RunPlanV2GradeResult {
        let started = session
        let result = try await call { try await RunPlanV2Service.uploadGrade(upload) }
        if isCurrent(started) { result.proposals.forEach(absorb) }
        await refreshQuietly()
        return result
    }

    /// The phone's effort guess for a run (`POST /effort`).
    func submitEffort(_ upload: RunPlanV2EffortUpload) async throws -> RunPlanV2EffortResult {
        try await call { try await RunPlanV2Service.submitEffort(upload) }
    }

    /// The user's 1–10 answer. The server may answer with an
    /// `effort_fatigue` / `effort_progression` proposal; the plan is refetched.
    /// Saves the runner's note; a proposal it makes lands with the others.
    func noteEffort(workoutId: String, note: String) async throws -> RunPlanV2NoteResult {
        let started = session
        let result = try await call { try await RunPlanV2Service.noteEffort(workoutId: workoutId, note: note) }
        if isCurrent(started) { result.proposals.forEach(absorb) }
        if !result.proposals.isEmpty { await refreshQuietly() }
        return result
    }

    func rateEffort(workoutId: String, rating: Int?) async throws -> RunPlanV2RatingResult {
        let started = session
        let result = try await call { try await RunPlanV2Service.rateEffort(workoutId: workoutId, rating: rating) }
        if isCurrent(started) { result.proposals.forEach(absorb) }
        await refreshQuietly()
        return result
    }

    // MARK: Flexible plan

    /// The plan picks each day with the runner (`schedule_mode: flexible`).
    var isFlexible: Bool { plan?.isFlexible ?? false }

    /// Today's options (`GET /flex/options`), for `flexOptionsDate`.
    @Published private(set) var flexOptions: RunPlanV2FlexOptions?
    @Published private(set) var flexOptionsDate: String?
    @Published private(set) var flexOptionsLoading = false
    /// The last read failed (the section offers a retry).
    @Published private(set) var flexOptionsFailed = false
    /// The option the runner picked today (cleared when the day changes).
    @Published private(set) var pickedFlexOption: (date: String, id: String)?
    private var flexOptionsAt: Date?
    /// Dates the last pick moved (its proposal's changes, minus the picked
    /// date), stamped with the local day they were picked on.
    @Published private(set) var flexMoved: (day: String, dates: Set<String>)?

    /// The plan page's orange dots: what the last pick moved, kept in memory
    /// until the day changes, the next pick, or a pull to refresh.
    var flexMovedDates: Set<String> {
        guard let moved = flexMoved, moved.day == RunPlanV2Date.todayKey() else { return [] }
        return moved.dates
    }

    func clearFlexMoved() {
        if flexMoved != nil { flexMoved = nil }
    }

    /// The options for any date today … today + 6 (the day sheet holds its
    /// own copy; the cached `flexOptions` stay today's).
    func fetchFlexOptions(for date: String) async throws -> RunPlanV2FlexOptions {
        try await call { try await RunPlanV2Service.flexOptions(date: date) }
    }

    /// Reads the options for `date` on a flexible plan. Skips a read under a
    /// minute old for the same date unless `force` (after a check-in, whose
    /// readiness re-ranks them).
    func loadFlexOptions(date: String = RunPlanV2Date.todayKey(), force: Bool = false) async {
        guard isFlexible else {
            if flexOptions != nil { flexOptions = nil; flexOptionsDate = nil }
            return
        }
        if !force, flexOptionsDate == date, flexOptions != nil, let at = flexOptionsAt,
           Date().timeIntervalSince(at) < 60 { return }
        guard !flexOptionsLoading || force else { return }
        let started = session
        flexOptionsLoading = true
        flexOptionsFailed = false
        defer { if isCurrent(started) { flexOptionsLoading = false } }
        do {
            let fresh = try await call { try await RunPlanV2Service.flexOptions(date: date) }
            guard isCurrent(started) else { return }
            flexOptions = fresh
            flexOptionsDate = date
            flexOptionsAt = Date()
            if let picked = pickedFlexOption, picked.date != date { pickedFlexOption = nil }
        } catch RunPlanV2Error.invalid(let code) where code == "not_flexible" {
            guard isCurrent(started) else { return }
            flexOptions = nil
            flexOptionsDate = nil
            await refreshQuietly()
        } catch {
            guard isCurrent(started) else { return }
            flexOptionsFailed = true
        }
    }

    /// The runner's tap on one of a date's options (today … today + 6): the
    /// server applies it at once (a `flex_pick` proposal, undoable like any
    /// other) and locks that date. Then the plan, every other week the pick
    /// touched, and today's options are read again; the moved dates get the
    /// page's dots. `option_gone` reloads today's options before it throws
    /// (the day sheet reloads its own).
    func pickFlexOption(_ option: RunPlanV2FlexOption, date: String = RunPlanV2Date.todayKey()) async throws {
        let started = session
        let today = RunPlanV2Date.todayKey()
        do {
            let result = try await call { try await RunPlanV2Service.flexPick(date: date, optionId: option.id) }
            guard isCurrent(started) else { return }
            if let p = result.proposal { lastApplied = p }
            pickedFlexOption = (date: date, id: option.id)
            var moved = Set(result.proposal?.changes.compactMap(\.local_date) ?? [])
            moved.remove(date)
            flexMoved = (day: today, dates: moved)
            await refreshQuietly()
            guard isCurrent(started) else { return }
            let thisWeek = Self.weekStart(of: today)
            var weeks = Set(moved.map { Self.weekStart(of: $0) })
            weeks.insert(Self.weekStart(of: date))
            weeks.remove(thisWeek)
            for monday in weeks.sorted() { await loadWeek(monday, force: true) }
            await loadFlexOptions(date: today, force: true)
        } catch RunPlanV2Error.invalid(let code) where code == "option_gone" {
            if isCurrent(started), date == today { await loadFlexOptions(date: today, force: true) }
            throw RunPlanV2Error.invalid(code)
        }
    }

    /// The coach's pick, left pending (the chat shows it as a card).
    @discardableResult
    func proposeFlexOption(date: String, optionId: String, source: String) async throws -> RunPlanV2Proposal {
        let started = session
        let proposal = try await call {
            try await RunPlanV2Service.flexPropose(date: date, optionId: optionId, source: source)
        }
        if isCurrent(started) { absorb(proposal) }
        return proposal
    }

    func addPattern(_ request: RunPlanV2PatternRequest) async throws {
        let started = session
        let list = try await call { try await RunPlanV2Service.addPattern(request) }
        guard isCurrent(started) else { return }
        setSchedule(patterns: list)
        await afterScheduleChange()
    }

    func deletePattern(id: String) async throws {
        let started = session
        let list = try await call { try await RunPlanV2Service.deletePattern(id: id) }
        guard isCurrent(started) else { return }
        setSchedule(patterns: list)
        await afterScheduleChange()
    }

    func addDayNote(_ request: RunPlanV2DayNoteRequest) async throws {
        let started = session
        let list = try await call { try await RunPlanV2Service.addDayNote(request) }
        guard isCurrent(started) else { return }
        setSchedule(dayNotes: list)
        await afterScheduleChange()
    }

    func deleteDayNote(date: String) async throws {
        let started = session
        let list = try await call { try await RunPlanV2Service.deleteDayNote(date: date) }
        guard isCurrent(started) else { return }
        setSchedule(dayNotes: list)
        await afterScheduleChange()
    }

    /// The served lists, at once (the refetch after may lag).
    private func setSchedule(patterns: [RunPlanV2Pattern]? = nil, dayNotes: [RunPlanV2DayNote]? = nil) {
        guard var fresh = current else { return }
        if let patterns { fresh.plan.patterns = patterns }
        if let dayNotes { fresh.plan.day_notes = dayNotes }
        current = fresh
        saveCache()
    }

    /// A pattern or note can move days: re-read the plan and today's options.
    private func afterScheduleChange() async {
        await refreshQuietly()
        if isFlexible { await loadFlexOptions(force: true) }
    }

    private func clearFlexState() {
        flexOptions = nil
        flexOptionsDate = nil
        flexOptionsAt = nil
        flexOptionsFailed = false
        flexOptionsLoading = false
        pickedFlexOption = nil
        flexMoved = nil
    }

    func setCoachOptOut(_ optOut: Bool) async throws {
        let started = session
        let ai = try await call { try await RunPlanV2Service.setCoachOptOut(optOut) }
        if isCurrent(started) { setAI(ai) }
    }

    func setAnthropicConsent(_ accepted: Bool) async throws {
        let started = session
        let ai = try await call { try await RunPlanV2Service.setAnthropicConsent(accepted) }
        if isCurrent(started) { setAI(ai) }
    }

    /// A proposal the phone's coach (or the server's Anthropic coach) made.
    func absorb(_ proposal: RunPlanV2Proposal) {
        guard proposal.isPending else { return }
        if proposal.isWalkSuggestion {
            suggestions.removeAll { $0.id == proposal.id || overlaps($0, proposal) }
            suggestions.append(proposal)
        } else {
            pendingProposals.removeAll { $0.id == proposal.id || overlaps($0, proposal) }
            pendingProposals.append(proposal)
        }
    }

    func setFitnessProfile(_ profile: RunPlanV2FitnessProfile?) { fitnessProfile = profile }

    func noteCoachFallback(_ message: String) {
        guard coachNotice == nil else { return }
        coachNotice = message
    }

    func acknowledgeCoachNotice() { coachNotice = nil }

    /// Sign-out: the cached plan belongs to the account we're leaving.
    func reset() {
        // In-flight requests of the account we're leaving must not land.
        generation += 1
        syncTask?.cancel()
        syncTask = nil
        isRefreshing = false
        PlanRunWatchSync.clearForSignOut()
        clearPlanState(clearCache: false)
        status = nil
        loaded = false
        plusRequired = false
        fitnessProfile = nil
        coachNotice = nil
        lastRefresh = nil
    }

    // MARK: Internals

    private func overlaps(_ a: RunPlanV2Proposal, _ b: RunPlanV2Proposal) -> Bool {
        // The server supersedes an older pending proposal touching the same date.
        a.changes.contains { c in b.changes.contains { $0.local_date == c.local_date } }
    }

    private func afterDecision() async {
        await refreshQuietly()
    }

    private func setAI(_ ai: RunPlanV2AI) {
        status?.ai = ai
        current?.ai = ai
    }

    private func call<T>(_ work: () async throws -> T) async throws -> T {
        let started = session
        do {
            return try await work()
        } catch let e as RunPlanV2Error {
            // Another account's failure says nothing about this one.
            guard isCurrent(started) else { throw e }
            if e == .plusRequired { plusRequired = true }
            if e == .noPlan { clearPlanState() }
            // The plan moved under this proposal (or its days passed): show
            // the plan as it is now, without the stale card.
            if e.refreshesPlan { Task { await self.refreshQuietly() } }
            throw e
        } catch {
            throw RunPlanV2Error.offline
        }
    }

    private func adoptCurrent(_ fresh: RunPlanV2Current, persist: Bool = true) {
        if fresh != current { dropOtherWeeks() }
        current = fresh
        pendingProposals = fresh.pending_proposals.filter { $0.isPending && !$0.isWalkSuggestion }
        suggestions = fresh.suggestions.filter(\.isPending)
        if let ai = fresh.ai { status?.ai = ai }
        plusRequired = false
        if persist { saveCache() }
    }

    private func clearPlanState(clearCache: Bool = true) {
        current = nil
        pendingProposals = []
        suggestions = []
        scheduledProposals = []
        lastApplied = nil
        dropOtherWeeks()
        clearFlexState()
        if clearCache { self.clearCache() }
    }

    private func saveCache() {
        // Keeps the goals' server estimates (request bodies never carry them).
        guard let userId, let current, let data = try? RunPlanV2GoalCache.encoder().encode(current) else { return }
        UserDefaults.standard.set(data, forKey: cachePrefix + userId)
    }

    private func clearCache() {
        guard let userId else { return }
        UserDefaults.standard.removeObject(forKey: cachePrefix + userId)
    }

    private func loadCache() -> RunPlanV2Current? {
        guard let userId, let data = UserDefaults.standard.data(forKey: cachePrefix + userId) else { return nil }
        return try? JSONDecoder().decode(RunPlanV2Current.self, from: data)
    }
}

/// Which coach drives the plan on this phone right now.
enum RunPlanV2CoachTier: String, Sendable {
    /// Code only (every Plus member).
    case formula
    /// Apple's model on this phone.
    case apple
    /// Claude, run by our server.
    case anthropic

    var isAI: Bool { self != .formula }
}
