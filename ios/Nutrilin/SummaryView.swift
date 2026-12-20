import Charts
import SwiftUI

/// Resúmenes diario, semanal, mensual y anual. Comida en azul, alcohol en naranja en todas las gráficas.
struct SummaryView: View {
    @EnvironmentObject private var state: AppState
    @State private var period: Period = .week
    @State private var day: String?
    @State private var summary: Summary?
    @State private var loading = false
    @State private var error: String?

    static let food = Color(light: 0x2A78D6, dark: 0x3987E5)
    static let alcohol = Color(light: 0xEB6834, dark: 0xD95926)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("Periodo", selection: $period) { ForEach(Period.allCases) { Text($0.label).tag($0) } }
                        .pickerStyle(.segmented)
                    if let summary {
                        navigator(summary)
                        kpis(summary)
                        if summary.period != .day { charts(summary) }
                        lists(summary)
                    } else if loading {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                    } else {
                        Text("Aún no hay datos descargados de este periodo. Tus registros siguen disponibles en Hoy.").foregroundStyle(.secondary)
                        if day != nil { Button("Volver al periodo actual") { day = nil } }
                    }
                    if !state.serverReachable { Text(state.connectionLine(at: SharedStore.cachedSummary(period, day: day ?? DayFormat.day(Date()))?.fetchedAt)).font(.caption).foregroundStyle(.secondary) }
                    if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                }
                .padding()
            }
            .navigationTitle("Resúmenes")
            .refreshable { await load() }
            .task(id: "\(period.rawValue)-\(day ?? "")") { await load() }
            .onReceive(state.$pending) { _ in summary = SharedStore.localSummary(period, day: day ?? DayFormat.day(Date())) }
            .onChange(of: period) { _, _ in day = nil }
        }
    }

    private func load() async {
        let date = day ?? DayFormat.day(Date())
        summary = SharedStore.localSummary(period, day: date)
        guard let client = state.client, !state.needsLogin else { return }
        loading = true; defer { loading = false }
        let beganAt = Date()
        do {
            let fresh = try await client.withTimeout(5).summary(period, day: day)
            SharedStore.save(summary: fresh, requestedDay: date, fetchedAt: beganAt)
            summary = SharedStore.localSummary(period, day: date)
            state.serverReachable = true; error = nil
        } catch APIError.connection { state.serverReachable = false; error = nil }
        catch { if !(error is CancellationError) { state.report(error); self.error = error.localizedDescription } }
    }

    private func navigator(_ s: Summary) -> some View {
        HStack {
            Button { day = s.prev } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Anterior")
            Spacer()
            Text(s.label.prefix(1).uppercased() + s.label.dropFirst()).font(.headline)
            Spacer()
            Button { day = s.next } label: { Image(systemName: "chevron.right") }.accessibilityLabel("Siguiente")
        }
        .buttonStyle(.bordered)
    }

    private func kpis(_ s: Summary) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            Tile(title: "Total consumido", value: "\(Num.kcal(s.totals.kcal)) kcal",
                 detail: "\(s.loggedDays) de \(s.daysInPeriod) días registrados")
            if s.period != .day {
                Tile(title: "Promedio diario", value: s.averages.kcal.map { "\(Num.kcal($0)) kcal" } ?? "—", detail: "días con comidas")
            }
            Tile(title: "Alcohol", value: "\(Num.drinks(s.totals.drinks)) bebidas",
                 detail: "\(s.alcoholDays) día\(s.alcoholDays == 1 ? "" : "s") con consumo · \(Num.kcal(s.totals.alcoholKcal)) kcal")
            Tile(title: "Balance", value: Num.signed(s.period == .day ? s.health.balanceKcal : s.averages.balanceKcal),
                 detail: s.period == .day ? "consumidas − gastadas" : "promedio por día")
            Tile(title: s.period == .day ? "Sueño" : "Sueño promedio", value: Num.hours(s.health.sleepMin),
                 detail: s.health.steps.map { "\(Num.kcal($0)) pasos\(s.period == .day ? "" : "/día")" } ?? "")
            Tile(title: "Peso", value: s.health.weightKg.map { String(format: "%.1f kg", $0) } ?? "—",
                 detail: s.health.weightChangeKg.map { String(format: "%+.1f kg en el periodo", $0) } ?? "")
        }
    }

    @ViewBuilder private func charts(_ s: Summary) -> some View {
        let unit: Calendar.Component = s.period == .year ? .month : .day
        ChartCard(title: "kcal por \(s.period == .year ? "mes" : "día")") {
            Chart(s.series) { p in
                BarMark(x: .value("Fecha", p.day, unit: unit), y: .value("kcal", s.period == .year ? p.kcal : (p.foodKcal ?? 0)))
                    .foregroundStyle(by: .value("Tipo", "Comida"))
                if s.period != .year {
                    BarMark(x: .value("Fecha", p.day, unit: unit), y: .value("kcal", p.alcoholKcal ?? 0))
                        .foregroundStyle(by: .value("Tipo", "Alcohol"))
                }
            }
            .chartForegroundStyleScale(["Comida": Self.food, "Alcohol": Self.alcohol])
            .chartLegend(s.period == .year ? .hidden : .visible)
        }
        ChartCard(title: "Bebidas alcohólicas") {
            Chart(s.series) { p in
                BarMark(x: .value("Fecha", p.day, unit: unit), y: .value("Bebidas", p.drinks)).foregroundStyle(Self.alcohol)
            }
        }
        ChartCard(title: "Sueño (horas)") {
            Chart(s.series.filter { $0.sleepMin != nil }) { p in
                BarMark(x: .value("Fecha", p.day, unit: unit), y: .value("Horas", Double(p.sleepMin ?? 0) / 60)).foregroundStyle(Self.food)
            }
        }
        ChartCard(title: s.period == .year ? "Pasos por día (promedio)" : "Pasos") {
            Chart(s.series.filter { $0.steps != nil }) { p in
                BarMark(x: .value("Fecha", p.day, unit: unit), y: .value("Pasos", p.steps ?? 0)).foregroundStyle(Self.food)
            }
        }
        let weights = s.series.filter { $0.weightKg != nil }
        if !weights.isEmpty {
            ChartCard(title: "Peso (kg)") {
                Chart(weights) { p in
                    LineMark(x: .value("Fecha", p.day, unit: unit), y: .value("kg", p.weightKg ?? 0)).foregroundStyle(Self.food)
                    PointMark(x: .value("Fecha", p.day, unit: unit), y: .value("kg", p.weightKg ?? 0)).foregroundStyle(Self.food)
                }
                .chartYScale(domain: .automatic(includesZero: false))
            }
        }
        ChartCard(title: "kcal por momento del día") {
            Chart(Meal.allCases) { meal in
                BarMark(x: .value("kcal", s.byMeal[meal.rawValue] ?? 0), y: .value("Momento", meal.label)).foregroundStyle(Self.food)
            }
        }
    }

    @ViewBuilder private func lists(_ s: Summary) -> some View {
        if !s.topFoods.isEmpty {
            GroupBox("Lo que más comiste") {
                ForEach(s.topFoods, id: \.self) { f in
                    HStack {
                        Text(f.title).lineLimit(1); Spacer()
                        Text("\(f.times ?? 0)×").monospacedDigit()
                        Text("~\(Num.kcal(f.kcalAvg)) kcal").foregroundStyle(.secondary).monospacedDigit()
                    }.font(.callout).padding(.vertical, 2)
                }
            }
        }
        if !s.drinksByType.isEmpty {
            GroupBox("Alcohol") {
                ForEach(s.drinksByType, id: \.self) { d in
                    HStack { Text(d.title); Spacer(); Text(Num.drinks(d.drinks)).monospacedDigit() }.font(.callout).padding(.vertical, 2)
                }
                Text("Días con consumo: " + s.alcoholDates.map { DayFormat.pretty($0) }.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }
        }
        if s.period == .day, let entries = s.entries, !entries.isEmpty {
            GroupBox("Registros") {
                ForEach(entries) { e in
                    HStack { Text(e.time).foregroundStyle(.secondary); Text(e.title).lineLimit(1); Spacer()
                        Text(e.kind == .agua ? Num.liters(e.waterMl ?? 0) : "\(Num.kcal(e.kcal)) kcal").monospacedDigit() }
                        .font(.callout).padding(.vertical, 2)
                }
            }
        }
    }
}

struct Tile: View {
    let title: String, value: String, detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold()).monospacedDigit().minimumScaleFactor(0.7).lineLimit(1)
            if !detail.isEmpty { Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct ChartCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content.frame(height: 180)
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }
}

extension Color {
    /// Color distinto para modo claro y oscuro (paleta validada para daltonismo).
    init(light: UInt32, dark: UInt32) {
        self.init(UIColor { traits in
            let v = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        })
    }
}
