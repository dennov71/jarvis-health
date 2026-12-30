import SwiftUI
import HealthKit
#if os(watchOS)
import UserNotifications
import WatchKit
import WidgetKit
#endif

@MainActor
final class DashboardModel: ObservableObject {
    static let shared = DashboardModel()
    private let health = HealthData()
    private var refreshTask: Task<Void, Never>?
    private var observing = false
    private var liveReport: Report?
    @Published private(set) var demo = ProcessInfo.processInfo.arguments.contains("--demo")
    @Published private(set) var report: Report?
    @Published private(set) var message: String?
    @Published private(set) var canConnect = false
    @Published private(set) var loading = false
    #if os(watchOS)
    @Published private(set) var temperatureAlerts = UserDefaults.standard.bool(forKey: "temperatureAlerts")
    @Published private(set) var temperatureAlertMessage: String?
    private let temperatureNotification = "wrist-temperature-trend"

    func setTemperatureAlerts(_ enabled: Bool) async {
        temperatureAlertMessage = nil
        let center = UNUserNotificationCenter.current()
        if enabled {
            do {
                let allowed = try await center.requestAuthorization(options: [.alert, .sound])
                guard allowed else {
                    temperatureAlertMessage = "Разреши уведомления Jarvis Health в настройках часов."
                    return
                }
            } catch {
                temperatureAlertMessage = error.localizedDescription
                return
            }
        } else {
            center.removePendingNotificationRequests(withIdentifiers: [temperatureNotification])
        }
        temperatureAlerts = enabled
        UserDefaults.standard.set(enabled, forKey: "temperatureAlerts")
        if enabled { await refresh() }
    }

    private func notifyAboutTemperature(_ reading: WristTemperature?, now: Date) async {
        guard temperatureAlerts, !demo, let reading, reading.elevatedForTwoNights,
              now.timeIntervalSince(reading.latest.date) < 24 * 3600 else { return }
        let defaults = UserDefaults.standard
        let day = Calendar.current.startOfDay(for: reading.latest.date)
        guard (defaults.object(forKey: "lastTemperatureAlertDay") as? Date) != day else { return }

        let content = UNMutableNotificationContent()
        content.title = "Температура выше обычной"
        content.body = "Две ночи подряд температура запястья выше твоей нормы. Если плохо себя чувствуешь, измерь температуру термометром."
        content.sound = .default
        let request = UNNotificationRequest(identifier: temperatureNotification, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
            defaults.set(day, forKey: "lastTemperatureAlertDay")
        } catch {
            temperatureAlertMessage = error.localizedDescription
        }
    }
    #endif

    func startObserving() {
        guard HKHealthStore.isHealthDataAvailable(), !observing else { return }
        observing = true
        health.observe { await DashboardModel.shared.refresh() }
    }

    func displayDemo(_ enabled: Bool) async {
        demo = enabled
        report = enabled ? Energy.sample() : liveReport
        if !enabled { await refresh() }
    }

    func connect() async {
        guard !loading, !demo else { return }
        loading = true
        defer { loading = false }
        do {
            try await health.authorize()
            startObserving()
            await refresh()
            await health.enableBackgroundDelivery()
        } catch {
            message = error.localizedDescription
        }
    }

    func saveBodyTemperature(_ value: Double) async throws {
        guard !demo else { return }
        try await health.saveBodyTemperature(value, at: .now)
        if let refreshTask { await refreshTask.value }
        await refresh()
    }

    func refresh() async {
        if let refreshTask {
            await refreshTask.value
            return
        }
        let task = Task {
            await load()
            refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    private func load() async {
        if demo {
            if report?.demo != true { report = Energy.sample() }
            return
        }
        guard HKHealthStore.isHealthDataAvailable() else {
            message = "На этом устройстве Apple Health недоступен."
            return
        }
        do {
            canConnect = try await health.shouldRequestAuthorization()
            let now = Date()
            let data = try await health.load(at: now)
            let current = Energy.report(data, now: now)
            liveReport = current
            if !demo { report = current }
            message = nil
            #if os(watchOS)
            await notifyAboutTemperature(current.wristTemperature, now: now)
            let snapshot = current.today?.energy.map { WidgetSnapshot(energy: $0, updated: now) }
            let previous = WidgetSnapshot.read()
            if previous?.energy != snapshot?.energy || (snapshot != nil && previous.map { now.timeIntervalSince($0.updated) >= 1800 } == true) {
                WidgetSnapshot.write(snapshot)
                WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.kind)
            }
            #endif
        } catch {
            message = error.localizedDescription
        }
    }
}

#if os(watchOS)
final class AppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        MainActor.assumeIsolated { DashboardModel.shared.startObserving() }
    }
}
#else
import UIKit

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        DashboardModel.shared.startObserving()
        return true
    }
}
#endif

@main
struct JarvisApp: App {
    #if os(watchOS)
    @WKApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    #else
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    #endif
    @Environment(\.scenePhase) private var phase
    @StateObject private var model = DashboardModel.shared

    var body: some Scene {
        WindowGroup {
            Dashboard(model: model)
                .preferredColorScheme(.dark)
                .task { await model.refresh() }
                .onChange(of: phase) { _, value in
                    if value == .active { Task { await model.refresh() } }
                }
        }
    }
}
