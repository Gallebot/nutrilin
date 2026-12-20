import SwiftUI

struct TodayView: View {
    @EnvironmentObject private var state: AppState
    @State private var editing: Entry?
    @State private var showWeight = false
    @State private var showDrink = false

    private var summary: Summary? { state.today }

    var body: some View {
        NavigationStack {
            List {
                if !state.serverReachable {
                    Section { Text(state.connectionLine).foregroundStyle(.secondary).font(.caption) }
                }
                if state.needsLogin {
                    Section { Button("Vuelve a iniciar sesión para sincronizar") { state.showLogin = true } }
                }
                if let error = state.errorMessage {
                    Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).font(.callout) }
                }
                Section { header }
                Section { quickActions }
                if !reviewPending.isEmpty { pendingSection }
                if let summary {
                    entrySections(summary)
                    if !state.frequent.isEmpty && state.isToday { frequentSection }
                } else if state.isLoading {
                    Section { HStack { Spacer(); ProgressView(); Spacer() } }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(state.isToday ? "Hoy" : DayFormat.pretty(state.day))
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button { Task { await state.move(days: -1) } } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("Día anterior")
                    if !state.isToday {
                        Button("Hoy") { Task { await state.goToday() } }
                    }
                    Button { Task { await state.move(days: 1) } } label: { Image(systemName: "chevron.right") }
                        .accessibilityLabel("Día siguiente")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { state.openCamera = false; state.showLog = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Registrar")
                }
            }
            .refreshable { await state.sync() }
            .task { if state.today == nil { await state.refresh() } }
            .sheet(item: $editing) { EditEntryView(entry: $0) }
            .sheet(isPresented: $showWeight) { WeightView() }
            .sheet(isPresented: $showDrink) { LogView(startWithCamera: false, alcohol: true) }
        }
    }

    private var header: some View {
        let t = summary?.totals
        let h = summary?.health
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(Num.kcal(t?.kcal ?? 0)).font(.system(size: 52, weight: .bold, design: .rounded)).contentTransition(.numericText())
                Text("kcal").font(.title3).foregroundStyle(.secondary)
                Spacer()
            }
            if state.localCount > 0 {
                Label("Incluye \(state.localCount) sin sincronizar", systemImage: "clock").font(.caption).foregroundStyle(.secondary)
            }
            if let t, t.alcoholKcal > 0 {
                Text("Comida \(Num.kcal(t.foodKcal)) · alcohol \(Num.kcal(t.alcoholKcal))").font(.subheadline).foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                GridRow {
                    Metric(title: "Gastadas", value: h?.burnedKcal.map { Num.kcal($0) } ?? "—", symbol: "flame")
                    Metric(title: "Balance", value: Num.signed(h?.balanceKcal), symbol: "plusminus")
                    Metric(title: "Sueño", value: Num.hours(h?.sleepMin), symbol: "bed.double")
                }
                GridRow {
                    Metric(title: "Bebidas", value: Num.drinks(t?.drinks), symbol: "wineglass")
                    Metric(title: "Agua", value: Num.liters(t?.waterMl ?? 0), symbol: "drop")
                    Metric(title: "Pasos", value: h?.steps.map { Num.kcal($0) } ?? "—", symbol: "figure.walk")
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var quickActions: some View {
        HStack(spacing: 10) {
            QuickButton(title: "Foto", symbol: "camera.fill") { state.openCamera = true; state.showLog = true }
            QuickButton(title: "Texto", symbol: "text.bubble.fill") { state.openCamera = false; state.showLog = true }
            QuickButton(title: "Bebida", symbol: "wineglass.fill") { showDrink = true }
            QuickButton(title: "Agua", symbol: "drop.fill") { Task { await state.addWater(250) } }
            QuickButton(title: "Peso", symbol: "scalemass.fill") { showWeight = true }
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
    }

    @ViewBuilder
    private func entrySections(_ s: Summary) -> some View {
        let entries = s.entries ?? []
        if entries.isEmpty {
            Section { Text("Aún no hay registros. Toca Foto o Texto para empezar.").foregroundStyle(.secondary) }
        }
        ForEach(Meal.allCases) { meal in
            let rows = entries.filter { $0.kind == .comida && $0.meal == meal }
            if !rows.isEmpty {
                Section {
                    ForEach(rows) { row($0) }
                } header: {
                    HStack { Label(meal.label, systemImage: meal.symbol); Spacer(); Text("\(Num.kcal(rows.reduce(0) { $0 + $1.kcal })) kcal") }
                }
            }
        }
        let drinks = entries.filter { $0.kind == .alcohol }
        if !drinks.isEmpty {
            Section("Alcohol") { ForEach(drinks) { row($0) } }
        }
        let water = entries.filter { $0.kind == .agua }
        if !water.isEmpty {
            Section("Agua") { ForEach(water) { row($0) } }
        }
    }

    private func row(_ e: Entry) -> some View {
        Button { editing = e } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.title).foregroundStyle(.primary)
                    HStack(spacing: 6) {
                        Text(e.time)
                        if state.pending.contains(where: { $0.uid == e.uid }) {
                            Image(systemName: "clock").accessibilityLabel("Pendiente de sincronizar")
                        }
                        if e.kind == .alcohol { Text("· \(Num.drinks(e.drinks)) bebida\(e.drinks == 1 ? "" : "s")") }
                        if e.confidence == "baja" { Label("revisar", systemImage: "exclamationmark.circle").foregroundStyle(.orange) }
                        if e.photoId != nil { Image(systemName: "photo") }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(e.kind == .agua ? Num.liters(e.waterMl ?? 0) : "\(Num.kcal(e.kcal)) kcal").monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .tint(.primary)
        .swipeActions {
            Button(role: .destructive) { Task { await state.delete(e) } } label: { Label("Eliminar", systemImage: "trash") }
        }
    }

    private var reviewPending: [PendingOp] {
        state.pending.filter { op in
            if op.error != nil { return true }
            switch op.kind { case .create, .update, .question: return false; default: return true }
        }
    }

    /// Lo capturado localmente: estimaciones listas para confirmar y cambios que esperan enviarse.
    private var pendingSection: some View {
        Section {
            ForEach(reviewPending) { op in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(op.title).foregroundStyle(.primary)
                        Group {
                            if let error = op.error { Text(error).foregroundStyle(.red) }
                            else if op.awaitsConfirmation { Text("Estimación lista: confírmala") }
                            else if state.isSendingPending { Text("Enviando…") }
                            else if case .estimate = op.kind { Text("Guardado para estimarse al sincronizar") }
                            else { Text("Pendiente de sincronizar") }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let kcal = op.kcal { Text("\(Num.kcal(kcal)) kcal").monospacedDigit().foregroundStyle(.secondary) }
                    if op.error != nil {
                        Button("Reintentar") { state.retryPending(op) }.buttonStyle(.bordered).controlSize(.small)
                    } else if op.awaitsConfirmation {
                        Button("Guardar") { Task { do { try await state.confirmPending(op) } catch { state.report(error) } } }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                }
                .swipeActions { Button("Descartar", role: .destructive) { state.discardPending(op) } }
            }
        } header: {
            Label("Pendientes", systemImage: "clock")
        } footer: {
            Text("Tus registros se guardan en el iPhone y se sincronizan solos. Las estimaciones suman después de confirmarlas. Desliza para descartar.")
        }
    }

    private var frequentSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(state.frequent) { item in
                        Button {
                            Task { do { try await state.relog(item) } catch { state.report(error) } }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(item.title).lineLimit(1)
                                Text("\(Num.kcal(item.kcal)) kcal").font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
        } header: { Text("Frecuentes") } footer: { Text("Un toque vuelve a registrarlo sin consultar a Gemini.") }
    }
}

struct Metric: View {
    let title: String, value: String, symbol: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct QuickButton: View {
    let title: String, symbol: String, action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title3)
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            .foregroundStyle(Color.accentColor)
        }
        .accessibilityLabel(title)
    }
}

struct WeightView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var kg: Double?
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Peso en kg", value: $kg, format: .number.precision(.fractionLength(0...1)))
                        .keyboardType(.decimalPad).font(.title2)
                } footer: { Text("Se guarda directamente en Apple Salud.") }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle("Registrar peso")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        guard let kg, (20...400).contains(kg) else { error = "Escribe un peso entre 20 y 400 kg."; return }
                        Task {
                            saving = true; defer { saving = false }
                            do { try await state.saveWeight(kg); dismiss() } catch { self.error = error.localizedDescription }
                        }
                    }
                    .disabled(kg == nil || saving)
                }
            }
            .task { if kg == nil { kg = await HealthService.shared.latestWeight() } }
        }
        .presentationDetents([.medium])
    }
}
