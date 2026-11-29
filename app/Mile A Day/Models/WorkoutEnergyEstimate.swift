import Foundation
import HealthKit

/// Active energy for a phone-tracked workout.
///
/// `HKWorkoutBuilder` computes nothing on its own — it only aggregates the
/// samples handed to it, and the tracker hands it distance. (The Watch gets
/// real calories because `HKLiveWorkoutDataSource` collects them from sensors
/// this app doesn't have.) So an in-app walk arrived in Apple Fitness with a
/// blank calorie figure, sitting next to Watch workouts that show one.
///
/// Three sources, best first (`resolve`):
///
/// 1. **The Watch's own measurement.** A run the phone records with the Watch
///    on the wrist (`WatchWorkoutLink`) streams the Watch session's active
///    energy (`WorkoutMirrorMessage.energy`). Apple's number from heart rate,
///    motion and the wrist's calibration is the most accurate there is, so
///    the phone writes THAT figure as its sample, when the Watch covered most
///    of the run.
/// 2. **Heart rate (Keytel et al. 2005, J Sports Sci 23:289).** With an
///    average heart rate and an age: gross kJ/min from HR, weight, age (and
///    VO₂max when known, the more accurate form), minus resting metabolism
///    (≈ 1 kcal/kg/h), since ACTIVE energy excludes it. Sex unknown → the mean
///    of the male and female equations.
/// 3. **Gait (ACSM level-ground equations, net of rest).**
///
///        walking   VO₂ = 0.1 · S + 3.5        running   VO₂ = 0.2 · S + 3.5
///
///    At 5 kcal per litre of O₂ the speed term cancels against duration:
///    `kcal = 0.005 · c · metres · kg` (c = 0.1 walking, 0.2 running). The
///    equation is chosen by GAIT, not speed: a run costs about the same per
///    mile at any speed (Margaria 1963; ~1 kcal/kg/km), so a 4 mph jog is
///    costed as running. (The old speed blend costed it as ~70% walking, and
///    David's Nov 28 run read 178 kcal against Apple's ~386 for a similar one.)
///    Walks keep the speed blend only inside the 3.7-5.0 mph gap, where a fast
///    walk is honestly neither.
///
/// No double counting: the phone writes exactly ONE active-energy sample per
/// workout, in the same `add` batch as distance (never a second call, which
/// could cost the walk its distance). When the Watch was on the run its own
/// samples also land in Health for the same minutes, as Watch samples always
/// do; Health's totals (Move ring, Active Energy) de-duplicate overlapping
/// samples by source priority, and the workout's own total is only the
/// phone's single sample, so nothing is summed twice. Copying the Watch's
/// samples into the workout instead would put the same calories in Health
/// twice under two sources, and the workout's totals are fixed at finish, so
/// linking them afterwards (`add(_:to:)`) wouldn't change the number Fitness
/// shows anyway. Heart rate needs no linking either: Fitness already draws a
/// phone workout's heart-rate graph from the Watch's samples in its time
/// window (seen on David's Nov 28 run), and linking would need heart-rate
/// SHARE permission, a new prompt for every install.
enum WorkoutEnergyEstimate {
    enum Gait: String, Codable {
        case walking, running
    }

    enum Method: String, Codable {
        case watch, heartRate = "heart_rate", gait
    }

    struct Inputs {
        var meters: Double
        /// Pause-excluded (the tracker's `recapDuration`).
        var activeSeconds: TimeInterval
        var gait: Gait?
        var bodyMassKilograms: Double?
        var ageYears: Double?
        var sex: HKBiologicalSex?
        /// Time-weighted average bpm over the run.
        var averageHeartRate: Double?
        /// mL/kg/min (HealthKit vo2Max, else the plan's VDOT, which Daniels
        /// defines as an effective VO₂max).
        var vo2max: Double?
        /// The Watch session's measured active energy for this run.
        var watchKilocalories: Double?
        /// Seconds of the run the Watch's energy covers.
        var watchCoverageSeconds: TimeInterval = 0
    }

    struct Result: Equatable {
        let kilocalories: Double
        let method: Method
        /// Body mass was the 155 lb fallback (the recap says so once).
        let usedFallbackMass: Bool
    }

    /// ACSM's two equations are each invalid inside the gap between them
    /// (walking holds to ~3.7 mph, running from ~5.0 mph). For a WALK the
    /// blend across it stands: a 4.5 mph power walk is honestly neither.
    private static let walkingCeilingMetersPerMinute = 99.2   // 3.7 mph
    private static let runningFloorMetersPerMinute = 134.1    // 5.0 mph

    /// Health holds no weight for plenty of people — it is part of no required
    /// setup — and a walk showing no calories at all is worse than one showing
    /// a typical-adult estimate. 70.3 kg is 155 lb.
    static let fallbackBodyMassKilograms = 70.3

    /// A cadence this high is running whatever the speed (walking tops out
    /// around 130-135 spm; running starts near 140-150).
    static let runningCadenceSpm = 140.0

    /// The gait for an activity type, cadence winning when it's known.
    static func gait(for activity: HKWorkoutActivityType?, cadenceSpm: Double? = nil) -> Gait? {
        if let cadenceSpm, cadenceSpm >= runningCadenceSpm { return .running }
        switch activity {
        case .running?: return .running
        case .walking?, .hiking?: return .walking
        default: return nil
        }
    }

    /// The best estimate the inputs allow, or nil when there is nothing to
    /// base one on.
    static func resolve(_ inputs: Inputs) -> Result? {
        guard inputs.meters > 0, inputs.activeSeconds > 0,
              inputs.meters.isFinite, inputs.activeSeconds.isFinite else { return nil }
        let mass = inputs.bodyMassKilograms.flatMap { $0 > 20 && $0 < 400 ? $0 : nil }
        let kilograms = mass ?? fallbackBodyMassKilograms
        let fallback = mass == nil
        let gaitValue = gaitKilocalories(meters: inputs.meters, activeSeconds: inputs.activeSeconds,
                                         kilograms: kilograms, gait: inputs.gait)

        // 1. The Watch, when it covered at least 85% of the run and the
        //    figure is plausible against the gait estimate (a Watch that
        //    joined late or dropped out undercounts; a glitch overcounts).
        if let watch = inputs.watchKilocalories, watch.isFinite, watch > 0,
           inputs.watchCoverageSeconds >= 0.85 * inputs.activeSeconds,
           watch >= 0.4 * gaitValue, watch <= 2.5 * gaitValue {
            return Result(kilocalories: watch, method: .watch, usedFallbackMass: false)
        }

        // 2. Heart rate.
        if let hr = inputs.averageHeartRate, hr >= 80, hr <= 220,
           let age = inputs.ageYears, age >= 12, age <= 100,
           let keytel = keytelKilocalories(heartRate: hr, kilograms: kilograms, age: age,
                                           sex: inputs.sex, vo2max: inputs.vo2max,
                                           minutes: inputs.activeSeconds / 60) {
            // Keytel's error is ±15-20% per person; keep it within a sane
            // band of the movement cost so one bad HR stream can't triple it.
            let bounded = min(max(keytel, 0.75 * gaitValue), 1.6 * gaitValue)
            if bounded.isFinite, bounded > 0 {
                return Result(kilocalories: bounded, method: .heartRate, usedFallbackMass: fallback)
            }
        }

        // 3. Gait.
        guard gaitValue.isFinite, gaitValue > 0 else { return nil }
        return Result(kilocalories: gaitValue, method: .gait, usedFallbackMass: fallback)
    }

    /// Active kilocalories from movement alone, or nil when there is nothing
    /// to base one on. `gait` nil (a workout of unknown type) keeps the speed
    /// blend.
    static func activeKilocalories(
        meters: Double,
        activeSeconds: TimeInterval,
        bodyMassKilograms: Double?,
        gait: Gait? = nil
    ) -> Double? {
        guard meters > 0, activeSeconds > 0 else { return nil }
        let kilograms = bodyMassKilograms.map { $0 > 0 ? $0 : fallbackBodyMassKilograms }
            ?? fallbackBodyMassKilograms
        return gaitKilocalories(meters: meters, activeSeconds: activeSeconds, kilograms: kilograms, gait: gait)
    }

    private static func gaitKilocalories(meters: Double, activeSeconds: TimeInterval,
                                         kilograms: Double, gait: Gait?) -> Double {
        let coefficient: Double
        if gait == .running {
            coefficient = 0.2
        } else {
            let metersPerMinute = meters / (activeSeconds / 60)
            let gapPosition = (metersPerMinute - walkingCeilingMetersPerMinute)
                / (runningFloorMetersPerMinute - walkingCeilingMetersPerMinute)
            coefficient = 0.1 + 0.1 * min(max(gapPosition, 0), 1)
        }
        return 0.005 * coefficient * meters * kilograms
    }

    /// Keytel 2005, net of rest. kJ/min → kcal/min (÷ 4.184).
    ///   with VO₂max  M: −95.7735 + 0.634·HR + 0.404·VO₂max + 0.394·W + 0.271·A
    ///                F: −59.3954 + 0.450·HR + 0.380·VO₂max + 0.103·W + 0.274·A
    ///   without      M: −55.0969 + 0.6309·HR + 0.1988·W + 0.2017·A
    ///                F: −20.4022 + 0.4472·HR − 0.1263·W + 0.0740·A
    static func keytelKilocalories(heartRate hr: Double, kilograms w: Double, age a: Double,
                                   sex: HKBiologicalSex?, vo2max: Double?, minutes: Double) -> Double? {
        guard minutes > 0 else { return nil }
        let male: Double
        let female: Double
        if let v = vo2max, v >= 15, v <= 90 {
            male = (-95.7735 + 0.634 * hr + 0.404 * v + 0.394 * w + 0.271 * a) / 4.184
            female = (-59.3954 + 0.45 * hr + 0.380 * v + 0.103 * w + 0.274 * a) / 4.184
        } else {
            male = (-55.0969 + 0.6309 * hr + 0.1988 * w + 0.2017 * a) / 4.184
            female = (-20.4022 + 0.4472 * hr - 0.1263 * w + 0.0740 * a) / 4.184
        }
        let gross: Double
        switch sex {
        case .male?: gross = male
        case .female?: gross = female
        default: gross = (male + female) / 2
        }
        // Resting metabolism (~1 kcal/kg/h) is basal, not active.
        let net = (gross - w / 60) * minutes
        return net.isFinite && net > 0 ? net : nil
    }

    /// The sample to hand `HKWorkoutBuilder`, spanning the whole workout the
    /// way the distance sample does. One sample, not one per pause segment:
    /// the builder sums them either way, and Apple Fitness reads the total.
    static func sample(kilocalories: Double?, start: Date, end: Date) -> HKQuantitySample? {
        guard end > start,
              let energyType = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned),
              let kilocalories,
              kilocalories > 0,
              // The sample shares an `add` batch with distance, and a batch is
              // rejected as a unit — so a NaN or infinity reaching HealthKit
              // would cost the walk its distance, not just its calories.
              kilocalories.isFinite
        else { return nil }

        return HKQuantitySample(
            type: energyType,
            quantity: HKQuantity(unit: .kilocalorie(), doubleValue: kilocalories),
            start: start,
            end: end
        )
    }

    /// Movement-only sample (the staged re-save of an older build's walk).
    static func sample(
        meters: Double,
        activeSeconds: TimeInterval,
        bodyMassKilograms: Double?,
        gait: Gait? = nil,
        start: Date,
        end: Date
    ) -> HKQuantitySample? {
        sample(kilocalories: activeKilocalories(meters: meters, activeSeconds: activeSeconds,
                                                bodyMassKilograms: bodyMassKilograms, gait: gait),
               start: start, end: end)
    }

    // MARK: The recap's one-time weight note

    private static let fallbackNoteKey = "workoutEnergyFallbackMassPending"
    private static let fallbackNoteShownKey = "workoutEnergyFallbackMassNoteShown"

    /// The workout just saved used the 155 lb fallback (set at the finish).
    static func noteFallbackMass(_ used: Bool) {
        UserDefaults.standard.set(used, forKey: fallbackNoteKey)
    }

    /// True once: the last save used the fallback and the note was never shown.
    static var shouldShowFallbackMassNote: Bool {
        UserDefaults.standard.bool(forKey: fallbackNoteKey)
            && !UserDefaults.standard.bool(forKey: fallbackNoteShownKey)
    }

    static func markFallbackMassNoteShown() {
        UserDefaults.standard.set(true, forKey: fallbackNoteShownKey)
    }
}
