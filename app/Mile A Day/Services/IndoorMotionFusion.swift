import Foundation

/// Indoor distance from two step counters at once: this iPhone's pedometer
/// and, on a run the phone records with a Watch on the wrist
/// (`WatchWorkoutLink`), the Watch's (`WorkoutMirrorMessage.motion`).
///
/// Each device only measures what it feels. A phone resting on a treadmill's
/// console counts nothing while the Watch counts every stride; an arm resting
/// on a desk counts nothing while the phone in a pocket counts the desk walk.
/// So the run is cut into 10-second windows and each window is credited ONCE,
/// from one device:
///   - only one device moved → that one;
///   - both moved and agree (within about a third) → the Watch, whose stride
///     is calibrated by the wrist's own outdoor GPS runs;
///   - both moved and disagree → the larger: the smaller one was missing the
///     motion (hand on a rail, phone bouncing on a shelf).
/// Never the sum, so the same strides are never counted twice, and nothing
/// here writes to Health: the phone's workout is the only copy.
///
/// Both feeds are cumulative odometers stamped with the time they're true
/// for. Windows settle `settleDelay` behind now, because a locked phone's
/// pedometer only answers the 10-second poll and the Watch's messages can
/// lag; data that turns up later than that for a settled window is dropped,
/// never credited twice. Until a window settles, the larger of the two
/// unsettled spans is shown (`total`), and the caller's ratchet keeps the
/// number from ever ticking back.
///
/// Without a Watch nothing settles and the total is the phone's own odometer,
/// exactly as before the Watch could help.
struct IndoorMotionFusion {
    struct Sample: Equatable {
        let at: Date
        let miles: Double
    }

    enum Source {
        case phone, watch
    }

    static let window: TimeInterval = 10
    static let settleDelay: TimeInterval = 30
    /// Below this pace a device isn't feeling the motion (about 0.6 mph).
    static let movingMph: Double = 0.6
    /// No one moves faster on foot indoors: caps a window's credit (a burst
    /// of late data must not land as one huge stride).
    static let maxMph: Double = 15
    /// Both moved: the Watch wins if it reads between these fractions of the phone.
    static let agreeLow: Double = 0.75
    static let agreeHigh: Double = 1.33

    private var phone: [Sample]
    private var watch: [Sample] = []
    /// A reconnected Watch session's odometer restarts at zero.
    private var watchOffset: Double = 0
    private var lastWatchRaw: Double?

    private(set) var settledAt: Date
    private(set) var settledMiles: Double = 0
    /// Settled miles credited from each device (the saved distance source).
    private(set) var phoneCredited: Double = 0
    private(set) var watchCredited: Double = 0

    init(start: Date) {
        settledAt = start
        phone = [Sample(at: start, miles: 0)]
    }

    var hasWatch: Bool { !watch.isEmpty }

    /// Which device measured most of the settled distance.
    var mainSource: Source { watchCredited > phoneCredited ? .watch : .phone }

    // MARK: Feeds

    /// The phone's pedometer: miles since `start`, true as of `at`.
    mutating func addPhone(miles: Double, at: Date) {
        Self.insert(Sample(at: at, miles: miles), into: &phone)
        // Phone only, the newest reading is all that's read.
        if !hasWatch, phone.count > 2 { phone.removeFirst(phone.count - 2) }
    }

    /// The Watch's odometer since its own session began, as of `at`.
    mutating func addWatch(miles raw: Double, at: Date) {
        guard raw.isFinite, raw >= 0 else { return }
        if let last = lastWatchRaw, raw < last - 0.005 {
            // A new Watch session (it reconnected): carry on from where the
            // old one stopped.
            watchOffset += last
        }
        lastWatchRaw = raw
        if watch.isEmpty {
            // The Watch joins: everything so far was the phone's. Windows
            // start here.
            let start = max(settledAt, min(at, phone.last?.at ?? at))
            let sofar = Self.value(phone, at: start)
            phoneCredited += max(0, sofar - settledMiles)
            settledMiles = max(settledMiles, sofar)
            settledAt = start
        }
        Self.insert(Sample(at: at, miles: raw + watchOffset), into: &watch)
    }

    // MARK: Settling

    /// Credits every whole window that ended `settleDelay` or more ago.
    mutating func settle(now: Date) {
        // Phone only: nothing to choose between, so never settle and never
        // drop a late batch (the total is simply the phone's odometer).
        guard hasWatch else { return }
        let horizon = now.addingTimeInterval(-Self.settleDelay)
        while settledAt.addingTimeInterval(Self.window) <= horizon {
            let end = settledAt.addingTimeInterval(Self.window)
            let (miles, source) = choose(from: settledAt, to: end)
            settledMiles += miles
            switch source {
            case .phone: phoneCredited += miles
            case .watch: watchCredited += miles
            }
            settledAt = end
        }
        trim()
    }

    /// Settled miles plus the larger device's span since then.
    func total() -> Double {
        guard hasWatch else { return phone.last?.miles ?? 0 }
        let p = max(0, (phone.last?.miles ?? 0) - Self.value(phone, at: settledAt))
        var span = p
        if let w = watchSpan(from: settledAt, to: watch.last?.at ?? settledAt) { span = max(span, w) }
        let cap = Self.maxMph / 3600 * max(0, (latest ?? settledAt).timeIntervalSince(settledAt))
        return settledMiles + min(span, cap)
    }

    private var latest: Date? {
        [phone.last?.at, watch.last?.at].compactMap { $0 }.max()
    }

    private func choose(from start: Date, to end: Date) -> (Double, Source) {
        let seconds = end.timeIntervalSince(start)
        let cap = Self.maxMph / 3600 * seconds
        let p = min(cap, max(0, Self.value(phone, at: end) - Self.value(phone, at: start)))
        guard let rawW = watchSpan(from: start, to: end) else { return (p, .phone) }
        let w = min(cap, rawW)
        let moving = Self.movingMph / 3600 * seconds
        switch (p >= moving, w >= moving) {
        case (true, false): return (p, .phone)
        case (false, true): return (w, .watch)
        case (true, true):
            if w >= p * Self.agreeLow, w <= p * Self.agreeHigh { return (w, .watch) }
            return w > p ? (w, .watch) : (p, .phone)
        case (false, false):
            return w > p ? (w, .watch) : (p, .phone)
        }
    }

    /// The Watch's miles over a span, nil while it hadn't reported yet (its
    /// first sample is its zero: nothing before it is known).
    private func watchSpan(from start: Date, to end: Date) -> Double? {
        guard let first = watch.first, end > first.at else { return nil }
        let from = max(start, first.at)
        return max(0, Self.value(watch, at: end) - Self.value(watch, at: from))
    }

    /// Drops samples no window can read again (keeps one before `settledAt`).
    private mutating func trim() {
        if let i = phone.lastIndex(where: { $0.at <= settledAt }), i > 0 { phone.removeFirst(i) }
        if let i = watch.lastIndex(where: { $0.at <= settledAt }), i > 0 { watch.removeFirst(i) }
    }

    // MARK: Series

    /// Keeps a series ordered by time and never decreasing: an odometer
    /// can't run backwards, so a lower late reading is lifted to its
    /// neighbour before it.
    private static func insert(_ sample: Sample, into series: inout [Sample]) {
        guard sample.miles.isFinite else { return }
        let index = series.firstIndex(where: { $0.at > sample.at }) ?? series.count
        let floor = index > 0 ? series[index - 1].miles : 0
        series.insert(Sample(at: sample.at, miles: max(sample.miles, floor)), at: index)
        var i = index + 1
        while i < series.count, series[i].miles < series[i - 1].miles {
            series[i] = Sample(at: series[i].at, miles: series[i - 1].miles)
            i += 1
        }
    }

    /// The odometer at `t`: linear between readings, held after the last one
    /// (no reading = no movement seen yet), the first reading before it.
    static func value(_ series: [Sample], at t: Date) -> Double {
        guard let first = series.first else { return 0 }
        if t <= first.at { return first.miles }
        guard let after = series.firstIndex(where: { $0.at >= t }) else { return series.last!.miles }
        let b = series[after]
        let a = series[after - 1]
        let span = b.at.timeIntervalSince(a.at)
        guard span > 0 else { return b.miles }
        return a.miles + (b.miles - a.miles) * (t.timeIntervalSince(a.at) / span)
    }
}
