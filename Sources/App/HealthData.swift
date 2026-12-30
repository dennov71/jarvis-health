import Foundation
import HealthKit

final class HealthData: Sendable {
    private let store = HKHealthStore()
    private let sleep = HKCategoryType(.sleepAnalysis)
    private let hrv = HKQuantityType(.heartRateVariabilitySDNN)
    private let restingPulse = HKQuantityType(.restingHeartRate)
    private let pulse = HKQuantityType(.heartRate)
    private let activeEnergy = HKQuantityType(.activeEnergyBurned)
    private let workout = HKWorkoutType.workoutType()
    private let bodyTemperature = HKQuantityType(.bodyTemperature)
    private let wristTemperature = HKQuantityType(.appleSleepingWristTemperature)

    private var types: Set<HKSampleType> { [sleep, hrv, restingPulse, pulse, activeEnergy, workout, wristTemperature, bodyTemperature] }

    func authorize() async throws {
        try await store.requestAuthorization(toShare: [], read: types)
    }

    func shouldRequestAuthorization() async throws -> Bool {
        try await store.statusForAuthorizationRequest(toShare: [], read: types) == .shouldRequest
    }

    func saveBodyTemperature(_ value: Double, at date: Date) async throws {
        if store.authorizationStatus(for: bodyTemperature) == .notDetermined {
            try await store.requestAuthorization(toShare: [bodyTemperature], read: [bodyTemperature])
        }
        guard store.authorizationStatus(for: bodyTemperature) == .sharingAuthorized else {
            throw BodyTemperatureError.writeAccess
        }
        let quantity = HKQuantity(unit: .degreeCelsius(), doubleValue: value)
        let sample = HKQuantitySample(type: bodyTemperature, quantity: quantity, start: date, end: date,
                                      metadata: [HKMetadataKeyWasUserEntered: true])
        try await store.save(sample)
    }

    func load(at now: Date) async throws -> HealthInput {
        let history = Calendar.current.date(byAdding: .day, value: -50, to: now) ?? now
        let recent = Calendar.current.date(byAdding: .day, value: -8, to: now) ?? now
        let sleepPredicate = HKQuery.predicateForSamples(withStart: history, end: now, options: [.strictEndDate])
        let sleepQuery = HKSampleQueryDescriptor(predicates: [.categorySample(type: sleep, predicate: sleepPredicate)], sortDescriptors: [])
        let bpm = HKUnit.count().unitDivided(by: .minute())

        async let nights = sleepQuery.result(for: store)
        async let variability = readings(hrv, .secondUnit(with: .milli), from: history, to: now)
        async let resting = readings(restingPulse, bpm, from: history, to: now)
        async let latest = readings(pulse, bpm, from: now.addingTimeInterval(-24 * 3600), to: now, limit: 1)
        async let activity = calories(from: recent, to: now)
        async let body = try? readings(bodyTemperature, .degreeCelsius(), from: history, to: now, limit: 1)
        async let temperature = try? readings(wristTemperature, .degreeCelsius(), from: history, to: now)
        let workoutPredicate = HKQuery.predicateForSamples(withStart: recent, end: now, options: [])
        let workoutQuery = HKSampleQueryDescriptor(predicates: [.workout(workoutPredicate)], sortDescriptors: [])
        async let workouts = workoutQuery.result(for: store)

        return try await HealthInput(sleep: nights.compactMap { sample in
            guard let stage = HKCategoryValueSleepAnalysis(rawValue: sample.value),
                  sample.endDate > sample.startDate else { return nil }
            let interval = DateInterval(start: sample.startDate, end: sample.endDate)
            switch stage {
            case .asleepCore: return SleepSample(interval: interval, stage: .core)
            case .asleepDeep: return SleepSample(interval: interval, stage: .deep)
            case .asleepREM: return SleepSample(interval: interval, stage: .rem)
            case .asleepUnspecified: return SleepSample(interval: interval, stage: .unspecified)
            default: return nil
            }
        }, hrv: variability, restingPulse: resting, pulse: latest, activity: activity, workouts: workouts.compactMap { sample in
            sample.endDate > sample.startDate ? DateInterval(start: sample.startDate, end: sample.endDate) : nil
        }, wristTemperature: temperature ?? [], bodyTemperature: body?.first)
    }

    func observe(_ update: @escaping @Sendable () async -> Void) {
        for type in [sleep as HKSampleType, hrv, restingPulse, activeEnergy, workout, wristTemperature, bodyTemperature] {
            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, complete, error in
                guard error == nil else {
                    complete()
                    return
                }
                Task {
                    await update()
                    complete()
                }
            }
            store.execute(query)
        }
    }

    func enableBackgroundDelivery() async {
        for type in [sleep as HKSampleType, hrv, restingPulse, activeEnergy, workout, wristTemperature, bodyTemperature] {
            do {
                try await store.enableBackgroundDelivery(for: type, frequency: .hourly)
            } catch {
                #if !targetEnvironment(simulator)
                NSLog("Jarvis Health: background delivery failed for %@ (%@)", type.identifier, error.localizedDescription)
                #endif
            }
        }
    }

    private func readings(_ type: HKQuantityType, _ unit: HKUnit, from: Date, to: Date, limit: Int? = nil) async throws -> [Reading] {
        let predicate = HKQuery.predicateForSamples(withStart: from, end: to, options: [.strictEndDate])
        let query = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: limit
        )
        return try await query.result(for: store).compactMap { sample in
            let value = sample.quantity.doubleValue(for: unit)
            return value.isFinite && value > 0 ? Reading(date: sample.endDate, value: value) : nil
        }
    }

    private func calories(from: Date, to: Date) async throws -> [Reading] {
        let predicate = HKQuery.predicateForSamples(withStart: from, end: to, options: [.strictEndDate])
        let query = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: activeEnergy, predicate: predicate),
            options: .cumulativeSum, anchorDate: Calendar.current.startOfDay(for: to),
            intervalComponents: DateComponents(minute: 15)
        )
        let results = try await query.result(for: store)
        return results.statistics().compactMap { bucket in
            guard bucket.endDate > from, bucket.startDate < to,
                  let value = bucket.sumQuantity()?.doubleValue(for: .kilocalorie()),
                  value.isFinite, value >= 0 else { return nil }
            return Reading(date: min(bucket.endDate, to), value: value)
        }
    }
}

private enum BodyTemperatureError: LocalizedError {
    case writeAccess

    var errorDescription: String? {
        "Разреши Jarvis Health записывать температуру тела в приложении «Здоровье» на iPhone."
    }
}
