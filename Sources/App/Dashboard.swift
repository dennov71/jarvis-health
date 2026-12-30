import Charts
import SwiftUI

struct Dashboard: View {
    @ObservedObject var model: DashboardModel
    @State private var enteringTemperature = false
    @State private var showingChargeExplanation = false
    @State private var savedTemperature: Double?
    private let mint = Color(red: 0.39, green: 0.90, blue: 0.72)
    private let background = Color(red: 0.06, green: 0.08, blue: 0.12)

    var body: some View {
        #if os(watchOS)
        ScrollView { content.padding(.horizontal, 4) }
            .background(background)
            .sheet(isPresented: $enteringTemperature) { temperatureEntry }
        #else
        NavigationStack {
            ScrollView {
                content.frame(maxWidth: 620).padding(.horizontal, 20).padding(.bottom, 32)
                    .frame(maxWidth: .infinity)
            }
            .background(background)
            .navigationTitle("Jarvis Health")
            .toolbar {
                Button("Обновить", systemImage: "arrow.clockwise") {
                    Task { await model.refresh() }
                }
            }
        }
        .sheet(isPresented: $enteringTemperature) { temperatureEntry }
        #endif
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            if model.demo {
                Label("Пример данных", systemImage: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(mint)
            }
            energyHero
            if !model.demo {
                if model.canConnect {
                    Button(model.report?.days.isEmpty == false ? "Обновить доступ к «Здоровью»" : "Подключить Apple Health") {
                        Task { await model.connect() }
                    }
                        .buttonStyle(.borderedProminent)
                        .tint(mint)
                        .foregroundStyle(.black)
                        .disabled(model.loading)
                }
                if let message = model.message {
                    Text("Apple Health · \(message)").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let report = model.report {
                if let day = report.today {
                    morningCard(day, at: report.updated)
                }
                bodyTemperatureCard(report.bodyTemperature)
                if let day = report.today {
                    metrics(day, report: report)
                    if !report.curve.isEmpty { dailyChart(report.curve) }
                    sleepDetails(day.night)
                } else if let lastNight = report.days.last?.night {
                    sleepDetails(lastNight)
                }
                temperatureDetails(report.wristTemperature)
                #if os(iOS)
                if !report.days.isEmpty { history(report) }
                #endif
                Text("Обновлено в \(report.updated.formatted(.dateTime.hour().minute()))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            #if os(watchOS)
            Button("Обновить", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                .font(.caption)
            #endif
            Button(model.demo ? "Выйти из демо" : "Посмотреть пример") {
                Task { await model.displayDemo(!model.demo) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }

    private var energyHero: some View {
        let day = model.report?.today
        let score = day?.energy
        return VStack(alignment: .leading, spacing: 8) {
            Label("Заряд организма", systemImage: "bolt.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(mint)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(score.map(String.init) ?? "—")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit()
                if score != nil {
                    Text("/ 100").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let score, let morning = day?.morningEnergy {
                ProgressView(value: Double(score), total: 100).tint(mint)
                    .accessibilityLabel("Заряд организма")
                    .accessibilityValue("\(score) из 100")
                Text("Утром \(morning) · Снижение \(morning - score)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if score < 35, day?.activityCalories != nil {
                    Text("Если чувствуешь усталость, сделай паузу или выбери лёгкую нагрузку.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(emptyMessage(day))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 19))
    }

    private func emptyMessage(_ day: DaySummary?) -> String {
        if let day { return "Калибровка · \(day.nightsForBaseline) из \(Energy.minimumNights) ночей" }
        if model.canConnect { return "Подключи «Здоровье», чтобы загрузить сон и активность." }
        if model.report == nil { return model.message == nil ? "Проверяем доступ к «Здоровью»…" : "Данные недоступны" }
        if model.report?.days.isEmpty == true { return "Нет записей сна. Проверь доступ к сну в «Здоровье»." }
        return "Свежая запись сна пока недоступна."
    }

    private func morningCard(_ day: DaySummary, at date: Date) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(Calendar.current.isDate(day.night.end, inSameDayAs: date) ? "Карточка утра" : "Последнее утро",
                  systemImage: "sunrise")
                .font(.headline)
                .foregroundStyle(mint)
            Text(day.night.end.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
                .font(.caption2)
                .foregroundStyle(.secondary)
            metric("Сон", duration(day.night.hours * 3600))
            metric("Утренний заряд", day.morningEnergy.map { "\($0) / 100" })
            if let lead = day.morningFactors.first(where: { $0.kind == .sleep }), let target = lead.reference {
                let difference = day.night.hours - target
                if abs(difference) >= 1.0 / 60 {
                    let change = difference < 0 ? "меньше" : "больше"
                    Text("Сон на \(duration(abs(difference) * 3600)) \(change) цели.")
                        .font(.caption)
                }
            }
            if day.morningEnergy == nil {
                Text("Собираем данные · \(day.nightsForBaseline) из \(Energy.minimumNights) ночей")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                showingChargeExplanation.toggle()
            } label: {
                HStack {
                    Text("Почему такой заряд")
                    Spacer()
                    Image(systemName: showingChargeExplanation ? "chevron.up" : "chevron.down")
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .font(.caption.weight(.semibold))
            .foregroundStyle(mint)
            .accessibilityValue(showingChargeExplanation ? "Развёрнуто" : "Свёрнуто")
            if showingChargeExplanation {
                VStack(alignment: .leading, spacing: 9) {
                    let totalWeight = day.morningFactors.filter { $0.score != nil }.map(\.weight).reduce(0, +)
                    ForEach(day.morningFactors) { factor in
                        factorExplanation(factor, totalWeight: totalWeight, showScore: day.morningEnergy != nil)
                    }
                    if let awake = day.awakeLoss, let activity = day.activityLoss {
                        Divider()
                        Text("После пробуждения").font(.caption.weight(.semibold))
                        metric("За \(duration(day.awakeHours * 3600)) бодрствования", "−\(awake)")
                        if let calories = day.activityCalories {
                            metric("Активность · \(Int(calories.rounded())) ккал", "−\(activity)")
                        } else {
                            Text("Данных об активности пока нет.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
    }

    private func factorExplanation(_ factor: MorningFactor, totalWeight: Double, showScore: Bool) -> some View {
        let (name, referenceName): (String, String) = switch factor.kind {
        case .sleep: ("Сон", "Цель")
        case .hrv: ("Ночной HRV", "Обычный")
        case .restingPulse: ("Пульс покоя", "Обычный")
        }
        return VStack(alignment: .leading, spacing: 3) {
            metric(name, factor.value.map { factorValue($0, for: factor.kind) })
            if let reference = factor.reference, let score = factor.score {
                Text("\(referenceName) · \(factorValue(reference, for: factor.kind))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if showScore, totalWeight > 0 {
                    Text("Оценка \(Int(score.rounded())) / 100 · вес \(Int((100 * factor.weight / totalWeight).rounded()))%")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(factor.value == nil ? "Замера нет, в расчёт не вошёл." : "Пока нет личной нормы, в расчёт не вошёл.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func factorValue(_ value: Double, for kind: MorningFactor.Kind) -> String {
        switch kind {
        case .sleep: duration(value * 3600)
        case .hrv: "\(Int(value.rounded())) мс"
        case .restingPulse: "\(Int(value.rounded())) уд/мин"
        }
    }

    private func bodyTemperatureCard(_ reading: Reading?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Температура тела", systemImage: "thermometer.medium").font(.headline)
            if let reading {
                metric("Последний замер", "\(reading.value.formatted(.number.precision(.fractionLength(1)))) °C")
                Text(reading.date.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if !model.demo {
                Button("Записать замер") {
                    savedTemperature = nil
                    enteringTemperature = true
                }
                .font(.caption.weight(.semibold))
                .tint(mint)
                if let savedTemperature {
                    Text("Сохранено · \(savedTemperature.formatted(.number.precision(.fractionLength(1)))) °C")
                        .font(.caption)
                        .foregroundStyle(mint)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var temperatureEntry: some View {
        TemperatureEntry { value in
            try await model.saveBodyTemperature(value)
            savedTemperature = value
        }
        .preferredColorScheme(.dark)
    }

    private func metrics(_ day: DaySummary, report: Report) -> some View {
        VStack(spacing: 7) {
            metric("Восстановление", day.recovery.map { "\($0)%" })
            metric("Стресс по HRV", report.stress.map { "\($0) / 100" })
            metric("HRV ночью", day.hrv.map { "\(Int($0.rounded())) мс" })
            metric("Пульс покоя", day.restingPulse.map { "\(Int($0.rounded())) уд/мин" })
            metric("Пульс", report.latestPulse.map { "\(Int($0.value.rounded())) уд/мин" })
            metric("Активность", day.activityCalories.map { "\(Int($0.rounded())) ккал" })
            metric("Тренировки", day.workoutMinutes.map { duration($0 * 60) })
        }
    }

    private func metric(_ label: String, _ value: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value ?? "—").monospacedDigit().multilineTextAlignment(.trailing)
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }

    private func dailyChart(_ points: [EnergyPoint]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("С пробуждения").font(.headline)
            Chart(points) { point in
                AreaMark(x: .value("Время", point.date), y: .value("Заряд", point.score))
                    .foregroundStyle(.linearGradient(colors: [mint.opacity(0.3), .clear], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Время", point.date), y: .value("Заряд", point.score))
                    .foregroundStyle(mint)
                if points.count == 1 {
                    PointMark(x: .value("Время", point.date), y: .value("Заряд", point.score))
                        .foregroundStyle(mint)
                }
            }
            .chartYScale(domain: 0...100)
            .chartYAxis { AxisMarks(values: [0, 50, 100]) }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) {
                    AxisValueLabel(format: .dateTime.hour().minute())
                }
            }
            #if os(watchOS)
            .frame(height: 84)
            #else
            .frame(height: 160)
            #endif
        }
    }

    private func sleepDetails(_ night: Night) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Последний сон").font(.headline)
            metric("Длительность", duration(night.hours * 3600))
            ForEach([SleepStage.deep, .core, .rem, .unspecified], id: \.self) { stage in
                if let seconds = night.stages[stage] {
                    metric(stageLabel(stage), duration(seconds))
                }
            }
        }
    }

    private func temperatureDetails(_ temperature: WristTemperature?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Температура запястья", systemImage: "thermometer.medium")
                .font(.headline)
            if let temperature {
                metric("Ночной замер", "\(temperature.latest.value.formatted(.number.precision(.fractionLength(1)))) °C")
                metric("Дата замера", temperature.latest.date.formatted(.dateTime.day().month(.abbreviated)))
                if let deviation = temperature.deviation {
                    metric("От личной нормы", "\(deviation.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()))) °C")
                } else {
                    Text("Личная норма · \(temperature.baselineNights) из \(WristTemperature.minimumBaselineNights) предыдущих ночей")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if temperature.elevatedForTwoNights {
                    Text("Выше обычной две ночи подряд. При недомогании измерь температуру термометром.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } else {
                Text("Ночных замеров пока нет. Спи в часах с включённым фокусированием «Сон» и проверь доступ к данным в «Здоровье».")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            #if os(watchOS)
            if !model.demo {
                Button(model.temperatureAlerts ? "Выключить оповещения" : "Включить оповещения") {
                    Task { await model.setTemperatureAlerts(!model.temperatureAlerts) }
                }
                .font(.caption)
                if let message = model.temperatureAlertMessage {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
            #endif
        }
    }

    private func stageLabel(_ stage: SleepStage) -> String {
        switch stage {
        case .deep: "Глубокий"
        case .core: "Базовый"
        case .rem: "Быстрый"
        case .unspecified: "Без фазы"
        }
    }

    private func duration(_ time: TimeInterval) -> String {
        let minutes = Int((time / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60) ч \(minutes % 60) мин" : "\(minutes) мин"
    }

    private func history(_ report: Report) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Последние 7 дней").font(.headline)
            Chart(report.days, id: \.night.end) { day in
                if let morning = day.morningEnergy {
                    BarMark(x: .value("День", day.night.end, unit: .day), y: .value("Утренний заряд", morning))
                        .foregroundStyle(mint.opacity(0.72))
                        .cornerRadius(3)
                }
            }
            .chartYScale(domain: 0...100)
            .chartXAxis { AxisMarks(values: .stride(by: .day)) { AxisValueLabel(format: .dateTime.weekday(.short)) } }
            .frame(height: report.days.contains { $0.morningEnergy != nil } ? 130 : 0)
            .accessibilityHidden(!report.days.contains { $0.morningEnergy != nil })
            ForEach(Array(report.days.reversed()), id: \.night.end) { day in
                metric(day.night.end.formatted(.dateTime.day().month(.abbreviated)),
                       [duration(day.night.hours * 3600), day.morningEnergy.map { "утром \($0)" }].compactMap { $0 }.joined(separator: " · "))
            }
        }
    }
}


private struct TemperatureEntry: View {
    @Environment(\.dismiss) private var dismiss
    #if os(watchOS)
    @State private var degrees: Int?
    @State private var tenths = 0
    #else
    @State private var input = ""
    #endif
    @State private var saving = false
    @State private var message: String?
    let save: (Double) async throws -> Void

    private var reading: Double? {
        #if os(watchOS)
        let value = degrees.map { Double($0) + Double(tenths) / 10 }
        #else
        let value = Double(input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "."))
        #endif
        guard let value, (25...50).contains(value) else { return nil }
        return value
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Записать замер").font(.headline)
                Text("Измерь температуру термометром и введи показание в °C.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #if os(watchOS)
                HStack(spacing: 4) {
                    Picker("Градусы", selection: $degrees) {
                        Text("—").tag(Int?.none)
                        ForEach(25...50, id: \.self) { value in Text(String(value)).tag(Optional(value)) }
                    }
                    Picker("Десятые", selection: $tenths) {
                        ForEach(0...9, id: \.self) { value in Text(",\(value)").tag(value) }
                    }
                }
                .frame(height: 64)
                #else
                TextField("Например, 36,6", text: $input)
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Температура в градусах Цельсия")
                if !input.isEmpty, reading == nil {
                    Text("Введи число от 25 до 50 °C.").font(.caption)
                }
                #endif
                Button("Сохранить в «Здоровье»") {
                    guard let reading, !saving else { return }
                    saving = true
                    message = nil
                    Task {
                        defer { saving = false }
                        do {
                            try await save(reading)
                            dismiss()
                        } catch {
                            message = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(reading == nil || saving)
                if let message { Text(message).font(.caption).foregroundStyle(.orange) }
                Button("Отмена", role: .cancel) { dismiss() }
                    .font(.caption)
                    .disabled(saving)
            }
            .padding()
        }
        .interactiveDismissDisabled(saving)
    }
}
