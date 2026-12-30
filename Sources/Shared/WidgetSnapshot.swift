import Foundation

struct WidgetSnapshot: Codable {
    static let kind = "JarvisEnergy"
    static let group = "group.com.example.jarvishealth"
    private static let key = "energySnapshot"

    let energy: Int
    let updated: Date

    static func read() -> Self? {
        guard let data = UserDefaults(suiteName: group)?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func write(_ value: Self?) {
        let defaults = UserDefaults(suiteName: group)
        defaults?.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }
}
