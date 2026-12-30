import Foundation

struct Reading {
    let date: Date
    let value: Double
}

struct SleepSample {
    let interval: DateInterval
    let stage: SleepStage
}

enum SleepStage: String, CaseIterable {
    case deep, core, rem, unspecified
}

struct Night {
    let start: Date
    let end: Date
    let stages: [SleepStage: TimeInterval]
    var hours: Double { stages.values.reduce(0, +) / 3600 }
}

struct EnergyPoint: Identifiable {
    let date: Date
    let score: Int
    var id: Date { date }
}

struct MorningFactor: Identifiable {
    enum Kind {
        case sleep, hrv, restingPulse
    }

    let kind: Kind
    let value: Double?
    let reference: Double?
    let score: Double?
    let weight: Double

    var id: Kind { kind }
}

struct DaySummary {
    let night: Night
    let nightsForBaseline: Int
    let workoutMinutes: Double?
    let hrv: Double?
    let restingPulse: Double?
    let recovery: Int?
    let morningEnergy: Int?
    let energy: Int?
    let activityCalories: Double?
    let morningFactors: [MorningFactor]
    let awakeHours: Double
    let awakeLoss: Int?
    let activityLoss: Int?
}

struct WristTemperature {
    static let minimumBaselineNights = 7

    let latest: Reading
    let baselineNights: Int
    let deviation: Double?
    let elevatedForTwoNights: Bool
}

struct Report {
    let days: [DaySummary]
    let today: DaySummary?
    let curve: [EnergyPoint]
    let stress: Int?
    let wristTemperature: WristTemperature?
    let bodyTemperature: Reading?
    let latestPulse: Reading?
    let updated: Date
    let demo: Bool
}

struct HealthInput {
    var sleep: [SleepSample] = []
    var hrv: [Reading] = []
    var restingPulse: [Reading] = []
    var pulse: [Reading] = []
    var activity: [Reading] = []
    var workouts: [DateInterval] = []
    var wristTemperature: [Reading] = []
    var bodyTemperature: Reading?
}

enum Energy {
    static let minimumNights = 7
    static func report(_ data: HealthInput, now: Date, demo: Bool = false) -> Report {
        let calendar = Calendar.current
        let nights = consolidateSleep(data.sleep).filter { $0.end <= now }
        let nightsWithReadings = nights.map { night in
            let hrv = median(data.hrv.filter { $0.date >= night.start && $0.date <= night.end }.map(\.value))
            let day = calendar.startOfDay(for: night.end)
            let nextDay = calendar.date(byAdding: .day, value: 1, to: day) ?? night.end
            let resting = median(data.restingPulse.filter { $0.date >= day && $0.date < nextDay && $0.date <= now }.map(\.value))
            return (night: night, hrv: hrv, resting: resting)
        }
        let summaries = nightsWithReadings.enumerated().map { index, entry in
            let (night, hrv, resting) = entry
            let cutoff = calendar.date(byAdding: .day, value: -42, to: night.end) ?? night.end
            let prior = nightsWithReadings.prefix(index).filter { $0.night.end >= cutoff }
            let recent = index == nights.count - 1
            let nextSleepStart = recent ? night.end.addingTimeInterval(24 * 3600) : nights[index + 1].start
            let end = min(now, nextSleepStart, night.end.addingTimeInterval(24 * 3600))
            let activity = data.activity.filter { $0.date > night.end && $0.date <= end }
            let calories = activity.isEmpty ? nil : activity.map(\.value).reduce(0, +)
            let hrvBaseline = baseline(prior.compactMap(\.hrv))
            let restingBaseline = baseline(prior.compactMap(\.resting))
            // A personal sleep baseline is bounded so that chronically short nights do not score as full recovery.
            let sleepTarget = min(9, max(7, median(prior.map { $0.night.hours }) ?? 8))
            let hrvScore = hrv.flatMap { value in hrvBaseline.map { clamp(78 + 75 * log(value / $0)) } }
            let restingScore = resting.flatMap { value in restingBaseline.map { clamp(78 - 3.5 * (value - $0)) } }
            let factors = [
                MorningFactor(kind: .sleep, value: night.hours, reference: sleepTarget,
                              score: clamp(100 * night.hours / sleepTarget), weight: 0.60),
                MorningFactor(kind: .hrv, value: hrv, reference: hrvBaseline, score: hrvScore, weight: 0.25),
                MorningFactor(kind: .restingPulse, value: resting, reference: restingBaseline,
                              score: restingScore, weight: 0.15)
            ]
            let available = factors.compactMap { factor in factor.score.map { (score: $0, weight: factor.weight) } }
            let nightCount = prior.count + 1
            let recovery = nightCount >= minimumNights
                ? available.reduce(0) { $0 + $1.score * $1.weight } / available.map(\.weight).reduce(0, +)
                : nil
            let morning = recovery.map { Int((18 + 0.82 * $0).rounded()) }
            let awakeOnly = morning.map { charge($0, wake: night.end, at: end, calories: 0) }
            let current = morning.map { charge($0, wake: night.end, at: end, calories: calories ?? 0) }
            let workoutTime = workoutMinutes(data.workouts, from: night.end, to: end)
            return DaySummary(
                night: night, nightsForBaseline: nightCount, workoutMinutes: workoutTime,
                hrv: hrv, restingPulse: resting,
                recovery: recovery.map { Int($0.rounded()) }, morningEnergy: morning,
                energy: current, activityCalories: calories, morningFactors: factors,
                awakeHours: max(0, end.timeIntervalSince(night.end) / 3600),
                awakeLoss: morning.flatMap { start in awakeOnly.map { start - $0 } },
                activityLoss: awakeOnly.flatMap { afterTime in current.map { afterTime - $0 } }
            )
        }
        let today = summaries.last.flatMap { now.timeIntervalSince($0.night.end) < 24 * 3600 ? $0 : nil }
        var curve: [EnergyPoint] = []
        if let today, let morning = today.morningEnergy {
            let wake = today.night.end
            let hours = Int(now.timeIntervalSince(wake) / 3600)
            var dates = (0...hours).map { wake.addingTimeInterval(Double($0) * 3600) }
            if let last = dates.last, now > last { dates.append(now) }
            let activity = data.activity.filter { $0.date > wake }
            curve = dates.map { date in
                let calories = activity.filter { $0.date <= date }.map(\.value).reduce(0, +)
                return EnergyPoint(date: date, score: charge(morning, wake: wake, at: date, calories: calories))
            }
        }
        let recentHRV = data.hrv.filter { $0.date <= now && $0.date > now.addingTimeInterval(-3 * 3600) }.max { $0.date < $1.date }
        let referenceHRV = baseline(nightsWithReadings.filter {
            $0.night.end >= (calendar.date(byAdding: .day, value: -42, to: now) ?? now)
                && !calendar.isDate($0.night.end, inSameDayAs: now)
        }.compactMap(\.hrv))
        let stress = recentHRV.flatMap { reading in
            referenceHRV.map { Int(clamp(45 - 85 * log(reading.value / $0)).rounded()) }
        }
        let historyStart = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)) ?? now
        let history = summaries.filter { $0.night.end >= historyStart }
        return Report(days: history, today: today, curve: curve, stress: stress,
                      wristTemperature: wristTemperature(data.wristTemperature, at: now, calendar: calendar),
                      bodyTemperature: data.bodyTemperature,
                      latestPulse: data.pulse.filter { $0.date <= now }.max { $0.date < $1.date },
                      updated: now, demo: demo)
    }

    private static func wristTemperature(_ readings: [Reading], at now: Date, calendar: Calendar) -> WristTemperature? {
        let byDay = Dictionary(grouping: readings.filter { $0.date <= now && $0.value.isFinite }) {
            calendar.startOfDay(for: $0.date)
        }
        let nights = byDay.values.compactMap { samples -> Reading? in
            guard let date = samples.map(\.date).max(), let value = median(samples.map(\.value)) else { return nil }
            return Reading(date: date, value: value)
        }.sorted { $0.date < $1.date }
        guard let latest = nights.last else { return nil }

        let latestDay = calendar.startOfDay(for: latest.date)
        let windowStart = calendar.date(byAdding: .day, value: -42, to: latestDay) ?? latestDay
        let previousNights = nights.dropLast().filter { $0.date >= windowStart }
        let previous = previousNights.last
        let yesterday = calendar.date(byAdding: .day, value: -1, to: latestDay)
        let consecutive = previous != nil && yesterday == previous.map { calendar.startOfDay(for: $0.date) }
        // Use a common baseline for both readings, leaving both nights out when history permits.
        let useTwoNightComparison = consecutive && previousNights.count > WristTemperature.minimumBaselineNights
        let reference = useTwoNightComparison ? previousNights.dropLast() : previousNights[...]
        let values = reference.map(\.value)
        let baseline = values.count >= WristTemperature.minimumBaselineNights ? median(values) : nil
        let deviation = baseline.map { latest.value - $0 }
        var elevated = false
        if useTwoNightComparison, let baseline, let previous {
            let mad = median(values.map { abs($0 - baseline) }) ?? 0
            let threshold = max(0.5, 3 * 1.4826 * mad)
            elevated = latest.value - baseline >= threshold && previous.value - baseline >= threshold
        }
        return WristTemperature(latest: latest, baselineNights: values.count, deviation: deviation,
                                elevatedForTwoNights: elevated)
    }

    private static func workoutMinutes(_ workouts: [DateInterval], from start: Date, to end: Date) -> Double? {
        let intervals = workouts.sorted { $0.start < $1.start }
        var cursor = start
        var duration = 0.0
        for interval in intervals {
            let from = max(cursor, interval.start)
            let to = min(end, interval.end)
            if to > from {
                duration += to.timeIntervalSince(from)
                cursor = to
            }
        }
        return duration > 0 ? duration / 60 : nil
    }

    private static func charge(_ morning: Int, wake: Date, at date: Date, calories: Double) -> Int {
        let awakeHours = max(0, date.timeIntervalSince(wake) / 3600)
        return Int(clamp(Double(morning) - 2.4 * awakeHours - 0.035 * calories).rounded())
    }

    private static func clamp(_ value: Double) -> Double { min(100, max(0, value)) }

    private static func median(_ values: [Double]) -> Double? {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return nil }
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    private static func baseline(_ values: [Double]) -> Double? {
        values.count >= 3 ? median(values) : nil
    }

    static func consolidateSleep(_ samples: [SleepSample]) -> [Night] {
        let sorted = samples.filter { $0.interval.duration > 0 }.sorted { $0.interval.start < $1.interval.start }
        var groups: [[SleepSample]] = []
        var groupEnd = Date.distantPast
        for sample in sorted {
            if sample.interval.start.timeIntervalSince(groupEnd) > 2 * 3600 {
                groups.append([])
            }
            groups[groups.count - 1].append(sample)
            groupEnd = max(groupEnd, sample.interval.end)
        }
        let sessions: [Night] = groups.compactMap { group in
            guard let start = group.first?.interval.start, let end = group.map(\.interval.end).max() else { return nil }
            let boundaries = Array(Set(group.flatMap { [$0.interval.start, $0.interval.end] })).sorted()
            var stages: [SleepStage: TimeInterval] = [:]
            for (left, right) in zip(boundaries, boundaries.dropFirst()) {
                let active = group.filter { $0.interval.start <= left && $0.interval.end >= right }
                let detailed = Set(active.map(\.stage)).subtracting([.unspecified])
                if !active.isEmpty {
                    let stage = detailed.count == 1 ? (detailed.first ?? .unspecified) : .unspecified
                    stages[stage, default: 0] += right.timeIntervalSince(left)
                }
            }
            let night = Night(start: start, end: end, stages: stages)
            return night.hours >= 3 ? night : nil
        }
        // Keep one main sleep session per day, by wake date.
        let byDay = Dictionary(grouping: sessions) { Calendar.current.startOfDay(for: $0.end) }
        return byDay.values.compactMap { $0.max { $0.hours < $1.hours } }.sorted { $0.end < $1.end }
    }

    static func sample(now: Date = .now) -> Report {
        var input = HealthInput()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let nominalWake = today.addingTimeInterval(7 * 3600)
        let previousWake = calendar.date(byAdding: .day, value: -1, to: nominalWake) ?? nominalWake.addingTimeInterval(-86400)
        let lastWake = nominalWake <= now ? nominalWake : previousWake
        for offset in 0..<18 {
            guard let end = calendar.date(byAdding: .day, value: -offset, to: lastWake) else { continue }
            let hours = 7.6 + Double((offset * 13) % 7 - 3) * 0.23
            var start = end.addingTimeInterval(-hours * 3600)
            for (stage, fraction) in [(SleepStage.deep, 0.19), (.core, 0.58), (.rem, 0.23)] {
                let stop = start.addingTimeInterval(hours * fraction * 3600)
                input.sleep.append(SleepSample(interval: DateInterval(start: start, end: stop), stage: stage))
                start = stop
            }
            input.hrv.append(Reading(date: end.addingTimeInterval(-1200), value: Double(55 + offset * 11 % 19)))
            input.restingPulse.append(Reading(date: end, value: Double(53 + offset * 7 % 10)))
            let temperature = offset < 2 ? 34.82 : 34.2 + Double(offset % 4) * 0.03
            input.wristTemperature.append(Reading(date: end, value: temperature))
            for hour in 1...17 {
                let date = end.addingTimeInterval(Double(hour) * 3600)
                if date <= now {
                    input.activity.append(Reading(date: date, value: Double(6 + hour * (offset + 7) % 43)))
                }
            }
        }
        let workoutEnd = min(now, lastWake.addingTimeInterval(11 * 3600))
        if workoutEnd.timeIntervalSince(lastWake) >= 2400 {
            input.workouts.append(DateInterval(start: workoutEnd.addingTimeInterval(-2400), end: workoutEnd))
        }
        input.bodyTemperature = Reading(date: now.addingTimeInterval(-1800), value: 36.6)
        input.pulse.append(Reading(date: now.addingTimeInterval(-180), value: 68))
        input.hrv.append(Reading(date: now.addingTimeInterval(-900), value: 56))
        return report(input, now: now, demo: true)
    }
}
