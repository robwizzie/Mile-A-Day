import Foundation

// Backs HIIT history up to the account (`PUT /hiit/sync`) and restores it on
// a phone that has none. The phone stays the one that plans and learns
// (`HIITPlanner`); the server only keeps what it recorded, so the session
// count and the speeds a runner worked up to survive a new phone.
enum HIITSync {
    private struct WireRep: Codable {
        var mph: Double
        var belt_measured: Bool?
        var peak_hr: Int?
        var recover_seconds: Int?
        var slow_recovery: Bool?
    }

    private struct WireSession: Codable {
        var id: String
        var started_at: String
        var local_date: String?
        var planned_reps: Int
        var run_mph: Double
        var walk_mph: Double
        var max_hr: Int?
        var stopped_early: Bool?
        var feel: Int?
        var reps: [WireRep]
    }

    private struct WireProfile: Codable {
        var run_mph: Double?
        var walk_mph: Double?
        var reps: Int?
        var observed_peak_hr: Int?
        var last_adjustment: String?
    }

    private struct Body: Encodable {
        var sessions: [WireSession]
        var profile: WireProfile?
    }

    private struct State: Decodable {
        var total_sessions: Int?
        var sessions: [WireSession]?
        var profile: WireProfile?
    }

    private static let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plainStamp = ISO8601DateFormatter()

    @MainActor private static var running = false
    @MainActor private static var again = false

    /// Fire and forget: after a session is saved or rated, and when the app
    /// comes to the front.
    /// Mirrors backend `HIIT_MEDAL_COUNTS`.
    private static let medalCounts = [1, 5, 10, 25, 50]

    static func syncSoon() {
        Task { @MainActor in await sync() }
    }

    /// Send what this phone has, take back what the account has. Quiet on
    /// failure: the next call sends everything again (the server ignores
    /// sessions it already holds).
    @MainActor
    static func sync() async {
        guard TokenStore.hasTokens, let token = TokenStore.accessToken,
              let me = TokenUtils.subject(from: token) else { return }
        guard !running else { again = true; return }
        running = true
        defer {
            running = false
            if again { again = false; syncSoon() }
        }

        let local = owned(HIITStore.load(), by: me)
        let body = Body(
            sessions: local.sessions.map(wire),
            profile: local.sessions.isEmpty ? nil : WireProfile(
                run_mph: local.runMph, walk_mph: local.walkMph, reps: local.reps,
                observed_peak_hr: local.observedPeakHR, last_adjustment: local.lastAdjustment?.rawValue))
        guard let data = try? JSONEncoder().encode(body),
              let state = try? await APIClient.fancyFetch(
                endpoint: "/hiit/sync", method: .PUT, body: data, responseType: State.self)
        else { return }

        // Read again: a session may have finished while the request was out.
        var profile = owned(HIITStore.load(), by: me)
        let known = Set(profile.sessions.map(\.id))
        let restored = (state.sessions ?? []).compactMap(record).filter { !known.contains($0.id) }
        if !restored.isEmpty {
            profile.sessions = (profile.sessions + restored).sorted { $0.date < $1.date }
        }
        // The server's profile only fills a phone that has learned nothing.
        if profile.runMph == nil, let saved = state.profile {
            profile.runMph = saved.run_mph
            profile.walkMph = saved.walk_mph ?? profile.walkMph
            profile.reps = saved.reps
            profile.observedPeakHR = saved.observed_peak_hr
            profile.lastAdjustment = saved.last_adjustment.flatMap(HIITAdjustment.init(rawValue:))
        }
        let before = local.totalCount ?? 0
        let total = max(state.total_sessions ?? 0, profile.sessions.count)
        profile.totalCount = total
        profile.ownerId = me
        HIITStore.save(profile)
        // The server grants a medal at these counts as part of the sync:
        // fetch it now so it shows after this session, not at the next launch.
        if medalCounts.contains(where: { before < $0 && $0 <= total }) {
            await UserManager.shared.refreshBadgesFromServer()
        }
    }

    /// History recorded under another account is not this one's to upload.
    private static func owned(_ profile: HIITProfile, by me: String) -> HIITProfile {
        if let owner = profile.ownerId, owner != me { return HIITProfile() }
        return profile
    }

    private static func wire(_ s: HIITSessionRecord) -> WireSession {
        WireSession(
            id: s.id.uuidString.lowercased(), started_at: stamp.string(from: s.date),
            local_date: DayKeyFormatter.string(from: s.date), planned_reps: s.plannedReps,
            run_mph: s.runMph, walk_mph: s.walkMph, max_hr: s.maxHR,
            stopped_early: s.stoppedEarly, feel: s.feel,
            reps: s.reps.map {
                WireRep(mph: $0.mph, belt_measured: $0.beltMeasured, peak_hr: $0.peakHR,
                        recover_seconds: $0.recoverSeconds, slow_recovery: $0.slowRecovery)
            })
    }

    private static func record(_ s: WireSession) -> HIITSessionRecord? {
        guard let id = UUID(uuidString: s.id),
              let date = stamp.date(from: s.started_at) ?? plainStamp.date(from: s.started_at),
              !s.reps.isEmpty else { return nil }
        return HIITSessionRecord(
            id: id, date: date, plannedReps: s.planned_reps, runMph: s.run_mph, walkMph: s.walk_mph,
            maxHR: s.max_hr,
            reps: s.reps.map {
                HIITRepRecord(mph: $0.mph, beltMeasured: $0.belt_measured ?? false, peakHR: $0.peak_hr,
                              recoverSeconds: $0.recover_seconds, slowRecovery: $0.slow_recovery ?? false)
            },
            stoppedEarly: s.stopped_early ?? false, feel: s.feel)
    }
}
