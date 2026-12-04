import Foundation
import HealthKit

/// Body mass and sex for `WorkoutEnergyEstimate`, read from Health only when
/// the user ALREADY allows it. Neither type is in the app's authorization
/// request (asking for weight just to show a walk's calories isn't worth the
/// prompt; see `healthKitReadTypes`), so on most phones both reads come back
/// empty and the estimate uses the typical adult. A denied or unasked read is
/// indistinguishable from "no data" and is never an error here.
///
/// Loaded when a workout starts (`preload()`), read synchronously at the
/// finish, where the energy is decided.
@MainActor
final class CalorieInputs {
    static let shared = CalorieInputs()

    private(set) var bodyMassKilograms: Double?
    private(set) var sex: HKBiologicalSex?

    private var loadedAt: Date?

    private init() {}

    func preload() {
        if let loadedAt, Date().timeIntervalSince(loadedAt) < 6 * 3600 { return }
        loadedAt = Date()
        let store = HealthKitManager.shared.healthStore
        if let value = try? store.biologicalSex().biologicalSex, value == .male || value == .female {
            sex = value
        }
        guard let massType = HKQuantityType.quantityType(forIdentifier: .bodyMass) else { return }
        let newest = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        let query = HKSampleQuery(sampleType: massType, predicate: nil, limit: 1, sortDescriptors: [newest]) { _, samples, _ in
            guard let sample = (samples as? [HKQuantitySample])?.first else { return }
            let kg = sample.quantity.doubleValue(for: .gramUnit(with: .kilo))
            Task { @MainActor in
                if kg > 20, kg < 400 { CalorieInputs.shared.bodyMassKilograms = kg }
            }
        }
        store.execute(query)
    }

    /// Age in years from the Run Plans profile (its date-of-birth read).
    var ageYears: Double? {
        RunFitnessAnalyzer.shared.profile?.age.map(Double.init)
    }

    /// VO₂max stand-in: the plan's VDOT (Daniels' effective VO₂max).
    var vo2max: Double? {
        RunFitnessAnalyzer.shared.profile?.vdot
    }
}
