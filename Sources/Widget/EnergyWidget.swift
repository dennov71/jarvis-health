import SwiftUI
import WidgetKit

private struct Entry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?

    var energy: Int? {
        snapshot.flatMap { date.timeIntervalSince($0.updated) < 3 * 3600 ? $0.energy : nil }
    }
}

private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry {
        Entry(date: .now, snapshot: WidgetSnapshot(energy: 74, updated: .now))
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : Entry(date: .now, snapshot: WidgetSnapshot.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let now = Date()
        let snapshot = WidgetSnapshot.read()
        var entries = [Entry(date: now, snapshot: snapshot)]
        if let expires = snapshot?.updated.addingTimeInterval(3 * 3600), expires > now {
            entries.append(Entry(date: expires, snapshot: nil))
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}

private struct ComplicationView: View {
    let entry: Entry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                Gauge(value: Double(entry.energy ?? 0), in: 0...100) {
                    Image(systemName: "bolt.fill")
                } currentValueLabel: {
                    Text(entry.energy.map(String.init) ?? "—")
                }
                .gaugeStyle(.accessoryCircular)
                .widgetAccentable()
            case .accessoryInline:
                Label(entry.energy.map { "Заряд \($0)" } ?? "Заряд —", systemImage: "bolt.fill")
            default:
                VStack(alignment: .leading, spacing: 2) {
                    Label("Заряд", systemImage: "bolt.fill").font(.headline).widgetAccentable()
                    Text(entry.energy.map { "\($0) / 100" } ?? "Открой Jarvis Health")
                        .font(.caption)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .containerBackground(.clear, for: .widget)
    }
}

@main
struct EnergyWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.kind, provider: Provider()) { entry in
            ComplicationView(entry: entry)
        }
        .configurationDisplayName("Заряд организма")
        .description("Последняя оценка заряда из Jarvis Health.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}
