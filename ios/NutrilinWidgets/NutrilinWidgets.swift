import AppIntents
import SwiftUI
import WidgetKit

@main
struct NutrilinWidgetsBundle: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        EstimateLiveActivity()
    }
}

struct TodayEntry: TimelineEntry {
    let date: Date
    let snapshot: SharedStore.Snapshot
}

struct TodayProvider: TimelineProvider {
    func placeholder(in context: Context) -> TodayEntry { TodayEntry(date: Date(), snapshot: .placeholder) }

    func getSnapshot(in context: Context, completion: @escaping (TodayEntry) -> Void) {
        let snapshot = context.isPreview ? .placeholder : SharedStore.localSnapshot
        completion(TodayEntry(date: Date(), snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayEntry>) -> Void) {
        Task {
            let beganAt = Date()
            if let client = SharedStore.client(), let summary = try? await client.withTimeout(4).summary(.day) { SharedStore.save(summary: summary, fetchedAt: beganAt) }
            let snapshot = SharedStore.localSnapshot
            let now = Date()
            let midnight = Calendar.current.startOfDay(for: now.addingTimeInterval(86_400))
            let entries = [TodayEntry(date: now, snapshot: snapshot),
                           TodayEntry(date: midnight, snapshot: SharedStore.snapshot(for: DayFormat.day(midnight)))]
            completion(Timeline(entries: entries, policy: .after(min(midnight, now.addingTimeInterval(30 * 60)))))
        }
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetRefresher.kind, provider: TodayProvider()) { entry in
            TodayWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Nutrilin hoy")
        .description("Calorías, bebidas y agua de hoy, con botón para sumar agua.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct TodayWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TodayEntry
    private var s: SharedStore.Snapshot { entry.snapshot }

    var body: some View {
        switch family {
        case .accessoryInline:
            Label("\(Num.kcal(s.kcal)) kcal · \(Num.drinks(s.drinks)) bebidas", systemImage: "fork.knife")
        case .accessoryCircular:
            VStack(spacing: 0) {
                Image(systemName: "fork.knife").font(.caption2)
                Text(short(s.kcal)).font(.headline).minimumScaleFactor(0.6)
                Text("kcal").font(.system(size: 8))
            }
            .widgetAccentable()
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label("Nutrilin", systemImage: "fork.knife").font(.caption2).widgetAccentable()
                Text("\(Num.kcal(s.kcal)) kcal").font(.headline)
                Text("\(Num.drinks(s.drinks)) bebidas · \(Num.liters(s.waterMl))").font(.caption2)
            }
        case .systemMedium:
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    header
                    kcal
                    if s.alcoholKcal > 0 { Text("Comida \(Num.kcal(s.foodKcal)) · alcohol \(Num.kcal(s.alcoholKcal))").font(.caption2).foregroundStyle(.secondary) }
                    Spacer(minLength: 0)
                    if let last = s.lastTitle { Text("Último: \(last)").font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    stat("flame", s.burnedKcal.map { "\(Num.kcal($0)) gastadas" } ?? "Sin datos de Salud")
                    stat("wineglass", "\(Num.drinks(s.drinks)) bebidas")
                    stat("drop", Num.liters(s.waterMl))
                    Spacer(minLength: 0)
                    HStack(spacing: 6) {
                        Button(intent: AddWaterIntent(milliliters: 250)) { Label("250 ml", systemImage: "plus") }
                        Link(destination: URL(string: "nutrilin://registrar?camara=1")!) {
                            Image(systemName: "camera.fill").padding(.horizontal, 6).padding(.vertical, 4)
                                .background(.tint.opacity(0.2), in: Capsule())
                        }
                        .accessibilityLabel("Registrar con foto")
                    }
                    .font(.caption.bold())
                }
            }
        default:
            VStack(alignment: .leading, spacing: 4) {
                header
                kcal
                Text("\(Num.drinks(s.drinks)) bebidas · \(Num.liters(s.waterMl))").font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(intent: AddWaterIntent(milliliters: 250)) { Label("Agua", systemImage: "plus") }
                    .font(.caption.bold())
            }
        }
    }

    private var header: some View {
        HStack {
            Label("Hoy", systemImage: "fork.knife").font(.caption.bold()).foregroundStyle(.tint)
            if Outbox.load().contains(where: { $0.answer == nil }) {
                Image(systemName: "clock").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Pendiente de sincronizar")
            }
        }
    }

    private var kcal: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(Num.kcal(s.kcal)).font(.system(size: 30, weight: .bold, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1)
            Text("kcal").font(.caption).foregroundStyle(.secondary)
        }
        .contentTransition(.numericText())
    }

    private func stat(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol).font(.caption).lineLimit(1)
    }

    private func short(_ value: Int) -> String {
        value >= 1000 ? String(format: "%.1fk", Double(value) / 1000) : "\(value)"
    }
}
