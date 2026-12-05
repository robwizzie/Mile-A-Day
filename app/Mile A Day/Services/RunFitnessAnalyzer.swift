import Combine
import Foundation
import HealthKit
import os

/// Run Plans v2 fitness analysis, ON THE PHONE (build spec §3, research rules
/// 14–18). Reads the last 100 running workouts from HealthKit with their full
/// heart-rate and distance sample series, finds steady running segments, and
/// computes the compact `RunPlanV2FitnessProfile` — the only thing that
/// leaves the phone (`PUT /run-plans/fitness-profile`). Raw samples never do.
///
/// Heart rate, resting HR, HRV and date of birth are NOT in
/// `HealthKitManager.healthKitReadTypes` (growing that set re-prompts every
/// install). They're asked for once, from plan setup's "What I found" step
/// (`requestAccess()`); before that, or if denied, the profile has no HR and
/// the coach describes effort instead of zones.
@MainActor
final class RunFitnessAnalyzer: ObservableObject {
    static let shared = RunFitnessAnalyzer()

    @Published private(set) var profile: RunPlanV2FitnessProfile?
    @Published private(set) var isAnalyzing = false
    /// The last analysis failed (HealthKit locked / unavailable).
    @Published private(set) var failed = false

    private var task: Task<RunPlanV2FitnessProfile?, Never>?
    private let cachePrefix = "runPlanV2FitnessProfileV2|"
    private let uploadedPrefix = "runPlanV2FitnessUploadedAt|"
    /// Legacy (v1) flag: the heart-rate ask was answered. Read for migration.
    static let accessAskedKey = "runPlanV2HRAccessAsked"
    /// The read-ask version the user answered (0 = never). Each version adds
    /// types; a user on an older one sees the plan screen's card once
    /// (`RunPlanHealthAccessCard`) and is never asked silently.
    static let accessVersionKey = "runPlanHRAccessVersion"
    /// v1: heart rate, resting HR, HRV, age. v2 (Nov 29 2026): + VO2 max,
    /// heart-rate recovery, running form metrics, sleep, respiratory rate,
    /// wrist temperature, workout effort, steps.
    static let currentAccessVersion = 2
    /// The card for this version was dismissed ("Not now").
    static let accessCardDismissedKey = "runPlanHRAccessCardDismissedVersion"
    /// The answered version, published so the card hides once answered.
    @Published private(set) var accessVersion: Int = RunFitnessAnalyzer.storedAccessVersion
    /// Recompute at most this often unless a new run invalidates it.
    private let maxAge: TimeInterval = 12 * 3600
    /// Bump when the analysis itself changes, so a new build recomputes the
    /// cached profile at once instead of up to 12 h later (2 = uneven
    /// stretches are never all-out, Dec 2 2026; 3 = first-mile zone-2 start
    /// speed, Dec 4 2026).
    static let analysisVersion = 3
    private static let analysisVersionKey = "runFitnessAnalysisVersion"
    private var invalidated = false
    /// One profile upload at a time (refreshes can overlap).
    private var uploading = false

    private init() {
        if let cached = loadCache() { profile = cached }
    }

    /// The extra read types this feature needs (asked on a tap only: plan
    /// setup, or the plan screen's card). Newer types resolve at runtime.
    nonisolated static var extraReadTypes: Set<HKObjectType> {
        var set = Set<HKObjectType>()
        let quantities: [HKQuantityTypeIdentifier] = [
            .heartRate, .restingHeartRate, .heartRateVariabilitySDNN,
            // v2
            .vo2Max, .respiratoryRate, .stepCount,
        ]
        for id in quantities {
            if let t = HKObjectType.quantityType(forIdentifier: id) { set.insert(t) }
        }
        if #available(iOS 16.0, *) {
            let v16: [HKQuantityTypeIdentifier] = [
                .heartRateRecoveryOneMinute, .runningSpeed, .runningPower, .runningStrideLength,
                .runningGroundContactTime, .runningVerticalOscillation, .appleSleepingWristTemperature,
            ]
            for id in v16 {
                if let t = HKObjectType.quantityType(forIdentifier: id) { set.insert(t) }
            }
        }
        if #available(iOS 18.0, *) {
            let v18: [HKQuantityTypeIdentifier] = [.workoutEffortScore, .estimatedWorkoutEffortScore]
            for id in v18 {
                if let t = HKObjectType.quantityType(forIdentifier: id) { set.insert(t) }
            }
        }
        if let t = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) { set.insert(t) }
        if let t = HKObjectType.characteristicType(forIdentifier: .dateOfBirth) { set.insert(t) }
        // Calories (`CalorieInputs`, Keytel 2005 / ACSM by weight): asked here,
        // with the Run Plans types the runner opted into, never on app launch.
        if let t = HKObjectType.characteristicType(forIdentifier: .biologicalSex) { set.insert(t) }
        if let t = HKObjectType.quantityType(forIdentifier: .bodyMass) { set.insert(t) }
        return set
    }

    /// The version on disk; the legacy v1 Bool counts as 1.
    static var storedAccessVersion: Int {
        let v = UserDefaults.standard.integer(forKey: accessVersionKey)
        if v > 0 { return v }
        return UserDefaults.standard.bool(forKey: accessAskedKey) ? 1 : 0
    }

    var hasAskedForAccess: Bool { accessVersion >= 1 }

    /// Answered an older ask (not never): the plan screen offers the new
    /// types once, until answered or dismissed.
    var needsAccessUpdate: Bool {
        accessVersion >= 1 && accessVersion < Self.currentAccessVersion
            && UserDefaults.standard.integer(forKey: Self.accessCardDismissedKey) < Self.currentAccessVersion
    }

    /// "Not now" on the card: not shown again until the next version.
    func dismissAccessUpdate() {
        UserDefaults.standard.set(Self.currentAccessVersion, forKey: Self.accessCardDismissedKey)
        objectWillChange.send()
    }

    /// Asks for heart rate / resting HR / HRV / age. User-initiated only
    /// (plan setup). HealthKit never says whether READ was granted; a denial
    /// just returns no samples, which the analysis already handles.
    func requestAccess() async {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        do {
            try await HealthKitManager.shared.healthStore.requestAuthorization(
                toShare: [], read: Self.extraReadTypes)
            UserDefaults.standard.set(true, forKey: Self.accessAskedKey)
            UserDefaults.standard.set(Self.currentAccessVersion, forKey: Self.accessVersionKey)
            accessVersion = Self.currentAccessVersion
            // The new types feed the next profile.
            invalidated = true
        } catch {
            // Treat like a denial: analysis runs without HR.
        }
    }

    /// A new run synced: the next refresh recomputes.
    func invalidate() { invalidated = true }

    /// Background-safe: recompute if the cache is old or a run invalidated it,
    /// then upload when the plan exists. Never prompts. A fresh profile whose
    /// upload failed is retried (`uploadIfNeeded` dedupes on `computed_at`).
    func refreshIfStale() {
        guard TokenStore.hasTokens else { return }
        if UserDefaults.standard.integer(forKey: Self.analysisVersionKey) < Self.analysisVersion { invalidated = true }
        if !invalidated, let fresh = profile, let at = RunPlanV2Date.parseTimestamp(fresh.computed_at),
           Date().timeIntervalSince(at) < maxAge {
            Task { await uploadIfNeeded(fresh) }
            return
        }
        Task { _ = await analyze(upload: true) }
    }

    /// Runs (or joins) one analysis. Off the main thread, capped at 100 runs.
    @discardableResult
    func analyze(upload: Bool) async -> RunPlanV2FitnessProfile? {
        if let task { return await task.value }
        let owner = SessionIdentity.cachedUserId
        isAnalyzing = true
        failed = false
        let includeHR = hasAskedForAccess
        let includeExtras = accessVersion >= 2
        let version = accessVersion
        let store = HealthKitManager.shared.healthStore
        let floor = HistoryWindow.floor
        // Any failed read → nil: keep the previous (cached) profile, don't
        // upload, and let the next `refreshIfStale` try again.
        let t = Task.detached(priority: .utility) { () -> RunPlanV2FitnessProfile? in
            do {
                var p = try await RunFitnessComputation(store: store, includeHR: includeHR, historyFloor: floor,
                                                        includeExtras: includeExtras).run()
                p.hk_access_version = version
                return p
            } catch {
                print("[RunFitness] analysis aborted, keeping the previous profile: \(error.localizedDescription)")
                return nil
            }
        }
        task = t
        let result = await t.value
        task = nil
        isAnalyzing = false
        guard let result else {
            failed = true
            return profile
        }
        // Signed out / switched account mid-analysis: these runs aren't theirs.
        guard owner != nil, SessionIdentity.cachedUserId == owner else { return nil }
        invalidated = false
        UserDefaults.standard.set(Self.analysisVersion, forKey: Self.analysisVersionKey)
        profile = result
        saveCache(result)
        RunPlanV2Store.shared.setFitnessProfile(result)
        if upload { await uploadIfNeeded(result) }
        return result
    }

    /// Uploads when the user has a plan (or is setting one up: `force`).
    func uploadIfNeeded(_ profile: RunPlanV2FitnessProfile, force: Bool = false) async {
        guard force || RunPlanV2Store.shared.hasPlan, RunPlanV2Store.shared.isPlus else { return }
        guard let userId = SessionIdentity.cachedUserId else { return }
        let key = uploadedPrefix + userId
        if !force, UserDefaults.standard.string(forKey: key) == profile.computed_at { return }
        guard !uploading else { return }
        uploading = true
        defer { uploading = false }
        do {
            let result = try await RunPlanV2Service.uploadFitnessProfile(profile)
            guard SessionIdentity.cachedUserId == userId else { return }
            UserDefaults.standard.set(profile.computed_at, forKey: key)
            result.proposals.forEach { RunPlanV2Store.shared.absorb($0) }
        } catch {
            // Next refresh retries.
        }
    }

    func reset() {
        task?.cancel()
        task = nil
        profile = nil
        isAnalyzing = false
        failed = false
    }

    private func saveCache(_ profile: RunPlanV2FitnessProfile) {
        guard let userId = SessionIdentity.cachedUserId, let data = try? JSONEncoder().encode(profile) else { return }
        UserDefaults.standard.set(data, forKey: cachePrefix + userId)
    }

    private func loadCache() -> RunPlanV2FitnessProfile? {
        guard let userId = SessionIdentity.cachedUserId,
              let data = UserDefaults.standard.data(forKey: cachePrefix + userId) else { return nil }
        return try? JSONDecoder().decode(RunPlanV2FitnessProfile.self, from: data)
    }
}

// MARK: - The computation (off main)

/// One run's fine-grained timeline: 10-second buckets from the start.
struct RunFitnessTimeline {
    static let bucket: TimeInterval = 10

    let start: Date
    let localDate: String
    let indoor: Bool
    let miles: Double
    let duration: TimeInterval
    /// Metres per bucket.
    var meters: [Double]
    /// Mean HR per bucket (nil = no sample in it).
    var hr: [Double?]
    /// Whether the distance series was fine enough to read pace from.
    var fine: Bool
    /// Steps per minute over the whole run (stepCount, any source), nil
    /// when not read. A run at 140+ spm is running even at 3.3-3.75 mph.
    var cadence: Double? = nil
}

struct RunFitnessSegment {
    let seconds: TimeInterval
    let meters: Double
    let avgHR: Double?
    let driftPct: Double?
    let date: Date

    var paceSPerMile: Double { meters > 0 ? seconds / (meters / 1609.344) : .infinity }
}

struct RunFitnessEffort {
    let meters: Double
    let seconds: Double
    let date: Date
    let localDate: String
    let indoor: Bool
    /// The stretch held an even pace (400 m chunks within 10%, `pacingCV`).
    /// A race or test is even; the fastest 10K inside a run of alternating
    /// 8:41 and 11:24 miles (David's Aug 2, Dec 2 2026) or of 4 easy miles
    /// then 2 fast ones is a training run, never `all_out`. Whole-run
    /// efforts from the history (one coarse sample) can't tell, so true.
    var even: Bool = true
}

struct RunFitnessComputation: Sendable {
    let store: HKHealthStore
    let includeHR: Bool
    let historyFloor: Date?
    /// Read-ask v2 answered: VO2 max, sleep, respiratory rate, wrist temperature.
    var includeExtras: Bool = false

    static let maxRuns = 100
    /// Faster than 16:00/mi counts as running (walk breaks are slower).
    static let runningSpeed = 1609.344 / (16 * 60)
    /// Slower than 18:00/mi for 20 s+ is a walk break.
    static let walkSpeed = 1609.344 / (18 * 60)
    static let mile = 1609.344

    func run() async throws -> RunPlanV2FitnessProfile {
        let now = Date()
        let workouts = try await fetchRuns()
        var timelines: [RunFitnessTimeline] = []
        // 4 runs at a time: HealthKit queues queries anyway; this keeps
        // memory flat (a run is ~360 buckets per hour).
        var index = 0
        while index < workouts.count {
            try Task.checkCancellation()
            let slice = Array(workouts[index..<min(index + 4, workouts.count)])
            // A read that FAILS (locked phone, HealthKit busy) fails the whole
            // analysis: dropping that run would compute, cache for 12 h and
            // upload a profile with less mileage than the runner has. The
            // caller keeps the previous profile and retries on the next
            // refresh. (A denied read is not an error: it returns no samples.)
            let built = try await withThrowingTaskGroup(of: RunFitnessTimeline.self) { group -> [RunFitnessTimeline] in
                for w in slice { group.addTask { try await timeline(for: w) } }
                var out: [RunFitnessTimeline] = []
                for try await t in group { out.append(t) }
                return out
            }
            timelines.append(contentsOf: built)
            index += 4
        }
        timelines.sort { $0.start > $1.start }

        // Cadence for the 30 most recent runs (steps / minutes; HealthKit's
        // statistics merge the phone's and the Watch's steps by priority).
        // Best effort: a failed read just leaves cadence unknown.
        for i in 0..<min(timelines.count, 30) {
            let t = timelines[i]
            guard t.duration > 120,
                  let steps = try? await cumulative(.stepCount, unit: .count(), start: t.start,
                                                    end: t.start.addingTimeInterval(t.duration)),
                  steps > 0 else { continue }
            let spm = steps / (t.duration / 60)
            if spm >= 60, spm <= 240 { timelines[i].cadence = spm }
        }

        let age = includeHR ? self.age() : nil
        var resting: [String: Double]?
        var hrv: [String: Double]?
        if includeHR {
            // 60 days: zones and the fatigue baseline read a clean window,
            // not the same week they're judging (audit #21).
            resting = try await dailyAverages(.restingHeartRate, unit: HKUnit.count().unitDivided(by: .minute()), days: 60)
            hrv = try await dailyAverages(.heartRateVariabilitySDNN, unit: .secondUnit(with: .milli), days: 60)
        }
        let firstEver = try await firstRunDate()
        // Every run ever, totals only (cheap): lifetime figures, training
        // age, and whole-run best efforts older than the 100-run window.
        let history = try await allRunTotals()

        var p = Self.profile(from: timelines, workouts: workouts, age: age, restingDaily: resting ?? [:],
                             hrvDaily: hrv ?? [:], firstEver: firstEver, history: history, now: now)
        if includeExtras { await addExtras(&p, now: now) }
        return p
    }

    // MARK: All-history totals

    /// One run's totals, from the workout alone (no sample series).
    struct RunTotal: Sendable {
        let start: Date
        let miles: Double
        let seconds: Double
        let indoor: Bool
    }

    /// Every running workout in the history window (full history for Mile A
    /// Day+), deduped like `fetchRuns`, newest first.
    private func allRunTotals() async throws -> [RunTotal] {
        let predicate = HistoryWindow.limitPredicate(HKQuery.predicateForWorkouts(with: .running), floor: historyFloor)
        return try await withCheckedThrowingContinuation { cont in
            let q = HKSampleQuery(sampleType: .workoutType(), predicate: predicate, limit: HKObjectQueryNoLimit,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]) { _, samples, error in
                if let error { cont.resume(throwing: error); return }
                let runs = (samples as? [HKWorkout] ?? []).filter { $0.madDistanceMiles > 0.1 && $0.madDuration > 120 }
                let totals = Self.dedupe(runs).map {
                    RunTotal(start: $0.startDate, miles: $0.madDistanceMiles, seconds: $0.madDuration, indoor: $0.isIndoorWorkout)
                }
                cont.resume(returning: totals)
            }
            store.execute(q)
        }
    }

    /// A cumulative quantity's sum over a span (statistics: sources merged).
    private func cumulative(_ id: HKQuantityTypeIdentifier, unit: HKUnit, start: Date, end: Date) async throws -> Double? {
        guard let type = HKQuantityType.quantityType(forIdentifier: id) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        return try await withCheckedThrowingContinuation { cont in
            let q = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: predicate, options: .cumulativeSum) { _, stats, error in
                if let error {
                    if let hk = error as? HKError, hk.code == .errorNoData { cont.resume(returning: nil) }
                    else { cont.resume(throwing: error) }
                    return
                }
                cont.resume(returning: stats?.sumQuantity()?.doubleValue(for: unit))
            }
            store.execute(q)
        }
    }

    // MARK: Read-ask v2 extras (best effort: a failed read leaves a field nil)

    private func addExtras(_ p: inout RunPlanV2FitnessProfile, now: Date) async {
        // VO2 max: the latest estimate (Apple measures it on outdoor walks/runs).
        if let type = HKQuantityType.quantityType(forIdentifier: .vo2Max),
           let latest = try? await latestSample(type) {
            let unit = HKUnit.literUnit(with: .milli).unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute()))
            let v = latest.quantity.doubleValue(for: unit)
            if v > 10, v < 95 {
                p.vo2max = Self.round1(v)
                p.vo2max_date = RunPlanV2Date.key(for: latest.endDate)
            }
        }
        let last7Keys: [String] = (0..<7).reversed().compactMap { RunPlanV2Date.addingDays(-$0, to: RunPlanV2Date.key(for: now)) }
        if let resp = try? await dailyAverages(.respiratoryRate, unit: HKUnit.count().unitDivided(by: .minute()), days: 7) {
            let row = last7Keys.map { resp[$0].map(Self.round1) }
            p.respiratory_rate_7d = row.contains { $0 != nil } ? row : nil
        }
        var wristTemps: [String: Double]?
        if #available(iOS 16.0, *) {
            wristTemps = try? await dailyAverages(.appleSleepingWristTemperature, unit: .degreeCelsius(), days: 60)
        }
        if let temps = wristTemps {
            // Delta against the nights before the last week (Apple stores
            // absolute temperature; illness shows as a rise over baseline).
            let recent = Set(last7Keys)
            let base = temps.filter { !recent.contains($0.key) }.map(\.value)
            if base.count >= 7 {
                let mean = base.reduce(0, +) / Double(base.count)
                let row = last7Keys.map { temps[$0].map { Self.round2($0 - mean) } }
                p.wrist_temp_delta_7d = row.contains { $0 != nil } ? row : nil
            }
        }
        if let sleep = try? await sleepHours(nights: 7, now: now) {
            let row = last7Keys.map { sleep[$0].map(Self.round1) }
            p.sleep_7d_h = row.contains { $0 != nil } ? row : nil
        }
    }

    private func latestSample(_ type: HKQuantityType) async throws -> HKQuantitySample? {
        try await withCheckedThrowingContinuation { cont in
            let q = HKSampleQuery(sampleType: type, predicate: nil, limit: 1,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]) { _, samples, error in
                if let error { cont.resume(throwing: error); return }
                cont.resume(returning: samples?.first as? HKQuantitySample)
            }
            store.execute(q)
        }
    }

    /// Hours asleep per night, keyed by the local date the night ENDS on.
    /// Overlapping sources (Watch + phone + a sleep app) are merged by
    /// taking the union of asleep intervals per night, never their sum.
    private func sleepHours(nights: Int, now: Date) async throws -> [String: Double] {
        guard let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else { return [:] }
        let start = now.addingTimeInterval(-Double(nights + 1) * 86_400)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now, options: [])
        let samples: [HKCategorySample] = try await withCheckedThrowingContinuation { cont in
            let q = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, s, error in
                if let error { cont.resume(throwing: error); return }
                cont.resume(returning: s as? [HKCategorySample] ?? [])
            }
            store.execute(q)
        }
        let inBed = HKCategoryValueSleepAnalysis.inBed.rawValue
        let awake = HKCategoryValueSleepAnalysis.awake.rawValue
        var byNight: [String: [(Date, Date)]] = [:]
        for s in samples where s.value != inBed && s.value != awake {
            byNight[RunPlanV2Date.key(for: s.endDate), default: []].append((s.startDate, s.endDate))
        }
        var out: [String: Double] = [:]
        for (night, spans) in byNight {
            let sorted = spans.sorted { $0.0 < $1.0 }
            var total: TimeInterval = 0
            var cur: (Date, Date)?
            for sp in sorted {
                if let c = cur, sp.0 <= c.1 {
                    cur = (c.0, max(c.1, sp.1))
                } else {
                    if let c = cur { total += c.1.timeIntervalSince(c.0) }
                    cur = sp
                }
            }
            if let c = cur { total += c.1.timeIntervalSince(c.0) }
            if total > 0 { out[night] = total / 3600 }
        }
        return out
    }

    // MARK: HealthKit reads

    private func fetchRuns() async throws -> [HKWorkout] {
        let predicate = HistoryWindow.limitPredicate(HKQuery.predicateForWorkouts(with: .running), floor: historyFloor)
        return try await withCheckedThrowingContinuation { cont in
            let q = HKSampleQuery(sampleType: .workoutType(), predicate: predicate, limit: Self.maxRuns,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]) { _, samples, error in
                if let error { cont.resume(throwing: error); return }
                let runs = (samples as? [HKWorkout] ?? []).filter { $0.madDistanceMiles > 0.1 && $0.madDuration > 120 }
                cont.resume(returning: Self.dedupe(runs))
            }
            store.execute(q)
        }
    }

    /// The same run recorded twice (Watch + a third-party app) overlaps in
    /// time: keep the longer recording.
    private static func dedupe(_ runs: [HKWorkout]) -> [HKWorkout] {
        var kept: [HKWorkout] = []
        for w in runs {
            if let i = kept.firstIndex(where: { $0.startDate < w.endDate && w.startDate < $0.endDate }) {
                if w.madDistanceMiles > kept[i].madDistanceMiles { kept[i] = w }
            } else {
                kept.append(w)
            }
        }
        return kept
    }

    private func firstRunDate() async throws -> Date? {
        let predicate = HistoryWindow.limitPredicate(HKQuery.predicateForWorkouts(with: .running), floor: historyFloor)
        return try await withCheckedThrowingContinuation { cont in
            let q = HKSampleQuery(sampleType: .workoutType(), predicate: predicate, limit: 1,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, samples, error in
                if let error { cont.resume(throwing: error); return }
                cont.resume(returning: samples?.first?.startDate)
            }
            store.execute(q)
        }
    }

    private final class SeriesBox: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock()
        private var _points: [(start: Date, end: Date, value: Double)] = []
        private var finished = false

        var count: Int { lock.lock(); defer { lock.unlock() }; return _points.count }
        var points: [(start: Date, end: Date, value: Double)] { lock.lock(); defer { lock.unlock() }; return _points }
        func append(_ p: (start: Date, end: Date, value: Double)) { lock.lock(); _points.append(p); lock.unlock() }
        /// True exactly once: whoever gets it resumes the continuation.
        func finish() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if finished { return false }
            finished = true
            return true
        }
    }

    /// Every value in [start, end], series samples expanded. A 20 s
    /// watchdog stops a query that never reports `done` and fails the read.
    private func series(_ id: HKQuantityTypeIdentifier, unit: HKUnit, start: Date, end: Date,
                        source: HKSource? = nil,
                        cap: Int = 20_000) async throws -> [(start: Date, end: Date, value: Double)] {
        guard let type = HKQuantityType.quantityType(forIdentifier: id) else { return [] }
        let window = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        // Distance is written by EVERY device that measured the run (iPhone
        // and Watch both), so an unfiltered sum counts it twice: only the
        // device that recorded the workout counts.
        let predicate: NSPredicate = source.map {
            NSCompoundPredicate(andPredicateWithSubpredicates: [window, HKQuery.predicateForObjects(from: $0)])
        } ?? window
        let box = SeriesBox()
        let store = self.store
        return try await withCheckedThrowingContinuation { cont in
            let q = HKQuantitySeriesSampleQuery(quantityType: type, predicate: predicate) { query, quantity, interval, _, done, error in
                if let error {
                    guard box.finish() else { return }
                    // "No data" is a successful empty answer, not a failure.
                    if let hk = error as? HKError, hk.code == .errorNoData {
                        cont.resume(returning: [])
                    } else {
                        cont.resume(throwing: error)
                    }
                    return
                }
                if let quantity, let interval, box.count < cap {
                    box.append((interval.start, interval.end, quantity.doubleValue(for: unit)))
                }
                if done || box.count >= cap {
                    guard box.finish() else { return }
                    if !done { store.stop(query) }
                    cont.resume(returning: box.points)
                }
            }
            store.execute(q)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20) {
                guard box.finish() else { return }
                store.stop(q)
                // A partial series would under-count this run: fail the read.
                cont.resume(throwing: RunFitnessReadError.timedOut)
            }
        }
    }

    /// Also used by `RunEffortEstimator` for one just-finished run.
    func timeline(for workout: HKWorkout) async throws -> RunFitnessTimeline {
        let start = workout.startDate
        let end = workout.endDate
        let span = max(end.timeIntervalSince(start), 1)
        let n = max(1, Int((span / RunFitnessTimeline.bucket).rounded(.up)))
        var meters = [Double](repeating: 0, count: n)
        var distance = try await series(.distanceWalkingRunning, unit: .meter(), start: start, end: end,
                                        source: workout.sourceRevision.source)
        if distance.isEmpty {
            distance = try await series(.distanceWalkingRunning, unit: .meter(), start: start, end: end)
        }
        // Fine = samples short enough to see a walk break in.
        let durations = distance.map { $0.end.timeIntervalSince($0.start) }.sorted()
        let median = durations.isEmpty ? .infinity : durations[durations.count / 2]
        let fine = !distance.isEmpty && median <= 60
        for p in distance {
            let ps = max(p.start.timeIntervalSince(start), 0)
            let pe = min(max(p.end.timeIntervalSince(start), ps), span)
            let len = pe - ps
            if len <= 0 {
                let i = min(n - 1, Int(ps / RunFitnessTimeline.bucket))
                meters[i] += p.value
                continue
            }
            var t = ps
            while t < pe {
                let i = min(n - 1, Int(t / RunFitnessTimeline.bucket))
                let bucketEnd = min(Double(i + 1) * RunFitnessTimeline.bucket, pe)
                let part = max(bucketEnd - t, 0)
                meters[i] += p.value * part / len
                if bucketEnd <= t { break }
                t = bucketEnd
            }
        }
        // The workout's own total is the truth: if the samples still add up
        // to more (another source slipped in), scale them down to it so
        // every pace keeps its real size.
        let totalMeters = workout.madDistanceMiles * 1609.344
        let sampled = meters.reduce(0, +)
        if totalMeters > 0, sampled > totalMeters * 1.1 {
            let k = totalMeters / sampled
            for i in 0..<n { meters[i] *= k }
        }
        var hr = [Double?](repeating: nil, count: n)
        if includeHR {
            let bpm = HKUnit.count().unitDivided(by: .minute())
            let samples = try await series(.heartRate, unit: bpm, start: start, end: end)
            var sums = [Double](repeating: 0, count: n)
            var counts = [Int](repeating: 0, count: n)
            for s in samples where s.value >= 40 && s.value <= 230 {
                let t = s.start.timeIntervalSince(start)
                guard t >= 0, t <= span else { continue }
                let i = min(n - 1, Int(t / RunFitnessTimeline.bucket))
                sums[i] += s.value
                counts[i] += 1
            }
            for i in 0..<n where counts[i] > 0 { hr[i] = sums[i] / Double(counts[i]) }
        }
        return RunFitnessTimeline(start: start, localDate: RunPlanV2Date.key(for: start), indoor: workout.isIndoorWorkout,
                           miles: workout.madDistanceMiles, duration: workout.madDuration,
                           meters: meters, hr: hr, fine: fine)
    }

    /// Daily average of a quantity over the last `days` days, by local date.
    private func dailyAverages(_ id: HKQuantityTypeIdentifier, unit: HKUnit, days: Int) async throws -> [String: Double] {
        guard let type = HKQuantityType.quantityType(forIdentifier: id) else { return [:] }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let end = Date()
        let anchor = cal.startOfDay(for: end)
        guard let start = cal.date(byAdding: .day, value: -days, to: anchor) else { return [:] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        return try await withCheckedThrowingContinuation { cont in
            let q = HKStatisticsCollectionQuery(quantityType: type, quantitySamplePredicate: predicate,
                                                options: .discreteAverage, anchorDate: anchor,
                                                intervalComponents: DateComponents(day: 1))
            q.initialResultsHandler = { _, results, error in
                if let error {
                    if let hk = error as? HKError, hk.code == .errorNoData { cont.resume(returning: [:]) }
                    else { cont.resume(throwing: error) }
                    return
                }
                var out: [String: Double] = [:]
                results?.enumerateStatistics(from: start, to: end) { stats, _ in
                    if let v = stats.averageQuantity()?.doubleValue(for: unit) {
                        out[RunPlanV2Date.key(for: stats.startDate)] = v
                    }
                }
                cont.resume(returning: out)
            }
            store.execute(q)
        }
    }

    private func age() -> Int? {
        guard let comps = try? store.dateOfBirthComponents(),
              let dob = Calendar(identifier: .gregorian).date(from: comps) else { return nil }
        let years = Calendar(identifier: .gregorian).dateComponents([.year], from: dob, to: Date()).year
        guard let years, years >= 10, years <= 100 else { return nil }
        return years
    }

    // MARK: Analysis

    static func profile(from runs: [RunFitnessTimeline], workouts: [HKWorkout], age: Int?,
                        restingDaily: [String: Double], hrvDaily: [String: Double],
                        firstEver: Date?, history: [RunTotal] = [], now: Date) -> RunPlanV2FitnessProfile {
        var p = RunPlanV2FitnessProfile()
        p.today = RunPlanV2Date.key(for: now)
        p.computed_at = RunPlanV2Date.timestamp(now)
        p.runs_analyzed = runs.count
        p.age = age

        let oldest = runs.last?.start
        let firstRun = [firstEver, oldest].compactMap { $0 }.min()
        p.first_run_date = firstRun.map(RunPlanV2Date.key(for:))
        // `total_miles` was always the analysed window's sum (kept for older
        // servers); the lifetime figures come from the all-history pass.
        p.total_miles = round2(runs.reduce(0) { $0 + $1.miles })
        p.runs_window_miles = p.total_miles
        if !history.isEmpty {
            p.lifetime_miles = round2(history.reduce(0) { $0 + $1.miles })
            p.lifetime_runs = history.count
        }

        // Volume: rolling 7-day weeks ending today, oldest first, from the
        // complete history when there is one (the 100-run window can miss
        // the start of week 6 for a frequent runner).
        let day: TimeInterval = 86_400
        let volume: [(start: Date, miles: Double)] = history.isEmpty
            ? runs.map { ($0.start, $0.miles) } : history.map { ($0.start, $0.miles) }
        func weekMiles(_ w: Int) -> Double {
            let hi = now.addingTimeInterval(-Double(w) * 7 * day)
            let lo = hi.addingTimeInterval(-7 * day)
            return round2(volume.filter { $0.start > lo && $0.start <= hi }.reduce(0) { $0 + $1.miles })
        }
        let weeks: [Double] = (0..<4).reversed().map(weekMiles)
        let weeks6: [Double] = (0..<6).reversed().map(weekMiles)
        p.weekly_miles_by_week = weeks
        p.weekly_miles_6w = weeks6
        p.weekly_miles_4w = round2(weeks.reduce(0, +) / 4)
        p.chronic_weekly_mi = chronicLoad(weeks4: weeks, weeks6: weeks6)
        let last30 = runs.filter { now.timeIntervalSince($0.start) <= 30 * day }
        p.longest_run_30d_mi = last30.map(\.miles).max().map(round2)
        p.longest_run_mi = (runs.map(\.miles) + history.map(\.miles)).max().map(round2)
        if !runs.isEmpty {
            p.treadmill_fraction = round2(Double(runs.filter(\.indoor).count) / Double(runs.count))
        }

        // Typical start hour (last 30 runs, median).
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let hours = runs.prefix(30).map { cal.component(.hour, from: $0.start) }.sorted()
        p.typical_run_hour = hours.isEmpty ? nil : hours[hours.count / 2]

        // Resting HR + HRV (oldest first, 7 days ending today).
        let last7Keys: [String] = (0..<7).reversed().compactMap { RunPlanV2Date.addingDays(-$0, to: RunPlanV2Date.key(for: now)) }
        let rest7 = last7Keys.map { restingDaily[$0].map { Int($0.rounded()) } }
        p.resting_hr_7d = rest7.contains { $0 != nil } ? rest7 : nil
        // Resting HR for the zones: the 60-day median OUTSIDE the last week
        // when there are 14+ such days, so a sick week can't move the zones
        // or hide itself from the fatigue check (audit #21).
        let recentKeys = Set(last7Keys)
        let restBase = restingDaily.filter { !recentKeys.contains($0.key) }.map(\.value)
        let restVals = rest7.compactMap { $0 }
        if restBase.count >= 14 {
            p.resting_hr = median(restBase).map { Int($0.rounded()) }
        } else if !restVals.isEmpty {
            p.resting_hr = median(restVals.map(Double.init)).map { Int($0.rounded()) }
        } else if !restingDaily.isEmpty {
            p.resting_hr = median(Array(restingDaily.values)).map { Int($0.rounded()) }
        }
        p.resting_hr_60d = baseline(restBase.count >= 14 ? restBase : Array(restingDaily.values))
        let hrv7 = last7Keys.map { hrvDaily[$0].map { Int($0.rounded()) } }
        p.hrv_7d_ms = hrv7.contains { $0 != nil } ? hrv7 : nil
        if hrvDaily.count >= 7 {
            p.hrv_baseline_ms = Int((hrvDaily.values.reduce(0, +) / Double(hrvDaily.count)).rounded())
        }
        let hrvBase = hrvDaily.filter { !recentKeys.contains($0.key) }.map(\.value)
        p.hrv_60d = baseline(hrvBase.count >= 14 ? hrvBase : Array(hrvDaily.values))

        // Max HR (rule 14): highest clean HR in the last 12 months, unless it's
        // so far under Tanaka it can't have been a hard effort.
        let tanaka = age.map { 208 - 0.7 * Double($0) }
        let yearRuns = runs.filter { now.timeIntervalSince($0.start) <= 365 * day }
        let observed = yearRuns.compactMap(cleanMaxHR).max()
        let hasHR = runs.contains { r in r.hr.compactMap { $0 }.count >= 30 }
        p.has_hr = hasHR
        if let observed, observed <= 225, tanaka.map({ observed >= $0 - 12 }) ?? true {
            p.max_hr = Int(observed.rounded())
            p.max_hr_source = "observed"
        } else if let tanaka, hasHR {
            p.max_hr = Int(tanaka.rounded())
            p.max_hr_source = "tanaka"
        }

        // Zones (rule 15): HR reserve with a measured resting HR, else %HRmax.
        if hasHR, let maxHR = p.max_hr.map(Double.init) {
            if let rest = p.resting_hr.map(Double.init), rest < maxHR - 40 {
                let r = maxHR - rest
                let cuts = [0.50, 0.60, 0.70, 0.80, 0.90, 1.0]
                p.zones = (1...5).map { z in
                    RunPlanV2Zone(zone: z, low: Int((rest + cuts[z - 1] * r).rounded()) + (z == 1 ? 0 : 1),
                                  high: Int((rest + cuts[z] * r).rounded()))
                }
                p.zone_method = "hrr"
            } else {
                let cuts = [0.55, 0.68, 0.80, 0.87, 0.93, 1.0]
                p.zones = (1...5).map { z in
                    RunPlanV2Zone(zone: z, low: Int((cuts[z - 1] * maxHR).rounded()) + (z == 1 ? 0 : 1),
                                  high: Int((cuts[z] * maxHR).rounded()))
                }
                p.zone_method = "hrmax"
            }
        }

        // Steady segments (rule 17) and run/walk habits.
        var segments: [RunFitnessSegment] = []
        var walkBreakRuns = 0
        var fineRuns = 0
        var runStretches: [Double] = []
        var walkStretches: [Double] = []
        for r in runs where r.fine {
            fineRuns += 1
            let a = analyzeStretches(r)
            segments.append(contentsOf: a.segments)
            if a.walkBreaks > 0 { walkBreakRuns += 1 }
            if a.walkBreaks >= 3 {
                runStretches.append(contentsOf: a.runStretches)
                walkStretches.append(contentsOf: a.walkStretches)
            }
        }
        if fineRuns > 0 {
            p.run_walk = RunPlanV2RunWalk(
                walk_break_runs_fraction: round2(Double(walkBreakRuns) / Double(fineRuns)),
                typical_run_s: median(runStretches).map { Int($0.rounded()) },
                typical_walk_s: median(walkStretches).map { Int($0.rounded()) })
        }
        let drifts = segments.compactMap(\.driftPct)
        let segHR = segments.compactMap(\.avgHR)
        p.steady_segments = RunPlanV2SteadySegments(
            count: segments.count,
            minutes: Int((segments.reduce(0) { $0 + $1.seconds } / 60).rounded()),
            median_pace_s: median(segments.map(\.paceSPerMile)).map { Int($0.rounded()) },
            median_hr: median(segHR).map { Int($0.rounded()) },
            cardiac_drift_pct: median(drifts).map { round1($0) },
            longest_steady_min: segments.map(\.seconds).max().map { Int(($0 / 60).rounded()) })

        // Zone 2 / easy pace at heart rate (prefer the last 8 weeks).
        let recentSegs = segments.filter { now.timeIntervalSince($0.date) <= 56 * day }
        let pool = recentSegs.count >= 5 ? recentSegs : segments
        if let z2 = p.zones.first(where: { $0.zone == 2 }), let lo = z2.low, let hi = z2.high {
            let inZ2 = pool.filter { ($0.avgHR ?? 0) >= Double(lo) && ($0.avgHR ?? 999) <= Double(hi) }
            p.zone2_pace_s = median(inZ2.map(\.paceSPerMile)).map { Int($0.rounded()) }
            p.zone2_hr = median(inZ2.compactMap(\.avgHR)).map { Int($0.rounded()) }
            let easy = pool.filter { ($0.avgHR ?? 999) <= Double(hi) }
            p.easy_pace_s = median(easy.map(\.paceSPerMile)).map { Int($0.rounded()) }
        }
        // Zone-2 SPEED, clamped by heart rate (audit #17): every 10-s bucket
        // from minute 10 to 30 with HR inside Z2 and running, per run, then
        // the median over runs (last 8 weeks when 3+ runs have it). What the
        // runner actually holds in zone 2, warmed up, however it was paced.
        if let z2 = p.zones.first(where: { $0.zone == 2 }), let lo = z2.low, let hi = z2.high {
            func z2Speed(_ r: RunFitnessTimeline) -> Double? {
                let b = RunFitnessTimeline.bucket
                let from = Int(600 / b), to = min(r.meters.count, Int(1800 / b))
                guard r.fine, to > from else { return nil }
                var speeds: [Double] = []
                for i in from..<to {
                    guard let h = r.hr[i], h >= Double(lo), h <= Double(hi) else { continue }
                    let v = r.meters[i] / b
                    if v >= walkSpeed { speeds.append(v) }
                }
                return speeds.count >= 30 ? median(speeds) : nil
            }
            let recentZ2 = runs.filter { now.timeIntervalSince($0.start) <= 56 * day }.compactMap(z2Speed)
            let z2Speeds = recentZ2.count >= 3 ? recentZ2 : runs.compactMap(z2Speed)
            p.zone2_speed_mps = median(z2Speeds).map(round2)

            // Zone-2 START speed (Dec 4 2026): what this runner runs in the
            // first mile of a zone-2 run, minutes 3–15 with the heart rate not
            // over zone 2, on runs that stayed easy (median HR from minute 5
            // to 30 no higher than zone 2's top + 1). Heart rate lags and then
            // drifts up, so it's well above `zone2_speed_mps` (minutes 10–30).
            // The upper quartile over runs: plan runs held at the plan's
            // slower start pull a median down. Seeds the plan run's start
            // (`PlanRunClimb`). (Dec 3's "climb speed", minute 1 until the
            // floor, read the slow first minutes and came out too low.)
            func startSpeed(_ r: RunFitnessTimeline) -> Double? {
                let b = RunFitnessTimeline.bucket
                guard r.fine, r.meters.count >= Int(900 / b), r.hr.count >= Int(900 / b) else { return nil }
                let settled = (Int(300 / b)..<min(r.hr.count, Int(1800 / b))).compactMap { r.hr[$0] }
                guard settled.count >= 30, let mid = median(settled), mid <= Double(hi) + 1 else { return nil }
                var speeds: [Double] = []
                for i in Int(180 / b)..<Int(900 / b) {
                    guard let h = r.hr[i], h <= Double(hi) else { continue }
                    let v = r.meters[i] / b
                    if v >= walkSpeed { speeds.append(v) }
                }
                return speeds.count >= 24 ? median(speeds) : nil
            }
            let recentStarts = runs.filter { now.timeIntervalSince($0.start) <= 56 * day }.compactMap(startSpeed)
            let starts = (recentStarts.count >= 3 ? recentStarts : runs.compactMap(startSpeed)).sorted()
            p.zone2_start_speed_mps = starts.count >= 2 ? round2(starts[Int((Double(starts.count - 1) * 0.75).rounded())]) : nil
        }

        // LTHR estimate (audit #37; Friel's 30-min test reads the last 20
        // minutes): the highest average HR held over a steady stretch of
        // 20+ minutes at 85%+ of max. Nil without such a run.
        if let maxHR = p.max_hr.map(Double.init) {
            let hard = segments.filter { $0.seconds >= 1200 && ($0.avgHR ?? 0) >= 0.85 * maxHR }
            p.lthr_estimate = hard.compactMap(\.avgHR).max().map { Int($0.rounded()) }
        }

        // Running cadence: the median over runs that read one.
        p.cadence_running_spm = median(runs.compactMap(\.cadence).filter { $0 >= 120 }).map { Int($0.rounded()) }

        if p.easy_pace_s == nil, !pool.isEmpty {
            // No HR: the slower 60th percentile of steady running reads as easy.
            let paces = pool.map(\.paceSPerMile).sorted()
            p.easy_pace_s = Int(paces[min(paces.count - 1, Int(Double(paces.count) * 0.6))].rounded())
        }

        // Best efforts: the fastest contiguous stretch covering each distance
        // on runs with a fine distance series, PLUS whole runs of about that
        // distance from the complete history (a treadmill mile test records
        // one coarse sample, so it never had a "stretch"; and older speed
        // work sits outside the 100-run window). Real fast efforts are kept
        // and flagged `all_out`, never dropped (David's 6:49 and 6:51 indoor
        // miles were real tests, Nov 29 2026); only physically implausible
        // ones (faster than 4:00/mi) are glitches.
        let targets: [(String, Double)] = [("mile", 1609.344), ("5k", 5000), ("10k", 10000),
                                           ("half", 21097.5), ("marathon", 42195)]
        var bests: [String: RunFitnessEffort] = [:]
        var recentBests: [RunFitnessEffort] = []
        // Every effort at every race distance, for the per-distance estimates.
        var allEfforts: [RunFitnessEffort] = []
        for r in runs where r.fine {
            for (key, m) in targets {
                guard let e = fastest(r, meters: m) else { continue }
                if bests[key].map({ e.seconds < $0.seconds }) ?? true { bests[key] = e }
                allEfforts.append(e)
                if now.timeIntervalSince(r.start) <= 56 * day { recentBests.append(e) }
            }
        }
        for h in history {
            let meters = h.miles * mile
            for (key, m) in targets where meters >= m && meters <= m * 1.06 {
                // Scaled down to the exact distance (an even pace is assumed).
                let seconds = h.seconds * m / meters
                guard seconds / (m / mile) >= 240 else { continue }
                let e = RunFitnessEffort(meters: m, seconds: seconds, date: h.start,
                                         localDate: RunPlanV2Date.key(for: h.start), indoor: h.indoor)
                if bests[key].map({ e.seconds < $0.seconds }) ?? true { bests[key] = e }
                allEfforts.append(e)
                if now.timeIntervalSince(h.start) <= 56 * day { recentBests.append(e) }
            }
        }
        // Near-maximal: 18%+ faster than the runner's own easy pace scaled to
        // the distance by Riegel (an all-out mile is ~25-30% faster than easy
        // running; a hard-but-controlled run is not).
        let typical = (p.easy_pace_s ?? p.steady_segments?.median_pace_s).map(Double.init)
        func allOut(_ e: RunFitnessEffort) -> Bool? {
            // An uneven stretch is a training run, whatever its pace.
            if !e.even { return false }
            guard let typical, typical > 0 else { return nil }
            let pace = e.seconds / (e.meters / mile)
            // Easy pace roughly holds for ~an hour; shorter races are faster.
            let expectedHard = typical * pow(e.meters / 10_000, 0.06) * 0.80
            return pace <= expectedHard * 1.02
        }
        p.best_efforts = targets.compactMap { key, _ in
            bests[key].map { RunPlanV2BestEffort(distance: key, seconds: Int($0.seconds.rounded()),
                                                  date: $0.localDate, indoor: $0.indoor, allOut: allOut($0)) }
        }

        // VDOT (rule 17) from the best effort of the last 8 weeks that lasted
        // 12+ minutes (5K and longer: the endurance the easy, threshold and
        // half-marathon paces depend on). A mile test alone would make them
        // far too fast; the server sets speed paces from `best_efforts`. Only
        // without such an effort do 5+ minute ones count, as before.
        // Only HARD efforts: a recent easy 5K at 15:00/mi is a run of race
        // length, not a race, and it scored David's fitness as VDOT 21.7
        // (Nov 29 2026) while his real 5K/10K said 28-37. `allOut` nil (no
        // easy pace to judge by) keeps the old behaviour.
        let hardRecent = recentBests.filter { allOut($0) ?? true }
        let longVdots = hardRecent.filter { $0.seconds >= 720 }.compactMap { vdot(meters: $0.meters, seconds: $0.seconds) }
        let vdots = longVdots.isEmpty
            ? hardRecent.filter { $0.seconds >= 300 }.compactMap { vdot(meters: $0.meters, seconds: $0.seconds) }
            : longVdots
        if let v = vdots.max(), v >= 20, v <= 85 {
            p.vdot = round1(v)
        }
        // Race estimates, each distance from the runner's best effort NEAREST
        // to it, discounted after 6 weeks by 0.15 VDOT a week (at most 5):
        // the server's `estimateVdotFor` / `decayedVdot`. One VDOT for every
        // distance said a 12:06 mile and a 40:01 5K for a runner whose recent
        // runs were all easy (Nov 30 2026), or a 22-minute 5K from one mile
        // test. A mile says little about a half; a 10K says more.
        let scored: [(meters: Double, v: Double)] = allEfforts.compactMap { e in
            guard let raw = vdot(meters: e.meters, seconds: e.seconds), raw >= 15, raw <= 85 else { return nil }
            let weeks = now.timeIntervalSince(e.date) / (7 * day)
            return (e.meters, raw - min(5, max(0, weeks - 6) * 0.15))
        }
        func estimate(_ meters: Double) -> Int? {
            // The nearest distance with an effort, and its best (aged) VDOT.
            guard let nearest = scored.min(by: { abs(log($0.meters / meters)) < abs(log($1.meters / meters)) })?.meters,
                  let best = scored.filter({ $0.meters == nearest }).map({ $0.v }).max() else { return nil }
            return timeFor(vdot: best, meters: meters)
        }
        // The headline VDOT is ENDURANCE fitness (12+ minute hard efforts, as
        // the server's `resolveVdot`): a mile test alone would read as a
        // 22-minute 5K runner. Without one, the aged effort nearest a 5K.
        if longVdots.isEmpty {
            let fiveK = scored.min(by: { abs(log($0.meters / 5000)) < abs(log($1.meters / 5000)) })?.meters
            let v = fiveK.flatMap { m in scored.filter({ $0.meters == m }).map({ $0.v }).max() }
            p.vdot = v.flatMap { $0 >= 20 && $0 <= 85 ? round1($0) : nil }
        }
        if !scored.isEmpty {
            p.race_estimates = RunPlanV2RaceEstimates(
                mile_s: estimate(1609.344), five_k_s: estimate(5000), ten_k_s: estimate(10000),
                half_s: estimate(21097.5), marathon_s: estimate(42195).map { Int(Double($0) * 1.03) })
        }

        // Critical speed from the best 3- and 12-minute efforts in 8 weeks.
        let recentRuns = runs.filter { $0.fine && now.timeIntervalSince($0.start) <= 56 * day }
        let d3 = recentRuns.compactMap { bestDistance($0, seconds: 180) }.max()
        let d12 = recentRuns.compactMap { bestDistance($0, seconds: 720) }.max()
        if let d3, let d12, d12 > d3 {
            let cs = (d12 - d3) / (720 - 180)
            if cs > 1.5, cs < 7 { p.critical_speed_mps = round2(cs) }
        }

        // Experience (contract v3; the server re-derives it with the same
        // inputs). Training age and lifetime volume count, not just the last
        // four weeks: one light week used to make a 3-year runner a novice.
        //   new: < 8 weeks or < 4 runs
        //   experienced: 1+ year, 20+ mi/week chronic, 500+ lifetime mi
        //   intermediate: 26+ weeks, (150+ lifetime mi or a 5+ mi run), 8+ mi/week
        //   novice: everyone else
        let weeksRunning = firstRun.map { now.timeIntervalSince($0) / (7 * day) } ?? 0
        let lifetime = p.lifetime_miles ?? p.total_miles ?? 0
        let chronic = p.chronic_weekly_mi ?? p.weekly_miles_4w ?? 0
        let longest = p.longest_run_mi ?? 0
        let runCount = max(runs.count, history.count)
        if weeksRunning < 8 || runCount < 4 {
            p.experience = "new"
        } else if weeksRunning >= 52, chronic >= 20, lifetime >= 500 {
            p.experience = "experienced"
        } else if weeksRunning >= 26, lifetime >= 150 || longest >= 5, chronic >= 8 {
            p.experience = "intermediate"
        } else {
            p.experience = "novice"
        }

        // Calibration (rule 18): only when history is thin.
        let runs8w = runs.filter { now.timeIntervalSince($0.start) <= 56 * day }
        let thin = runs8w.count < 3 || (p.vdot == nil && recentSegs.count < 3)
        p.calibration_needed = thin
        if thin {
            switch p.experience {
            case "new": p.calibration_kind = "mile_tt_talk_test"
            case "novice": p.calibration_kind = "3k"
            default:
                let canRun30 = (p.steady_segments?.longest_steady_min ?? 0) >= 30
                p.calibration_kind = hasHR && canRun30 ? "lthr_30min" : "5k"
            }
        }
        return p
    }

    /// Chronic weekly load (audit #1): the most of these three, so one light
    /// week can't define the runner — the 4-week mean, the 4-week median,
    /// and the mean of the best 3 of the last 6 weeks.
    static func chronicLoad(weeks4: [Double], weeks6: [Double]) -> Double? {
        guard !weeks4.isEmpty else { return nil }
        let mean4 = weeks4.reduce(0, +) / Double(weeks4.count)
        let med4 = median(weeks4) ?? mean4
        let best3 = Array(weeks6.sorted(by: >).prefix(3))
        let mean3 = best3.isEmpty ? 0 : best3.reduce(0, +) / Double(best3.count)
        return round2(max(mean4, med4, mean3))
    }

    /// Mean and standard deviation, nil under 7 values.
    static func baseline(_ xs: [Double]) -> RunPlanV2Baseline? {
        let v = xs.filter(\.isFinite)
        guard v.count >= 7 else { return nil }
        let mean = v.reduce(0, +) / Double(v.count)
        let sd = (v.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(v.count - 1)).squareRoot()
        return RunPlanV2Baseline(mean: round1(mean), sd: round1(sd))
    }

    /// Highest HR held over two adjacent 10-s buckets (a spike in one bucket
    /// is usually a strap artefact).
    static func cleanMaxHR(_ r: RunFitnessTimeline) -> Double? {
        var best: Double?
        for i in 1..<max(r.hr.count, 1) {
            guard let a = r.hr[i - 1], let b = r.hr[i], abs(a - b) <= 6 else { continue }
            let v = min(a, b)
            if best.map({ v > $0 }) ?? true { best = v }
        }
        return best
    }

    struct StretchResult {
        var segments: [RunFitnessSegment] = []
        var walkBreaks = 0
        var runStretches: [Double] = []
        var walkStretches: [Double] = []
    }

    /// Splits a run into running and walking stretches (30-s smoothed speed),
    /// then keeps running stretches ≥ 3 min after the first 5 min (rule 16) as
    /// steady segments, trimmed where pace wanders off the stretch's median.
    static func analyzeStretches(_ r: RunFitnessTimeline) -> StretchResult {
        let b = RunFitnessTimeline.bucket
        let n = r.meters.count
        guard n >= 6 else { return StretchResult() }
        var smooth = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let lo = max(0, i - 1), hi = min(n - 1, i + 1)
            smooth[i] = r.meters[lo...hi].reduce(0, +) / (Double(hi - lo + 1) * b)
        }
        var out = StretchResult()
        enum State { case run, walk }
        var stretches: [(state: State, from: Int, to: Int)] = []
        // 3.3-3.75 mph is a slow run or a brisk walk: the run's cadence
        // decides (140+ spm is running), else the state before it carries on.
        let jogging = (r.cadence ?? 0) >= 140
        for i in 0..<n {
            let s: State = smooth[i] >= runningSpeed ? .run
                : (smooth[i] <= walkSpeed ? .walk : (jogging ? .run : (stretches.last?.state ?? .run)))
            if let last = stretches.last, last.state == s {
                stretches[stretches.count - 1].to = i
            } else {
                stretches.append((s, i, i))
            }
        }
        // A walk break: ≥ 20 s of walking with running on both sides.
        for (k, st) in stretches.enumerated() {
            let len = Double(st.to - st.from + 1) * b
            if st.state == .walk, k > 0, k < stretches.count - 1, len >= 20 {
                out.walkBreaks += 1
                out.walkStretches.append(len)
            } else if st.state == .run {
                out.runStretches.append(len)
            }
        }
        let skip = Int(300 / b)
        for st in stretches where st.state == .run {
            let from = max(st.from, skip)
            guard st.to - from + 1 >= Int(180 / b) else { continue }
            // Trim to the longest run of buckets within ±15% of the median speed.
            let speeds = Array(smooth[from...st.to])
            guard let med = median(speeds), med > 0 else { continue }
            var bestFrom = from, bestTo = from - 1, curFrom = from
            for i in from...st.to {
                if abs(smooth[i] - med) / med > 0.15 {
                    curFrom = i + 1
                } else if i - curFrom > bestTo - bestFrom {
                    bestFrom = curFrom
                    bestTo = i
                }
            }
            let count = bestTo - bestFrom + 1
            guard count >= Int(180 / b) else { continue }
            let meters = r.meters[bestFrom...bestTo].reduce(0, +)
            let seconds = Double(count) * b
            let hrs = r.hr[bestFrom...bestTo].compactMap { $0 }
            let avgHR = hrs.count >= count / 3 && !hrs.isEmpty ? hrs.reduce(0, +) / Double(hrs.count) : nil
            // Decoupling (Friel Pa:HR) over the WHOLE running stretch, not the
            // ±15% trim: the trim cut away exactly the late slow-down that
            // holding zone 2 costs (audit #17). Equal halves, 10 min minimum.
            var drift: Double?
            let fullCount = st.to - from + 1
            if Double(fullCount) * b >= 600 {
                let mid = from + fullCount / 2
                let h1 = r.hr[from..<mid].compactMap { $0 }, h2 = r.hr[mid...st.to].compactMap { $0 }
                let m1 = r.meters[from..<mid].reduce(0, +), m2 = r.meters[mid...st.to].reduce(0, +)
                if h1.count >= (mid - from) / 3, h2.count >= (st.to - mid + 1) / 3,
                   !h1.isEmpty, !h2.isEmpty, m1 > 0, m2 > 0 {
                    let e1 = (h1.reduce(0, +) / Double(h1.count)) / m1
                    let e2 = (h2.reduce(0, +) / Double(h2.count)) / m2
                    drift = (e2 / e1 - 1) * 100
                }
            }
            out.segments.append(RunFitnessSegment(seconds: seconds, meters: meters, avgHR: avgHR, driftPct: drift,
                                              date: r.start.addingTimeInterval(Double(bestFrom) * b)))
        }
        return out
    }

    /// Fastest contiguous stretch of a run covering `meters` (two pointers
    /// over the buckets). Nil when the run is shorter.
    private static func fastest(_ r: RunFitnessTimeline, meters target: Double) -> RunFitnessEffort? {
        let m = r.meters
        guard m.reduce(0, +) >= target else { return nil }
        var best: Double = .infinity
        var bestRange = 0..<0
        var lo = 0
        var sum = 0.0
        for hi in 0..<m.count {
            sum += m[hi]
            while lo < hi, sum - m[lo] >= target {
                sum -= m[lo]
                lo += 1
            }
            if sum >= target {
                // Prorate the last bucket so a window isn't charged 10 s for a metre.
                let over = sum - target
                let lastFrac = m[hi] > 0 ? min(over / m[hi], 1) : 0
                let t = Double(hi - lo + 1) * RunFitnessTimeline.bucket - lastFrac * RunFitnessTimeline.bucket
                if t < best {
                    best = t
                    bestRange = lo..<(hi + 1)
                }
            }
        }
        guard best.isFinite else { return nil }
        // Implausible (faster than 4:00/mi for this runner population): a
        // GPS jump or a bad sample, not an effort.
        guard best / (target / mile) >= 240 else { return nil }
        let cv = pacingCV(Array(m[bestRange]))
        return RunFitnessEffort(meters: target, seconds: best, date: r.start, localDate: r.localDate, indoor: r.indoor,
                                even: cv.map { $0 <= 0.10 } ?? true)
    }

    /// Coefficient of variation of the pace over ~400 m chunks of a stretch
    /// (bucketed metres); nil with fewer than 4 chunks.
    static func pacingCV(_ meters: [Double]) -> Double? {
        var paces: [Double] = []
        var chunkM = 0.0, chunkS = 0.0
        for x in meters {
            chunkM += x
            chunkS += RunFitnessTimeline.bucket
            if chunkM >= 400 {
                paces.append(chunkS / chunkM)
                chunkM = 0
                chunkS = 0
            }
        }
        guard paces.count >= 4 else { return nil }
        let mean = paces.reduce(0, +) / Double(paces.count)
        guard mean > 0 else { return nil }
        let sd = (paces.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(paces.count)).squareRoot()
        return sd / mean
    }

    private static func bestDistance(_ r: RunFitnessTimeline, seconds: Double) -> Double? {
        let k = Int(seconds / RunFitnessTimeline.bucket)
        guard r.meters.count >= k, k > 0 else { return nil }
        var sum = r.meters[0..<k].reduce(0, +)
        var best = sum
        if r.meters.count > k {
            for i in k..<r.meters.count {
                sum += r.meters[i] - r.meters[i - k]
                best = max(best, sum)
            }
        }
        // Faster than 3:30/mi isn't a run.
        return best / seconds <= mile / 210 ? best : nil
    }

    /// Daniels & Gilbert VDOT for a performance.
    static func vdot(meters: Double, seconds: Double) -> Double? {
        let t = seconds / 60
        guard t > 0 else { return nil }
        let v = meters / t
        let vo2 = -4.60 + 0.182258 * v + 0.000104 * v * v
        let pct = 0.8 + 0.1894393 * exp(-0.012778 * t) + 0.2989558 * exp(-0.1932605 * t)
        return pct > 0 ? vo2 / pct : nil
    }

    /// Race time for a VDOT (bisection on Daniels' formula).
    static func timeFor(vdot target: Double, meters: Double) -> Int? {
        var lo = meters / 1609.344 * 150.0, hi = meters / 1609.344 * 1800.0
        for _ in 0..<60 {
            let mid = (lo + hi) / 2
            guard let v = vdot(meters: meters, seconds: mid) else { return nil }
            if v > target { lo = mid } else { hi = mid }
        }
        return Int(((lo + hi) / 2).rounded())
    }

    static func median(_ xs: [Double]) -> Double? {
        let s = xs.filter(\.isFinite).sorted()
        guard !s.isEmpty else { return nil }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    static func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }
    static func round1(_ x: Double) -> Double { (x * 10).rounded() / 10 }
}

extension HistoryWindow {
    /// `limit(_:)` with a floor read on the main thread beforehand (the
    /// analysis runs detached).
    static func limitPredicate(_ base: NSPredicate, floor: Date?) -> NSPredicate {
        guard let floor else { return base }
        let window = HKQuery.predicateForSamples(withStart: floor, end: nil, options: .strictStartDate)
        return NSCompoundPredicate(andPredicateWithSubpredicates: [base, window])
    }
}

/// A HealthKit read that never answered (the series watchdog).
enum RunFitnessReadError: Error {
    case timedOut
}
