import Combine
import Foundation
import HealthKit
import WidgetKit
import WatchConnectivity
import CoreLocation
import os

#if os(watchOS)
private func workoutIndexLog(_ message: String) {}

struct WorkoutRecord: Codable, Identifiable {
    let id: String
    let deviceEndDate: Date
    let localDate: Date
    let localEndTime: Date
    let timezoneOffset: Int
    let distance: Double
    let duration: TimeInterval
    let workoutType: String
    let processedDate: Date
    
    init(id: String,
         deviceEndDate: Date,
         localDate: Date,
         localEndTime: Date,
         timezoneOffset: Int,
         distance: Double,
         duration: TimeInterval,
         workoutType: String,
         processedDate: Date = Date()) {
        self.id = id
        self.deviceEndDate = deviceEndDate
        self.localDate = localDate
        self.localEndTime = localEndTime
        self.timezoneOffset = timezoneOffset
        self.distance = distance
        self.duration = duration
        self.workoutType = workoutType
        self.processedDate = processedDate
    }
    
    init(from workout: HKWorkout, timezoneCorrectedDate: Date, timezoneOffset: Int = 0) {
        self.id = workout.uuid.uuidString
        self.deviceEndDate = workout.endDate
        self.localDate = timezoneCorrectedDate
        
        // The workout's real end instant, unshifted. Local formatters render it
        // in the device's timezone already; adding `timezoneOffset` hours on top
        // moved the displayed clock time by that offset a SECOND time.
        self.localEndTime = workout.endDate
        
        self.timezoneOffset = timezoneOffset
        self.distance = workout.madDistanceMiles
        self.duration = workout.madDuration
        
        switch workout.workoutActivityType {
        case .running:
            self.workoutType = "running"
        case .walking:
            self.workoutType = "walking"
        case .cycling:
            self.workoutType = "cycling"
        case .hiking:
            self.workoutType = "hiking"
        default:
            self.workoutType = "other"
        }
        
        self.processedDate = Date()
    }
    
    var averagePace: TimeInterval? {
        guard distance > 0 else { return nil }
        return (duration / 60.0) / distance
    }
    
    var qualifies: Bool {
        distance >= 0.95
    }
}

struct WorkoutIndex: Codable {
    var workoutsByDate: [String: [WorkoutRecord]]
    var qualifyingDays: Set<String>
    var currentStreak: Int
    var lastUpdated: Date
    var latestWorkoutDate: Date?
    var latestWorkoutUUID: String?
    var version: Int
    var totalWorkouts: Int
    var totalLifetimeMiles: Double
    
    init() {
        self.workoutsByDate = [:]
        self.qualifyingDays = Set()
        self.currentStreak = 0
        self.lastUpdated = Date.distantPast
        self.latestWorkoutDate = nil
        self.latestWorkoutUUID = nil
        self.version = 1
        self.totalWorkouts = 0
        self.totalLifetimeMiles = 0.0
    }
    
    mutating func add(records: [WorkoutRecord]) {
        guard !records.isEmpty else { return }
        
        for record in records {
            let key = dateKey(from: record.localDate)
            workoutsByDate[key, default: []].append(record)
            
            totalWorkouts += 1
            totalLifetimeMiles += record.distance
            
            if record.qualifies {
                qualifyingDays.insert(key)
            }
            
            if let latest = latestWorkoutDate {
                if record.deviceEndDate > latest {
                    latestWorkoutDate = record.deviceEndDate
                    latestWorkoutUUID = record.id
                }
            } else {
                latestWorkoutDate = record.deviceEndDate
                latestWorkoutUUID = record.id
            }
        }
        
        lastUpdated = Date()
    }
    
    func workouts(for date: Date) -> [WorkoutRecord] {
        let key = dateKey(from: date)
        return workoutsByDate[key] ?? []
    }
    
    func hasQualifyingWorkout(on date: Date) -> Bool {
        let key = dateKey(from: date)
        return qualifyingDays.contains(key)
    }
    
    func totalMiles(for date: Date) -> Double {
        workouts(for: date).reduce(0) { $0 + $1.distance }
    }
    
    var allDates: [Date] {
        workoutsByDate.keys.compactMap { dateFromKey($0) }.sorted()
    }
    
    private func dateKey(from date: Date) -> String {
        DayKeyFormatter.string(from: date)
    }
    
    private func dateFromKey(_ key: String) -> Date? {
        DayKeyFormatter.date(from: key)
    }
}

extension WorkoutIndex {
    private static let indexKey = "com.mileaday.workoutIndex.v1"
    
    func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        
        if let data = try? encoder.encode(self) {
            UserDefaults.standard.set(data, forKey: Self.indexKey)
            workoutIndexLog("[WorkoutIndex] ✅ Saved index: \(totalWorkouts) workouts, \(currentStreak) day streak")
        }
    }
    
    static func load() -> WorkoutIndex? {
        guard let data = UserDefaults.standard.data(forKey: indexKey) else {
            workoutIndexLog("[WorkoutIndex] No cached index found")
            return nil
        }
        
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        
        if let index = try? decoder.decode(WorkoutIndex.self, from: data) {
            workoutIndexLog("[WorkoutIndex] ✅ Loaded index: \(index.totalWorkouts) workouts, \(index.currentStreak) day streak")
            return index
        } else {
            workoutIndexLog("[WorkoutIndex] ❌ Failed to load index from stored data")
            return nil
        }
    }
    
    static func clear() {
        UserDefaults.standard.removeObject(forKey: indexKey)
        workoutIndexLog("[WorkoutIndex] 🗑️ Cleared cached index")
    }
}

final class WorkoutProcessor {
    private let calendar = Calendar.current
    
    func processWorkout(_ workout: HKWorkout) -> WorkoutRecord {
        let (localDate, offset) = determineLocalDateWithOffset(for: workout)
        return WorkoutRecord(from: workout, timezoneCorrectedDate: localDate, timezoneOffset: offset)
    }
    
    func processWorkouts(_ workouts: [HKWorkout]) -> [WorkoutRecord] {
        var records: [WorkoutRecord] = []
        
        for workout in workouts {
            let (localDate, offset) = determineLocalDateWithOffset(for: workout)
            records.append(WorkoutRecord(from: workout, timezoneCorrectedDate: localDate, timezoneOffset: offset))
        }
        
        return records
    }
    
    func calculateStreak(from records: [WorkoutRecord]) -> Int {
        var milesByDate: [Date: Double] = [:]
        
        for record in records {
            milesByDate[record.localDate, default: 0] += record.distance
        }
        
        let qualifyingDays = Set(milesByDate.filter { $0.value >= 0.95 }.keys)
        guard !qualifyingDays.isEmpty else { return 0 }
        
        let today = calendar.startOfDay(for: Date())
        var currentStreak = 0
        
        if qualifyingDays.contains(today) {
            currentStreak += 1
        }
        
        var checkDate = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        
        while qualifyingDays.contains(checkDate) {
            currentStreak += 1
            guard let previousDay = calendar.date(byAdding: .day, value: -1, to: checkDate) else { break }
            checkDate = previousDay
            
            if currentStreak > 36_500 { break } // runaway guard, not a cap
        }
        
        return currentStreak
    }
    
    func qualifyingDays(from records: [WorkoutRecord]) -> Set<Date> {
        var milesByDate: [Date: Double] = [:]
        
        for record in records {
            milesByDate[record.localDate, default: 0] += record.distance
        }
        
        return Set(milesByDate.filter { $0.value >= 0.95 }.keys)
    }
    
    /// The local calendar day a workout belongs to: the device calendar day of
    /// its START. Mirrors the iOS `WorkoutProcessor` (and the server's
    /// `local_date`) exactly — see that copy for why the old "unusual hour"
    /// offset search had to go. Second value stays for the persisted
    /// `timezoneOffset` field and is always 0.
    private func determineLocalDateWithOffset(for workout: HKWorkout) -> (Date, Int) {
        (calendar.startOfDay(for: workout.startDate), 0)
    }
}

#endif

/// The ONE "yyyy-MM-dd" day-key formatter (the WorkoutIndex's key format:
/// current calendar + time zone, POSIX locale).
///
/// Every caller used to build a fresh `DateFormatter` per call, and the index
/// is walked a day at a time — hundreds to thousands of formatter builds on
/// the main thread on every dashboard refresh. Cached, and rebuilt only when
/// the time zone or calendar actually changes, so a trip across zones still
/// keys days the way it always did. Dependency-free on purpose: this file is
/// a Watch member.
enum DayKeyFormatter {
    /// An unfair lock, never `NSLock`: this is taken thousands of times per
    /// index walk on HealthKit's background queues AND from main-thread view
    /// bodies. `NSLock` is a default pthread mutex — no priority inheritance —
    /// so when a backgrounded app's throttled utility thread was descheduled
    /// holding it, the main thread waited on it with nothing boosting the
    /// owner, and the background scene-update watchdog killed the app
    /// (0x8BADF00D "stuck (deadlock)", ~0% app CPU, main parked in a pthread
    /// mutex wait under a SwiftUI body). `os_unfair_lock` pushes the waiter's
    /// priority onto the owner.
    private static let lock = OSAllocatedUnfairLock()
    private static var cached: (DateFormatter, String)?

    private static func formatter() -> DateFormatter {
        let tz = TimeZone.current
        let cal = Calendar.current
        let signature = "\(tz.identifier)|\(cal.identifier)"
        lock.lock(); defer { lock.unlock() }
        if let (f, sig) = cached, sig == signature { return f }
        let f = DateFormatter()
        f.calendar = cal
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd"
        cached = (f, signature)
        return f
    }

    static func string(from date: Date) -> String { formatter().string(from: date) }
    static func date(from key: String) -> Date? { formatter().date(from: key) }
}

class HealthKitManager: ObservableObject {
    static let shared = HealthKitManager()
    
    let healthStore = HKHealthStore()
    
    @Published var isAuthorized = false
    @Published var todaysDistance: Double = 0.0 {
        didSet {
            #if os(iOS)
            // Sync the latest distance to the paired Apple Watch. Deferred to the
            // next runloop because this didSet fires inside HealthKitManager.init
            // (loadCachedData + workout-index hydration). pushSnapshotIfReady reads
            // HealthKitManager.shared; calling it synchronously during the
            // singleton's own static init re-enters dispatch_once and traps with
            // EXC_BREAKPOINT.
            DispatchQueue.main.async {
                MADWatchBridge.shared.pushSnapshotIfReady()
            }
            #endif
        }
    }
    @Published var todaysWorkouts: [HKWorkout] = []  // Only today's workouts (for stats)
    @Published var recentWorkouts: [HKWorkout] = []
    @Published var totalLifetimeMiles: Double = 0.0
    @Published var fastestMilePace: TimeInterval = 0.0
    @Published var mostMilesInOneDay: Double = 0.0
    @Published var retroactiveStreak: Int = 0 {
        didSet {
            #if os(iOS)
            // The iPhone has the authoritative streak (full HK history + workout
            // index); the watch only sees what HealthKit has synced locally, so
            // push every change so the watch can show the same number. Deferred
            // for the same reason as todaysDistance above — this fires during
            // HealthKitManager.shared static init and must not re-enter it.
            DispatchQueue.main.async {
                MADWatchBridge.shared.pushSnapshotIfReady()
            }
            #endif
        }
    }
    @Published var mostMilesWorkouts: [HKWorkout] = []
    @Published var todaysSteps: Int = 0
    /// The local day `todaysSteps` was READ for (start of that day), or nil
    /// before the first successful read. The number alone can't say which
    /// day it belongs to: an app resumed after midnight still holds
    /// yesterday's count until the next fetch lands, and the widget mirror
    /// must never stamp that as today's.
    var todaysStepsDay: Date?
    @Published var dailyStepsData: [Date: Int] = [:]
    @Published var dailyMileGoals: [Date: Bool] = [:]
    /// Streak tokens currently held (0–3), mirrored from the iPhone via
    /// WatchConnectivity. Display-only on the watch — the phone owns all
    /// token logic; 0 (feature off) hides the watch's token pill.
    @Published var heldStreakTokens: Int = 0
    
    // Caching properties.
    // Only the ones actually read from views remain @Published — internal-cache
    // values are plain `var` so mutating them doesn't trigger SwiftUI invalidations.
    @Published var cachedWorkouts: [HKWorkout] = []
    var lastWorkoutCacheUpdate: Date?
    var cachedFastestMilePace: TimeInterval = 0.0
    @Published var cachedMostMilesInOneDay: Double = 0.0
    var cachedTotalLifetimeMiles: Double = 0.0
    var cachedRetroactiveStreak: Int = 0
    var cachedLatestWorkoutDate: Date?
    var cachedWorkoutCount: Int = 0
    @Published var fastestMileWorkouts: [HKWorkout] = []
    @Published var currentStreakFastestMileWorkouts: [HKWorkout] = []
    
    // Efficient deduplication tracking
    var cachedWorkoutUUIDs: Set<UUID> = []

    /// Guards celebration triggers: true only after BOTH fetchTodaysDistance()
    /// AND workout index (streak data) have completed at least once this session.
    @Published var hasLoadedInitialData: Bool = false
    var hasTodaysDistanceLoaded: Bool = false
    var hasIndexOrStreakLoaded: Bool = false

    /// True once fetchTodaysDistance() has actually SUCCEEDED this session — not
    /// merely been attempted. Distinct from `hasTodaysDistanceLoaded`, which flips
    /// true even when the query ERRORS (locked device) so `hasLoadedInitialData`
    /// never hangs. Celebrations gate on THIS: on a cold launch behind a locked
    /// screen the query errors, `todaysDistance` keeps the value `loadCachedData()`
    /// seeded from last night, and firing on it re-showed "mile complete / streak
    /// safe" + the photo prompt for yesterday's already-posted mile until a second
    /// launch refreshed the cache.
    @Published var hasFreshTodaysDistance: Bool = false
    @Published private(set) var todaysDistanceDayStamp: String?

    var hasFreshTodaysDistanceForCurrentDay: Bool {
        hasFreshTodaysDistance && todaysDistanceDayStamp == Self.localDayStamp()
    }

    /// True once fetchRecentWorkouts() has SUCCEEDED at least once this session.
    /// Lets the UI tell "still loading / query erroring" apart from a genuine
    /// empty list, so a locked-device launch stops flashing "No recent workouts".
    @Published var hasLoadedRecentWorkoutsOnce: Bool = false

    private static func localDayStamp(for date: Date = Date()) -> String {
        DayKeyFormatter.string(from: date)
    }

    func checkInitialDataReady() {
        if hasTodaysDistanceLoaded && hasIndexOrStreakLoaded && !hasLoadedInitialData {
            hasLoadedInitialData = true
            print("[HealthKit] ✅ Initial data fully loaded - celebrations now permitted")
        }
    }

    // MARK: - NEW: Persistent Workout Index (Phase 1 - Architectural Redesign)
    /// Single source of truth for workout data - eliminates inconsistencies
    #if !os(watchOS)
    @Published var workoutIndex: WorkoutIndex? {
        didSet { _workoutsByUUID = nil }
    }
    let workoutProcessor = WorkoutProcessor()
    var isIndexBuilding = false

    /// O(1) UUID lookup cache — rebuilt lazily when workoutIndex changes
    private var _workoutsByUUID: [String: WorkoutRecord]?

    /// Non-mutating lookup of a workout record by UUID (safe to call from view body)
    func workoutRecord(forUUID uuid: String) -> WorkoutRecord? {
        if _workoutsByUUID == nil {
            guard let index = workoutIndex else { return nil }
            var dict = [String: WorkoutRecord]()
            dict.reserveCapacity(index.totalWorkouts)
            for (_, records) in index.workoutsByDate {
                for record in records {
                    dict[record.id] = record
                }
            }
            _workoutsByUUID = dict
        }
        return _workoutsByUUID?[uuid]
    }
    #endif

    #if os(watchOS)
    /// Timestamp of the most recent iPhone-pushed snapshot. The watch's local HK
    /// store is often missing workouts the iPhone has (3rd-party imports, older
    /// history), so when a recent snapshot exists we trust iPhone's numbers over
    /// the local fallback calc.
    var lastIOSSnapshotAt: Date?
    #endif

    /// A no-op, but its argument used to be built every call (string
    /// interpolation, some calling `activeStreak()` over the whole index).
    /// `@autoclosure` means it never is.
    func log(_ message: @autoclosure () -> String) {}
    
    // Current streak caching properties.
    // cachedCurrentStreakStats is read from views; the others are internal cache.
    var cachedCurrentStreakFastestPace: TimeInterval = 0.0
    @Published var cachedCurrentStreakStats: (totalMiles: Double, mostMiles: Double, fastestPace: TimeInterval, streakDays: Int) = (0.0, 0.0, 0.0, 0)
    var lastCurrentStreakStatsUpdate: Date?
    
    init() {
        #if os(watchOS)
        // For watchOS, use simplified initialization
        loadCachedData()
        #else
        // PHASE 1: Try to load workout index first (instant)
        if let cachedIndex = WorkoutIndex.load() {
            self.workoutIndex = cachedIndex
            log("[HealthKit] ✅ Loaded workout index: \(cachedIndex.activeStreak()) day streak, \(cachedIndex.totalWorkouts) workouts")

            // Use index data immediately (no 72→161 jump!). Derive the streak as
            // of NOW rather than trusting the stored snapshot, which goes stale
            // once the calendar advances past the grace window with no new runs.
            self.retroactiveStreak = cachedIndex.activeStreak()
            self.hasIndexOrStreakLoaded = true
        } else {
            log("[HealthKit] 📋 No workout index found - will build on first data fetch")
        }

        // Load cached data on initialization
        loadCachedData()
        #endif

        // Activate the iPhone ⇄ Watch bridge on both platforms. The bridge
        // shuttles authoritative iOS data (streak, today's distance, goal,
        // name) to the watch so the two never disagree.
        MADWatchBridge.shared.activate()

        // Resolve real authorization immediately. Nothing else here does: the
        // flag is set by requestAuthorization, which only the UI calls, so a
        // background-launched process read HealthKit with it still false and
        // every query no-opped. This never prompts, and its callback is
        // deferred to the main queue, so it can't re-enter this init.
        refreshAuthorizationStatus()
    }
    
    // MARK: - Caching Methods
    
    /// Loads cached data from UserDefaults
    private func loadCachedData() {
        let defaults = UserDefaults.standard
        
        // Load cached values
        cachedFastestMilePace = defaults.double(forKey: "cachedFastestMilePace")
        cachedMostMilesInOneDay = defaults.double(forKey: "cachedMostMilesInOneDay")
        cachedTotalLifetimeMiles = defaults.double(forKey: "cachedTotalLifetimeMiles")
        cachedRetroactiveStreak = defaults.integer(forKey: "cachedRetroactiveStreak")
        cachedWorkoutCount = defaults.integer(forKey: "cachedWorkoutCount")
        
        // Load last cache update date
        if let lastUpdate = defaults.object(forKey: "lastWorkoutCacheUpdate") as? Date {
            lastWorkoutCacheUpdate = lastUpdate
        }
        
        // Load latest workout date
        if let latestWorkoutDate = defaults.object(forKey: "cachedLatestWorkoutDate") as? Date {
            cachedLatestWorkoutDate = latestWorkoutDate
        }
        
        // Load current streak cached data
        cachedCurrentStreakFastestPace = defaults.double(forKey: "cachedCurrentStreakFastestPace")
        let cachedStreakTotalMiles = defaults.double(forKey: "cachedCurrentStreakTotalMiles")
        let cachedStreakMostMiles = defaults.double(forKey: "cachedCurrentStreakMostMiles")
        let cachedStreakDays = defaults.integer(forKey: "cachedCurrentStreakDays")
        cachedCurrentStreakStats = (cachedStreakTotalMiles, cachedStreakMostMiles, cachedCurrentStreakFastestPace, cachedStreakDays)
        
        if let lastStreakUpdate = defaults.object(forKey: "lastCurrentStreakStatsUpdate") as? Date {
            lastCurrentStreakStatsUpdate = lastStreakUpdate
        }
        
        // Set current values from cache if available
        if cachedFastestMilePace > 0 {
            fastestMilePace = cachedFastestMilePace
        }
        if cachedMostMilesInOneDay > 0 {
            mostMilesInOneDay = cachedMostMilesInOneDay
        }
        if cachedTotalLifetimeMiles > 0 {
            totalLifetimeMiles = cachedTotalLifetimeMiles
        }
        // Raise-only: on iOS, init already derived retroactiveStreak from the
        // workout index (activeStreak() as of now), which is fresher truth than
        // this snapshot — the cache may hold a transient low value saved while
        // the index had a hole (see UserManager.vettedHealthKitStreak).
        if cachedRetroactiveStreak > retroactiveStreak {
            retroactiveStreak = cachedRetroactiveStreak
        }
            }
    
    /// Saves current data to cache
    func saveCachedData() {
        let defaults = UserDefaults.standard
        
        // Save current values
        defaults.set(fastestMilePace, forKey: "cachedFastestMilePace")
        defaults.set(mostMilesInOneDay, forKey: "cachedMostMilesInOneDay")
        defaults.set(totalLifetimeMiles, forKey: "cachedTotalLifetimeMiles")
        defaults.set(retroactiveStreak, forKey: "cachedRetroactiveStreak")
        defaults.set(cachedWorkoutCount, forKey: "cachedWorkoutCount")
        defaults.set(Date(), forKey: "lastWorkoutCacheUpdate")
        
        // Save latest workout date if available
        if let latestWorkoutDate = cachedLatestWorkoutDate {
            defaults.set(latestWorkoutDate, forKey: "cachedLatestWorkoutDate")
        }
        
        // Save current streak cache
        defaults.set(cachedCurrentStreakStats.fastestPace, forKey: "cachedCurrentStreakFastestPace")
        defaults.set(cachedCurrentStreakStats.totalMiles, forKey: "cachedCurrentStreakTotalMiles")
        defaults.set(cachedCurrentStreakStats.mostMiles, forKey: "cachedCurrentStreakMostMiles")
        defaults.set(cachedCurrentStreakStats.streakDays, forKey: "cachedCurrentStreakDays")
        defaults.set(Date(), forKey: "lastCurrentStreakStatsUpdate")
        
        // UPDATE: Only update @Published properties on main thread
        if Thread.isMainThread {
            // Update cached values (these are @Published properties)
            cachedFastestMilePace = fastestMilePace
            if cachedMostMilesInOneDay != mostMilesInOneDay { cachedMostMilesInOneDay = mostMilesInOneDay }
            cachedTotalLifetimeMiles = totalLifetimeMiles
            cachedRetroactiveStreak = retroactiveStreak
            lastWorkoutCacheUpdate = Date()
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                // Update cached values (these are @Published properties)
                self.cachedFastestMilePace = self.fastestMilePace
                if self.cachedMostMilesInOneDay != self.mostMilesInOneDay {
                    self.cachedMostMilesInOneDay = self.mostMilesInOneDay
                }
                self.cachedTotalLifetimeMiles = self.totalLifetimeMiles
                self.cachedRetroactiveStreak = self.retroactiveStreak
                self.lastWorkoutCacheUpdate = Date()
            }
        }
    }
    
    /// Checks if cache is still valid and if we need to fetch new workouts
    private func isCacheValid() -> Bool {
        guard let lastUpdate = lastWorkoutCacheUpdate else { return false }
        let oneHourAgo = Date().addingTimeInterval(-3600) // 1 hour
        return lastUpdate > oneHourAgo
    }
    
    /// Checks if we need to fetch new workouts based on latest workout date
    /// Uses a lightweight query to check for new workouts without fetching them
    func needsNewWorkoutFetch() -> Bool {
        // If no cached data, we need to fetch
        guard cachedLatestWorkoutDate != nil else { 
            log("[HealthKit] No cached data, need initial fetch")
            return true 
        }
        
        // If cache is older than 1 hour, check for new workouts
        guard let lastUpdate = lastWorkoutCacheUpdate else { 
            log("[HealthKit] No last update time, need to fetch")
            return true 
        }
        
        let oneHourAgo = Date().addingTimeInterval(-3600)
        if lastUpdate < oneHourAgo {
            log("[HealthKit] Cache is older than 1 hour, checking for new workouts...")
            // Perform lightweight check to see if there are new workouts
            return hasNewWorkoutsSinceCache()
        }
        
        // If we have very recent cache (< 1 hour), we're good
        log("[HealthKit] Cache is recent (< 1 hour), no need to fetch")
        return false
    }
    
    /// Lightweight query to check if there are new workouts without fetching them
    private func hasNewWorkoutsSinceCache() -> Bool {
        guard let lastWorkoutDate = cachedLatestWorkoutDate else { return true }
        
        // This is a synchronous check - in production, you might want to make this async
        // For now, we'll use a simple heuristic: if it's a new day or > 1 hour, assume there might be new workouts
        let calendar = Calendar.current
        let now = Date()
        
        // If last workout was yesterday or earlier, likely new workouts exist
        if !calendar.isDate(lastWorkoutDate, inSameDayAs: now) {
            log("[HealthKit] Last workout was on different day, likely new workouts exist")
            return true
        }
        
        // If last cache update was more than 2 hours ago, check again
        if let lastUpdate = lastWorkoutCacheUpdate {
            let twoHoursAgo = now.addingTimeInterval(-2 * 3600)
            if lastUpdate < twoHoursAgo {
                log("[HealthKit] Cache is > 2 hours old, checking for new workouts")
                return true
            }
        }
        
        log("[HealthKit] Recent cache for today, likely no new workouts")
        return false
    }
    
    /// Gets the date to start fetching workouts from (either from cache or beginning)
    func getWorkoutFetchStartDate() -> Date? {
        // If we have a cached latest workout date, start from there
        if let lastWorkoutDate = cachedLatestWorkoutDate {
            // Add a small buffer (1 hour) to catch any workouts that might have been recorded
            // at the same time but processed slightly later
            return lastWorkoutDate.addingTimeInterval(-3600) // 1 hour buffer
        }
        
        // No cached data, start from beginning
        return nil
    }
    
    /// The types we read from HealthKit. Shared by the authorization request and
    /// the non-prompting status check so the two can never drift apart.
    var healthKitReadTypes: Set<HKObjectType> {
        [
            HKObjectType.workoutType(),
            HKObjectType.quantityType(forIdentifier: .distanceWalkingRunning)!,
            HKObjectType.quantityType(forIdentifier: .activeEnergyBurned)!,
            HKObjectType.quantityType(forIdentifier: .stepCount)!,
            // Deliberately NOT here: bodyMass. It briefly was (to scale the
            // WorkoutEnergyEstimate calories), but asking for someone's weight
            // to show a walk's calories is a worse trade than a less
            // personalized estimate — the estimate now always uses the
            // typical-adult fallback. Re-adding ANY type here re-prompts every
            // existing install once (getRequestStatusForAuthorization flips
            // back to .shouldRequest), so grow this set only for features
            // worth that interruption.
            HKSeriesType.workoutRoute()
        ]
    }

    /// The types we write (for workout tracking). workoutRoute share access lets
    /// in-app GPS workouts save their route, which is what the feed's route maps
    /// are built from at sync time.
    // Not private: the Health Access screen reports on exactly these two sets,
    // and a screen that listed its own hand-written copy would drift the first
    // time a type is added here — telling the user everything is fine about a
    // permission the app is actually blocked on.
    var healthKitWriteTypes: Set<HKSampleType> {
        [
            HKObjectType.workoutType(),
            HKObjectType.quantityType(forIdentifier: .distanceWalkingRunning)!,
            HKObjectType.quantityType(forIdentifier: .activeEnergyBurned)!,
            HKSeriesType.workoutRoute()
        ]
    }

    /// Resolve authorization WITHOUT prompting, so a process that never shows UI
    /// can still read HealthKit.
    ///
    /// `isAuthorized` only ever became true inside `requestAuthorization`'s
    /// completion — a UI path — which made it really mean "did someone ask
    /// during THIS process", not "is this app authorized". It starts false in
    /// every new process, and HealthKit's own background delivery launches this
    /// app with no UI constantly, so in those processes every read guarded on
    /// the flag silently no-opped: the index logged "❌ Not authorized" and
    /// `recentWorkouts` stayed empty even though the user had granted access
    /// long ago.
    ///
    /// `.unnecessary` means every type we use has already been answered for, so
    /// queries can run. That is exactly what `requestAuthorization`'s `success`
    /// already meant — neither reports whether READ access was *granted*, which
    /// Apple hides by design (a denied read just returns no samples).
    func refreshAuthorizationStatus(completion: ((Bool) -> Void)? = nil) {
        guard HKHealthStore.isHealthDataAvailable() else {
            completion?(false)
            return
        }
        healthStore.getRequestStatusForAuthorization(
            toShare: healthKitWriteTypes,
            read: healthKitReadTypes
        ) { [weak self] status, _ in
            DispatchQueue.main.async {
                guard let self else {
                    completion?(false)
                    return
                }
                // Only ever promote to true — never clobber a live grant from an
                // in-flight requestAuthorization. Deliberately no other side
                // effects: this is a question, not a request. Background
                // delivery stays owned by requestAuthorization, which the UI
                // runs on every foreground launch.
                if status == .unnecessary && !self.isAuthorized {
                    self.isAuthorized = true
                }
                completion?(self.isAuthorized)
            }
        }
    }

    // Request authorization to access HealthKit data
    func requestAuthorization(completion: @escaping (Bool) -> Void) {
        guard HKHealthStore.isHealthDataAvailable() else {
            completion(false)
            return
        }

        healthStore.requestAuthorization(
            toShare: healthKitWriteTypes,
            read: healthKitReadTypes
        ) { success, error in
            DispatchQueue.main.async {
                self.isAuthorized = success

                // Enable background delivery for workouts when authorized
                if success {
                    self.enableBackgroundDelivery()
                }

                completion(success)
            }
        }
    }

    /// Whether the user has explicitly turned OFF *write* access to Workouts for
    /// this app. Unlike reads (which Apple hides — a denied read just returns no
    /// samples), share-authorization status is reliable, so an in-app workout
    /// that fails to save can distinguish "user denied Health access"
    /// (actionable — send them to Settings) from a transient save failure.
    /// `.notDetermined` and `.sharingAuthorized` both return false: the former
    /// will prompt on the next save attempt, the latter is already fine.
    func isWorkoutSharingDenied() -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else { return false }
        return healthStore.authorizationStatus(for: HKObjectType.workoutType()) == .sharingDenied
    }

    /// Whether *active energy* write access is off, independently of Workouts.
    ///
    /// Checked before the estimated energy sample joins the workout's sample
    /// batch: `HKWorkoutBuilder.add` accepts or rejects a batch as a UNIT, so a
    /// sample for a denied type would take the distance sample down with it and
    /// save a workout with no distance at all — the exact silent failure the
    /// distance-rejection logging exists to catch. Share status is reliable
    /// (unlike reads), so this is answerable rather than guessed at.
    func isActiveEnergySharingDenied() -> Bool {
        guard HKHealthStore.isHealthDataAvailable(),
              let energyType = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) else { return false }
        return healthStore.authorizationStatus(for: energyType) == .sharingDenied
    }

    /// Whether *route* write access is off, independently of Workouts.
    ///
    /// These are two separate switches in Settings > Health > Data Access, and a
    /// walk saves perfectly well with Workouts allowed and Route denied — it just
    /// arrives with no map, in Apple Fitness and in our own feed alike, with no
    /// error anywhere (`finishRoute` reports failure but nothing else can tell
    /// that apart from "this walk had no GPS"). Share status is reliable, unlike
    /// read status, so this is worth asking before blaming the trace.
    func isRouteSharingDenied() -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else { return false }
        return healthStore.authorizationStatus(for: HKSeriesType.workoutRoute()) == .sharingDenied
    }

    // Enable background delivery for HealthKit data
    private func enableBackgroundDelivery() {
        let workoutType = HKObjectType.workoutType()
        
        healthStore.enableBackgroundDelivery(for: workoutType, frequency: .immediate) { success, error in
            if success {
            } else {
                // Background delivery failed
            }
        }
    }
    
    // Fetch today's running/walking distance from workouts only
    // Updated to use location-aware day calculation
    ///
    /// `completion` (main queue) answers ONE question: did HealthKit actually
    /// answer? `false` = not authorized or the query errored — on a LOCKED
    /// device HealthKit's store is protected and every read fails, and that is
    /// exactly when a Watch walk lands and wakes us in the background. The
    /// published `todaysDistance` is then still whatever was cached earlier,
    /// so anything that WRITES from it (the widget store, the reminder) must
    /// wait for `true` — see MADBackgroundService.
    func fetchTodaysDistance(completion: ((Bool) -> Void)? = nil) {
        guard isAuthorized else {
            if let completion { DispatchQueue.main.async { completion(false) } }
            return
        }
        
        let now = Date()
        let fetchDayStamp = Self.localDayStamp(for: now)
        
        // Get all recent workouts to filter by local timezone
        let runningPredicate = HKQuery.predicateForWorkouts(with: .running)
        let walkingPredicate = HKQuery.predicateForWorkouts(with: .walking)
        let compoundPredicate = NSCompoundPredicate(orPredicateWithSubpredicates: [runningPredicate, walkingPredicate])
        
        // Look for workouts from the last 48 hours to catch timezone edge cases
        let lookbackTime = Calendar.current.date(byAdding: .hour, value: -48, to: now)!
        let recentPredicate = HKQuery.predicateForSamples(withStart: lookbackTime, end: now, options: .strictStartDate)
        let finalPredicate = NSCompoundPredicate(andPredicateWithSubpredicates: [compoundPredicate, recentPredicate])
        
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        
        let query = HKSampleQuery(
            sampleType: HKObjectType.workoutType(),
            predicate: HistoryWindow.limit(finalPredicate),
            limit: HKObjectQueryNoLimit,
            sortDescriptors: [sortDescriptor]
        ) { [weak self] _, samples, error in
            guard let self = self else { return }

            // Query failed — most commonly because the device is locked when a
            // background refresh fires (HealthKit data is protected while locked,
            // so the query errors out). Treat this as "no answer", NOT "0 miles":
            // writing 0 here was randomly resetting the widgets to 0 mi / not
            // completed until the next foreground launch.
            if error != nil {
                DispatchQueue.main.async {
                    if !self.hasTodaysDistanceLoaded {
                        self.hasTodaysDistanceLoaded = true
                        self.checkInitialDataReady()
                    }
                    completion?(false)
                }
                return
            }

            // Reached only on a SUCCESSFUL query (locked-device errors returned
            // above). `hasFreshTodaysDistance` is deliberately NOT flipped here:
            // it must land in the SAME main-queue block that publishes
            // todaysDistance/todaysWorkouts (below). Flipping it in its own
            // earlier block let the Dashboard's onChange run the celebration
            // check against the STALE cached values — the goal guard failed (or
            // read yesterday's workout uuid), and the flame/photo-prompt/fresh
            // window were skipped for a mile that genuinely completed.

            #if os(watchOS)
            let workouts = ((samples as? [HKWorkout]) ?? [])
            #else
            let workouts = ((samples as? [HKWorkout]) ?? [])
                .filter { !DeletedWorkoutRegistry.contains($0.uuid.uuidString) }
            #endif
            guard !workouts.isEmpty else {
                // Successful query, genuinely no workouts in the window — a real 0.
                DispatchQueue.main.async {
                    self.todaysDistance = 0.0
                    self.todaysWorkouts = []
                    self.todaysDistanceDayStamp = fetchDayStamp
                    self.hasFreshTodaysDistance = true
                    #if !os(watchOS)
                    // Get current goal from widget store or default to 1.0
                    let widgetData = WidgetDataStore.load()
                    let currentGoal = widgetData.goal
                    let safeGoal = currentGoal > 0 ? currentGoal : 1.0

                    // Use unified progress calculation
                    WidgetDataStore.save(todayMiles: 0, goal: safeGoal)
                    #endif
                    if !self.hasTodaysDistanceLoaded {
                        self.hasTodaysDistanceLoaded = true
                        self.checkInitialDataReady()
                    }
                    completion?(true)
                }
                return
            }

            let todaysWorkouts = self.filterWorkoutsByDeviceToday(workouts: workouts)
            self.processTodaysWorkouts(todaysWorkouts, dayStamp: fetchDayStamp, completion: completion)
        }
        
        healthStore.execute(query)
    }
    
    /// Retries left for a `fetchRecentWorkouts` that errored out. A locked
    /// device is the common case and it resolves on its own, so a couple of
    /// spaced retries recover the list without waiting for the next refresh.
    private var recentWorkoutsRetriesLeft = 3

    // Fetch recent running/walking workouts (last 30 days, capped at 50).
    // The date predicate keeps HealthKit from scanning all-time history just to
    // pull the most recent samples — far cheaper for users with long histories.
    func fetchRecentWorkouts() {
        // print, not log(): log() is a no-op stub, so this path had no voice at
        // all — an empty Recent Workouts list looked identical whether the query
        // was skipped, errored, or genuinely returned nothing.
        guard isAuthorized else {
            print("[HealthKit] ⏭️ fetchRecentWorkouts skipped — isAuthorized == false")
            return
        }

        let runningPredicate = HKQuery.predicateForWorkouts(with: .running)
        let walkingPredicate = HKQuery.predicateForWorkouts(with: .walking)
        let workoutTypePredicate = NSCompoundPredicate(orPredicateWithSubpredicates: [runningPredicate, walkingPredicate])

        let thirtyDaysAgo = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date.distantPast
        let datePredicate = HKQuery.predicateForSamples(withStart: thirtyDaysAgo, end: nil, options: .strictEndDate)
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [workoutTypePredicate, datePredicate])

        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)

        let query = HKSampleQuery(
            sampleType: HKObjectType.workoutType(),
            predicate: HistoryWindow.limit(predicate),
            limit: 50,
            sortDescriptors: [sortDescriptor]
        ) { [weak self] _, samples, error in
            guard let self = self else { return }

            // Query failed — most commonly because the device is locked
            // (HealthKit data is protected while locked, so the query errors
            // rather than returning). Same rule as fetchTodaysDistance: this is
            // "no answer", NOT "no workouts". Keep the last good list and retry,
            // because swallowing the error left the list empty until something
            // else happened to call fetchAllWorkoutData again.
            guard error == nil, let workouts = samples as? [HKWorkout] else {
                print("[HealthKit] ⚠️ fetchRecentWorkouts failed: \(error?.localizedDescription ?? "nil samples") — will retry")
                self.retryFetchRecentWorkouts()
                return
            }

            // Successful query: trust the result, empty or not (a real zero).
            DispatchQueue.main.async {
                print("[HealthKit] ✅ fetchRecentWorkouts → \(workouts.count) workouts")
                self.recentWorkoutsRetriesLeft = 3
                self.recentWorkouts = workouts
                // Only NOW is an empty list meaningful — before the first success
                // the UI must show "loading", not "no recent workouts".
                self.hasLoadedRecentWorkoutsOnce = true
                #if !os(watchOS)
                // Fold anything new into the all-history cache too. With an
                // index on disk, nothing else ever adds to `cachedWorkouts`
                // after launch (`fetchWorkoutsSmartly` returns early), so the
                // Workouts calendar — which reads only that cache — showed
                // today's walk as missing until the app was next relaunched.
                // An EMPTY cache is skipped: the full-history fetch fills it,
                // and seeding it with 30 days would make that fetch think it
                // already had everything.
                if !self.cachedWorkouts.isEmpty {
                    self.updateCachedWorkoutData(with: workouts)
                }
                #endif
            }
        }

        healthStore.execute(query)
    }

    /// Re-run a failed recent-workouts query a few times, backing off, so a
    /// launch behind a locked screen still fills the list once it unlocks.
    private func retryFetchRecentWorkouts() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.recentWorkoutsRetriesLeft > 0 else { return }
            let attempt = 4 - self.recentWorkoutsRetriesLeft
            self.recentWorkoutsRetriesLeft -= 1
            let delay = Double(attempt) * 2.0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.fetchRecentWorkouts()
            }
        }
    }
    
    // Helper method to check if user has completed their mile goal today
    // Includes a small offset (0.05 miles) for rounding
    func hasCompletedMileToday() -> Bool {
        return todaysDistance >= 0.95
    }
    
    // MARK: - Today's Stats (Computed Properties)
    
    /// Today's total workout duration in seconds (uses todaysWorkouts for accuracy)
    var todaysTotalDuration: TimeInterval {
        return todaysWorkouts.reduce(0) { $0 + $1.madDuration }
    }

    /// Today's average pace in minutes per mile (calculated from today's workouts only)
    var todaysAveragePace: TimeInterval? {
        // Calculate from today's workouts directly for accuracy
        var totalDuration: TimeInterval = 0
        var totalMiles: Double = 0

        for workout in todaysWorkouts {
            let miles = workout.madDistanceMiles
            if miles > 0 {
                totalDuration += workout.madDuration
                totalMiles += miles
            }
        }

        guard totalMiles > 0 else { return nil }
        let pace = (totalDuration / 60.0) / totalMiles
        // Sanity check: pace should be between 2:00/mi and 30:00/mi
        guard pace >= 2.0 && pace <= 30.0 else { return nil }
        return pace
    }

    /// Today's walking distance in miles (sum of walking-type workouts only).
    var todaysWalkingDistance: Double {
        todaysWorkouts.reduce(0.0) { sum, workout in
            guard workout.workoutActivityType == .walking else { return sum }
            return sum + workout.madDistanceMiles
        }
    }

    /// Today's fastest pace from individual workouts (best single workout pace today)
    var todaysFastestPace: TimeInterval? {
        var fastestPace: TimeInterval = .infinity

        for workout in todaysWorkouts {
            let miles = workout.madDistanceMiles
            if miles >= 0.3 { // Only consider workouts with meaningful distance
                let pace = (workout.madDuration / 60.0) / miles
                // Sanity check: pace should be between 2:00/mi and 30:00/mi
                if pace >= 2.0 && pace < fastestPace {
                    fastestPace = pace
                }
            }
        }

        return fastestPace == .infinity ? nil : fastestPace
    }

    /// Today's total calories burned (estimated from workouts)
    var todaysTotalCalories: Double {
        return todaysWorkouts.reduce(0) { total, workout in
            if #available(iOS 18.0, *) {
                if let statistics = workout.statistics(for: HKQuantityType(.activeEnergyBurned)),
                   let energy = statistics.sumQuantity() {
                    return total + energy.doubleValue(for: .kilocalorie())
                }
            } else if let energyBurned = workout.totalEnergyBurned {
                // Fallback for iOS versions before the deprecation of totalEnergyBurned
                return total + energyBurned.doubleValue(for: .kilocalorie())
            }
            return total
        }
    }
    
    /// Number of workouts completed today
    var todaysWorkoutCount: Int {
        return todaysWorkouts.count
    }
    
    // Get distance in miles from a workout
    func distanceInMiles(from workout: HKWorkout) -> Double {
        workout.madDistanceMiles
    }
    
    // MARK: - New Methods for Enhanced Tracking
    
    // Fetch total lifetime miles from all running and walking workouts
    func fetchTotalLifetimeMiles() {
        guard isAuthorized else { return }
        
        // Look for both running and walking workouts
        let runningPredicate = HKQuery.predicateForWorkouts(with: .running)
        let walkingPredicate = HKQuery.predicateForWorkouts(with: .walking)
        let compoundPredicate = NSCompoundPredicate(orPredicateWithSubpredicates: [runningPredicate, walkingPredicate])
        
        let query = HKSampleQuery(
            sampleType: HKObjectType.workoutType(),
            predicate: HistoryWindow.limit(compoundPredicate),
            limit: HKObjectQueryNoLimit,
            sortDescriptors: nil
        ) { [weak self] _, samples, error in
            guard let self = self, let workouts = samples as? [HKWorkout] else { return }
            
            var totalMiles: Double = 0.0
            
            for workout in workouts {
                totalMiles += workout.madDistanceMiles
            }
            
            DispatchQueue.main.async {
                self.totalLifetimeMiles = totalMiles
            }
        }
        
        healthStore.execute(query)
    }
    
    // calculatePersonalRecords, fetchFastestMilePace, processWorkoutsByDay moved to HealthKitManager+PersonalRecords.swift
    
    /// Legacy method: groups workouts by device timezone (pre-location-aware behavior)
    func groupWorkoutsByDeviceDay(workouts: [HKWorkout]) -> [Date: [HKWorkout]] {
        var workoutsByDay: [Date: [HKWorkout]] = [:]
        let calendar = Calendar.current
        
        for workout in workouts {
            let dateComponents = calendar.dateComponents([.year, .month, .day], from: workout.startDate)
            if let date = calendar.date(from: dateComponents) {
                if workoutsByDay[date] == nil {
                    workoutsByDay[date] = []
                }
                workoutsByDay[date]?.append(workout)
            }
        }
        
        return workoutsByDay
    }
    
    /// Filters workouts to those that belong to "today" in the device timezone.
    /// A workout is attributed to the day it STARTED — matching groupWorkoutsByDeviceDay,
    /// the timezone-aware streak grouping, the backend's `local_date` (= start date),
    /// and Apple Health's own daily totals. Keying off endDate instead pulled a workout
    /// that started before midnight but ended after it into today, adding that whole run
    /// to Today's Progress (a walk left "on as it crossed 12am") and falsely completing
    /// the daily goal — while the streak, backend, and Apple Health all counted it
    /// yesterday.
    func filterWorkoutsByDeviceToday(workouts: [HKWorkout]) -> [HKWorkout] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())

        return workouts.filter { workout in
            let workoutDate = calendar.startOfDay(for: workout.startDate)
            return workoutDate == today
        }
    }
    
    /// Processes today's filtered workouts to calculate distance and update UI
    func processTodaysWorkouts(_ todaysWorkouts: [HKWorkout], dayStamp: String? = nil, completion: ((Bool) -> Void)? = nil) {
        // Approve whatever was already writing before this build, once. Done
        // here rather than at launch because HealthKit answers nothing on a
        // locked device, and grandfathering an empty list would make every real
        // source look new — turning the consent prompt into noise exactly when
        // it needs to be trusted.
        // ...and only once the 30-day list has actually arrived. Today's
        // workouts are not the source list: an app that wrote yesterday but not
        // yet today doesn't appear in them, so drawing the line off that is the
        // same silent mile-loss as drawing it off nothing.
        WorkoutSourcePreferences.shared.grandfatherIfNeeded(
            existingBundleIds: recentWorkouts.map {
                $0.sourceRevision.source.bundleIdentifier
            } + todaysWorkouts.map { $0.sourceRevision.source.bundleIdentifier },
            listIsComplete: hasLoadedRecentWorkoutsOnce
        )
        // Counted ONCE per real activity. This used to be a plain sum over
        // every HealthKit workout, which double-counts the same walk whenever a
        // second app (Google Health, Strava, a watch platform) also wrote it —
        // a 1.02 mi walk read as 1.98. The backend already excluded those, but
        // this number never asked the backend, so nothing server-side could
        // ever move it. See WorkoutDedup: same rule, same thresholds.
        let totalMiles = WorkoutDedup.totalMiles(todaysWorkouts)

        DispatchQueue.main.async {
            #if os(watchOS)
            // The watch's HK store can be missing workouts the iPhone has (3rd-party
            // imports often sync to phone but not watch). Take the larger of the
            // two so we never visibly under-count today's miles.
            if let last = self.lastIOSSnapshotAt,
               Date().timeIntervalSince(last) < 24 * 60 * 60,
               self.todaysDistance > totalMiles {
                // Keep the iOS-pushed value; local query was lower.
            } else {
                self.todaysDistance = totalMiles
            }
            #else
            self.todaysDistance = totalMiles
            #endif
            self.todaysWorkouts = todaysWorkouts
            self.todaysDistanceDayStamp = dayStamp ?? Self.localDayStamp()
            // Same block as the data it vouches for: observers that fire on
            // this flag must see the values it describes (see fetchTodaysDistance).
            self.hasFreshTodaysDistance = true
            #if !os(watchOS)
            // Get current goal from widget store or default to 1.0
            let widgetData = WidgetDataStore.load()
            let currentGoal = widgetData.goal
            let safeGoal = currentGoal > 0 ? currentGoal : 1.0

            // Use unified progress calculation
            WidgetDataStore.save(todayMiles: totalMiles, goal: safeGoal)
            #endif
            if !self.hasTodaysDistanceLoaded {
                self.hasTodaysDistanceLoaded = true
                self.checkInitialDataReady()
            }
            completion?(true)
        }
    }
    
    // MARK: - Location-Aware Workout Grouping
    
    /// Groups workouts by local day based on workout location time zones
    /// This ensures that streaks are calculated based on the local time where the workout occurred,
    /// not the user's current time zone
    private func groupWorkoutsByLocalDay(workouts: [HKWorkout], completion: @escaping ([Date: [HKWorkout]]) -> Void) {
        var workoutsByDay: [Date: [HKWorkout]] = [:]
        let dispatchGroup = DispatchGroup()
        let processQueue = DispatchQueue(label: "com.mileaday.workout-processing", qos: .userInitiated)
        
        
        // Limit concurrent operations to prevent overwhelming the system
        let maxConcurrentOperations = min(workouts.count, 10)
        let semaphore = DispatchSemaphore(value: maxConcurrentOperations)
        
        for workout in workouts {
            dispatchGroup.enter()
            semaphore.wait()
            
            processQueue.async {
                self.getLocalCalendar(for: workout) { calendar in
                    defer {
                        semaphore.signal()
                        dispatchGroup.leave()
                    }
                    
                    // Get the local date components for this workout
                    let dateComponents = calendar.dateComponents([.year, .month, .day], from: workout.endDate)
                    
                    if let localDate = calendar.date(from: dateComponents) {
                        DispatchQueue.main.async {
                            if workoutsByDay[localDate] == nil {
                                workoutsByDay[localDate] = []
                            }
                            workoutsByDay[localDate]?.append(workout)
                        }
                        
                    } else {
                        // Could not create local date for workout
                    }
                }
            }
        }
        
        // Use notify instead of wait to avoid blocking
        dispatchGroup.notify(queue: .main) {
            completion(workoutsByDay)
        }
    }
    
    /// Filters workouts to find those that occurred "today" in their local time zone
    private func filterWorkoutsForToday(workouts: [HKWorkout], completion: @escaping ([HKWorkout]) -> Void) {
        // For now, use a simpler approach to avoid deadlocks
        // We'll filter based on device timezone and add location-aware logic later
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        
        let todaysWorkouts = workouts.filter { workout in
            localDay(for: workout) == today
        }
        
        completion(todaysWorkouts)
    }
    
    /// Filters workouts to find those that occurred on a specific date in their local time zone
    func filterWorkoutsForSpecificDate(workouts: [HKWorkout], targetDate: Date, completion: @escaping ([HKWorkout]) -> Void) {
        // Use device timezone for now to avoid deadlocks
        let calendar = Calendar.current
        let targetDateStart = calendar.startOfDay(for: targetDate)
        
        let targetDateWorkouts = workouts.filter { workout in
            localDay(for: workout) == targetDateStart
        }
        
        completion(targetDateWorkouts)
    }
    
    // MARK: - Timezone Utilities
    
    /// Gets the local calendar for a workout based on its location
    /// Falls back to intelligent timezone guessing and then device timezone
    func getLocalCalendar(for workout: HKWorkout, completion: @escaping (Calendar) -> Void) {
        // Try to get location from workout metadata first
        if let location = getLocationFromWorkoutMetadata(workout) {
            let timeZone = getTimeZone(for: location)
            var calendar = Calendar.current
            calendar.timeZone = timeZone
            completion(calendar)
            return
        }
        
        // Try to get location from workout route
        getLocationFromWorkoutRoute(workout) { [weak self] location in
            if let location = location {
                let timeZone = self?.getTimeZone(for: location) ?? TimeZone.current
                var calendar = Calendar.current
                calendar.timeZone = timeZone
                completion(calendar)
                return
            }
            
            // Fallback: Try to guess timezone based on workout timing patterns
            if let guessedTimeZone = self?.guessTimeZoneFromWorkoutTiming(workout) {
                var calendar = Calendar.current
                calendar.timeZone = guessedTimeZone
                completion(calendar)
                return
            }
            
            // Final fallback to device timezone
            completion(Calendar.current)
        }
    }
    
    /// Attempts to guess timezone based on workout timing patterns
    /// This is a heuristic fallback when location data isn't available
    private func guessTimeZoneFromWorkoutTiming(_ workout: HKWorkout) -> TimeZone? {
        // If the workout has metadata indicating it was recorded by a specific app,
        // we might be able to make educated guesses about timezone based on
        // the user's historical patterns
        
        // For now, we'll use a simple heuristic: if the workout time seems unusual
        // for the current timezone (e.g., 3 AM local time), it might have been
        // recorded in a different timezone
        
        let currentCalendar = Calendar.current
        let workoutHour = currentCalendar.component(.hour, from: workout.endDate)
        
        // If workout was at an unusual hour (midnight to 5 AM), it might be from another timezone
        if workoutHour >= 0 && workoutHour <= 5 {
            // This is a very basic heuristic - in a production app, you'd want more sophisticated logic
            // based on user's travel patterns, app usage history, etc.
        }
        
        return nil // Return nil to use device timezone as final fallback
    }
    
    /// Extracts location from workout metadata if available
    private func getLocationFromWorkoutMetadata(_ workout: HKWorkout) -> CLLocation? {
        // Check if workout has metadata with location
        if let metadata = workout.metadata {
            // Look for location in various possible metadata keys
            // Some apps store location data in custom metadata
            // This is a simplified approach - in practice you'd need app-specific parsing
            
            // For now, we don't have a standard way to extract location from metadata
            // This could be enhanced in the future for specific fitness apps
            _ = metadata[HKMetadataKeyWorkoutBrandName] // Acknowledge we checked for brand name
        }
        return nil
    }
    
    /// Gets location from workout route if available
    private func getLocationFromWorkoutRoute(_ workout: HKWorkout, completion: @escaping (CLLocation?) -> Void) {
        // Query for workout routes associated with this workout
        let routePredicate = HKQuery.predicateForObjects(from: workout)
        
        let routeQuery = HKAnchoredObjectQuery(
            type: HKSeriesType.workoutRoute(),
            predicate: routePredicate,
            anchor: nil,
            limit: 1
        ) { [weak self] _, samples, _, _, error in
            guard let self = self,
                  let routes = samples as? [HKWorkoutRoute],
                  let route = routes.first else {
                completion(nil)
                return
            }
            
            // Get first location from the route
            let locationQuery = HKWorkoutRouteQuery(route: route) { _, locations, done, error in
                if let firstLocation = locations?.first {
                    completion(firstLocation)
                } else if done {
                    completion(nil)
                }
            }
            
            self.healthStore.execute(locationQuery)
        }
        
        healthStore.execute(routeQuery)
    }

    /// Whether the workout has ANY GPS route sample — a limit-1 existence probe
    /// that never enumerates route locations, unlike fetchAllRouteLocations.
    /// Use for cheap "offer the route toggle?" checks.
    func hasRouteData(for workout: HKWorkout) async -> Bool {
        await withCheckedContinuation { continuation in
            let predicate = HKQuery.predicateForObjects(from: workout)
            let query = HKAnchoredObjectQuery(
                type: HKSeriesType.workoutRoute(),
                predicate: predicate,
                anchor: nil,
                limit: 1
            ) { _, samples, _, _, _ in
                continuation.resume(returning: (samples?.isEmpty == false))
            }
            healthStore.execute(query)
        }
    }

    /// Fetches all GPS location points from the route associated with a workout.
    /// Returns an empty array if no route data exists (indoor/manual workouts).
    func fetchAllRouteLocations(for workout: HKWorkout) async -> [CLLocation] {
        // Step 1: Get all HKWorkoutRoute objects for this workout
        let routes: [HKWorkoutRoute] = await withCheckedContinuation { continuation in
            let predicate = HKQuery.predicateForObjects(from: workout)
            let query = HKAnchoredObjectQuery(
                type: HKSeriesType.workoutRoute(),
                predicate: predicate,
                anchor: nil,
                limit: HKObjectQueryNoLimit
            ) { _, samples, _, _, error in
                if let routes = samples as? [HKWorkoutRoute] {
                    continuation.resume(returning: routes)
                } else {
                    continuation.resume(returning: [])
                }
            }
            healthStore.execute(query)
        }

        guard !routes.isEmpty else { return [] }

        // Step 2: For each route, collect all location batches
        var allLocations: [CLLocation] = []

        for route in routes {
            let locations: [CLLocation] = await withCheckedContinuation { continuation in
                var accumulated: [CLLocation] = []
                let routeQuery = HKWorkoutRouteQuery(route: route) { _, locations, done, error in
                    if let locations = locations {
                        accumulated.append(contentsOf: locations)
                    }
                    if done {
                        continuation.resume(returning: accumulated)
                    }
                }
                self.healthStore.execute(routeQuery)
            }
            allLocations.append(contentsOf: locations)
        }

        // Sort by timestamp to ensure correct order
        allLocations.sort { $0.timestamp < $1.timestamp }

        return allLocations
    }

    /// Gets the appropriate timezone for a given location
    private func getTimeZone(for location: CLLocation) -> TimeZone {
        // For more accurate timezone detection, we could use a timezone database
        // For now, we'll use a simplified approach based on coordinate ranges
        
        let latitude = location.coordinate.latitude
        let longitude = location.coordinate.longitude
        
        // Common timezone mappings (simplified)
        // Hawaii: UTC-10
        if longitude >= -161 && longitude <= -154 && latitude >= 18.9 && latitude <= 22.3 {
            return TimeZone(identifier: "Pacific/Honolulu") ?? TimeZone.current
        }
        
        // Pacific Time: UTC-8/-7
        if longitude >= -125 && longitude <= -114 {
            return TimeZone(identifier: "America/Los_Angeles") ?? TimeZone.current
        }
        
        // Mountain Time: UTC-7/-6
        if longitude >= -115 && longitude <= -104 {
            return TimeZone(identifier: "America/Denver") ?? TimeZone.current
        }
        
        // Central Time: UTC-6/-5
        if longitude >= -105 && longitude <= -87 {
            return TimeZone(identifier: "America/Chicago") ?? TimeZone.current
        }
        
        // Eastern Time: UTC-5/-4 (includes Philadelphia)
        if longitude >= -88 && longitude <= -67 {
            return TimeZone(identifier: "America/New_York") ?? TimeZone.current
        }
        
        // Fallback to current timezone
        return TimeZone.current
    }
    
    // calculateRetroactiveStreak moved to HealthKitManager+StreakCalculation.swift
    
    // fetchAllWorkoutData moved to HealthKitManager+DataFetching.swift
    
    // performInitialWorkoutFetch, fetchWorkoutsSmartly, updateCachedWorkoutData,
    // recalculateStatsWithAllWorkouts moved to HealthKitManager+DataFetching.swift

    // Format pace in minutes:seconds per mile
    func formatPace(minutesPerMile: TimeInterval) -> String {
        guard minutesPerMile > 0 else { return "N/A" }
        
        let totalSeconds = Int(minutesPerMile * 60)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        
        return String(format: "%d:%02d /mi", minutes, seconds)
    }
    
    // fetchFastestMilePaceSmartly, fetchWorkoutSplits, calculateFastestMileTime moved to HealthKitManager+PersonalRecords.swift
    
    // Streak calculation methods moved to HealthKitManager+StreakCalculation.swift
    
    // Step counter functions moved to HealthKitManager+DataFetching.swift
    
    // updateCalendarWithTimezoneCorrectedData moved to HealthKitManager+DataFetching.swift
    
    // fetchMonthlyStepsData and groupWorkoutsWithTimezoneAwareness moved to HealthKitManager+DataFetching.swift
    
    // MARK: - Workout Lookup Methods (moved to HealthKitManager+WorkoutIndex.swift)
    
    // MARK: - Workout Index Management (moved to HealthKitManager+WorkoutIndex.swift)
    
    /// The local calendar day a workout belongs to — the ONE rule every surface
    /// that buckets workouts into days must use.
    ///
    /// It is the device calendar day of the workout's START, which is exactly how
    /// the server derives `local_date` (WorkoutSyncService formats
    /// `workout.startDate` with `TimeZone.current`). Bucketing by END instead
    /// silently disagrees with the server for any walk that crosses midnight —
    /// the app draws an empty day while the server counts the mile and keeps the
    /// streak alive, which is indistinguishable from data loss to the user.
    func localDay(for workout: HKWorkout) -> Date {
        Calendar.current.startOfDay(for: workout.startDate)
    }


    #if os(watchOS)
    // MARK: - Watch Summary Refresh
    /// Refreshes today's distance and the current streak from HealthKit. The watch
    /// app can't rely on iOS pushing fresh values, so it queries HK directly each
    /// time the home screen appears or returns to the foreground.
    func refreshWatchSummary() {
        if !isAuthorized {
            requestAuthorization { [weak self] ok in
                guard ok else { return }
                self?.refreshWatchSummary()
            }
            return
        }

        fetchTodaysDistance()
        recalculateWatchStreak()
    }

    /// Fetches the last year of running/walking workouts and recomputes the streak
    /// in-line using the same threshold as iOS (>= 0.95 mi qualifies a day). Stays
    /// self-contained because the iOS streak-calculation extension isn't compiled
    /// into the watch target. Only used as a fallback when no recent iPhone
    /// snapshot is available — iPhone's value is authoritative.
    func recalculateWatchStreak() {
        guard isAuthorized else { return }

        // If iPhone pushed us a snapshot recently, trust it. Local HK on the
        // watch is often missing workouts the iPhone has (imports from Strava /
        // Garmin / Nike, older history that hasn't synced) so recomputing here
        // can produce a much smaller number than the truth.
        if let last = lastIOSSnapshotAt, Date().timeIntervalSince(last) < 24 * 60 * 60 {
            return
        }

        let runningPredicate = HKQuery.predicateForWorkouts(with: .running)
        let walkingPredicate = HKQuery.predicateForWorkouts(with: .walking)
        let typePredicate = NSCompoundPredicate(orPredicateWithSubpredicates: [runningPredicate, walkingPredicate])

        let oneYearAgo = Calendar.current.date(byAdding: .day, value: -365, to: Date()) ?? Date.distantPast
        let datePredicate = HKQuery.predicateForSamples(withStart: oneYearAgo, end: Date(), options: .strictStartDate)
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [typePredicate, datePredicate])

        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)

        let query = HKSampleQuery(
            sampleType: HKObjectType.workoutType(),
            predicate: HistoryWindow.limit(predicate),
            limit: HKObjectQueryNoLimit,
            sortDescriptors: [sort]
        ) { [weak self] _, samples, _ in
            guard let self = self else { return }
            let workouts = (samples as? [HKWorkout]) ?? []
            let byDay = self.groupWorkoutsByDeviceDay(workouts: workouts)

            // Per-day mile totals, then qualifying days (>= 0.95 mi).
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: Date())
            var qualifying: Set<Date> = []
            for (date, dayWorkouts) in byDay {
                let miles = dayWorkouts.reduce(0.0) { sum, w in
                    sum + w.madDistanceMiles
                }
                if miles >= 0.95 { qualifying.insert(date) }
            }

            // Walk back from today counting consecutive qualifying days. If today
            // doesn't qualify yet, the streak still includes yesterday's chain —
            // matches iOS behavior, so the streak doesn't read 0 first thing in
            // the morning before the user has run.
            var streak = 0
            var probe = today
            if qualifying.contains(probe) {
                streak += 1
                probe = calendar.date(byAdding: .day, value: -1, to: probe) ?? probe
            } else {
                probe = calendar.date(byAdding: .day, value: -1, to: probe) ?? probe
            }
            while qualifying.contains(probe) {
                streak += 1
                guard let prev = calendar.date(byAdding: .day, value: -1, to: probe) else { break }
                probe = prev
                if streak > 36_500 { break } // runaway guard, not a cap
            }

            DispatchQueue.main.async {
                self.retroactiveStreak = streak
                self.cachedRetroactiveStreak = streak
                self.saveCachedData()
                if !self.hasIndexOrStreakLoaded {
                    self.hasIndexOrStreakLoaded = true
                    self.checkInitialDataReady()
                }
            }
        }

        healthStore.execute(query)
    }
    #endif
}

// MARK: - iPhone ⇄ Watch Bridge
// One small WCSession owner shared by both platforms. Lives in the same file as
// HealthKitManager because that file is already compiled into both targets.
//
// iOS side: pushes the authoritative HealthKit snapshot (streak + today's
// distance) plus profile bits (goal, first name) every time they change, using
// `updateApplicationContext` — the latest dict is held by the system and
// delivered to the watch on the next connection.
//
// Watch side: applies any received context to `HealthKitManager.shared` and
// `UserManager.shared`. On launch, it also pulls the last cached context out
// of `WCSession.receivedApplicationContext` so the watch shows the real
// numbers immediately, before any new push arrives.
final class MADWatchBridge: NSObject {
    static let shared = MADWatchBridge()

    private var isActivated = false
    private var lastPushedHash: Int = 0
    private var lastFacePushHash: Int = 0

    #if os(iOS)
    /// Run Plans v2: the coming week's runnable plan days for the Watch
    /// (`PlanRunDay.json(_:)`), written only by the iPhone-only
    /// `PlanRunWatchSync`. PERSISTED, not in-memory: most pushes (including
    /// background HealthKit launches) happen before `RunPlanV2Store` exists,
    /// and a context without the key deletes the Watch's copy.
    /// nil = no plan (or signed out): the key is left out on purpose.
    static let planRunJSONKey = "MAD_watchPlanRunDaysV2"
    var planRunJSON: String? {
        get { UserDefaults.standard.string(forKey: Self.planRunJSONKey) }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue, forKey: Self.planRunJSONKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.planRunJSONKey)
            }
        }
    }
    #endif

    private override init() { super.init() }

    func activate() {
        guard WCSession.isSupported() else { return }
        if isActivated { return }
        isActivated = true
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    #if os(iOS)
    /// Push the current snapshot if WCSession is up and the watch app is
    /// installed. Safe to call from arbitrary update sites — coalesces by
    /// hashing so identical contexts don't re-transmit.
    func pushSnapshotIfReady() {
        guard isActivated else { return }
        guard WCSession.default.activationState == .activated else { return }
        guard WCSession.default.isPaired, WCSession.default.isWatchAppInstalled else { return }

        let hk = HealthKitManager.shared
        let user = UserManager.shared.currentUser

        var payload: [String: Any] = [
            // Display-grade streak: hk.retroactiveStreak can transiently hold an
            // unverified low value mid-recompute (WorkoutIndex hole). The user
            // model's streak is quarantine-protected (vettedHealthKitStreak), so
            // never push below it — the watch renders this number directly.
            "streak": max(hk.retroactiveStreak, user.streak),
            "todayMiles": hk.todaysDistance,
            "goalMiles": user.goalMiles > 0 ? user.goalMiles : 1.0,
            "firstName": user.firstName ?? "",
            "name": user.name,
            "ts": Date().timeIntervalSince1970
        ]

        // Carry the backend auth token + user id so the watch can upload
        // workouts directly. The watch never refreshes tokens — it relies on
        // these pushes, which is safe because access tokens last 30 days.
        //
        // Never ship a mismatched pair. The watch builds self-scoped upload
        // URLs from this id and authorizes with this token, so if they name
        // different accounts every upload 403s — and the watch has no refresh,
        // no sign-out and no auth UI to recover with. Withholding credentials
        // leaves it read-only until the phone resolves the mismatch (which
        // SessionIdentity does at launch/foreground or on the next 403).
        let identityAgrees = !SessionIdentity.isMismatched
        let authToken = identityAgrees ? UserDefaults.standard.string(forKey: "authToken") : nil
        let backendUserId = identityAgrees ? UserDefaults.standard.string(forKey: "backendUserId") : nil
        if let authToken { payload["authToken"] = authToken }
        if let backendUserId { payload["backendUserId"] = backendUserId }

        // Held streak tokens ride along so the watch can show the shield
        // count next to the streak. Reads the last-applied payload only —
        // no fetch; 0 (feature off) simply hides the watch pill.
        let tokensReady = StreakTokensState.shared.payload.map {
            [$0.double_down.held, $0.streak_save.held, $0.streak_assist.held]
                .filter { $0 }.count
        } ?? 0
        payload["tokensReady"] = tokensReady

        // What Flamey owns and wears, so he looks the same on the wrist. These
        // are the same mirrors the home screen widget reads.
        let flameyOwned = WidgetDataStore.loadFlameyOwnedItems().map(\.rawValue).sorted()
        let flameyChoice = try? JSONEncoder().encode(WidgetDataStore.loadFlameyChoice())
        let flameySignup = WidgetDataStore.loadFlameySignupDate()?.timeIntervalSince1970
        payload["flameyOwned"] = flameyOwned
        if let flameyChoice { payload["flameyChoice"] = flameyChoice }
        if let flameySignup { payload["flameySignup"] = flameySignup }

        // Run Plans v2 (Mile A Day+): the coming week's sessions, so the Watch
        // can coach today's even after midnight with the phone app closed.
        // Omitted when there is none — the context REPLACES the last one, so a
        // missing key is how the Watch learns the plan is gone.
        let planRunJSON = self.planRunJSON
        if let planRunJSON { payload[PlanRunDay.contextKey] = planRunJSON }

        // Hash on the value-bearing fields only (not the timestamp) so we don't
        // re-send identical state. Token + id are included so a token change
        // forces a re-push.
        let stableHash = "\(payload["streak"] ?? 0)|\(payload["todayMiles"] ?? 0)|\(payload["goalMiles"] ?? 0)|\(payload["firstName"] ?? "")|\(payload["name"] ?? "")|\(authToken ?? "")|\(backendUserId ?? "")|\(tokensReady)|\(flameyOwned)|\(flameyChoice?.hashValue ?? 0)|\(flameySignup ?? 0)|\(planRunJSON ?? "")".hashValue
        if stableHash == lastPushedHash { return }
        lastPushedHash = stableHash

        pushToWatchFace(streak: payload["streak"] as? Int ?? 0, miles: hk.todaysDistance,
                        goal: payload["goalMiles"] as? Double ?? 1.0)

        do {
            try WCSession.default.updateApplicationContext(payload)
        } catch {
            print("[MADWatchBridge] updateApplicationContext failed: \(error.localizedDescription)")
        }
    }

    /// A plain context waits until the Watch app next runs. With one of our
    /// complications on the face, this path wakes it, so a mile walked with
    /// only the phone still reaches the wrist. iOS rations these per day, so
    /// only what the face shows counts, and tenths of a mile at the finest.
    /// Numbers only: the auth token never travels this way.
    private func pushToWatchFace(streak: Int, miles: Double, goal: Double) {
        let session = WCSession.default
        guard session.isComplicationEnabled, session.remainingComplicationUserInfoTransfers > 0 else { return }
        let shown = "\(streak)|\(goal)|\(miles >= goal)|\(Int(miles * 10))".hashValue
        guard shown != lastFacePushHash else { return }
        lastFacePushHash = shown
        session.transferCurrentComplicationUserInfo([
            "streak": streak, "todayMiles": miles, "goalMiles": goal, "ts": Date().timeIntervalSince1970
        ])
    }
    #endif

    #if os(watchOS)
    /// Apply a snapshot from iOS to the local managers.
    fileprivate func apply(context: [String: Any]) {
        DispatchQueue.main.async {
            let hk = HealthKitManager.shared
            let userManager = UserManager.shared

            // Mark that we just heard from the iPhone so the local fallback
            // streak calc stays out of the way.
            hk.lastIOSSnapshotAt = Date()

            if let streak = context["streak"] as? Int {
                // Always trust iPhone's streak over any local HK calculation.
                hk.retroactiveStreak = streak
                hk.cachedRetroactiveStreak = streak
                hk.saveCachedData()
                if !hk.hasIndexOrStreakLoaded {
                    hk.hasIndexOrStreakLoaded = true
                    hk.checkInitialDataReady()
                }
            }
            // A context can sit undelivered past midnight: yesterday's miles
            // must not read as today's on Flamey or the watch face.
            let sentAt = (context["ts"] as? TimeInterval).map(Date.init(timeIntervalSince1970:))
            let sentToday = sentAt.map(Calendar.current.isDateInToday) ?? true
            if sentToday, let miles = context["todayMiles"] as? Double, miles >= 0 {
                // Watch may have its own live workout-in-progress that's farther
                // along than iPhone's snapshot — keep the larger value so we
                // never visibly regress mid-workout.
                if miles > hk.todaysDistance {
                    hk.todaysDistance = miles
                }
            }
            if let goal = context["goalMiles"] as? Double, goal > 0 {
                userManager.currentUser.goalMiles = goal
            }
            if let first = context["firstName"] as? String, !first.isEmpty {
                userManager.currentUser.firstName = first
            }
            if let nm = context["name"] as? String, !nm.isEmpty {
                userManager.currentUser.name = nm
            }
            if let token = context["authToken"] as? String, !token.isEmpty {
                UserDefaults.standard.set(token, forKey: "authToken")
            }
            if let backendUserId = context["backendUserId"] as? String, !backendUserId.isEmpty {
                UserDefaults.standard.set(backendUserId, forKey: "backendUserId")
            }
            if let tokens = context["tokensReady"] as? Int {
                hk.heldStreakTokens = tokens
            }
            WatchFlameyWardrobe.apply(context: context)
            // Run Plans v2. Only from a FULL context (`flameyOwned` is always
            // in one): the watch-face path (`didReceiveUserInfo`) carries a
            // subset without this key, and reading its absence there as "no
            // plan" would wipe today's session.
            if context["flameyOwned"] != nil {
                WatchPlanRunStore.shared.apply(json: context[PlanRunDay.contextKey] as? String)
            }
            userManager.saveUserData()
            WatchComplicationSync.update(streak: hk.retroactiveStreak, miles: hk.todaysDistance,
                                         goal: userManager.currentUser.goalMiles > 0 ? userManager.currentUser.goalMiles : 1.0)
        }
    }

    /// Hydrate from the last-cached iOS snapshot. Call on watch launch so the
    /// home screen displays the real streak immediately rather than 0.
    func hydrateFromCachedContext() {
        let ctx = WCSession.default.receivedApplicationContext
        if !ctx.isEmpty { apply(context: ctx) }
    }
    #endif
}

extension MADWatchBridge: WCSessionDelegate {
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if let error = error {
            print("[MADWatchBridge] activation error: \(error.localizedDescription)")
        }
        #if os(iOS)
        // Once activation finishes, send the initial snapshot so the watch is
        // immediately in sync without waiting for the next data change.
        DispatchQueue.main.async {
            self.pushSnapshotIfReady()
        }
        #else
        // On the watch, pick up whatever the iPhone last pushed.
        let ctx = session.receivedApplicationContext
        if !ctx.isEmpty {
            self.apply(context: ctx)
        }
        #endif
    }

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) { }

    /// A Watch-only plan run's grade (`PlanRunWatchGrade`), queued on the
    /// phone to upload once that workout syncs.
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard let data = userInfo[PlanRunWatchGrade.userInfoKey] as? Data else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .madWatchPlanRunGrade, object: data)
        }
    }

    func sessionDidDeactivate(_ session: WCSession) {
        // Required when switching watches; re-activate to keep working with the
        // newly-paired device.
        WCSession.default.activate()
    }
    #endif

    #if os(watchOS)
    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        apply(context: applicationContext)
    }

    /// The watch-face path (`pushToWatchFace`): same fields, a subset of them.
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        apply(context: userInfo)
    }
    #endif
}

// MARK: - The number we showed you

/// A receipt for every workout this app's own tracker measured: the distance
/// that was on screen at the moment the user pressed Finish.
///
/// The tracker's number used to be handed to HealthKit and then thrown away.
/// From that point on, every surface re-derived the distance from HealthKit and
/// the on-device counting rules — a different pipeline with different failure
/// modes — so "0.34 while walking, 0.22 once it saved" had nothing standing in
/// its way. The write can fail silently (Workouts share access granted but
/// Walking + Running Distance denied, and `HKWorkoutBuilder.add`'s error was
/// discarded), the workout can miss a stale read cache, and the counting rules
/// can vote it out of a day's total.
///
/// So we keep the receipt. `HKWorkout.madDistanceMiles` never returns less than
/// it, which makes the invariant structural rather than a property of five
/// pipelines all behaving: what the tracker showed is the floor for what every
/// screen — and the server — is allowed to show afterwards.
///
/// The receipt only ever RAISES, and only for workouts this app measured
/// itself. A third-party recording is untouched, and a HealthKit value that is
/// somehow larger still wins. The single exception is the user typing a
/// distance on the edit screen: that is an answer rather than a floor, so it
/// wins in both directions and for any workout (`userOverride`).
///
/// Lives here rather than in its own file because `WorkoutDedup` below consults
/// it and both are compiled into the Watch target — see the note above
/// `WorkoutDedup`. Same rule: no dependencies beyond Foundation + HealthKit.
final class TrackedWorkoutLedger {
    static let shared = TrackedWorkoutLedger()

    /// How long a receipt is kept. Long enough to cover every screen that can
    /// still show the workout (the 30-day recent list, the month calendar),
    /// short enough that the store stays a few KB.
    private static let retention: TimeInterval = 90 * 24 * 60 * 60
    private static let storageKey = "com.mileaday.trackedWorkoutDistancesV1"

    private struct Entry: Codable {
        let miles: Double
        let recordedAt: Date
        /// Whether the tracker itself measured this workout. Optional because
        /// it is decoded from blobs written before an edit could mint an
        /// entry — every one of those came from the tracker, so nil is true.
        let tracked: Bool?
        /// The user typed this number on the edit screen. Authoritative in
        /// BOTH directions (see `resolvedMiles`); a tracker receipt is only
        /// ever a floor. Optional for the same decode reason.
        let userChosen: Bool?

        var isTrackerMeasured: Bool { tracked != false }
        var isUserChosen: Bool { userChosen == true }
    }

    private let defaults = UserDefaults.standard
    /// Read on every row render, so it stays in memory rather than re-decoding.
    /// Guarded by `lock`: the write lands on `finishWorkout`'s completion queue
    /// while the reads come from HealthKit's own query queues and the main
    /// thread, so an unsynchronised dictionary here is a data race, not a
    /// theoretical one. An unfair lock rather than `NSLock` for the reason on
    /// `DayKeyFormatter.lock`: `madDistanceMiles` reads this from main-thread
    /// view bodies while background queues hold it, and only `os_unfair_lock`
    /// boosts a throttled owner.
    private var entries: [String: Entry]
    private let lock = OSAllocatedUnfairLock()

    private init() {
        entries = Self.decode(defaults.data(forKey: Self.storageKey)) ?? [:]
        durations = Self.decodeDurations(defaults.data(forKey: Self.durationStorageKey)) ?? [:]
    }

    private static func decode(_ data: Data?) -> [String: Entry]? {
        guard let data else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([String: Entry].self, from: data)
    }

    /// Stamp what the tracker showed. Monotonic per workout — a later write can
    /// only raise the receipt, so nothing downstream can be talked back down.
    func record(workoutId: String, miles: Double) {
        guard miles > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        // A number the user typed outranks the tracker's own, so a late
        // receipt must not raise it back to what was measured.
        if let existing = entries[workoutId] {
            guard !existing.isUserChosen, existing.miles < miles else { return }
        }
        entries[workoutId] = Entry(
            miles: miles, recordedAt: Date(), tracked: true, userChosen: nil)
        let cutoff = Date().addingTimeInterval(-Self.retention)
        entries = entries.filter { $0.value.recordedAt >= cutoff }
        persistLocked()
    }

    /// The number this workout is worth, given what HealthKit stores for it.
    ///
    /// A tracker receipt is a FLOOR — HealthKit winning when it is larger is
    /// the point (see the type's note). A number the USER typed is not a
    /// floor, it is the answer: it wins outright, including when it is
    /// smaller. Without that, correcting a treadmill walk downwards changed
    /// nothing — `max` handed back the recorded distance on every screen, and
    /// the next full sync re-uploaded it over the edit the server had
    /// accepted, so the mile stayed whatever it was before the edit.
    func resolvedMiles(forWorkoutId workoutId: String, healthKitMiles: Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[workoutId] else { return healthKitMiles }
        if entry.isUserChosen { return entry.miles }
        return max(healthKitMiles, entry.miles)
    }

    /// What the tracker showed for this workout, if this app measured it.
    func miles(forWorkoutId workoutId: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return entries[workoutId]?.miles
    }

    /// Whether this app's own tracker measured this workout. The counting rules
    /// use it to make sure a walk the user watched being recorded can never be
    /// voted out of their own total by another app's copy of it.
    ///
    /// An edit-minted entry answers FALSE: editing someone else's recording
    /// supplies a number, not a measurement, and must not buy that recording
    /// the protection our own walks get from duplicate detection.
    func isTracked(_ workoutId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[workoutId]?.isTrackerMeasured == true
    }

    /// Whether this app holds a distance for the workout at all — tracked or
    /// typed. "Is there a number to show", where `isTracked` is "did we
    /// measure it".
    func hasDistance(_ workoutId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[workoutId] != nil
    }

    /// Record a number the USER chose — the one caller that may lower it. The
    /// monotonic rule exists to stop the PIPELINE talking the number down; a
    /// deliberate edit on the edit screen is the user talking it down, and the
    /// receipt fighting them (flooring the display back to the tracked value
    /// forever) would turn the safety net into a bug.
    ///
    /// Kept for workouts the tracker never measured too — the edit screen is
    /// reachable from any workout's detail, and a Watch treadmill run edited
    /// there has exactly the same claim to the user's number. `tracked` stays
    /// false for those, so an edit still never mints a measurement.
    func userOverride(workoutId: String, miles: Double) {
        guard miles > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        entries[workoutId] = Entry(
            miles: miles,
            recordedAt: Date(),
            tracked: entries[workoutId]?.isTrackerMeasured ?? false,
            userChosen: true)
        let cutoff = Date().addingTimeInterval(-Self.retention)
        entries = entries.filter { $0.value.recordedAt >= cutoff }
        persistLocked()
    }

    /// What the tracker measured, if this app measured the workout and the
    /// user hasn't typed over it. The edit screen's baseline for "how far did
    /// this edit move the number".
    func trackerMiles(forWorkoutId workoutId: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[workoutId], entry.isTrackerMeasured, !entry.isUserChosen
        else { return nil }
        return entry.miles
    }

    // MARK: Edited durations

    /// The time the user typed on the edit screen, keyed by workout id.
    ///
    /// HealthKit is read-only for workouts this app didn't write, so an edited
    /// duration can't go back into Apple Health — and every screen read
    /// `HKWorkout.duration` directly. The edit saved on the server, the row
    /// said "edited", and the time on screen (and in the edit sheet when it
    /// was reopened) stayed exactly what the phone recorded. Kept apart from
    /// the distance entries because a time edit doesn't make a distance.
    private static let durationStorageKey = "com.mileaday.userWorkoutDurationsV1"

    private struct DurationEntry: Codable {
        let seconds: TimeInterval
        let recordedAt: Date
    }

    /// Guarded by `lock`, like `entries`.
    private var durations: [String: DurationEntry]

    private static func decodeDurations(_ data: Data?) -> [String: DurationEntry]? {
        guard let data else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([String: DurationEntry].self, from: data)
    }

    /// The user's own time for this workout. Wins outright, like
    /// `userOverride` does for distance.
    func userOverrideDuration(workoutId: String, seconds: TimeInterval) {
        guard seconds > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        durations[workoutId] = DurationEntry(seconds: seconds, recordedAt: Date())
        let cutoff = Date().addingTimeInterval(-Self.retention)
        durations = durations.filter { $0.value.recordedAt >= cutoff }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(durations) {
            defaults.set(data, forKey: Self.durationStorageKey)
        }
    }

    /// The time the user chose for this workout, if they edited it.
    func userDuration(forWorkoutId workoutId: String) -> TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return durations[workoutId]?.seconds
    }

    /// Caller must hold `lock`.
    private func persistLocked() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

extension HKWorkout {
    /// THE distance for this workout, in miles.
    ///
    /// Every surface that shows or sums a workout's distance goes through this
    /// rather than reading `totalDistance` itself. For anything this app didn't
    /// record it IS `totalDistance`; for a walk our own tracker measured it can
    /// never be less than the number the tracker showed while measuring it;
    /// and for one the user edited it is exactly what they typed.
    var madDistanceMiles: Double {
        let stored = totalDistance?.doubleValue(for: HKUnit.mile()) ?? 0
        return TrackedWorkoutLedger.shared.resolvedMiles(
            forWorkoutId: uuid.uuidString, healthKitMiles: stored)
    }

    /// THE duration for this workout, in seconds: what the user typed on the
    /// edit screen if they edited it, else what HealthKit recorded. Every
    /// surface that shows a workout's time or a pace from it reads this, for
    /// the same reason distance goes through `madDistanceMiles`. Duplicate
    /// detection keeps the raw `duration`, which is about when the device
    /// recorded, not how long the user says it took.
    var madDuration: TimeInterval {
        TrackedWorkoutLedger.shared.userDuration(forWorkoutId: uuid.uuidString) ?? duration
    }

    /// What the device measured, before any edit — the baseline the edit
    /// screen judges a correction against. The tracker's receipt when it
    /// measured more than HealthKit stored (see `TrackedWorkoutLedger`).
    var recordedDistanceMiles: Double {
        let stored = totalDistance?.doubleValue(for: HKUnit.mile()) ?? 0
        return max(stored, TrackedWorkoutLedger.shared.trackerMiles(forWorkoutId: uuid.uuidString) ?? 0)
    }
}

// MARK: - Counting each real walk once

/// Which apps are allowed to add to your miles.
///
/// Duplicate detection only catches a third-party recording that OVERLAPS one of
/// ours. It cannot catch the other failure: Fitbit and friends auto-detect
/// activity and write their own "Outdoor Walk" for a trip to the shops. Nothing
/// overlaps, so the app reads it as a genuine separate walk and counts a mile
/// the user never chose to log. That is "extra workouts added without them
/// knowing", and it needs consent rather than a cleverer threshold — no
/// timestamp comparison can tell an unwanted auto-detected walk from a real one.
///
/// **Nobody's existing total moves when this ships.** Sources already writing
/// are grandfathered as approved at first launch (`grandfatherIfNeeded`), the
/// same trick the backend's `dedupe_since` uses: the migration instant becomes
/// the line, so history is untouched and only what comes AFTER needs an answer.
/// A source that shows up later is `pending` — it does not count until asked,
/// because counting first and apologising later is the bug.
final class WorkoutSourcePreferences: ObservableObject {
    static let shared = WorkoutSourcePreferences()

    enum Decision: String {
        case counted
        case ignored
    }

    private static let decisionsKey = "workoutSourceDecisionsV1"
    private static let grandfatheredKey = "workoutSourceGrandfatheredV1"
    private static let grandfatheredAtKey = "workoutSourceGrandfatheredAtV1"
    private let defaults = UserDefaults.standard

    /// bundle id → the user's answer. Absent means never asked.
    @Published private(set) var decisions: [String: String]

    /// The instant this app started asking about new sources. Everything
    /// recorded before it counts, whatever we know about its source — see
    /// `countsWithoutAsking`. Nil until the line has been drawn.
    private(set) var grandfatheredAt: Date?

    private init() {
        decisions = defaults.dictionary(forKey: Self.decisionsKey) as? [String: String] ?? [:]
        grandfatheredAt = defaults.object(forKey: Self.grandfatheredAtKey) as? Date
        if grandfatheredAt == nil, defaults.bool(forKey: Self.grandfatheredKey) {
            // Grandfathered by the earlier build, which recorded no line. Draw
            // it now: everything already recorded counts (which un-does any
            // source that build missed and has been quietly subtracting since),
            // and only what arrives from here on has to be asked about.
            let line = Date()
            grandfatheredAt = line
            defaults.set(line, forKey: Self.grandfatheredAtKey)
        }
    }

    func decision(for bundleId: String) -> Decision? {
        decisions[bundleId].flatMap(Decision.init(rawValue:))
    }

    /// Whether a workout predates the moment this app started asking about new
    /// sources — in which case it counts, whatever we do or don't know about
    /// the app that wrote it. Consent governs what shows up from now on, never
    /// miles someone already banked.
    ///
    /// This is what makes the feature safe to be wrong about. Grandfathering by
    /// bundle id alone depends on having seen every source in the exact instant
    /// the flag was set — off a list filled by a separate async query that
    /// returns nothing on a locked device. Miss a source in that instant and it
    /// stayed `pending` forever, quietly subtracting itself from every daily
    /// total that had been counting it for months, with nothing on screen to
    /// explain the drop. A timestamp can't be missed. (Same line the backend's
    /// `dedupe_since` draws, for the same reason.)
    ///
    /// Before the line exists, everything is "before" it: nothing has been
    /// established as new yet, and counting is the only answer that can't lose
    /// a mile.
    func isBeforeGrandfatherLine(_ recordedAt: Date) -> Bool {
        guard let line = grandfatheredAt else { return true }
        return recordedAt < line
    }

    /// First-party sources never need approval — Mile A Day's own recordings and
    /// Apple's are the ones the user already expects to be there, and asking
    /// about them would turn consent into a nuisance nobody reads.
    func counts(bundleId: String) -> Bool {
        if WorkoutDedup.isFirstParty(bundleId: bundleId) { return true }
        return decision(for: bundleId) == .counted
    }

    /// True when we have never asked about this source, so it is neither
    /// counting nor refused — it is waiting on the user.
    func isPending(bundleId: String) -> Bool {
        !WorkoutDedup.isFirstParty(bundleId: bundleId) && decision(for: bundleId) == nil
    }

    func set(_ decision: Decision, for bundleId: String) {
        decisions[bundleId] = decision.rawValue
        defaults.set(decisions, forKey: Self.decisionsKey)
    }

    /// Approve every source already writing workouts, ONCE, so upgrading to this
    /// build never silently drops a mile someone already banked.
    ///
    /// Runs from the workout fetch, where the real source list is known. Doing
    /// it at launch instead would grandfather an empty list on a locked device
    /// (HealthKit queries error before first unlock) and then treat every real
    /// source as new — the exact false-positive that would make the prompt
    /// untrustworthy on the one occasion it matters.
    ///
    /// - Parameter listIsComplete: false while the 30-day recent-workouts query
    ///   still hasn't come back. Today's workouts alone are NOT the source list
    ///   — a source that wrote yesterday and not yet today is invisible in it —
    ///   so drawing the line off that partial answer is the same mistake as
    ///   drawing it off an empty one, just harder to notice.
    func grandfatherIfNeeded(existingBundleIds: [String], listIsComplete: Bool) {
        guard !defaults.bool(forKey: Self.grandfatheredKey) else { return }
        guard listIsComplete, !existingBundleIds.isEmpty else { return }
        for bundleId in existingBundleIds where decisions[bundleId] == nil {
            decisions[bundleId] = Decision.counted.rawValue
        }
        let line = Date()
        grandfatheredAt = line
        defaults.set(decisions, forKey: Self.decisionsKey)
        defaults.set(line, forKey: Self.grandfatheredAtKey)
        defaults.set(true, forKey: Self.grandfatheredKey)
    }
}

/// Workouts the user has told us to count or not count, overruling automatic
/// source consent + duplicate detection.
///
/// The rule below is a guess — a good one, but a guess about two recordings the
/// app can only see through timestamps and distances. Someone who walks a mile,
/// stops, and walks a near-identical mile an hour later is not doing anything
/// unusual, and no threshold can tell that apart from one walk written twice.
/// Google Health can also invent a workout that looks real enough to count.
/// So the verdict has to be reversible in BOTH directions, and the reversal has
/// to STICK: a sync, a relaunch or a recalibrate must not quietly re-apply a
/// decision the user already overruled.
///
/// Local, and deliberately so. `DuplicateDecisionService` records the same
/// choice server-side for streaks and the feed, but every distance this app
/// draws is summed on-device from HealthKit and never asks the server — so a
/// server-only override would leave the button looking broken, which is the
/// exact failure that made the on-device rule necessary in the first place.
/// Both are written; this is the one that moves the number on screen.
final class WorkoutDedupOverrides: ObservableObject {
    static let shared = WorkoutDedupOverrides()

    private static let countKey = "workoutDedupCountAnywayV1"
    private static let excludeKey = "workoutDedupExcludeAnywayV1"
    private let defaults = UserDefaults.standard

    /// HKWorkout UUID strings the user has restored to their total.
    @Published private(set) var countAnyway: Set<String>
    /// HKWorkout UUID strings the user has removed from their total.
    @Published private(set) var excludeAnyway: Set<String>

    private init() {
        countAnyway = Set(defaults.stringArray(forKey: Self.countKey) ?? [])
        excludeAnyway = Set(defaults.stringArray(forKey: Self.excludeKey) ?? [])
    }

    func isCountedAnyway(_ workoutId: String) -> Bool {
        countAnyway.contains(workoutId)
    }

    func isExcludedAnyway(_ workoutId: String) -> Bool {
        excludeAnyway.contains(workoutId)
    }

    func setCountAnyway(_ on: Bool, for workoutId: String) {
        if on {
            countAnyway.insert(workoutId)
            excludeAnyway.remove(workoutId)
        } else {
            countAnyway.remove(workoutId)
        }
        persist()
    }

    func setExcludeAnyway(_ on: Bool, for workoutId: String) {
        if on {
            excludeAnyway.insert(workoutId)
            countAnyway.remove(workoutId)
        } else {
            excludeAnyway.remove(workoutId)
        }
        persist()
    }

    func clearDecision(for workoutId: String) {
        countAnyway.remove(workoutId)
        excludeAnyway.remove(workoutId)
        persist()
    }

    private func persist() {
        defaults.set(Array(countAnyway), forKey: Self.countKey)
        defaults.set(Array(excludeAnyway), forKey: Self.excludeKey)
    }
}

/// The same walk, recorded by two apps, counted once.
///
/// Every third-party fitness platform — Google Health, Strava, Garmin, WHOOP —
/// reaches this app by writing into Apple Health. So the SAME walk arrives
/// twice with two UUIDs, and summing HealthKit naively counts it twice. A
/// 1.02 mi walk with Google Health also recording 0.96 mi of it reads as 1.98.
///
/// The backend already solves this (`duplicateExclusionStatements` in
/// workoutService.ts) and that fixes streaks, leaderboards and the feed. It does
/// NOT fix what this app displays, because every "today's distance" on screen is
/// summed on-device straight from HealthKit and never asks the server what
/// counts. That gap is why the dashboard, the Road view and Insights could each
/// show a different, inflated number for the same day.
///
/// So the rule lives here too, deliberately duplicated rather than fetched:
/// these sums run offline, on launch, and inside widget/background paths where a
/// round trip isn't available. The THRESHOLDS below are the contract — they must
/// stay identical to the server's constants or the two will disagree, which is
/// the exact failure this exists to end.
///
/// **Why it's in this file and not its own.** `HealthKitManager.swift` is shared
/// with the Watch target, and the Watch target is NOT a synchronized folder —
/// its membership lives in `project.pbxproj`, which is off-limits. A new file
/// under `app/Mile A Day/` therefore auto-joins the iPhone target ONLY, so the
/// iPhone built fine while the Watch failed with `Cannot find 'WorkoutDedup' in
/// scope` on the call below. Anything a dual-membership file needs must sit in a
/// dual-membership file. For the same reason this type must stay free of
/// main-app-only dependencies: no SwiftUI, no MADTheme, no FitnessSourceCatalog.
enum WorkoutDedup {
    // ─── Must match backend/src/services/workoutService.ts ───────────────
    /// Share of the SHORTER workout that must overlap before it's the same run.
    static let minOverlapRatio = 0.5
    /// How far two measurements of one route may disagree (fraction of longer).
    static let distanceTolerance = 0.2
    /// Absolute floor for the above, so short walks aren't held to a few feet.
    static let distanceFloor = 0.1
    /// How much of the shorter workout must sit inside the longer one before
    /// it's treated as a fragment of the same activity.
    static let containmentRatio = 0.9

    /// A walk Mile A Day or Apple itself recorded — the sources a user already
    /// expects to be there.
    ///
    /// Mirrors `FitnessSourceCatalog.isAppleSource`, which is a bare
    /// `com.apple.` prefix test; it can't be CALLED here because that catalog is
    /// iPhone-only (see the note above). `WorkoutAttribution` delegates to this
    /// so the UI and the arithmetic can't drift apart.
    static func isFirstParty(bundleId: String?) -> Bool {
        guard let bundleId, !bundleId.isEmpty else { return true }
        let lower = bundleId.lowercased()
        return lower.contains("mileaday") || lower.contains("mile-a-day")
            || lower.hasPrefix("com.apple.")
    }

    /// One workout, reduced to what the rule needs.
    private struct Candidate {
        let index: Int
        let uuid: String
        let bundleId: String
        let start: Date
        let end: Date
        let duration: TimeInterval
        let miles: Double
        /// Mile A Day's own recording. Preferred survivor: it's the copy that
        /// carries the GPS route, which is also the server's first tiebreak.
        let isFirstParty: Bool
        /// Measured by THIS app's tracker, with the user watching the number
        /// climb. Outranks everything and is never excluded — see `ranked`.
        let isTracked: Bool
    }

    /// Indices of workouts that should NOT be counted, because another workout
    /// in the same array already covers them.
    ///
    /// Returns indices rather than a filtered array so callers can both sum the
    /// survivors AND show the user what was left out — never removing a workout
    /// silently is a requirement, not a nicety.
    static func duplicateIndices(in workouts: [HKWorkout]) -> Set<Int> {
        Set(duplicateSources(in: workouts).keys)
    }

    /// Excluded index → the index of the workout that already covers it.
    ///
    /// The pairing is the whole point: "not counted" on its own is the app
    /// taking a walk away with no reason given. Naming the recording that
    /// covers it turns that into a statement the user can check against their
    /// own memory of the walk — and disagree with, if we got it wrong.
    /// - Parameter applyingOverrides: pass `false` to ask what the RULE thinks,
    ///   ignoring the user's decisions. The detail screen needs that to offer an
    ///   undo — once an override is in force the workout is no longer excluded,
    ///   so there'd otherwise be nothing left to explain what was undone.
    /// - Parameter skipping: indices already out of the total for a DIFFERENT
    ///   reason (an un-approved source). They take no part: a recording that
    ///   isn't counted must not be the "keeper" that knocks a counted one out,
    ///   or the walk leaves the total twice over and lands in it zero times.
    static func duplicateSources(
        in workouts: [HKWorkout], applyingOverrides: Bool = true,
        skipping: Set<Int> = []
    ) -> [Int: Int] {
        var excluded: [Int: Int] = [:]
        guard workouts.count > 1 else { return excluded }
        let restored = applyingOverrides ? WorkoutDedupOverrides.shared.countAnyway : []

        // Exact repeats first. Two entries with one UUID are one workout by
        // definition, whatever any distance rule says.
        var firstIndexByUUID: [String: Int] = [:]
        var candidates: [Candidate] = []
        for (index, workout) in workouts.enumerated() {
            guard !skipping.contains(index) else { continue }
            let uuid = workout.uuid.uuidString
            if let first = firstIndexByUUID[uuid] {
                excluded[index] = first
                continue
            }
            firstIndexByUUID[uuid] = index

            let duration = workout.duration
            guard duration > 0 else { continue }
            let bundle = workout.sourceRevision.source.bundleIdentifier
            candidates.append(
                Candidate(
                    index: index,
                    uuid: uuid,
                    bundleId: bundle,
                    start: workout.startDate,
                    end: workout.endDate,
                    duration: duration,
                    miles: workout.madDistanceMiles,
                    isFirstParty: isFirstParty(bundleId: bundle),
                    isTracked: TrackedWorkoutLedger.shared.isTracked(uuid)
                )
            )
        }

        // Preferred survivor sorts FIRST, so a later candidate is only ever
        // dropped in favour of a better one. A walk our own tracker measured
        // wins outright — the user watched that number being taken, and no
        // other app's copy of it may replace it in their own total. Then Mile A
        // Day's copy generally (it has the route); then the longer distance,
        // since a fragment can't be longer than the walk that contains it.
        let ranked = candidates.sorted {
            if $0.isTracked != $1.isTracked { return $0.isTracked }
            if $0.isFirstParty != $1.isFirstParty { return $0.isFirstParty }
            if $0.miles != $1.miles { return $0.miles > $1.miles }
            return $0.index < $1.index
        }

        for (position, candidate) in ranked.enumerated() {
            if excluded[candidate.index] != nil { continue }
            // Never drop a walk this app measured itself. Ranking first already
            // makes it the keeper in any pair; this is the belt to that braces,
            // so no future tiebreak can quietly make the tracked walk the loser.
            if candidate.isTracked { continue }
            // The user already looked at this one and said it was a separate
            // walk. That answer outranks the rule, permanently.
            if restored.contains(candidate.uuid) { continue }
            for keeper in ranked[..<position] {
                if excluded[keeper.index] != nil { continue }
                if isSameActivity(candidate, keeper) {
                    excluded[candidate.index] = keeper.index
                    break
                }
            }
        }
        return excluded
    }

    /// Two recordings of one real-world activity.
    ///
    /// Same-source pairs normally aren't matched: one app segmenting its own
    /// walk is that app's business. The exception is an exact copy (same end
    /// second, length and distance): Strava, Garmin Connect, Fitbit and Oura
    /// write one activity to Health more than once under fresh UUIDs. Mirrors
    /// `exactCopySql` in the backend.
    private static func isSameActivity(_ a: Candidate, _ b: Candidate) -> Bool {
        guard a.bundleId != b.bundleId else { return isExactCopy(a, b) }

        let overlap = min(a.end, b.end).timeIntervalSince(max(a.start, b.start))
        guard overlap >= minOverlapRatio * min(a.duration, b.duration) else {
            return false
        }

        // Either both apps recorded the whole activity, so the distances
        // agree...
        let budget = max(distanceFloor, distanceTolerance * max(a.miles, b.miles))
        if abs(a.miles - b.miles) <= budget { return true }

        // ...or `a` is a FRAGMENT of `b`: its window sits almost entirely inside
        // and it covers no more ground. An app that starts tracking partway
        // through writes a short workout inside the long one, and 0.36 vs 1.84
        // fails every distance test while being unmistakably the same walk.
        return overlap >= containmentRatio * a.duration && a.miles <= b.miles
    }

    private static func isExactCopy(_ a: Candidate, _ b: Candidate) -> Bool {
        abs(a.end.timeIntervalSince(b.end)) <= 1
            && abs(a.duration - b.duration) <= 1
            && abs(a.miles - b.miles) <= 0.005
    }

    /// Why a workout isn't in the total. Nil means it is.
    ///
    /// One enum rather than two booleans because the two reasons need different
    /// words on screen — "we already counted this walk" and "you haven't let
    /// this app add walks" are not the same message, and showing the wrong one
    /// makes the app look like it's inventing rules.
    enum ExclusionReason: Equatable {
        /// Another recording on the same day already covers it.
        case duplicate
        /// The user said not to count this exact workout.
        case userExcluded
        /// The user turned this source off.
        case sourceIgnored
        /// We have never asked whether this source may add to their miles.
        case sourcePending
    }

    /// Workouts kept out of the total because of their SOURCE, by index.
    /// Nothing to do with duplicates — this is only "has the user let this app
    /// add to their miles yet".
    static func consentExclusions(in workouts: [HKWorkout]) -> [Int: ExclusionReason] {
        var out: [Int: ExclusionReason] = [:]
        let prefs = WorkoutSourcePreferences.shared
        let overrides = WorkoutDedupOverrides.shared
        for (index, workout) in workouts.enumerated() {
            let id = workout.uuid.uuidString
            if overrides.isExcludedAnyway(id) {
                out[index] = .userExcluded
                continue
            }
            if overrides.isCountedAnyway(id) { continue }
            let bundleId = workout.sourceRevision.source.bundleIdentifier
            if isFirstParty(bundleId: bundleId) { continue }
            switch prefs.decision(for: bundleId) {
            case .counted: continue
            // An explicit "don't count this app" applies to everything it ever
            // wrote — that answer is the user's, and it outranks the line.
            case .ignored: out[index] = .sourceIgnored
            case nil:
                // Never asked. Only what arrived AFTER we started asking waits
                // on an answer; anything older was already in their total and
                // must not quietly leave it.
                if prefs.isBeforeGrandfatherLine(workout.startDate) { continue }
                out[index] = .sourcePending
            }
        }
        return out
    }

    /// Why each workout is or isn't counted, AND what covers the ones that
    /// aren't — resolved together, because the two answers have to agree. Read
    /// them separately and the label can name a "keeper" that is itself out of
    /// the total.
    static func breakdown(
        in workouts: [HKWorkout]
    ) -> (reasons: [Int: ExclusionReason], coveredBy: [Int: Int]) {
        var reasons = consentExclusions(in: workouts)
        // Duplicate detection runs over what's LEFT — the array minus the
        // consent exclusions, not the whole array. It used to be handed
        // everything, so an un-approved copy could still be chosen as the
        // keeper: the approved recording was marked `.duplicate` of it, the
        // un-approved one stayed `.sourcePending`, and the walk vanished from
        // the day entirely. That is a daily total going DOWN for no reason a
        // user could see.
        let coveredBy = duplicateSources(in: workouts, skipping: Set(reasons.keys))
        for (index, _) in coveredBy where reasons[index] == nil {
            reasons[index] = .duplicate
        }
        return (reasons, coveredBy)
    }

    /// Why each workout in the array is or isn't counted, by index.
    static func exclusions(in workouts: [HKWorkout]) -> [Int: ExclusionReason] {
        breakdown(in: workouts).reasons
    }

    /// Total miles for a set of workouts, counting each real activity once.
    ///
    /// THE function for "how far did they go". Every surface that shows a day's
    /// distance should call this rather than summing the array itself — that's
    /// what stops the dashboard, the Road view and Insights from disagreeing.
    static func totalMiles(_ workouts: [HKWorkout]) -> Double {
        let excluded = exclusions(in: workouts)
        var total = 0.0
        for (index, workout) in workouts.enumerated() where excluded[index] == nil {
            total += workout.madDistanceMiles
        }
        return total
    }

    /// The workouts that actually count, in their original order.
    static func counting(_ workouts: [HKWorkout]) -> [HKWorkout] {
        let excluded = exclusions(in: workouts)
        guard !excluded.isEmpty else { return workouts }
        return workouts.enumerated()
            .filter { excluded[$0.offset] == nil }
            .map(\.element)
    }
}

// MARK: - History window

// Lives here (not in PlusStore) because this file is in the Watch target too
// and every historical query in it reads the window. The Watch never records
// a floor, so it keeps full history (and its own 365-day read).

/// How far back this account reads Apple Health. A non-member imports one
/// year before the day they signed up (the server decides: `history_floor`
/// on `/plus/status`, FIXED at signup, never a rolling year); Founding
/// Runners and anyone who has ever had Plus get everything. EVERY historical
/// HealthKit read and upload goes through `clamp`, so the streak the phone
/// computes and the one the server stores are built from the same days (the
/// upload drops anything older, too).
///
/// Stored in UserDefaults (not on the MainActor store) so HealthKit callbacks
/// on any queue can read it. No floor recorded = full history: an existing
/// account is never capped by a status that simply hasn't loaded yet.
enum HistoryWindow {
    private static let key = "historyFloorV1"
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Start of the first day that counts, or nil for full history.
    static var floor: Date? {
        guard let raw = UserDefaults.standard.string(forKey: key),
              let day = formatter.date(from: raw) else { return nil }
        return Calendar.current.startOfDay(for: day)
    }

    /// True while this account imports only its past year.
    static var isCapped: Bool { floor != nil }

    /// `start` moved up to the floor (nil start = "all time" = the floor).
    static func clamp(_ start: Date?) -> Date? {
        guard let floor else { return start }
        guard let start else { return floor }
        return max(start, floor)
    }

    /// Records the server's answer. Returns true when the floor just LIFTED
    /// (capped before, full history now): the caller imports the rest.
    /// `floor` is the server's `history_floor` ("yyyy-MM-dd", nil = full).
    @discardableResult
    static func update(floor raw: String?, fullHistory: Bool?) -> Bool {
        let wasCapped = isCapped
        if let raw, !raw.isEmpty, fullHistory != true {
            UserDefaults.standard.set(raw, forKey: key)
            return false
        }
        UserDefaults.standard.removeObject(forKey: key)
        return wasCapped
    }

    static func reset() { UserDefaults.standard.removeObject(forKey: key) }

    /// A workout query's predicate, limited to the history window: `base`
    /// AND "starts on or after the floor". Unchanged with full history. Safe on
    /// any query (a recent-days one is already inside the window).
    static func limit(_ base: NSPredicate?) -> NSPredicate? {
        guard let floor else { return base }
        let window = HKQuery.predicateForSamples(withStart: floor, end: nil, options: .strictStartDate)
        guard let base else { return window }
        return NSCompoundPredicate(andPredicateWithSubpredicates: [base, window])
    }
}

extension Notification.Name {
    /// The history floor lifted (they joined Mile A Day+): import the rest.
    static let madHistoryFloorLifted = Notification.Name("madHistoryFloorLifted")
}


// MARK: - Run Plans v2: live plan run (iPhone + Watch)
//
// Run Plans (Mile A Day+): the server plans every session as a list of
// segments (warm up, reps, recoveries, cool down). Both the iPhone's
// `PlanRunCoachV2` and the Watch's `WatchWorkoutManager` walk those segments
// during a run and decide WHEN to say something, so the shapes, the walking
// and the cue timing live HERE: this file is compiled into both targets and
// the Watch target can't see new iPhone files. Same rule as `WorkoutDedup`:
// Foundation only, no SwiftUI, no app types. Nothing here invents a plan
// number — distances, durations, paces, speeds and HR bands all arrive from
// the server; this only measures the run against them. The WORDS are each
// platform's own (the phone speaks sentences, the Watch shows a few words).

/// One block of a planned session. Paces are seconds per MILE, HR in bpm.
/// `index` is the block's position in the server's `day.segments`, which is
/// what the grade upload names.
struct PlanRunSegment: Codable, Equatable {
    var index: Int
    /// warmup | steady | work | recover | cooldown | walk
    var kind: String
    var distanceMiles: Double?
    var durationSeconds: Double?
    var targetPace: Double?
    /// Fastest allowed.
    var paceLow: Double?
    /// Slowest allowed.
    var paceHigh: Double?
    /// The treadmill cue (`3600 / target`, 0.1 mph).
    var speedMph: Double?
    var hrLow: Double?
    var hrHigh: Double?
    var zone: Int?
    /// pace | hr | pace_and_hr | effort
    var scoreBy: String?
    /// How it should feel, for runners without heart rate.
    var feel: String?
    var rep: Int?
    var reps: Int?

    var isWork: Bool { kind == "work" }
    var isRecover: Bool { kind == "recover" }
    var isWarmup: Bool { kind == "warmup" }
    var isCooldown: Bool { kind == "cooldown" }
    var isWalk: Bool { kind == "walk" }

    /// Measured by distance (else by time, else open-ended).
    var isDistanceBased: Bool { (distanceMiles ?? 0) > 0 }
    var isDurationBased: Bool { !isDistanceBased && (durationSeconds ?? 0) > 0 }

    /// Paces that count as on target: the server's band when it sent one,
    /// else ±10 s/mi around the target. nil = no pace target (easy jog, walk).
    var paceBand: ClosedRange<Double>? {
        if let low = paceLow, let high = paceHigh, low > 0, high >= low { return low...high }
        guard let target = targetPace, target > 0 else { return nil }
        return (target - 10)...(target + 10)
    }

    /// The band to hold once the coach moved the target (`adjusted`, s/mi):
    /// the plan's band width, centred on the moved target. nil adjusted = the
    /// plan's band.
    func effectiveBand(adjusted: Double?) -> ClosedRange<Double>? {
        guard let adjusted, adjusted > 0 else { return paceBand }
        let half = paceBand.map { max(5, ($0.upperBound - $0.lowerBound) / 2) } ?? 10
        return (adjusted - half)...(adjusted + half)
    }

    /// The pace to quote: the target, else the band's middle.
    var quotedPace: Double? {
        if let targetPace, targetPace > 0 { return targetPace }
        guard let band = paceBand else { return nil }
        return (band.lowerBound + band.upperBound) / 2
    }

    /// Seconds this block should take (nil when it can't be known).
    var expectedSeconds: Double? {
        if isDurationBased { return durationSeconds }
        if isDistanceBased, let miles = distanceMiles, let pace = quotedPace { return miles * pace }
        return nil
    }

    /// Reps under 2 minutes are coached on pace only (research rule 16): HR
    /// can't catch up inside one.
    var isShortRep: Bool { isWork && (expectedSeconds ?? .infinity) < 120 }

    /// Scored on heart rate (when there is any).
    var scoresHeartRate: Bool { scoreBy == "hr" || scoreBy == "pace_and_hr" }

    /// A stride: a short timed pick-up (20–40 s). Scored on its own ±4%
    /// band, from when the runner (or the belt) reaches 95% of its speed.
    var isStride: Bool { isWork && isDurationBased && (durationSeconds ?? 0) <= 40 }
}

/// One planned day as the live coach (and the Watch) needs it. The iPhone's
/// app context carries the coming week's days as a JSON ARRAY under
/// `contextKey`; the Watch picks the one dated today.
struct PlanRunDay: Codable, Equatable {
    static let contextKey = "runPlanV2Days"

    /// The plan's local day, Gregorian `yyyy-MM-dd` (same as `RunPlanV2Date`).
    var date: String
    /// easy | long | tempo | intervals | race | calibration
    var kind: String
    var title: String
    var subtitle: String?
    var estDurationSeconds: Double?
    var shoeId: String?
    var shoeName: String?
    var segments: [PlanRunSegment]
    /// The server day's `version` this session was built from (the grade
    /// upload's `prescription_version`). Optional: older pushes have none.
    var version: Int? = nil
    /// What a mid-run change may do today (the server day's `limits`,
    /// contract §6). nil = an older server: no changes are offered.
    /// Optional and last, like `version`: older builds' JSON has none.
    var limits: PlanRunLimits? = nil
    /// The tempo block a "Fast finish" turns the end of a steady block into:
    /// the plan's own threshold pace, bands and HR (`PlanRunCoachV2.finishTemplate`).
    /// nil = no fast finish on offer. Its length and index are set when used.
    var finishBlock: PlanRunSegment? = nil

    var isForToday: Bool { date == Self.dayKey(for: Date()) }

    /// An easy or long run over 45 minutes: heart rate governs, the pace is
    /// allowed to slow (research rule 16).
    var holdsHeartRate: Bool {
        (kind == "easy" || kind == "long") && (estDurationSeconds ?? 0) > 45 * 60
    }

    var isEasyDay: Bool { kind == "easy" || kind == "long" }

    static func dayKey(for date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// nil for no days (so the key is omitted).
    static func json(_ days: [PlanRunDay]) -> String? {
        guard !days.isEmpty, let data = try? JSONEncoder().encode(days) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decodeDays(_ json: String?) -> [PlanRunDay] {
        guard let json, let data = json.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([PlanRunDay].self, from: data)) ?? []
    }
}

// MARK: Mid-run changes (flexible-plan contract §6)

/// The server's limits for a plan date (`ServedDay.limits`).
struct PlanRunLimits: Codable, Equatable {
    /// The date's spike limit: "Go longer" never takes the run past it.
    var maxMi: Double?
    /// Yesterday and tomorrow aren't hard: a fast finish is allowed.
    var hardFinishOk: Bool?
    /// Strides are allowed.
    var stridesOk: Bool?
}

/// One change the runner made mid-run, sent with the grade (`audibles`).
/// Snake-case keys: it IS the wire shape.
struct PlanRunAudible: Codable, Equatable {
    /// add_strides | fast_finish | go_longer | cut_short
    var kind: String
    /// The plan clock when it was made, seconds.
    var at_s: Int
    var detail: String?
}

/// A change the runner can make from the Details page.
enum PlanRunChange: Equatable {
    /// 4 × 20 s strides (60 s jog between) after the block in progress.
    case addStrides
    /// The last mile (or last third) of the current / last steady block at
    /// the plan's tempo pace.
    case fastFinish
    /// More miles on the current steady block or the cool-down.
    case goLonger(miles: Double)
    /// The plan ends after the block in progress.
    case cutShort

    var kind: String {
        switch self {
        case .addStrides: return "add_strides"
        case .fastFinish: return "fast_finish"
        case .goLonger: return "go_longer"
        case .cutShort: return "cut_short"
        }
    }
}

/// What can be changed right now, with the blocks each change would make
/// (for the confirm). Empty = nothing on offer.
struct PlanRunChangeOptions: Equatable {
    /// One of the strides "Add strides" adds; nil = not on offer.
    var stride: PlanRunSegment?
    /// The tempo block "Fast finish" makes; nil = not on offer.
    var fastFinish: PlanRunSegment?
    /// True when the fast finish is the end of the block in progress.
    var fastFinishInCurrent = false
    /// Miles "Go longer" can add (0.5, 1), and the block it lengthens.
    var longer: [Double] = []
    var longerBlock: PlanRunSegment?
    var longerInCurrent = false
    var cutShort = false

    var isEmpty: Bool { stride == nil && fastFinish == nil && longer.isEmpty && !cutShort }
}

/// Where the runner is in the plan, for one tick.
struct PlanRunStatus: Codable, Equatable {
    let index: Int
    let segment: PlanRunSegment
    let next: PlanRunSegment?
    /// Time left in a duration segment.
    let remainingSeconds: Double?
    /// Distance left in a distance segment.
    let remainingMiles: Double?
    /// 0...1 through this segment (0 for an open-ended one).
    let progress: Double
    /// Seconds into this segment.
    let segmentSeconds: Double
    /// 1-based number of the current work segment, or of the one just run
    /// during its recovery. nil before the first.
    let workNumber: Int?
    let workCount: Int
    /// Work segments finished.
    let workDone: Int
    let finished: Bool

    var isLastWork: Bool { segment.isWork && workNumber == workCount }
    /// The number the NEXT work segment carries ("Interval 4 in 1:12").
    var upcomingWorkNumber: Int { segment.isWork ? (workNumber ?? 0) + 1 : workDone + 1 }
    /// The next work segment is the last one.
    var nextIsLastWork: Bool { (next?.isWork ?? false) && upcomingWorkNumber == workCount }
}

/// Walks a plan's segments against the run's distance and clock. Value type,
/// no timers: callers feed it from the tick they already have. Codable so a
/// relaunched tracker can pick the plan up where it was.
///
/// `clock` must be WALL time minus manual pauses — never a moving clock that
/// freezes while the runner stands, or a timed recovery spent standing
/// would never end.
struct PlanRunTracker: Codable, Equatable {
    enum Change: Equatable {
        /// First sample: the plan starts here.
        case began
        /// Moved into the segment at this position.
        case advanced(Int)
        case finished
    }

    /// Changes only through `revise` (a mid-run change), and only from the
    /// block in progress on: what was run stays as it was.
    private(set) var segments: [PlanRunSegment]
    private(set) var index = 0
    private(set) var finished = false
    private var seeded = false
    private var startMiles: Double = 0
    private var startClock: Double = 0
    /// 1-based work ordinal per position (nil for non-work segments).
    private var workOrdinals: [Int?]
    private(set) var workCount: Int

    init(segments: [PlanRunSegment]) {
        self.segments = segments
        let counted = Self.ordinals(segments)
        workOrdinals = counted.ordinals
        workCount = counted.count
    }

    private static func ordinals(_ segments: [PlanRunSegment]) -> (ordinals: [Int?], count: Int) {
        var ordinals: [Int?] = []
        var count = 0
        for segment in segments {
            if segment.isWork {
                count += 1
                ordinals.append(count)
            } else {
                ordinals.append(nil)
            }
        }
        return (ordinals, count)
    }

    var isEmpty: Bool { segments.isEmpty }

    /// A mid-run change: the block in progress becomes `current` (nil = as it
    /// is; same index, so its start and stats carry on) and everything after
    /// it becomes `tail`. Blocks already run never change.
    mutating func revise(current: PlanRunSegment?, tail: [PlanRunSegment]) {
        guard !finished, segments.indices.contains(index) else { return }
        var fresh = Array(segments[0..<index])
        fresh.append(current ?? segments[index])
        fresh.append(contentsOf: tail)
        segments = fresh
        let counted = Self.ordinals(fresh)
        workOrdinals = counted.ordinals
        workCount = counted.count
    }

    /// Advance on a new sample. Returns what changed, if anything. A distance
    /// segment that overshoots hands the extra to the next one (GPS lands in
    /// steps).
    mutating func step(miles: Double, clock: Double) -> Change? {
        guard !segments.isEmpty, !finished else { return nil }
        guard seeded else {
            seeded = true
            startMiles = miles
            startClock = clock
            return .began
        }
        var moved = false
        while index < segments.count, isComplete(segments[index], miles: miles, clock: clock) {
            let segment = segments[index]
            if segment.isDistanceBased {
                startMiles += segment.distanceMiles ?? 0
                startClock = clock
            } else {
                startClock += segment.durationSeconds ?? 0
                startMiles = miles
            }
            if index == segments.count - 1 {
                finished = true
                return .finished
            }
            index += 1
            moved = true
        }
        return moved ? .advanced(index) : nil
    }

    private func isComplete(_ segment: PlanRunSegment, miles: Double, clock: Double) -> Bool {
        if segment.isDistanceBased {
            // ~5 m of slack so a rep never hangs one GPS step short.
            return miles - startMiles >= (segment.distanceMiles ?? 0) - 0.003
        }
        if segment.isDurationBased {
            return clock - startClock >= (segment.durationSeconds ?? 0) - 0.5
        }
        return false
    }

    /// 1-based work number at a position: the work itself, or the last one
    /// before it (a recovery belongs to the rep it follows).
    func workNumber(at i: Int) -> Int? {
        guard !workOrdinals.isEmpty else { return nil }
        var probe = min(i, workOrdinals.count - 1)
        while probe >= 0 {
            if let n = workOrdinals[probe] { return n }
            probe -= 1
        }
        return nil
    }

    func status(miles: Double, clock: Double) -> PlanRunStatus? {
        guard !segments.isEmpty else { return nil }
        let i = min(index, segments.count - 1)
        let segment = segments[i]
        let next: PlanRunSegment? = (!finished && i + 1 < segments.count) ? segments[i + 1] : nil
        let seconds = seeded ? max(0, clock - startClock) : 0
        let covered = seeded ? max(0, miles - startMiles) : 0

        var remainingSeconds: Double?
        var remainingMiles: Double?
        var progress: Double = 0
        if segment.isDistanceBased, let d = segment.distanceMiles {
            remainingMiles = finished ? 0 : max(0, d - covered)
            progress = finished ? 1 : min(1, covered / d)
        } else if segment.isDurationBased, let t = segment.durationSeconds {
            remainingSeconds = finished ? 0 : max(0, t - seconds)
            progress = finished ? 1 : min(1, seconds / t)
        }

        let current = workOrdinals[i]
        var done = 0
        if let n = workNumber(at: i) { done = (current != nil && !finished) ? n - 1 : n }

        return PlanRunStatus(
            index: i, segment: segment, next: next,
            remainingSeconds: remainingSeconds, remainingMiles: remainingMiles,
            progress: progress, segmentSeconds: seconds,
            workNumber: workNumber(at: i), workCount: workCount, workDone: done,
            finished: finished)
    }
}

/// Pace vs the segment's band, with a 2 s/mi dead band past its edges so a
/// stride's drift is silence. Drift is quoted against the target.
enum PlanRunPaceCall: Codable, Equatable {
    case onTarget
    /// Seconds per mile faster than target.
    case fast(Double)
    /// Seconds per mile slower than target.
    case slow(Double)

    static let deadBand: Double = 2

    /// `adjusted`: the coach's moved target (`PlanRunCoachEngine.adjustedPace`),
    /// so a runner who eased off when told to is never called slow for it.
    static func judge(pace: Double?, segment: PlanRunSegment, adjusted: Double? = nil) -> PlanRunPaceCall? {
        guard let pace, pace > 0, let band = segment.effectiveBand(adjusted: adjusted),
              let target = adjusted ?? segment.quotedPace else { return nil }
        if pace < band.lowerBound - deadBand { return .fast(max(1, target - pace)) }
        if pace > band.upperBound + deadBand { return .slow(max(1, pace - target)) }
        return .onTarget
    }
}

enum PlanRunHRCall: Codable, Equatable {
    /// Over the segment's ceiling.
    case high(bpm: Int, ceiling: Int)
    /// Climbing toward the ceiling, not over it yet: ease off now so it
    /// never crosses (an easy run's zone 2 becoming zone 3).
    case rising(bpm: Int, ceiling: Int)
    /// Under the floor: an HR-scored rep's, or zone 2's on an easy block
    /// (walking isn't zone 2).
    case low(bpm: Int, floor: Int)
    /// Easing off can't hold the zone any more (the target would drop below
    /// a jog): walk a minute, run again once it's under `resumeUnder`.
    case walk(bpm: Int, resumeUnder: Int)
    /// After a walk break: heart rate is back down, run again.
    case runAgain(bpm: Int)
    /// Heart rate has settled low in the zone for 2 minutes: the eased
    /// target steps back toward the plan.
    case unwind(bpm: Int)
    /// The run's first block starts at the runner's own early zone-2 speed,
    /// quicker than the block's (`PlanRunClimb`).
    case climbStart(floor: Int)
    /// Heart rate in the middle of the zone: one 0.1 mph step down toward the
    /// block's own speed (`first` = the first step, `last` = at it now).
    case climbStep(bpm: Int, first: Bool, last: Bool)
}

/// The start of a run's first easy block, recovery block or warm-up (Dec 3,
/// reworked Dec 4 2026). Heart rate lags effort by minutes and drifts up over
/// a run, so the speed that holds zone 2 in minute 40 is well under the one
/// that holds it in mile 1. The block starts at the runner's OWN early
/// zone-2 speed (the profile's `zone2_start_speed_mps` over
/// `zone2_speed_mps`, as `ratio`, plus a learned `deltaMph`), holds it until
/// the heart rate reaches the middle of the zone, then comes down 0.1 mph a
/// minute (every 30 s near the top) while it stays at or over the middle,
/// holding while it's under, until it's at the block's own speed.
struct PlanRunClimb: Codable, Equatable {
    /// The start target and the block's own, s/mi.
    var boosted: Double
    var plan: Double
    var floor: Double
    var middle: Double
    var ceiling: Double?
    var startedAt: Double
    /// When the heart rate first reached the middle (the steps begin).
    var reachedAt: Double?
    var steps = 0
    var lastStepClock = 0.0
    var lastHRClock = 0.0
    var overshot = false
    /// Running sum of (actual − target) mph × seconds, for the learning.
    var diffMphSeconds = 0.0
    var diffSeconds = 0.0

    /// Mph rounded to the belt's 0.1, as a pace.
    static func pace(mph: Double) -> Double { 3600 / max(1, (mph * 10).rounded() / 10) }

    /// One 0.1 mph (`by` mph) step slower than `current`, never past the plan.
    func stepped(from current: Double, by mph: Double) -> Double {
        let next = (3600 / current) - mph
        return next <= 3600 / plan + 0.05 ? plan : Self.pace(mph: next)
    }
}

/// How a climb went, for the platform to tune the next start (mph).
struct PlanRunClimbOutcome: Codable, Equatable {
    /// Seconds from the start to the middle of the zone; nil = never.
    var reachSeconds: Double?
    /// Seconds the climb ran.
    var seconds: Double
    /// Heart rate went over the ceiling while climbing.
    var overshot: Bool
    /// How much faster (mph, + = faster) the runner actually ran than the
    /// climb's targets, on average; nil = no speed to judge.
    var ranFasterMph: Double?

    /// The change to the learned start (mph). A runner who sets the belt
    /// themselves is the strongest evidence: most of that gap is adopted.
    /// Else quicker when the middle of the zone took over 9 minutes (or never
    /// came), gentler when it came in under 3 or overshot.
    var deltaChange: Double {
        if overshot { return -0.2 }
        if let fast = ranFasterMph, abs(fast) >= 0.15 { return min(max(fast * 0.7, -0.5), 0.5) }
        if let reach = reachSeconds {
            if reach > 540 { return 0.1 }
            if reach < 180 { return -0.1 }
            return 0
        }
        return seconds >= 540 ? 0.1 : 0
    }
}

/// What the coach wants said on this tick. The text is each platform's.
enum PlanRunEvent: Codable, Equatable {
    /// First tick: the plan starts with `status.segment`.
    case began
    /// 10 seconds before the next segment.
    case lead(PlanRunSegment)
    /// "3, 2, 1, go" into the next segment.
    case go(PlanRunSegment)
    /// Into a new segment; `countedDown` = the lead and go were already said.
    case advanced(countedDown: Bool)
    case finished
    case pace(PlanRunPaceCall)
    case heartRate(PlanRunHRCall)
    /// No heart rate: a reminder of how it should feel (the segment's own
    /// words, or "" for the platform's default).
    case feel(String)
}

/// Pace over the last `span` seconds from (clock, miles) samples: the coach's
/// 15–20 s smoothing, so a correction answers what you're doing now without
/// chasing a single GPS step.
struct PlanRunPaceWindow {
    private struct Point {
        let clock: Double
        let miles: Double
    }

    let span: Double
    private var points: [Point] = []

    init(span: Double = 20) { self.span = span }

    mutating func reset() { points = [] }

    mutating func add(clock: Double, miles: Double) {
        if let last = points.last, last.clock >= clock { return }
        points.append(Point(clock: clock, miles: miles))
        while let first = points.first, clock - first.clock > span + 5 { points.removeFirst() }
    }

    /// Seconds per mile, nil while there's too little to say.
    var pace: Double? {
        guard let newest = points.last,
              let anchor = points.first(where: { newest.clock - $0.clock <= span }) else { return nil }
        let seconds = newest.clock - anchor.clock
        let miles = newest.miles - anchor.miles
        guard seconds >= 12, miles > 0.004 else { return nil }
        let value = seconds / miles
        guard value > 180, value < 3600 else { return nil }
        return value
    }
}

/// Heart rate averaged over the last 15 s of ticks.
struct PlanRunHRWindow {
    private struct Point {
        let clock: Double
        let bpm: Double
    }

    private var points: [Point] = []

    mutating func reset() { points = [] }

    mutating func add(clock: Double, bpm: Double?) {
        if let last = points.last, last.clock >= clock { return }
        while let first = points.first, clock - first.clock > 15 { points.removeFirst() }
        guard let bpm, bpm > 30, bpm < 240 else { return }
        points.append(Point(clock: clock, bpm: bpm))
    }

    var average: Double? {
        guard points.count >= 3 else { return nil }
        return points.map(\.bpm).reduce(0, +) / Double(points.count)
    }
}

/// The 15 s heart-rate average over the last 90 s, to tell a heart rate
/// that is still climbing from one that has levelled off.
struct PlanRunHRTrend {
    private struct Point {
        let clock: Double
        let bpm: Double
    }

    private var points: [Point] = []

    mutating func reset() { points = [] }

    mutating func add(clock: Double, average: Double?) {
        if let last = points.last, last.clock >= clock { return }
        while let first = points.first, clock - first.clock > 90 { points.removeFirst() }
        guard let average else { return }
        points.append(Point(clock: clock, bpm: average))
    }

    /// Beats per minute gained over the last minute, nil with under 45 s of data.
    var risePerMinute: Double? {
        guard let newest = points.last,
              let old = points.first(where: { newest.clock - $0.clock <= 60 }),
              newest.clock - old.clock >= 45 else { return nil }
        return (newest.bpm - old.bpm) / (newest.clock - old.clock) * 60
    }
}

/// How one segment went, for the grade upload (`POST /run-plans/grades`).
struct PlanRunSegmentStats: Codable, Equatable {
    var index: Int
    /// Seconds judged: on heart rate when the segment is scored on it and
    /// there is a heart rate (`PlanRunCoachEngine.score`), else on pace. The
    /// first 15 s of a segment (the pace window catching up) and the heart
    /// rate's lag (`hrGrace`) don't count. `fastSeconds` on heart rate =
    /// over the ceiling (working too hard), `slowSeconds` = under the floor.
    var scoredSeconds: Double = 0
    var inBandSeconds: Double = 0
    var fastSeconds: Double = 0
    var slowSeconds: Double = 0
    var hrSum: Double = 0
    var hrSeconds: Double = 0
    var actualSeconds: Double?
    var actualMiles: Double?
    /// Heart rate after the grace period only (`hrGrace`): the block's
    /// settled average, without the climb at its start. Optional: stats
    /// persisted by older builds have none.
    var settledHrSum: Double?
    var settledHrSeconds: Double?
    /// Strides: pace × seconds while scored, for the stride's own pace.
    var stridePaceSum: Double?
    /// Strides: the runner reached 95% of the stride's speed.
    var strideReached: Bool?

    var avgPace: Double? {
        guard let s = actualSeconds, let m = actualMiles, m > 0.01 else { return nil }
        let pace = s / m
        return pace > 180 && pace < 3600 ? pace : nil
    }

    var avgHR: Double? { hrSeconds > 0 ? hrSum / hrSeconds : nil }

    var avgHRSettled: Double? {
        guard let s = settledHrSeconds, s > 0, let sum = settledHrSum else { return nil }
        return sum / s
    }

    /// A stride's pace over the part that counted (from 95% of its speed).
    var stridePace: Double? {
        guard let sum = stridePaceSum, scoredSeconds > 0 else { return nil }
        return sum / scoredSeconds
    }
}

/// Everything a relaunched tracker needs to pick the plan back up.
struct PlanRunSnapshot: Codable, Equatable {
    var day: PlanRunDay
    var tracker: PlanRunTracker
    var stats: [PlanRunSegmentStats]
    var segmentStartClock: Double
    var segmentStartMiles: Double
    // Optional, so a snapshot from an older build still decodes.
    var adjustedPace: Double? = nil
    var hrCuesThisSegment: Int? = nil
    var risingCuesThisSegment: Int? = nil
    var lastMoveClock: Double? = nil
    var walkResumeUnder: Int? = nil
    var recorder: PlanRunSeriesRecorder? = nil
    var cueLog: [PlanRunCueLog]? = nil
    /// Mid-run changes so far (the tracker carries the revised segments).
    var audibles: [PlanRunAudible]? = nil
    /// The index the next added block gets.
    var nextIndex: Int? = nil
    var climb: PlanRunClimb? = nil
    var climbOutcome: PlanRunClimbOutcome? = nil
}

/// What else the platform knows on a tick, for the run's series
/// (`PlanRunSeriesRecorder`). All optional: the Watch passes none.
struct PlanRunTickExtras {
    /// Seconds since the heart rate was measured.
    var hrAgeSeconds: Double? = nil
    /// ftms | watch | gps | pedometer
    var speedSource: String? = nil
    var inclinePct: Double? = nil
    var cadenceSpm: Double? = nil
}

/// One coach cue, for the series' `derived.cues` (did the runner follow it?).
struct PlanRunCueLog: Codable, Equatable {
    var t_s: Double
    var kind: String
    var target_before: Double?
    var target_after: Double?
}

/// One 15-second row of the run (contract §2 `series.rows`), encoded as a
/// positional array in `PlanRunSeries.cols` order.
struct PlanRunSeriesRow: Codable, Equatable {
    var t: Double
    var hr: Double?
    var hrAge: Double?
    var speed: Double?
    var src: String?
    var incline: Double?
    var cadence: Double?
    var seg: Int
    var target: Double?
    var adjusted: Double?
    var cue: String?

    init(t: Double, hr: Double?, hrAge: Double?, speed: Double?, src: String?, incline: Double?,
         cadence: Double?, seg: Int, target: Double?, adjusted: Double?, cue: String?) {
        self.t = t; self.hr = hr; self.hrAge = hrAge; self.speed = speed; self.src = src
        self.incline = incline; self.cadence = cadence; self.seg = seg; self.target = target
        self.adjusted = adjusted; self.cue = cue
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode((t).rounded())
        func num(_ v: Double?, _ places: Double) throws {
            if let v, v.isFinite { try c.encode((v * places).rounded() / places) } else { try c.encodeNil() }
        }
        try num(hr, 1)
        try num(hrAge, 1)
        try num(speed, 100)
        if let src { try c.encode(src) } else { try c.encodeNil() }
        try num(incline, 10)
        try num(cadence, 1)
        try c.encode(seg)
        try num(target, 1)
        try num(adjusted, 1)
        if let cue { try c.encode(cue) } else { try c.encodeNil() }
    }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        func d() throws -> Double? { try c.decodeNil() ? nil : c.decode(Double.self) }
        func str() throws -> String? { try c.decodeNil() ? nil : c.decode(String.self) }
        t = try c.decode(Double.self)
        hr = try d(); hrAge = try d(); speed = try d(); src = try str()
        incline = try d(); cadence = try d()
        seg = try c.decode(Int.self)
        target = try d(); adjusted = try d(); cue = try str()
    }
}

/// The run's 15-second series (contract §2).
struct PlanRunSeries: Codable, Equatable {
    var v = 1
    var step_s = 15
    var cols = ["t_s", "hr", "hr_age_s", "speed_mps", "speed_src", "incline_pct", "cadence_spm",
                "seg", "target_pace_s", "adjusted_pace_s", "cue"]
    var rows: [PlanRunSeriesRow]
}

/// Folds the 1 Hz ticks into 15-second rows: mean heart rate, speed from the
/// distance covered (or the belt's mean speed), the latest incline/cadence,
/// the block (server index), the plan's and the coach's target, and the
/// first cue said in the window. At most 960 rows (4 hours).
struct PlanRunSeriesRecorder: Codable, Equatable {
    static let step: Double = 15
    static let maxRows = 960

    private(set) var rows: [PlanRunSeriesRow] = []
    private var bucketStart: Double?
    private var bucketMiles: Double = 0
    private var hrSum: Double = 0
    private var hrCount: Double = 0
    private var hrAge: Double?
    private var beltSum: Double = 0
    private var beltCount: Double = 0
    private var src: String?
    private var incline: Double?
    private var cadence: Double?
    private var seg = 0
    private var target: Double?
    private var adjusted: Double?
    private var cue: String?

    mutating func add(clock: Double, miles: Double, bpm: Double?, beltMps: Double?, extras: PlanRunTickExtras,
                      seg: Int, target: Double?, adjusted: Double?) {
        if bucketStart == nil { bucketStart = clock; bucketMiles = miles }
        if let bpm { hrSum += bpm; hrCount += 1 }
        if let age = extras.hrAgeSeconds { hrAge = age }
        if let beltMps { beltSum += beltMps; beltCount += 1 }
        if let s = extras.speedSource { src = s }
        if let i = extras.inclinePct { incline = i }
        if let c = extras.cadenceSpm { cadence = c }
        self.seg = seg
        self.target = target
        self.adjusted = adjusted
        if let start = bucketStart, clock - start >= Self.step { flush(clock: clock, miles: miles) }
    }

    mutating func noteCue(_ kind: String) {
        if cue == nil { cue = kind }
    }

    /// Closes the open window (the run ended).
    mutating func finish(clock: Double, miles: Double) {
        guard let start = bucketStart, clock - start >= 5 else { return }
        flush(clock: clock, miles: miles)
    }

    private mutating func flush(clock: Double, miles: Double) {
        guard let start = bucketStart else { return }
        let seconds = max(1, clock - start)
        let speed: Double? = beltCount > 0
            ? beltSum / beltCount
            : (miles >= bucketMiles ? (miles - bucketMiles) * 1609.344 / seconds : nil)
        if rows.count < Self.maxRows {
            rows.append(PlanRunSeriesRow(
                t: start, hr: hrCount > 0 ? hrSum / hrCount : nil, hrAge: hrAge,
                speed: speed.flatMap { $0 >= 0 && $0 < 12 ? $0 : nil }, src: src, incline: incline,
                cadence: cadence, seg: seg, target: target, adjusted: adjusted, cue: cue))
        }
        bucketStart = clock
        bucketMiles = miles
        hrSum = 0; hrCount = 0; hrAge = nil; beltSum = 0; beltCount = 0; cue = nil
    }
}

/// One rep of a work block, for `derived.reps`.
struct PlanRunRepSummary: Codable, Equatable {
    var seg: Int
    var target_pace_s: Double?
    var pace_s: Double?
    var peak_speed_mps: Double?
    var hr_peak: Double?
    var hr_end: Double?
    var hrr60: Double?
    var cadence: Double?
    var s_at_or_above_z5_low: Double?
}

/// How the runner answered a cue (contract §2 `derived.cues`).
struct PlanRunCueSummary: Codable, Equatable {
    var t_s: Double
    var kind: String
    var target_before: Double?
    var target_after: Double?
    /// Seconds until the speed moved 3%+ the way the cue asked; nil if it
    /// never did (or the cue asked for no speed change).
    var obeyed_after_s: Double?
}

/// What the plan learns from the run's series (contract §2 `derived`).
/// Speeds in m/s, paces in s/mi, heart rate in bpm. Every field optional:
/// a run without heart rate (no Watch) still sends what it has.
struct PlanRunDerived: Codable, Equatable {
    var hr_coverage_pct: Double?
    var speed_coverage_pct: Double?
    var source: String?
    var indoor: Bool?
    var warmup_end_s: Double?
    var z2_speed_settled_mps: Double?
    var z2_speed_end_mps: Double?
    var speed_fade_pct_at_z2: Double?
    var speed_at_ref_hr_mps: Double?
    var ref_hr: Double?
    var hr_per_mps: Double?
    var decoupling_pct: Double?
    var hr_slope_bpm_per_10min: Double?
    var efficiency_factor: Double?
    var avg_hr_settled: Double?
    var time_in_zone_s: [Double]?
    var above_ceiling_s: Double?
    var walk_s: Double?
    var reps: [PlanRunRepSummary]?
    var stride_delta: Double?
    var stride_reps_done: Int?
    var cues: [PlanRunCueSummary]?
}

/// Builds `PlanRunDerived` from the series. Pure: shared by the phone and
/// the Watch (a Watch-only plan run computes its own).
///
/// Science behind each number: decoupling = Friel's Pa:HR (speed per beat,
/// first vs second half of the steady running; > 5% = aerobic durability
/// still building, Maunder 2021); zone-2 speed = the speed held with HR in
/// zone 2 once settled (minutes 10–20) vs the last 10 minutes; the HR-speed
/// regression gives the speed at a reference HR (Buchheit 2014: submaximal
/// HR at a fixed speed tracks fitness) and the runner's own bpm per m/s,
/// which sizes the live coach's moves; HRR60 = HR drop in the minute after
/// a rep (Daanen 2012). Walking = moving under 1.6 m/s (≈ 3.6 mph) on a run
/// block, or a walk break the coach called.
enum PlanRunDerivedBuilder {
    static func compute(series rows: [PlanRunSeriesRow], segments: [PlanRunSegment], stats: [PlanRunSegmentStats],
                        zones: [ClosedRange<Double>]?, cues: [PlanRunCueLog],
                        source: String?, indoor: Bool?, avgHRSettled: Double?) -> PlanRunDerived {
        var d = PlanRunDerived()
        let step = PlanRunSeriesRecorder.step
        d.source = source
        d.indoor = indoor
        d.avg_hr_settled = avgHRSettled.map { ($0 * 10).rounded() / 10 }
        guard !rows.isEmpty else { return d }
        let n = Double(rows.count)
        d.hr_coverage_pct = round1(Double(rows.filter { $0.hr != nil }.count) / n * 100)
        d.speed_coverage_pct = round1(Double(rows.filter { $0.speed != nil }.count) / n * 100)

        var bySeg: [Int: PlanRunSegment] = [:]
        for s in segments { bySeg[s.index] = s }
        // The easy (zone-2) running: steady HR-scored blocks.
        let z2Seg = segments.first { $0.kind == "steady" && ($0.scoreBy == "hr" || $0.zone == 2) && $0.hrHigh != nil }
        let z2Band: ClosedRange<Double>? = {
            if let z = zones, z.count >= 2 { return z[1] }
            guard let hi = z2Seg?.hrHigh else { return nil }
            return (z2Seg?.hrLow ?? (hi - 12))...hi
        }()
        func isSteady(_ r: PlanRunSeriesRow) -> Bool {
            guard let seg = bySeg[r.seg] else { return false }
            return seg.kind == "steady"
        }
        func walking(_ r: PlanRunSeriesRow) -> Bool {
            guard let v = r.speed else { return false }
            return v > 0.3 && v < 1.6
        }

        // Warm-up end: first window after 5:00 with HR inside zone 2.
        if let band = z2Band {
            d.warmup_end_s = rows.first { $0.t >= 300 && ($0.hr.map { band.contains($0) } ?? false) }?.t
        }
        let warm = d.warmup_end_s ?? 300
        let running = rows.filter { isSteady($0) && $0.t >= warm && $0.hr != nil && ($0.speed ?? 0) >= 1.6 }

        // Zone-2 speed, settled (minutes 10–20) and at the end (last 10).
        if let band = z2Band {
            // Recovery blocks (zone 1) are run under zone 2 on purpose: a
            // speed from one is no zone-2 speed (it dragged the plan's easy
            // pace down, Dec 3 2026).
            let inZ = running.filter { band.contains($0.hr!) && bySeg[$0.seg]?.zone != 1 }
            let settled = inZ.filter { $0.t >= 600 && $0.t < 1200 }.compactMap(\.speed)
            let endT = (running.last?.t ?? 0) - 600
            let ending = inZ.filter { $0.t >= max(endT, 1200) }.compactMap(\.speed)
            d.z2_speed_settled_mps = median(settled).map(round2)
            d.z2_speed_end_mps = median(ending).map(round2)
            if let a = d.z2_speed_settled_mps, let b = d.z2_speed_end_mps, a > 0 {
                d.speed_fade_pct_at_z2 = round1((a - b) / a * 100)
            }
        }

        // HR = a + b·speed after warm-up, skipping 90 s after a 5%+ speed change.
        var fit: [(Double, Double)] = []
        var lastChange = -Double.infinity
        var prevSpeed: Double?
        for r in running {
            guard let v = r.speed, let hr = r.hr else { continue }
            if let p = prevSpeed, p > 0, abs(v - p) / p >= 0.05 { lastChange = r.t }
            prevSpeed = v
            if r.t - lastChange >= 90 { fit.append((v, hr)) }
        }
        if fit.count >= 8 {
            let mx = fit.map(\.0).reduce(0, +) / Double(fit.count)
            let my = fit.map(\.1).reduce(0, +) / Double(fit.count)
            let sxx = fit.map { ($0.0 - mx) * ($0.0 - mx) }.reduce(0, +)
            let sxy = fit.map { ($0.0 - mx) * ($0.1 - my) }.reduce(0, +)
            if sxx > 0.01 {
                let b = sxy / sxx
                let a = my - b * mx
                if b > 5, b < 120 {
                    d.hr_per_mps = round1(b)
                    let ref = z2Band.map { ($0.lowerBound + $0.upperBound) / 2 } ?? 147
                    d.ref_hr = ref
                    let v = (ref - a) / b
                    if v > 0.5, v < 8 { d.speed_at_ref_hr_mps = round2(v) }
                }
            }
        }

        // Decoupling: speed per beat, first half vs second half (≥ 10 min).
        let steadyRun = running.filter { !walking($0) }
        if let first = steadyRun.first?.t, let last = steadyRun.last?.t, last - first >= 600 {
            let mid = (first + last) / 2
            func ef(_ rs: [PlanRunSeriesRow]) -> Double? {
                let hr = rs.compactMap(\.hr).reduce(0, +), v = rs.compactMap(\.speed).reduce(0, +)
                return hr > 0 ? v / hr : nil
            }
            if let a = ef(steadyRun.filter { $0.t < mid }), let b = ef(steadyRun.filter { $0.t >= mid }), a > 0 {
                d.decoupling_pct = round1((a - b) / a * 100)
            }
            let hrMean = steadyRun.compactMap(\.hr).reduce(0, +) / Double(steadyRun.count)
            let vMean = steadyRun.compactMap(\.speed).reduce(0, +) / Double(steadyRun.count)
            if hrMean > 0 { d.efficiency_factor = round2(vMean * 60 / hrMean) }
        }

        // HR slope on constant-speed stretches (±2%, ≥ 5 min): drift at a
        // fixed belt speed (Coyle & González-Alonso 2001).
        var slopes: [(slope: Double, weight: Double)] = []
        var stretch: [PlanRunSeriesRow] = []
        func closeStretch() {
            guard let a = stretch.first, let b = stretch.last, b.t - a.t >= 300 else { stretch = []; return }
            let pts = stretch.compactMap { r in r.hr.map { (r.t, $0) } }
            guard pts.count >= 6 else { stretch = []; return }
            let mt = pts.map(\.0).reduce(0, +) / Double(pts.count)
            let mh = pts.map(\.1).reduce(0, +) / Double(pts.count)
            let stt = pts.map { ($0.0 - mt) * ($0.0 - mt) }.reduce(0, +)
            let sth = pts.map { ($0.0 - mt) * ($0.1 - mh) }.reduce(0, +)
            if stt > 0 { slopes.append((sth / stt * 600, b.t - a.t)) }
            stretch = []
        }
        for r in running {
            if let v = r.speed, let ref = stretch.first?.speed, ref > 0, abs(v - ref) / ref <= 0.02 {
                stretch.append(r)
            } else {
                closeStretch()
                stretch = [r]
            }
        }
        closeStretch()
        if !slopes.isEmpty {
            let w = slopes.map(\.weight).reduce(0, +)
            d.hr_slope_bpm_per_10min = round1(slopes.map { $0.slope * $0.weight }.reduce(0, +) / w)
        }

        // Time in zone (profile zones), above the block's ceiling, walking.
        if let z = zones, z.count == 5 {
            var t = [Double](repeating: 0, count: 5)
            for r in rows { if let hr = r.hr, let i = z.firstIndex(where: { $0.contains(hr.rounded()) }) { t[i] += step } }
            d.time_in_zone_s = t
        }
        d.above_ceiling_s = rows.filter { r in
            guard let hr = r.hr, let hi = bySeg[r.seg]?.hrHigh else { return false }
            return hr > hi + 2
        }.count.toSeconds(step)
        d.walk_s = rows.filter { r in
            guard let seg = bySeg[r.seg], seg.kind == "steady" || seg.kind == "recover" else { return false }
            return walking(r) || r.cue == "walk"
        }.count.toSeconds(step)

        // Reps (work blocks that aren't strides).
        var reps: [PlanRunRepSummary] = []
        let z5Low = zones.flatMap { $0.count == 5 ? $0[4].lowerBound : nil }
        for (i, seg) in segments.enumerated() where seg.isWork && !seg.isStride {
            let rs = rows.filter { $0.seg == seg.index }
            guard !rs.isEmpty else { continue }
            var rep = PlanRunRepSummary(seg: seg.index)
            rep.target_pace_s = seg.quotedPace
            rep.pace_s = stats.indices.contains(i) ? stats[i].avgPace.map { $0.rounded() } : nil
            rep.peak_speed_mps = rs.compactMap(\.speed).max().map(round2)
            rep.hr_peak = rs.compactMap(\.hr).max()
            rep.hr_end = rs.last?.hr
            if let endT = rs.last?.t, let end = rep.hr_end,
               let after = rows.first(where: { $0.t >= endT + 60 && $0.t < endT + 90 })?.hr {
                rep.hrr60 = (end - after).rounded()
            }
            let cad = rs.compactMap(\.cadence)
            if !cad.isEmpty { rep.cadence = (cad.reduce(0, +) / Double(cad.count)).rounded() }
            if let z5 = z5Low { rep.s_at_or_above_z5_low = rs.filter { ($0.hr ?? 0) >= z5 }.count.toSeconds(step) }
            reps.append(rep)
        }
        if !reps.isEmpty { d.reps = reps }

        // Strides: their pace (from 95% of the speed on) vs target.
        var deltas: [Double] = []
        var done = 0
        for (i, seg) in segments.enumerated() where seg.isStride {
            guard stats.indices.contains(i), let target = seg.quotedPace, target > 0 else { continue }
            if stats[i].scoredSeconds >= 10 { done += 1 }
            if let p = stats[i].stridePace { deltas.append(p / target - 1) }
        }
        if !deltas.isEmpty {
            d.stride_delta = round3(deltas.reduce(0, +) / Double(deltas.count))
            d.stride_reps_done = done
        }

        // Did the runner follow each cue (a 3%+ speed move the right way)?
        var cueRows: [PlanRunCueSummary] = []
        for c in cues {
            var sum = PlanRunCueSummary(t_s: c.t_s, kind: c.kind, target_before: c.target_before, target_after: c.target_after)
            let wantSlower: Bool?
            switch c.kind {
            case "high", "rising", "walk", "pace_fast": wantSlower = true
            case "low", "unwind", "run_again", "pace_slow": wantSlower = false
            default: wantSlower = nil
            }
            if let wantSlower, let at = rows.last(where: { $0.t <= c.t_s })?.speed, at > 0 {
                let later = rows.first { r in
                    guard r.t > c.t_s, r.t <= c.t_s + 300, let v = r.speed else { return false }
                    return wantSlower ? v <= at * 0.97 : v >= at * 1.03
                }
                sum.obeyed_after_s = later.map { max(0, $0.t - c.t_s) }
            }
            cueRows.append(sum)
        }
        if !cueRows.isEmpty { d.cues = cueRows }
        return d
    }

    private static func median(_ xs: [Double]) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        let m = s.count / 2
        return s.count % 2 == 0 ? (s[m - 1] + s[m]) / 2 : s[m]
    }
    private static func round1(_ x: Double) -> Double { (x * 10).rounded() / 10 }
    private static func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }
    private static func round3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
}

private extension Int {
    func toSeconds(_ step: Double) -> Double { Double(self) * step }
}

extension Notification.Name {
    /// The Watch sent a Watch-only plan run's grade (`PlanRunWatchGrade`
    /// JSON as the object); `PlanRunCoachV2` queues it for upload.
    static let madWatchPlanRunGrade = Notification.Name("madWatchPlanRunGrade")
}

/// A Watch-only plan run's grade, sent to the iPhone (`transferUserInfo`,
/// key `planRunGrade`) to upload once that workout syncs.
struct PlanRunWatchGrade: Codable, Equatable {
    static let userInfoKey = "planRunGrade"
    var date: String
    var workoutUUID: String
    var actualMiles: Double
    var segments: [PlanRunSegmentStats]
    var repPaces: [Double]
    var avgHR: Double?
    var series: PlanRunSeries?
    var derived: PlanRunDerived?
    var prescriptionVersion: Int?
    var endedAt: Date
}

/// A run-plan clock that counts at exactly a second a second (Dec 4 2026):
/// every timer on the plan screens (the block's time left, time left at
/// your pace, a block's time so far, the run's clock) is drawn from a WALL
/// CLOCK date this publishes, redrawn several times a second, never from the
/// 1 Hz tick or a recomputed estimate. An exact source (a timed block, the
/// run's clock) re-anchors whenever it's half a second off. An estimate (a
/// distance block's time at your pace, which moves with every distance
/// update) jumps only when it's 20+ s off (a real change of speed); off by
/// 2–20 s it is eased back toward the estimate by up to 0.15 s per second
/// (a second lasts 0.85–1.15 s, never skipped or held), so it never drifts
/// away from the estimate and never jumps for distance noise.
struct PlanRunSteadyClock: Equatable {
    private(set) var date: Date?
    private var key: Int?
    private var lastUpdate: Date?

    mutating func update(key: Int, to estimate: Date?, exact: Bool, now: Date = Date()) {
        guard let estimate else { self = PlanRunSteadyClock(); return }
        let elapsed = lastUpdate.map { min(max(now.timeIntervalSince($0), 0), 3) } ?? 1
        lastUpdate = now
        guard let current = date, self.key == key else {
            date = estimate
            self.key = key
            return
        }
        let gap = estimate.timeIntervalSince(current)
        if exact {
            if abs(gap) > 0.5 { date = estimate }
            return
        }
        if abs(gap) >= 20 {
            date = estimate
        } else if abs(gap) >= 2 {
            let step = min(abs(gap), 0.15 * elapsed)
            date = current.addingTimeInterval(gap > 0 ? step : -step)
        }
    }

    /// Whole seconds between now and `date` (left, or so far), never negative.
    static func seconds(from a: Date, to b: Date) -> Double {
        max(0, b.timeIntervalSince(a).rounded(.down))
    }
}

/// The up-next countdown's number, drawn from the wall clock: the phone and
/// the Watch publish when it reaches 0 and redraw every 0.1 s, so each whole
/// second shows for a whole second (the 1 Hz tick drifts against them and
/// skipped or held numbers).
enum PlanRunCountdownClock {
    /// Whole seconds shown (10…1, 0 = due), from `endsAt` at `now`.
    static func seconds(until endsAt: Date, now: Date) -> Int {
        max(0, min(10, Int(endsAt.timeIntervalSince(now).rounded(.up))))
    }

    /// Two ends a tick's jitter apart are the same end (no republish).
    static func same(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return abs(a.timeIntervalSince(b)) < 0.25
        default: return false
        }
    }
}

/// Decides, one tick at a time, what the plan coach should say. Rules
/// (build spec §8, research rule 16):
///  - Segment changes are counted down: a lead 10 s out, then "3, 2, 1, go".
///    Distance segments use the smoothed pace (or belt speed) for the ETA.
///  - Pace corrections from the 20 s window, outside the band plus a dead
///    band, with a minimum gap and a per-segment cap ("fewer cues" doubles
///    the gaps and lowers the cap). Never in the last 15 s of a segment.
///  - Heart rate only when there is some, and only once it has had time to
///    rise (`hrGrace`: the run's first 5 minutes, a block's first 90 s).
///    On an HR block the coach is a dead-time-aware controller aimed at the
///    zone's MIDDLE: a target move waits 2 minutes before the next (heart
///    rate answers a speed change in 1–3 minutes), nothing is said while the
///    heart rate is already falling after a move, the eased target UNWINDS
///    back toward the plan once the heart rate has sat in the lower half of
///    the zone for 2 minutes, and when easing off would mean shuffling
///    slower than a jog it calls a walk break instead (run/walk, rule 19).
///    Step size comes from the runner's own bpm-per-speed slope when known.
///  - Tempo (`pace_and_hr`) work is paced; heart rate is only a ceiling
///    guard after 3 minutes of the rep, and when it fires the rep's target
///    eases a step like any other (every "ease off" moves the number on
///    screen, Dec 1 2026). No HR on reps under 2 minutes.
///  - The 10 s countdown runs on its own clock (`countdownLeft`): armed
///    hidden ~14 s out and pulled toward the live estimate by at most 0.35 s
///    a tick, then shown at 10 and run on the clock alone (no more steering).
///  - No heart rate: how it should feel, at the start of a segment (the
///    platform adds it) and every 10 minutes on a long easy block.
struct PlanRunCoachEngine {
    /// The day as it was served (its `segments` are the original
    /// prescription; `liveDay` has the revised ones).
    private(set) var day: PlanRunDay
    var fewerCues: Bool
    /// How long an added stride is: 20 s, 30 s on a treadmill (the belt
    /// takes seconds to spin up; `PlanRunCoachV2.begin` stretches the plan's
    /// own strides the same way). Not persisted: the platform sets it.
    var strideSeconds: Double = 20
    /// Mid-run changes, in order (the grade's `audibles`).
    private(set) var audibles: [PlanRunAudible] = []
    /// The index a block added mid-run gets: after every original one, so
    /// the grade's per-segment stats never collide with the served day's.
    private var nextIndex: Int
    static let maxAudibles = 10
    /// The runner's own heart-rate response, bpm per m/s (a previous run's
    /// `derived.hr_per_mps`): sizes each target move. nil = 4% steps.
    var hrPerMps: Double?
    /// The first block's start speed over its own (`PlanRunClimb`): the
    /// runner's early zone-2 speed over their settled one, from the profile;
    /// nil = 1.10. Clamped to `climbRatioRange`.
    var climbRatio: Double?
    /// The learned correction to that start, mph (`PlanRunClimbOutcome`).
    var climbDeltaMph: Double = 0
    /// Zone 2's floor and ceiling from the profile: a warm-up carries only a
    /// ceiling.
    var zone2Floor: Double?
    var zone2Ceiling: Double?
    static let climbRatioRange: ClosedRange<Double> = 1.0...1.35
    /// The start-of-run climb in progress; nil before, after, or never.
    private(set) var climb: PlanRunClimb?
    /// How it went, once it's over (one per run).
    private(set) var climbOutcome: PlanRunClimbOutcome?
    private(set) var tracker: PlanRunTracker
    private(set) var status: PlanRunStatus?
    /// Smoothed pace (or the belt's) this tick, seconds per mile.
    private(set) var pace: Double?
    /// 15 s average heart rate, nil without a source.
    private(set) var heartRate: Double?
    /// The pace (s/mi) the coach has moved this block to after a heart-rate
    /// call: slower when it said ease off, faster when it said pick it up,
    /// back toward the plan when it unwinds. What the screens show as the
    /// target (the plan's number stays the plan's); nil = the plan's.
    private(set) var adjustedPace: Double?
    /// A walk break is on: run again once the heart rate is under this.
    private(set) var walkResumeUnder: Int?
    private(set) var stats: [PlanRunSegmentStats]
    private(set) var recorder = PlanRunSeriesRecorder()
    private(set) var cueLog: [PlanRunCueLog] = []

    private var paceWindow = PlanRunPaceWindow(span: 20)
    private var hrWindow = PlanRunHRWindow()
    private var hrTrend = PlanRunHRTrend()
    private var lastClock: Double?
    private var lastMiles: Double = 0
    private var segmentStartClock: Double = 0
    private var segmentStartMiles: Double = 0
    // Per-segment cue state.
    private var leadFired = false
    private var goFired = false
    /// The clock (`tick`'s) at which the up-next countdown reaches 0; nil
    /// while none runs.
    private var countdownEnd: Double?
    /// Seconds left on the up-next countdown (the last ~10 s of a block that
    /// has a next one), what the screens show; nil while none runs. Never
    /// rises, and falls about a second a second.
    private(set) var countdownLeft: Double?
    /// `countdownEnd` while the countdown is on screen, for screens that draw
    /// the number from their own clock (`PlanRunCountdownClock`) instead of
    /// the 1 Hz tick, which drifts against whole seconds and skips them.
    var countdownEndClock: Double? { countdownLeft == nil ? nil : countdownEnd }
    private var lastCueClock = -Double.infinity
    private var lastPaceCueClock = -Double.infinity
    private var lastHRCueClock = -Double.infinity
    private var lastFeelClock = -Double.infinity
    private var lastMoveClock = -Double.infinity
    private var lowHalfSince: Double?
    private var paceCuesThisSegment = 0
    private var hrCuesThisSegment = 0
    private var risingCuesThisSegment = 0
    private var lastPaceCall: PlanRunPaceCall?

    /// Slowest a block's eased target goes before the coach calls a walk
    /// break instead: 3.5 mph (17:09/mi, the slowest jog, David's call Dec 5
    /// 2026; it was 4.3 until Dec 4, which stopped a drifting long run's
    /// ease-offs at 4.2), or one step past the plan when the plan is that slow.
    static func walkFloorPace(plan: Double) -> Double { max(3600 / 3.5, plan * 1.04) }

    /// Where running starts again after a walk break: 4.0 mph, or one step
    /// past the plan when the plan is that slow (not the 3.5 mph floor: a
    /// shuffle is no way back into a run).
    static func runAgainPace(plan: Double) -> Double { max(900, plan * 1.04) }

    init(day: PlanRunDay, fewerCues: Bool) {
        self.day = day
        self.fewerCues = fewerCues
        tracker = PlanRunTracker(segments: day.segments)
        stats = day.segments.map { PlanRunSegmentStats(index: $0.index) }
        nextIndex = (day.segments.map(\.index).max() ?? -1) + 1
    }

    /// Resume a relaunched run. The first tick after this does NOT re-announce.
    init(snapshot: PlanRunSnapshot, fewerCues: Bool) {
        day = snapshot.day
        self.fewerCues = fewerCues
        tracker = snapshot.tracker
        stats = snapshot.stats.count == snapshot.tracker.segments.count
            ? snapshot.stats
            : snapshot.tracker.segments.map { PlanRunSegmentStats(index: $0.index) }
        segmentStartClock = snapshot.segmentStartClock
        segmentStartMiles = snapshot.segmentStartMiles
        lastCueClock = snapshot.segmentStartClock
        adjustedPace = snapshot.adjustedPace
        hrCuesThisSegment = snapshot.hrCuesThisSegment ?? 0
        risingCuesThisSegment = snapshot.risingCuesThisSegment ?? 0
        lastMoveClock = snapshot.lastMoveClock ?? -Double.infinity
        walkResumeUnder = snapshot.walkResumeUnder
        recorder = snapshot.recorder ?? PlanRunSeriesRecorder()
        cueLog = snapshot.cueLog ?? []
        audibles = snapshot.audibles ?? []
        let top = (snapshot.day.segments + snapshot.tracker.segments).map(\.index).max() ?? -1
        nextIndex = max(snapshot.nextIndex ?? 0, top + 1)
        climb = snapshot.climb
        climbOutcome = snapshot.climbOutcome
    }

    var snapshot: PlanRunSnapshot {
        PlanRunSnapshot(day: day, tracker: tracker, stats: stats,
                        segmentStartClock: segmentStartClock, segmentStartMiles: segmentStartMiles,
                        adjustedPace: adjustedPace, hrCuesThisSegment: hrCuesThisSegment,
                        risingCuesThisSegment: risingCuesThisSegment,
                        lastMoveClock: lastMoveClock.isFinite ? lastMoveClock : nil,
                        walkResumeUnder: walkResumeUnder, recorder: recorder, cueLog: cueLog,
                        audibles: audibles.isEmpty ? nil : audibles, nextIndex: nextIndex,
                        climb: climb, climbOutcome: climbOutcome)
    }

    var isFinished: Bool { tracker.finished }

    /// The day as it is being run: the served day with the revised segments.
    var liveDay: PlanRunDay {
        var live = day
        live.segments = tracker.segments
        return live
    }

    /// The run's final prescription when the runner changed it, else nil.
    var revisedSegments: [PlanRunSegment]? { audibles.isEmpty ? nil : tracker.segments }

    /// The plan's tempo block arrived after the run began (the phone reads
    /// the plan's threshold pace from the server).
    mutating func setFinishBlock(_ block: PlanRunSegment?) {
        day.finishBlock = block
    }

    /// One tick. `clock` = wall time minus manual pauses; `miles` = the run's
    /// distance; `beltPace` = the paired treadmill's speed as a pace (it wins
    /// over GPS/pedometer); `heartRate` = the latest bpm, nil without a source
    /// (callers pass nil once a reading is 20 s old).
    mutating func tick(clock: Double, miles: Double, beltPace: Double?, heartRate bpm: Double?,
                       extras: PlanRunTickExtras = PlanRunTickExtras()) -> [PlanRunEvent] {
        paceWindow.add(clock: clock, miles: miles)
        pace = beltPace ?? paceWindow.pace
        hrWindow.add(clock: clock, bpm: bpm)
        heartRate = hrWindow.average
        hrTrend.add(clock: clock, average: heartRate)
        let dt = lastClock.map { min(max(clock - $0, 0), 3) } ?? 0
        lastClock = clock
        lastMiles = miles

        let before = status
        let change = tracker.step(miles: miles, clock: clock)
        guard let fresh = tracker.status(miles: miles, clock: clock) else { return [] }
        if let before, dt > 0 { score(before, dt: dt, clock: clock) }
        status = fresh

        var events: [PlanRunEvent]
        switch change {
        case .some(.began):
            startSegment(clock: clock, miles: miles)
            events = [.began]
        case .some(.advanced):
            if let before { closeSegment(before.index, clock: clock, miles: miles) }
            let countedDown = leadFired && goFired
            startSegment(clock: clock, miles: miles)
            events = [.advanced(countedDown: countedDown)]
        case .some(.finished):
            closeSegment(fresh.index, clock: clock, miles: miles)
            countdownEnd = nil
            countdownLeft = nil
            events = [.finished]
        case .none:
            events = fresh.finished ? [] : (cue(fresh, clock: clock).map { [$0] } ?? [])
        }
        for event in events { log(event, clock: clock) }
        recorder.add(clock: clock, miles: miles, bpm: bpm,
                     beltMps: beltPace.map { 1609.344 / $0 }, extras: extras,
                     seg: fresh.segment.index, target: fresh.segment.quotedPace, adjusted: adjustedPace)
        return events
    }

    /// The run ended: close the segment in progress and the series.
    mutating func close(clock: Double, miles: Double) {
        recorder.finish(clock: clock, miles: miles)
        guard !tracker.finished, let status else { return }
        closeSegment(status.index, clock: clock, miles: miles)
    }

    /// Paces of the work segments that were run, seconds per mile.
    var repPaces: [Double] {
        zip(tracker.segments, stats).compactMap { segment, stat in
            segment.isWork && !segment.isStride ? stat.avgPace : nil
        }
    }

    /// Time-weighted average heart rate over the run.
    var averageHeartRate: Double? {
        let seconds = stats.map(\.hrSeconds).reduce(0, +)
        guard seconds > 0 else { return nil }
        return stats.map(\.hrSum).reduce(0, +) / seconds
    }

    /// The run's average heart rate after each block's grace period.
    var averageHeartRateSettled: Double? {
        let seconds = stats.compactMap(\.settledHrSeconds).reduce(0, +)
        guard seconds > 0 else { return nil }
        return stats.compactMap(\.settledHrSum).reduce(0, +) / seconds
    }

    // MARK: Mid-run changes (contract §6)

    /// What one change would do: the block in progress (nil = unchanged),
    /// every block after it, and the block it makes or lengthens.
    private struct Revision {
        var current: PlanRunSegment?
        var tail: [PlanRunSegment]
        var made: PlanRunSegment?
        var inCurrent: Bool
        var detail: String
    }

    /// The changes on offer right now. nil = none can be: no server limits
    /// (an older server), the plan is done, or ten changes were made.
    func changeOptions() -> PlanRunChangeOptions? {
        guard day.limits != nil, !tracker.finished, audibles.count < Self.maxAudibles else { return nil }
        var options = PlanRunChangeOptions()
        if let r = revision(.addStrides) { options.stride = r.made }
        if let r = revision(.fastFinish) {
            options.fastFinish = r.made
            options.fastFinishInCurrent = r.inCurrent
        }
        for extra in [0.5, 1.0] {
            guard let r = revision(.goLonger(miles: extra)) else { continue }
            options.longer.append(extra)
            options.longerBlock = r.made
            options.longerInCurrent = r.inCurrent
        }
        options.cutShort = revision(.cutShort) != nil
        return options
    }

    /// Makes a change: the block in progress and everything after it are
    /// replaced (blocks already run, and this block's start and stats, are
    /// kept); added blocks get indexes after every original one. False when
    /// the change isn't on offer.
    @discardableResult
    mutating func revise(_ change: PlanRunChange) -> Bool {
        guard day.limits != nil, !tracker.finished, audibles.count < Self.maxAudibles,
              let r = revision(change) else { return false }
        let position = tracker.index
        tracker.revise(current: r.current, tail: r.tail)
        let kept = (0...position).map { i in
            stats.indices.contains(i) ? stats[i] : PlanRunSegmentStats(index: tracker.segments[i].index)
        }
        stats = kept + r.tail.map { PlanRunSegmentStats(index: $0.index) }
        nextIndex = max(nextIndex, (tracker.segments.map(\.index).max() ?? -1) + 1)
        // The countdown was for the old next block, or the old length.
        let clock = lastClock ?? 0
        countdownEnd = nil
        countdownLeft = nil
        leadFired = false
        goFired = false
        lastCueClock = clock
        status = tracker.status(miles: lastMiles, clock: clock)
        audibles.append(PlanRunAudible(kind: change.kind, at_s: Int(max(0, clock).rounded()), detail: r.detail))
        return true
    }

    private func revision(_ change: PlanRunChange) -> Revision? {
        guard let now = tracker.status(miles: lastMiles, clock: lastClock ?? 0), !now.finished,
              tracker.segments.indices.contains(now.index) else { return nil }
        let position = now.index
        let current = tracker.segments[position]
        let rest = Array(tracker.segments.dropFirst(position + 1))
        let limits = day.limits

        switch change {
        case .addStrides:
            guard limits?.stridesOk == true, !made(change), let pace = stridePace else { return nil }
            var added: [PlanRunSegment] = []
            var n = nextIndex
            for rep in 1...4 {
                added.append(PlanRunSegment(
                    index: n, kind: "work", durationSeconds: strideSeconds, targetPace: pace,
                    paceLow: pace, paceHigh: pace, speedMph: Self.mph(pace), scoreBy: "pace",
                    feel: "Quick and relaxed, not a sprint.", rep: rep, reps: 4))
                n += 1
                if rep < 4 {
                    added.append(PlanRunSegment(
                        index: n, kind: "recover", durationSeconds: 60,
                        feel: "Easy jog or walk. Let your breathing settle before the next one.",
                        rep: rep, reps: 4))
                    n += 1
                }
            }
            let tail = added + rest
            guard fits(current: current, tail: tail, now: now, strict: false) else { return nil }
            return Revision(current: nil, tail: tail, made: added.first, inCurrent: false,
                            detail: "4 x \(Int(strideSeconds)) s strides after block \(position + 1)")

        case .fastFinish:
            guard limits?.hardFinishOk == true, !made(change), let template = day.finishBlock,
                  template.quotedPace != nil else { return nil }
            if current.kind == "steady", let cut = finishCut(current, done: done(now)) {
                let tempo = tempoBlock(template, like: current, length: cut.finish)
                let tail = [tempo] + rest
                guard fits(current: cut.keep, tail: tail, now: now, strict: false) else { return nil }
                return Revision(current: cut.keep, tail: tail, made: tempo, inCurrent: true,
                                detail: "last \(Self.lengthText(tempo)) of block \(position + 1) at tempo")
            }
            guard let j = rest.lastIndex(where: { $0.kind == "steady" }),
                  let cut = finishCut(rest[j], done: 0) else { return nil }
            let tempo = tempoBlock(template, like: rest[j], length: cut.finish)
            var tail = rest
            tail[j] = cut.keep
            tail.insert(tempo, at: j + 1)
            guard fits(current: current, tail: tail, now: now, strict: false) else { return nil }
            return Revision(current: nil, tail: tail, made: tempo, inCurrent: false,
                            detail: "last \(Self.lengthText(tempo)) of block \(position + 2 + j) at tempo")

        case .goLonger(let extra):
            guard extra > 0, let maxMi = limits?.maxMi, maxMi > 0 else { return nil }
            if current.kind == "steady" || current.isCooldown, let longer = lengthened(current, by: extra) {
                guard fits(current: longer, tail: rest, now: now, strict: true) else { return nil }
                return Revision(current: longer, tail: rest, made: longer, inCurrent: true,
                                detail: "+\(Self.milesText(extra)) mi on block \(position + 1)")
            }
            guard let j = rest.lastIndex(where: { $0.isCooldown }) ?? rest.lastIndex(where: { $0.kind == "steady" }),
                  let longer = lengthened(rest[j], by: extra) else { return nil }
            var tail = rest
            tail[j] = longer
            guard fits(current: current, tail: tail, now: now, strict: true) else { return nil }
            return Revision(current: nil, tail: tail, made: longer, inCurrent: false,
                            detail: "+\(Self.milesText(extra)) mi on block \(position + 2 + j)")

        case .cutShort:
            guard !rest.isEmpty else { return nil }
            return Revision(current: nil, tail: [], made: nil, inCurrent: true,
                            detail: "plan ended after block \(position + 1) of \(tracker.segments.count)")
        }
    }

    private func made(_ change: PlanRunChange) -> Bool {
        audibles.contains { $0.kind == change.kind }
    }

    /// How far into the block in progress, in its own unit (miles or seconds).
    private func done(_ now: PlanRunStatus) -> Double {
        let segment = now.segment
        if segment.isDistanceBased, let d = segment.distanceMiles { return max(0, d - (now.remainingMiles ?? d)) }
        if segment.isDurationBased, let t = segment.durationSeconds { return max(0, t - (now.remainingSeconds ?? t)) }
        return 0
    }

    /// Splits a steady block for a fast finish: the last mile, or the last
    /// third when that's shorter, never more than is left to run (with a
    /// little room); at least a quarter mile (90 s on a timed block).
    private func finishCut(_ block: PlanRunSegment, done: Double) -> (keep: PlanRunSegment, finish: Double)? {
        if block.isDistanceBased, let d = block.distanceMiles {
            let finish = (min(1, d / 3, d - done - 0.05) * 20).rounded(.down) / 20
            guard finish >= 0.25 else { return nil }
            var keep = block
            keep.distanceMiles = ((d - finish) * 100).rounded() / 100
            return (keep, finish)
        }
        if block.isDurationBased, let t = block.durationSeconds {
            let mile = block.quotedPace ?? easyPace ?? .infinity
            let finish = (min(mile, t / 3, t - done - 20) / 5).rounded(.down) * 5
            guard finish >= 90 else { return nil }
            var keep = block
            keep.durationSeconds = t - finish
            return (keep, finish)
        }
        return nil
    }

    /// The plan's tempo block, `length` long in `like`'s unit, as a new block.
    private func tempoBlock(_ template: PlanRunSegment, like block: PlanRunSegment, length: Double) -> PlanRunSegment {
        var tempo = template
        tempo.index = nextIndex
        tempo.kind = "work"
        tempo.rep = nil
        tempo.reps = nil
        if block.isDistanceBased {
            tempo.distanceMiles = length
            tempo.durationSeconds = nil
        } else {
            tempo.distanceMiles = nil
            tempo.durationSeconds = length
        }
        if tempo.speedMph == nil, let pace = tempo.quotedPace { tempo.speedMph = Self.mph(pace) }
        return tempo
    }

    /// `block` with `extra` more miles (a timed block: that far at its pace).
    private func lengthened(_ block: PlanRunSegment, by extra: Double) -> PlanRunSegment? {
        var longer = block
        if block.isDistanceBased, let d = block.distanceMiles {
            longer.distanceMiles = ((d + extra) * 100).rounded() / 100
            return longer
        }
        if block.isDurationBased, let t = block.durationSeconds, let pace = block.quotedPace ?? easyPace {
            longer.durationSeconds = (t + extra * pace).rounded()
            return longer
        }
        return nil
    }

    /// The revised run stays inside the server's check (total ≤ the larger of
    /// the spike limit and the day's plan, plus a little) and, for `strict`
    /// (Go longer), never past the spike limit, counting what was actually
    /// run so far plus what's left.
    private func fits(current: PlanRunSegment, tail: [PlanRunSegment], now: PlanRunStatus, strict: Bool) -> Bool {
        guard let maxMi = day.limits?.maxMi, maxMi > 0 else { return !strict }
        let before = tracker.segments.prefix(now.index).map(plannedMiles).reduce(0, +)
        let ahead = tail.map(plannedMiles).reduce(0, +)
        let planned = before + plannedMiles(current) + ahead
        let left = max(0, plannedMiles(current) - doneMiles(now))
        let run = lastMiles + left + ahead
        if strict { return planned <= maxMi + 0.01 && run <= maxMi + 0.01 }
        let original = day.segments.map(plannedMiles).reduce(0, +)
        return planned <= max(maxMi, original) + 0.2
    }

    private func doneMiles(_ now: PlanRunStatus) -> Double {
        if now.segment.isDistanceBased { return done(now) }
        let pace = now.segment.quotedPace ?? easyPace ?? 600
        return done(now) / pace
    }

    /// A block's planned miles (a timed block at its pace, else easy pace).
    private func plannedMiles(_ segment: PlanRunSegment) -> Double {
        if segment.isDistanceBased { return segment.distanceMiles ?? 0 }
        guard segment.isDurationBased, let t = segment.durationSeconds else { return 0 }
        let pace = segment.quotedPace ?? easyPace ?? 600
        return pace > 0 ? t / pace : 0
    }

    /// The day's easy pace: its first easy-running block with a pace.
    private var easyPace: Double? {
        day.segments.first { !$0.isWork && !$0.isWalk && $0.quotedPace != nil }?.quotedPace
    }

    /// The day's own stride pace when it has strides, else its fastest work
    /// pace, else a fifth quicker than easy.
    private var stridePace: Double? {
        let all = day.segments + tracker.segments
        if let pace = all.first(where: { $0.isStride && $0.quotedPace != nil })?.quotedPace { return pace }
        if let pace = all.filter(\.isWork).compactMap(\.quotedPace).min() { return pace }
        return easyPace.map { ($0 * 0.8).rounded() }
    }

    private static func mph(_ pace: Double) -> Double? {
        pace > 0 ? (3600 / pace * 10).rounded() / 10 : nil
    }

    private static func milesText(_ miles: Double) -> String {
        var text = String(format: "%.2f", miles)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    private static func lengthText(_ segment: PlanRunSegment) -> String {
        if segment.isDistanceBased, let d = segment.distanceMiles { return "\(milesText(d)) mi" }
        return "\(Int((segment.durationSeconds ?? 0).rounded())) s"
    }

    private mutating func log(_ event: PlanRunEvent, clock: Double) {
        let kind: String
        switch event {
        case .heartRate(let call):
            switch call {
            case .high: kind = "high"
            case .rising: kind = "rising"
            case .low: kind = "low"
            case .walk: kind = "walk"
            case .runAgain: kind = "run_again"
            case .unwind: kind = "unwind"
            case .climbStart: kind = "climb"
            case .climbStep: kind = "climb_down"
            }
        case .pace(let call):
            switch call {
            case .fast: kind = "pace_fast"
            case .slow: kind = "pace_slow"
            case .onTarget: return
            }
        default:
            return
        }
        recorder.noteCue(kind)
        if cueLog.count < 200 {
            cueLog.append(PlanRunCueLog(t_s: clock, kind: kind, target_before: lastTargetBefore,
                                        target_after: adjustedPace ?? status?.segment.quotedPace))
        }
    }
    private var lastTargetBefore: Double?

    // MARK: Segments

    private mutating func startSegment(clock: Double, miles: Double) {
        if climb != nil { endClimb(clock: clock) }
        segmentStartClock = clock
        segmentStartMiles = miles
        leadFired = false
        goFired = false
        countdownEnd = nil
        countdownLeft = nil
        paceCuesThisSegment = 0
        hrCuesThisSegment = 0
        risingCuesThisSegment = 0
        adjustedPace = nil
        walkResumeUnder = nil
        lowHalfSince = nil
        lastPaceCall = nil
        // A segment change was just announced: every correction waits a full
        // gap, and the feel reminder counts from here.
        lastCueClock = clock
        lastPaceCueClock = clock
        lastHRCueClock = clock
        lastFeelClock = clock
        lastMoveClock = -Double.infinity
    }

    private mutating func closeSegment(_ position: Int, clock: Double, miles: Double) {
        guard stats.indices.contains(position) else { return }
        stats[position].actualSeconds = max(0, clock - segmentStartClock)
        stats[position].actualMiles = max(0, miles - segmentStartMiles)
    }

    /// Heart rate lags effort by 1–3 minutes, so it isn't held to a band
    /// until it has had time to get there: the run's first 5 minutes (you
    /// can't start in zone 2; research rule 16), and each block's first
    /// 90 s, or 2 minutes on a cool-down after harder running.
    static func hrGrace(_ segment: PlanRunSegment, clock: Double, segmentSeconds: Double) -> Bool {
        clock < 300 || segmentSeconds < (segment.isCooldown ? 120 : 90)
    }

    private mutating func score(_ status: PlanRunStatus, dt: Double, clock: Double) {
        let position = status.index
        guard stats.indices.contains(position), !status.finished else { return }
        let segment = status.segment
        if let bpm = heartRate {
            stats[position].hrSum += bpm * dt
            stats[position].hrSeconds += dt
            if !Self.hrGrace(segment, clock: clock, segmentSeconds: status.segmentSeconds) {
                stats[position].settledHrSum = (stats[position].settledHrSum ?? 0) + bpm * dt
                stats[position].settledHrSeconds = (stats[position].settledHrSeconds ?? 0) + dt
            }
        }
        // Strides: their own ±4% band, from the moment the runner (or the
        // belt, which takes seconds to spin up) reaches 95% of the speed.
        if segment.isStride, let target = segment.quotedPace, target > 0 {
            guard let pace, pace > 0 else { return }
            if stats[position].strideReached != true {
                guard pace <= target / 0.95 else { return }
                stats[position].strideReached = true
            }
            stats[position].scoredSeconds += dt
            stats[position].stridePaceSum = (stats[position].stridePaceSum ?? 0) + pace * dt
            if pace < target * 0.96 {
                stats[position].fastSeconds += dt
            } else if pace > target * 1.04 {
                stats[position].slowSeconds += dt
            } else {
                stats[position].inBandSeconds += dt
            }
            return
        }
        guard status.segmentSeconds >= 15 else { return }
        switch segment.scoreBy ?? "" {
        case "effort":
            // Judged by how it felt, not by a number.
            return
        case "hr" where segment.hrHigh != nil || segment.hrLow != nil:
            // A walk break the coach called is the prescription on an HR
            // day, not a miss.
            if walkResumeUnder != nil {
                stats[position].scoredSeconds += dt
                stats[position].inBandSeconds += dt
                return
            }
            if let bpm = heartRate {
                // An HR-scored block is on target while the heart rate is in
                // its zone, however much the pace had to slow to keep it there.
                guard !Self.hrGrace(segment, clock: clock, segmentSeconds: status.segmentSeconds) else { return }
                stats[position].scoredSeconds += dt
                // A cool-down's heart rate is still coming down from the work.
                let slack: Double = segment.isCooldown ? 8 : 2
                if let high = segment.hrHigh, bpm > high + slack {
                    stats[position].fastSeconds += dt
                } else if let low = segment.hrLow, bpm < low - 3 {
                    stats[position].slowSeconds += dt
                } else {
                    stats[position].inBandSeconds += dt
                }
                return
            }
            // No heart rate: pace stands in, but slowing down is never wrong
            // on a day scored on heart rate.
            guard let band = segment.paceBand, let pace else { return }
            stats[position].scoredSeconds += dt
            if pace < band.lowerBound {
                stats[position].fastSeconds += dt
            } else {
                stats[position].inBandSeconds += dt
            }
            return
        default:
            // pace, pace_and_hr (pace governs tempo work), and the rest.
            break
        }
        // Against the coach's moved target when it moved one: easing off
        // when told to is on target.
        guard let band = segment.effectiveBand(adjusted: adjustedPace), let pace else { return }
        stats[position].scoredSeconds += dt
        if pace < band.lowerBound {
            stats[position].fastSeconds += dt
        } else if pace > band.upperBound {
            stats[position].slowSeconds += dt
        } else {
            stats[position].inBandSeconds += dt
        }
    }

    // MARK: Cues

    /// Starts, steers or drops the up-next countdown; returns its seconds left.
    /// A distance block's end is only an estimate (distance arrives in
    /// uneven steps, pace wobbles), so the countdown is anchored once at
    /// ~10 s and then only nudged toward the estimate: it never jumps or
    /// climbs. Dropped when the runner clearly stopped (estimate 15 s past it).
    private mutating func runCountdown(_ status: PlanRunStatus, eta: Double?, clock: Double) -> Double? {
        guard status.next != nil, !status.finished, let eta else {
            countdownEnd = nil
            countdownLeft = nil
            return nil
        }
        if let end = countdownEnd {
            let target = clock + eta
            if target - end > 15 {
                countdownEnd = nil
                countdownLeft = nil
                return nil
            }
            // Steered only while it's still hidden (more than 10 s out); once
            // on screen it runs on the clock alone, exactly a second a second,
            // so no number is skipped or held and the voice's "3, 2, 1" lands
            // on the screen's. Re-anchored to 10 the moment it comes into
            // view, so the panel always opens on 10 when there's room for it.
            if end - clock > 10 {
                let steered = end + min(max(target - end, -0.35), 0.35)
                countdownEnd = steered - clock <= 10 ? clock + 10 : steered
            }
        } else if eta <= 14, status.segmentSeconds >= 3 {
            // Armed early and hidden, so a distance estimate that lurches
            // (GPS and the pedometer report in steps) is absorbed before the
            // panel shows, instead of the panel opening on 8.
            countdownEnd = clock + eta
        }
        guard let end = countdownEnd, end - clock <= 10 else { countdownLeft = nil; return nil }
        let left = max(0, end - clock)
        countdownLeft = left
        return left
    }

    /// Seconds until this segment ends, nil when it can't be told.
    private func eta(_ status: PlanRunStatus) -> Double? {
        if let seconds = status.remainingSeconds { return seconds }
        if let miles = status.remainingMiles, let pace = pace ?? status.segment.quotedPace { return miles * pace }
        return nil
    }

    private mutating func cue(_ status: PlanRunStatus, clock: Double) -> PlanRunEvent? {
        let segment = status.segment
        let left = eta(status)
        trackLowHalf(segment, clock: clock)

        // The countdown outranks everything and ignores every gap: it has to
        // land on time. The lead needs >5 s of runway for "3, 2, 1". Both
        // read the countdown's own clock, so the voice and the screen agree.
        let countdown = runCountdown(status, eta: left, clock: clock)
        if let next = status.next, let countdown {
            if !leadFired, countdown > 5, status.segmentSeconds >= 8 {
                leadFired = true
                lastCueClock = clock
                return .lead(next)
            }
            // A beat early: the phone speaks "3", "2", "1" one by one on the
            // countdown's own clock (`PlanRunCoachV2.countIn`).
            if leadFired, !goFired, countdown <= 4.2 {
                goFired = true
                lastCueClock = clock
                return .go(next)
            }
        }
        if leadFired || countdown != nil { return nil }
        // The start-of-run climb outranks the gaps (its steps are timed) and,
        // while it runs, the heart-rate controller stays out of it.
        if let call = climbCall(status, clock: clock) {
            lastTargetBefore = adjustedPace ?? segment.quotedPace
            lastHRCueClock = clock
            lastCueClock = clock
            return .heartRate(call)
        }
        if climb != nil { return nil }
        // Quiet into a change: a correction now would only collide with it.
        if status.next != nil, let left, left < 15 { return nil }
        guard clock - lastCueClock >= (fewerCues ? 25 : 12) else { return nil }

        if let call = heartRateCall(status, clock: clock) {
            lastTargetBefore = adjustedPace ?? segment.quotedPace
            adjust(for: call, segment: segment, clock: clock)
            hrCuesThisSegment += 1
            lastHRCueClock = clock
            lastCueClock = clock
            return .heartRate(call)
        }
        if let call = paceCall(status, clock: clock) {
            lastTargetBefore = adjustedPace ?? segment.quotedPace
            paceCuesThisSegment += 1
            lastPaceCall = call
            lastPaceCueClock = clock
            lastCueClock = clock
            return .pace(call)
        }
        // Every 10 minutes into a block, which only a long easy one reaches.
        if heartRate == nil, !segment.isWork, !segment.isWalk,
           clock - lastFeelClock >= (fewerCues ? 20 * 60 : 10 * 60) {
            lastFeelClock = clock
            lastCueClock = clock
            return .feel(segment.feel ?? "")
        }
        return nil
    }

    // MARK: Climb (start of the run)

    /// Starts, steps or ends the start-of-run climb (`PlanRunClimb`).
    private mutating func climbCall(_ status: PlanRunStatus, clock: Double) -> PlanRunHRCall? {
        let segment = status.segment
        guard var c = climb else {
            // Once per run, in its first block's first 2 minutes, as soon as
            // there's a heart rate to steer it by.
            guard climbOutcome == nil, status.index == 0, status.segmentSeconds < 120, clock < 180,
                  let bpm = heartRate,
                  let start = Self.climbStart(segment, ratio: climbRatio, deltaMph: climbDeltaMph,
                                              zone2Floor: zone2Floor, zone2Ceiling: zone2Ceiling, clock: clock)
            else { return nil }
            // Already in the zone's middle (a run started warm): nothing to climb.
            guard bpm < start.middle else {
                climbOutcome = PlanRunClimbOutcome(reachSeconds: nil, seconds: 0, overshot: false, ranFasterMph: nil)
                return nil
            }
            var started = start
            started.lastHRClock = clock
            climb = started
            adjustedPace = started.boosted
            lastMoveClock = clock
            return .climbStart(floor: Int(started.floor.rounded()))
        }
        // What the runner actually runs against the target (one sample a
        // tick, ~1 s), for the learning.
        if let pace, pace > 0, let target = adjustedPace {
            c.diffMphSeconds += (3600 / pace - 3600 / target)
            c.diffSeconds += 1
        }
        guard let bpm = heartRate else {
            climb = c
            // A minute without a heart rate: back to the block's own speed.
            if clock - c.lastHRClock > 60 {
                adjustedPace = nil
                endClimb(clock: clock)
            }
            return nil
        }
        c.lastHRClock = clock
        climb = c
        let current = adjustedPace ?? c.plan
        // Over the ceiling: straight to the block's speed; the controller
        // takes it from there.
        if let ceiling = c.ceiling, bpm > ceiling {
            c.overshot = true
            climb = c
            adjustedPace = nil
            lastMoveClock = clock
            endClimb(clock: clock)
            return .climbStep(bpm: Int(bpm.rounded()), first: c.steps == 0, last: true)
        }
        let nearTop = c.ceiling.map { bpm >= $0 - 2 } ?? false
        if c.reachedAt == nil {
            guard bpm >= c.middle || nearTop else {
                // 15 minutes and still under the middle: that speed is the
                // one that gets there; the controller carries on from it.
                if clock - c.startedAt > 15 * 60 { endClimb(clock: clock) }
                return nil
            }
            c.reachedAt = clock
        } else {
            // A step a minute (30 s near the top) while it's at or over the
            // middle; holding while it's under.
            guard bpm >= c.middle - 1, clock - c.lastStepClock >= (nearTop ? 30 : 60) else {
                climb = c
                if clock - c.startedAt > 30 * 60 { endClimb(clock: clock) }
                return nil
            }
        }
        let first = c.steps == 0
        c.steps += 1
        c.lastStepClock = clock
        lastMoveClock = clock
        let next = c.stepped(from: current, by: nearTop ? 0.2 : 0.1)
        climb = c
        if next >= c.plan - 0.5 {
            adjustedPace = nil
            endClimb(clock: clock)
            return .climbStep(bpm: Int(bpm.rounded()), first: first, last: true)
        }
        adjustedPace = next
        return .climbStep(bpm: Int(bpm.rounded()), first: first, last: false)
    }

    private mutating func endClimb(clock: Double) {
        guard let c = climb else { return }
        climbOutcome = PlanRunClimbOutcome(
            reachSeconds: c.reachedAt.map { $0 - c.startedAt }, seconds: clock - c.startedAt, overshot: c.overshot,
            ranFasterMph: c.diffSeconds >= 60 ? c.diffMphSeconds / c.diffSeconds : nil)
        climb = nil
    }

    /// The climb a block would start with, or nil: easy or recovery running
    /// or a warm-up with a zone to reach (work, walks and cool-downs never
    /// climb). Start = the block's speed × `ratio` + `deltaMph`, at least
    /// 0.1 and at most 1.2 mph over it, rounded to the belt's 0.1.
    static func climbStart(_ segment: PlanRunSegment, ratio: Double?, deltaMph: Double,
                           zone2Floor: Double?, zone2Ceiling: Double?, clock: Double) -> PlanRunClimb? {
        guard segment.kind == "steady" || segment.isWarmup,
              let plan = segment.quotedPace, plan > 0 else { return nil }
        // A recovery block (zone 1) climbs to its OWN range, never zone 2's.
        let ownLow = (segment.hrLow ?? 0) > 0 ? segment.hrLow : nil
        let ownHigh = (segment.hrHigh ?? 0) > 0 ? segment.hrHigh : nil
        let floor = segment.zone == 1 ? ownLow : ownLow ?? zone2Floor
        let ceiling = segment.zone == 1 ? ownHigh : (ownLow != nil ? ownHigh : zone2Ceiling ?? ownHigh)
        guard let floor, floor > 60 else { return nil }
        let middle = ceiling.map { ($0 + floor) / 2 } ?? floor + 5
        let r = min(max(ratio ?? 1.10, climbRatioRange.lowerBound), climbRatioRange.upperBound)
        let planMph = 3600 / plan
        let startMph = min(max(planMph * r + deltaMph, planMph + 0.1), planMph + 1.2)
        let boosted = PlanRunClimb.pace(mph: startMph)
        guard boosted < plan - 1 else { return nil }
        return PlanRunClimb(boosted: boosted, plan: plan, floor: floor, middle: middle, ceiling: ceiling, startedAt: clock)
    }

    /// How close under the ceiling counts as the top of the zone: a quarter
    /// of the zone's width, at least 2 bpm (2 in a 140-149 range, 3 in
    /// 142-153). Screens use it too ("Near the top").
    static func nearTop(_ segment: PlanRunSegment) -> Double {
        guard let high = segment.hrHigh, let low = segment.hrLow, high > low else { return 3 }
        return max(2, ((high - low) * 0.25).rounded())
    }

    /// The zone's middle: what the controller aims at.
    private static func zoneMiddle(_ segment: PlanRunSegment) -> Double? {
        let ceiling = (segment.hrHigh ?? 0) > 0 ? segment.hrHigh : nil
        let floor = (segment.hrLow ?? 0) > 0 ? segment.hrLow : nil
        switch (floor, ceiling) {
        case let (f?, c?): return (f + c) / 2
        case let (nil, c?): return c - 6
        case let (f?, nil): return f + 6
        default: return nil
        }
    }

    /// When the heart rate entered the lower half of the zone (floor to
    /// middle) and has stayed there; nil once it leaves.
    private mutating func trackLowHalf(_ segment: PlanRunSegment, clock: Double) {
        guard let bpm = heartRate, let mid = Self.zoneMiddle(segment) else { lowHalfSince = nil; return }
        let floor = (segment.hrLow ?? 0) > 0 ? segment.hrLow! - 3 : -Double.infinity
        if bpm <= mid, bpm >= floor {
            if lowHalfSince == nil { lowHalfSince = clock }
        } else {
            lowHalfSince = nil
        }
    }

    private mutating func heartRateCall(_ status: PlanRunStatus, clock: Double) -> PlanRunHRCall? {
        let segment = status.segment
        guard climb == nil, let bpm = heartRate else { return nil }
        guard !segment.isShortRep else { return nil }
        // Reps are coached on pace unless the plan scores them on HR.
        if segment.isWork, !segment.scoresHeartRate { return nil }
        let ceiling = (segment.hrHigh ?? 0) > 0 ? segment.hrHigh : nil
        let floor = (segment.hrLow ?? 0) > 0 ? segment.hrLow : nil
        guard ceiling != nil || floor != nil else { return nil }
        let settled = !Self.hrGrace(segment, clock: clock, segmentSeconds: status.segmentSeconds)
        guard settled else { return nil }
        let slack: Double = segment.isCooldown ? 8 : 2
        let trend = hrTrend.risePerMinute ?? 0
        let sinceMove = clock - lastMoveClock
        // Reminders while it stays out of the zone get a little further apart
        // (60, 90, then 120 s; double with fewer cues), never capped.
        let base: Double = fewerCues ? 120 : 60
        let gapOK = clock - lastHRCueClock >= base * (1 + 0.5 * Double(min(hrCuesThisSegment, 2)))

        // Tempo work: pace governs; heart rate only guards the ceiling after
        // 3 minutes of the rep (VO₂ kinetics: HR keeps rising through it).
        if segment.isWork, segment.scoreBy == "pace_and_hr" {
            guard let ceiling, status.segmentSeconds >= 180, bpm > ceiling + slack, gapOK else { return nil }
            return .high(bpm: Int(bpm.rounded()), ceiling: Int(ceiling.rounded()))
        }

        // A walk break: run again once it's well down.
        if let resume = walkResumeUnder {
            return bpm < Double(resume) ? .runAgain(bpm: Int(bpm.rounded())) : nil
        }

        if let ceiling, bpm > ceiling + slack {
            // Already coming down after a move: give it time (dead time).
            if trend <= -2, sinceMove < 180 { return nil }
            guard gapOK else { return nil }
            // Easing further would drop below a jog: walk instead.
            if sinceMove >= 120, let plan = segment.quotedPace ?? pace,
               (proposedSlower(plan: plan) ?? 0) > Self.walkFloorPace(plan: plan) {
                return .walk(bpm: Int(bpm.rounded()), resumeUnder: Int((ceiling - 10).rounded()))
            }
            return .high(bpm: Int(bpm.rounded()), ceiling: Int(ceiling.rounded()))
        }
        // Climbing toward it: in the top of the zone (`nearTop`) and rising
        // fast enough to cross it within a minute, and the last move has had
        // time to work. (It used to fire 5 bpm under the ceiling at any 2 bpm
        // a minute: "ease off" at 145 in a 140-149 range, Dec 3 2026.)
        // No cap per block (a long run drifts up for an hour: Dec 4 2026 it
        // went quiet at 4.2 mph after two), but never once the target is
        // already at the slowest jog (`walkFloorPace`): over the ceiling
        // from there is a walk break.
        if let ceiling, !segment.isCooldown, bpm >= ceiling - Self.nearTop(segment), trend >= 2,
           bpm + trend >= ceiling + 1, sinceMove >= 120, gapOK,
           (adjustedPace ?? segment.quotedPace ?? 0) < Self.walkFloorPace(plan: segment.quotedPace ?? pace ?? 600) - 1 {
            risingCuesThisSegment += 1
            return .rising(bpm: Int(bpm.rounded()), ceiling: Int(ceiling.rounded()))
        }
        // Settled low in the zone for 2 minutes after an ease-off: give some
        // speed back (unwind), one step at a time.
        if let adjusted = adjustedPace, let plan = segment.quotedPace, adjusted > plan * 1.01,
           let since = lowHalfSince, clock - since >= 120, sinceMove >= 120, trend < 2,
           clock - lastHRCueClock >= 60 {
            return .unwind(bpm: Int(bpm.rounded()))
        }
        // Under the floor: HR rises slowly, so not in the first 5 minutes
        // of the run or 90 s of a block; never on a warm-up or cool-down
        // (they're meant to be gentle), and only clearly under (3+ bpm).
        guard let floorBpm = floor, clock >= 5 * 60, status.segmentSeconds >= 90,
              !segment.isWarmup, !segment.isCooldown, sinceMove >= 120, gapOK else { return nil }
        if bpm < floorBpm - (segment.isWork ? 5 : 3) {
            return .low(bpm: Int(bpm.rounded()), floor: Int(floorBpm.rounded()))
        }
        return nil
    }

    /// The pace an ease-off would move to: from the slower of what they run
    /// and the current target, by the runner's own bpm-per-speed slope
    /// (aiming at the zone middle), else 4%; each move 2–8%.
    private func proposedSlower(plan: Double) -> Double? {
        guard let segment = status?.segment else { return nil }
        let from = [pace, adjustedPace].compactMap { $0 }.max() ?? plan
        var factor = 1.04
        if let k = hrPerMps, k > 5, k < 120, let bpm = heartRate, let mid = Self.zoneMiddle(segment) {
            let speed = 1609.344 / from
            let newSpeed = speed - max(0, bpm - mid) / k
            if newSpeed > 0 { factor = min(max(speed / newSpeed, 1.02), 1.08) }
        }
        return from * factor
    }

    /// Moves the block's target after a heart-rate call. Never slower than
    /// the walk floor (that's a walk break) or past 35% faster than the plan.
    /// Every ease-off or pick-up moves it at least 2% from the target on
    /// screen, so what the coach says always shows as a new number (tempo
    /// reps included: their ceiling guard eases the rep's target too).
    private mutating func adjust(for call: PlanRunHRCall, segment: PlanRunSegment, clock: Double) {
        guard let plan = segment.quotedPace ?? pace else { return }
        let floorPace = Self.walkFloorPace(plan: plan)
        let current = adjustedPace ?? plan
        let now = [pace, adjustedPace].compactMap { $0 }
        var next: Double?
        switch call {
        case .high:
            next = min(max(proposedSlower(plan: plan) ?? plan * 1.04, current * 1.02), floorPace)
        case .rising:
            // Half a step: it's still under the ceiling.
            let from = now.max() ?? plan
            next = min(max(from, current) * 1.02, floorPace)
        case .low:
            next = min(now.min() ?? plan, current) / 1.04
        case .unwind(let bpm):
            // Well under the middle: straight back to the plan; else a step.
            let mid = Self.zoneMiddle(segment) ?? Double(bpm)
            let stepped = (adjustedPace ?? plan) / 1.04
            next = Double(bpm) <= mid - 3 || stepped <= plan * 1.01 ? nil : stepped
        case .walk(_, let resume):
            walkResumeUnder = resume
            lastMoveClock = clock
            return
        case .runAgain:
            walkResumeUnder = nil
            lowHalfSince = nil
            next = min(Self.runAgainPace(plan: plan), floorPace)
        case .climbStart, .climbStep:
            // The climb sets its own targets (`climbCall`).
            return
        }
        if let n = next {
            adjustedPace = min(max(n, plan / 1.35), floorPace)
            if let a = adjustedPace, abs(a - plan) / plan < 0.01 { adjustedPace = nil }
        } else {
            adjustedPace = nil
        }
        lastMoveClock = clock
    }

    private func paceCall(_ status: PlanRunStatus, clock: Double) -> PlanRunPaceCall? {
        let segment = status.segment
        // Scored on heart rate with a heart rate: it alone decides faster or
        // slower (`heartRateCall`), so pace never argues with it.
        if heartRate != nil, segment.scoreBy == "hr" { return nil }
        // A stride's own band (±4%) is the score; the voice stays out of it.
        if segment.isStride { return nil }
        guard let call = PlanRunPaceCall.judge(pace: pace, segment: segment, adjusted: adjustedPace) else { return nil }
        let gap: Double = segment.isWork ? (fewerCues ? 60 : 30) : (fewerCues ? 180 : 75)
        guard paceCuesThisSegment < (fewerCues ? 2 : 3), clock - lastPaceCueClock >= gap else { return nil }
        switch call {
        case .onTarget:
            // Only worth saying right after a correction landed.
            guard !fewerCues, let previous = lastPaceCall, previous != .onTarget else { return nil }
        case .fast:
            guard status.segmentSeconds >= 20 else { return nil }
        case .slow:
            guard status.segmentSeconds >= (segment.isWork ? 30 : 60) else { return nil }
            // Heart rate governs: easy runs over 45 minutes and HR-scored
            // easy blocks let the pace slow.
            if heartRate != nil, day.holdsHeartRate || segment.scoreBy == "hr" { return nil }
            if day.isEasyDay, clock > 45 * 60 { return nil }
        }
        return call
    }
}

/// "1:40", "1:02:10". Plan clocks, for both platforms.
enum PlanRunFormat {
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
}

// MARK: - Phone run ⇄ Watch (mirrored workout session)

/// What the iPhone and the Watch say to each other over a MIRRORED
/// `HKWorkoutSession` (`sendToRemoteWorkoutSession(data:)`, iOS 17 /
/// watchOS 10) while a run the iPhone records is live. The phone started
/// the Watch's session (`startWatchApp(with:)`); the Watch's session is
/// the heart-rate source and the wrist's plan screen, and it DISCARDS its
/// own workout at the end: the phone's workout is the one saved.
///
/// Lives here because both targets compile this file. JSON, Foundation
/// only. Add cases and fields (Optional), never rename: a phone and a
/// Watch on different builds must still read what they know, and an
/// unknown case simply fails to decode and is ignored.
enum WorkoutMirrorMessage: Codable, Equatable {
    /// Watch → phone: the latest heart rate and when the Watch measured it.
    case heartRate(bpm: Double, at: Date)
    /// Watch → phone, indoor runs: the Watch's step distance (miles) since
    /// its session began, as of `at`. Never saved on the Watch; the phone
    /// blends it with its own pedometer (`IndoorMotionFusion`). An older
    /// phone can't decode it and drops it.
    case motion(miles: Double, at: Date)
    /// Watch → phone: the Watch session's measured active energy (kcal)
    /// since it began, as of `at`. The phone writes this as the workout's
    /// calories (`WorkoutEnergyEstimate`); an older phone drops it.
    case energy(kcal: Double, at: Date)
    /// Phone → Watch: the run as the phone measures it (every 2 s, and at
    /// once when the plan coach fires an event).
    case run(WorkoutMirrorRun)
    /// Either way: the runner ended the run on this device. The Watch
    /// ends its session and discards it; the phone ends and saves its run.
    case ended

    var encoded: Data? { try? JSONEncoder().encode(self) }

    static func decode(_ data: Data) -> WorkoutMirrorMessage? {
        try? JSONDecoder().decode(WorkoutMirrorMessage.self, from: data)
    }
}

/// One phone → Watch update. The phone owns distance (GPS, pedometer or
/// treadmill) and the plan coach; the Watch only mirrors them.
struct WorkoutMirrorRun: Codable, Equatable {
    /// When the phone sent it: events in a batch the Watch got late (it was
    /// suspended) are shown, never tapped.
    var at: Date
    /// This run's distance, miles.
    var miles: Double
    /// Wall time minus manual pauses (the plan's clock).
    var elapsed: Double
    var paused: Bool
    /// The plan day (`PlanRunDay.date`), nil for a run without a plan.
    var planDate: String?
    /// Where the run is in the plan: segment index, the segment itself
    /// (kind, targets, HR band), its elapsed and remaining, the rep count.
    var status: PlanRunStatus?
    /// The coach's smoothed pace (or the belt's), seconds per mile.
    var pace: Double?
    /// The plan coach's events since the last update: the Watch taps and
    /// shows its own few words for each (`WatchWorkoutManager.cue`).
    var events: [PlanRunEvent]
    /// The coach's moved target after a heart-rate call (s/mi); nil = the
    /// plan's. Optional and last: an older Watch ignores it.
    var adjustedPace: Double? = nil
    /// A paired treadmill feeds this run: the wrist shows belt speed as the
    /// target, like the phone. Optional and last, like `adjustedPace`.
    var onTreadmill: Bool? = nil
    /// The belt's speed, mph, 0.1 (`PlanRunCoachV2.beltMph`).
    var beltMph: Double? = nil
    /// Seconds left on the up-next countdown (`PlanRunCoachEngine.countdownLeft`),
    /// so the wrist shows the phone's number; nil = none. Optional and last.
    var countdown: Double? = nil
    /// A walk break the coach called: run again under this bpm. Optional, last.
    var walkResumeUnder: Int? = nil
}

#if os(watchOS)
/// The plan days the iPhone last pushed. Watch-only; fed by
/// `MADWatchBridge.apply` from a full app context, persisted by the system
/// (`receivedApplicationContext`, re-applied at launch).
final class WatchPlanRunStore: ObservableObject {
    static let shared = WatchPlanRunStore()

    @Published private(set) var days: [PlanRunDay] = []

    /// Today's session, when one was pushed (read at render time, so it
    /// rolls over at midnight without a new push).
    var today: PlanRunDay? {
        days.first { $0.isForToday && !$0.segments.isEmpty }
    }

    /// Called on the main thread from `MADWatchBridge.apply`.
    func apply(json: String?) {
        let fresh = PlanRunDay.decodeDays(json)
        if fresh != days { days = fresh }
    }
}
#endif
