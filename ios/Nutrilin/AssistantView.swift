import FoundationModels
import SwiftUI

/// Preguntas en lenguaje sencillo. Por defecto usa el modelo de Apple Intelligence en el iPhone (sin tokens de Gemini);
/// si no está disponible, o si lo eliges, pregunta a Gemini a través del servidor.
struct AssistantView: View {
    @EnvironmentObject private var state: AppState
    @AppStorage("assistantEngine") private var engine = Engine.apple.rawValue
    @State private var messages: [ChatMessage] = []
    @State private var question = ""
    @State private var busy = false
    @FocusState private var focused: Bool

    enum Engine: String, CaseIterable, Identifiable {
        case apple, gemini
        var id: String { rawValue }
        var label: String { self == .apple ? "Apple (en el iPhone)" : "Gemini" }
    }

    private var appleAvailable: Bool { SystemLanguageModel.default.availability == .available }
    private var selected: Engine { Engine(rawValue: engine) == .gemini || !appleAvailable ? .gemini : .apple }

    private let suggestions = ["¿Qué tanto comí hoy?", "¿Cuántos días tomé este mes?", "¿Cómo dormí esta semana?",
                               "¿Qué comí más esta semana?", "¿Comí más que ayer?"]

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if messages.isEmpty { intro }
                        ForEach(messages) { bubble($0).id($0.id) }
                        if busy { ProgressView().padding(.leading, 12).id("busy") }
                    }
                    .padding()
                }
                .onChange(of: messages.count) { _, _ in withAnimation { proxy.scrollTo(messages.last?.id, anchor: .bottom) } }
            }
            .safeAreaInset(edge: .bottom) { inputBar }
            .navigationTitle("Asistente")
            .task { restore() }
            .onReceive(state.$pending) { _ in restore() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Motor", selection: $engine) {
                            ForEach(Engine.allCases) { Text($0.label).tag($0.rawValue) }
                        }
                        if !messages.isEmpty { Button("Borrar conversación", role: .destructive) {
                            do {
                                try Outbox.update { $0.removeAll { if case .question = $0.kind { return true }; return false } }
                                messages = []; persist(); state.reloadLocal()
                            } catch { state.report(error) }
                        } }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pregunta sobre lo que registraste.").font(.headline)
            Text(appleAvailable
                 ? "Motor: \(selected.label). El modelo de Apple responde en el iPhone sin gastar consultas de Gemini."
                 : "Apple Intelligence no está disponible en este dispositivo o está desactivado; se usará Gemini.")
                .font(.callout).foregroundStyle(.secondary)
            FlowButtons(items: suggestions) { q in question = q; Task { await send() } }
        }
    }

    private func bubble(_ m: ChatMessage) -> some View {
        VStack(alignment: m.role == .user ? .trailing : .leading, spacing: 2) {
            Text(m.text)
                .padding(10)
                .background(m.role == .user ? Color.accentColor : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                .foregroundStyle(m.role == .user ? Color.white : Color.primary)
            if let engine = m.engine { Text(engine).font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: m.role == .user ? .trailing : .leading)
    }

    private var inputBar: some View {
        HStack {
            TextField("Escribe tu pregunta", text: $question, axis: .vertical)
                .lineLimit(1...4).focused($focused).textFieldStyle(.roundedBorder)
                .onSubmit { Task { await send() } }
            Button { Task { await send() } } label: { Image(systemName: "arrow.up.circle.fill").font(.title) }
                .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                .accessibilityLabel("Enviar")
        }
        .padding(.horizontal).padding(.vertical, 8)
        .background(.bar)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(messages) { SharedStore.defaults.set(data, forKey: "conversation") }
    }

    private func restore() {
        if let data = SharedStore.defaults.data(forKey: "conversation"), let saved = try? JSONDecoder().decode([ChatMessage].self, from: data) { messages = saved }
        for op in Outbox.load() {
            guard case .question(let text, _) = op.kind else { continue }
            if !messages.contains(where: { $0.id == op.id }) { messages.append(ChatMessage(id: op.id, role: .user, text: text)) }
            if let i = messages.firstIndex(where: { $0.id == op.id }) {
                messages[i].engine = op.answer == nil ? (op.error ?? "Guardado en el iPhone · pendiente de sincronizar") : nil
            }
            if let answer = op.answer, !messages.contains(where: { $0.id == answer.id }) { messages.append(answer) }
        }
        persist()
    }

    private func send() async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        let history = messages
        let user = ChatMessage(role: .user, text: q)
        question = ""; messages.append(user); persist()
        busy = true; defer { busy = false }
        if selected == .apple {
            do {
                let answer = try await askApple(q, history: history)
                messages.append(ChatMessage(role: .model, text: answer, engine: "Apple Intelligence · en el iPhone"))
                persist(); return
            } catch is CancellationError { return }
            catch { /* Si Apple no responde, la pregunta queda para Gemini en la cola. */ }
        }
        do {
            try Outbox.add(PendingOp(id: user.id, kind: .question(text: q, history: history)))
            state.reloadLocal(); restore()
            await state.sync()
            restore()
        } catch {
            state.report(error)
            messages.append(ChatMessage(role: .model, text: "No se pudo guardar en el iPhone: \(error.localizedDescription)"))
            persist()
        }
    }

    /// El contexto del modelo local también funciona con lo último descargado y los registros del iPhone.
    private func askApple(_ question: String, history: [ChatMessage]) async throws -> String {
        let day = SharedStore.localDay()
        let summaries: [(Period, String)] = [(.week, "ESTA SEMANA"), (.month, "ESTE MES"), (.year, "ESTE AÑO")]
        let cached = summaries.compactMap { period, name in
            SharedStore.localSummary(period).map { AssistantContext.describe($0, name: name) }
        }.joined(separator: "\n")
        let session = LanguageModelSession(instructions: """
            Eres el asistente de Nutrilin, la app personal de registro de comidas del usuario en México. Responde en español \
            sencillo, breve (máximo 120 palabras) y con cifras redondeadas. Usa solo los datos proporcionados; si falta un dato, dilo. \
            El usuario solo lleva un registro, sin metas: no le pongas metas ni lo regañes. No des diagnósticos médicos.
            """)
        let recent = history.suffix(4).map { "\($0.role == .user ? "Usuario" : "Asistente"): \($0.text)" }.joined(separator: "\n")
        let prompt = """
            Fecha y hora: \(DayFormat.day(Date())) \(DayFormat.time(Date()))
            \(AssistantContext.describe(day, name: "HOY", detail: true))
            \(cached.isEmpty ? "No hay resúmenes de otros periodos descargados." : cached)
            \(recent.isEmpty ? "" : "Conversación reciente:\n\(recent)")
            Pregunta: \(question)
            """
        return try await session.respond(to: prompt).content
    }
}

enum AssistantContext {
    static func describe(_ s: Summary, name: String, detail: Bool = false) -> String {
        var lines = ["\(name) (\(s.label)): \(s.totals.kcal) kcal en total (comida \(s.totals.foodKcal), alcohol \(s.totals.alcoholKcal)); " +
                     "\(Num.drinks(s.totals.drinks)) bebidas alcohólicas en \(s.alcoholDays) días; agua \(s.totals.waterMl) ml; " +
                     "\(s.loggedDays) de \(s.daysInPeriod) días con comidas registradas."]
        if s.period != .day, let avg = s.averages.kcal { lines.append("Promedio \(avg) kcal por día registrado.") }
        let h = s.health
        var health: [String] = []
        if let v = h.burnedKcal { health.append("gastadas \(v) kcal") }
        if let v = h.activeKcal { health.append("activas \(v) kcal\(s.period == .day ? "" : "/día")") }
        if let v = h.steps { health.append("pasos \(v)\(s.period == .day ? "" : "/día")") }
        if let v = h.sleepMin { health.append("sueño \(Num.hours(v))\(s.period == .day ? "" : " promedio")") }
        if let v = h.weightKg { health.append(String(format: "peso %.1f kg", v)) }
        if let v = h.weightChangeKg { health.append(String(format: "cambio de peso %+.1f kg", v)) }
        if !health.isEmpty { lines.append("Apple Salud: " + health.joined(separator: ", ") + ".") }
        if detail, let entries = s.entries, !entries.isEmpty {
            lines.append("Registros: " + entries.map { e in
                e.kind == .agua ? "\(e.time) agua \(e.waterMl ?? 0) ml"
                : "\(e.time) \(e.meal?.label ?? (e.kind == .alcohol ? "bebida" : "")) \(e.title) \(e.kcal) kcal"
            }.joined(separator: "; ") + ".")
        }
        if !detail, !s.topFoods.isEmpty {
            lines.append("Más frecuentes: " + s.topFoods.prefix(5).map { "\($0.title) (\($0.times ?? 0)×)" }.joined(separator: ", ") + ".")
        }
        if !s.drinksByType.isEmpty {
            lines.append("Bebidas: " + s.drinksByType.map { "\($0.title) \(Num.drinks($0.drinks))" }.joined(separator: ", ") + ".")
        }
        return lines.joined(separator: " ")
    }
}

struct FlowButtons: View {
    let items: [String]
    let action: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items, id: \.self) { item in
                Button(item) { action(item) }.buttonStyle(.bordered).controlSize(.small)
            }
        }
    }
}
