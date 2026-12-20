import AppIntents
import Foundation
import UIKit

enum MealOption: String, AppEnum {
    case desayuno, almuerzo, comida, cena, colacion
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Momento del día"
    static let caseDisplayRepresentations: [MealOption: DisplayRepresentation] = [
        .desayuno: "Desayuno", .almuerzo: "Almuerzo", .comida: "Comida", .cena: "Cena", .colacion: "Colación",
    ]
    var meal: Meal { Meal(rawValue: rawValue) ?? .comida }
}

private func requireClient() throws -> APIClient {
    guard let client = SharedStore.client() else { throw IntentMessage("Abre Nutrilin e inicia sesión primero.") }
    return client
}

/// Atajos siempre persiste antes de consultar. La estimación y el guardado comparten la cola de la app.
private func queueEstimate(text: String, photo: Data?, kind: EntryKind, meal: Meal?, at moment: Date, client: APIClient) async throws -> Int? {
    let name = try photo.map(Outbox.savePhoto)
    let op = PendingOp(kind: .estimate(text: text, kind: kind, meal: meal, at: moment, photo: name, source: "atajo", autoSave: true))
    do { try Outbox.add(op) } catch { if let name { Outbox.deletePhoto(name) }; throw error }
    await IntentSync.attempt(client)
    return try Outbox.read().confirmed.first { $0.uid == op.id.uuidString }?.kcal
}

private let queuedLine = IntentSync.queuedLine

struct LogMealIntent: AppIntent {
    static let title: LocalizedStringResource = "Registrar comida"
    static let description = IntentDescription("Estima las calorías de una comida con Gemini a partir de una descripción y/o foto, y la guarda.")

    @Parameter(title: "Descripción", requestValueDialog: "¿Qué comiste?")
    var text: String?

    @Parameter(title: "Foto", supportedContentTypes: [.image])
    var photo: IntentFile?

    @Parameter(title: "Momento")
    var meal: MealOption?

    static var parameterSummary: some ParameterSummary {
        Summary("Registrar \(\.$text) con \(\.$photo)") { \.$meal }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<Int> {
        let client = try requireClient()
        let now = Date()
        let chosen = meal?.meal ?? Meal.forTime(now)
        var description = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if photo == nil && description.isEmpty {
            description = try await $text.requestValue("¿Qué comiste?")
        }
        let jpeg = photo.flatMap { UIImage(data: $0.data) }.flatMap { ImageTools.jpeg($0) }
        let kcal = try await queueEstimate(text: description, photo: jpeg, kind: .comida, meal: chosen, at: now, client: client)
        if let kcal { return .result(value: kcal, dialog: "Comida guardada: \(Num.kcal(kcal)) kcal.") }
        return .result(value: 0, dialog: IntentDialog(stringLiteral: queuedLine))
    }
}

struct LogDrinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Registrar bebida"
    static let description = IntentDescription("Registra bebidas alcohólicas, por ejemplo «2 cervezas» o «1 mojito».")

    @Parameter(title: "Bebida", requestValueDialog: "¿Qué tomaste?")
    var drink: String

    @Parameter(title: "Cantidad", default: 1, inclusiveRange: (1, 30))
    var count: Int

    static var parameterSummary: some ParameterSummary { Summary("Registrar \(\.$count) \(\.$drink)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let client = try requireClient()
        let text = drink.first?.isNumber == true ? drink : "\(count) \(drink)"
        let kcal = try await queueEstimate(text: text, photo: nil, kind: .alcohol, meal: nil, at: Date(), client: client)
        if let kcal { return .result(dialog: "Bebida guardada: \(Num.kcal(kcal)) kcal.") }
        return .result(dialog: IntentDialog(stringLiteral: queuedLine))
    }
}

struct DaySummaryIntent: AppIntent {
    static let title: LocalizedStringResource = "Resumen de hoy"
    static let description = IntentDescription("Dice cuántas calorías, bebidas y agua llevas hoy, y lo que marca Apple Salud.")

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<Int> {
        let client = try requireClient()
        _ = await WidgetRefresher.refresh(using: client.withTimeout(4))
        let s = SharedStore.localSnapshot
        var parts = ["Hoy llevas \(Num.kcal(s.kcal)) kcal"]
        if s.alcoholKcal > 0 { parts.append("de ellas \(Num.kcal(s.alcoholKcal)) de alcohol (\(Num.drinks(s.drinks)) bebidas)") }
        if s.waterMl > 0 { parts.append("\(Num.liters(s.waterMl)) de agua") }
        if let burned = s.burnedKcal { parts.append("y has gastado \(Num.kcal(burned)) kcal") }
        return .result(value: s.kcal, dialog: "\(parts.joined(separator: ", ")).")
    }
}

struct LogWeightIntent: AppIntent {
    static let title: LocalizedStringResource = "Registrar peso"
    static let description = IntentDescription("Guarda tu peso en Apple Salud.")

    @Parameter(title: "Peso (kg)", inclusiveRange: (20, 400), requestValueDialog: "¿Cuánto pesas hoy, en kilos?")
    var kg: Double

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await HealthService.shared.saveWeight(kg)
        if let client = SharedStore.client() {
            let days = await HealthService.shared.days(from: Calendar.current.date(byAdding: .day, value: -1, to: Date())!, to: Date())
            if !days.isEmpty { try Outbox.add(PendingOp(kind: .health(days))) }
            await IntentSync.attempt(client)
        }
        return .result(dialog: "Guardé \(String(format: "%.1f", kg)) kg en Apple Salud.")
    }
}

struct OpenLogIntent: AppIntent {
    static let title: LocalizedStringResource = "Abrir cámara de Nutrilin"
    static let description = IntentDescription("Abre Nutrilin listo para fotografiar tu comida.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "nutrilin://registrar?camara=1")!))
    }
}

struct NutrilinShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LogMealIntent(), phrases: ["Registrar comida en \(.applicationName)", "Anotar comida en \(.applicationName)"],
                    shortTitle: "Registrar comida", systemImageName: "fork.knife")
        AppShortcut(intent: LogDrinkIntent(), phrases: ["Registrar bebida en \(.applicationName)", "Anotar alcohol en \(.applicationName)"],
                    shortTitle: "Registrar bebida", systemImageName: "wineglass")
        AppShortcut(intent: DaySummaryIntent(), phrases: ["Resumen de hoy en \(.applicationName)", "¿Cuánto he comido hoy en \(.applicationName)?"],
                    shortTitle: "Resumen de hoy", systemImageName: "chart.bar")
        AppShortcut(intent: AddWaterIntent(), phrases: ["Registrar agua en \(.applicationName)"],
                    shortTitle: "Registrar agua", systemImageName: "drop")
        AppShortcut(intent: LogWeightIntent(), phrases: ["Registrar peso en \(.applicationName)"],
                    shortTitle: "Registrar peso", systemImageName: "scalemass")
        AppShortcut(intent: OpenLogIntent(), phrases: ["Fotografiar comida en \(.applicationName)"],
                    shortTitle: "Cámara", systemImageName: "camera")
    }
}
