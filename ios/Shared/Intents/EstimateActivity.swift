import ActivityKit
import AppIntents
import Foundation

/// Live Activity de una estimación con Gemini: progreso, resultado y botones para no tener que abrir la app.
struct EstimateActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable { case queued, estimating, ready, saving, saved, failed }

        var phase: Phase
        /// La barra avanza sola con el reloj entre `startedAt` y la duración esperada (Gemini no informa avance).
        var startedAt: Date
        var expectedSeconds: Double
        var hasPhoto: Bool
        var title: String?
        var kcal: Int?
        /// Desglose corto, descripción en curso, error o total del día según la fase.
        var detail: String?
        var confidence: String?
        var question: String?
        var answers: [String] = []

        var expectedEnd: Date { startedAt.addingTimeInterval(expectedSeconds) }
    }

    var createdAt: Date
}

enum EstimateLink {
    /// Abre la pantalla de revisión con la estimación pendiente.
    static let review = URL(string: "nutrilin://estimacion")!
    /// Igual, con el teclado listo para responder la pregunta de Gemini.
    static let answer = URL(string: "nutrilin://estimacion?responder=1")!
}

enum EstimateAction: Sendable {
    case save
    case reestimate(answer: String?)
    case discard
}

/// Puente entre los botones (que el widget necesita conocer) y la app, que es quien los ejecuta.
@MainActor
enum EstimateActions {
    static var handler: ((EstimateAction) async -> Void)?

    static func run(_ action: EstimateAction) async {
        await handler?(action)
    }
}

struct SaveEstimateIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Guardar estimación"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await EstimateActions.run(.save)
        return .result()
    }
}

struct ReestimateIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Volver a estimar"
    static let isDiscoverable = false

    @Parameter(title: "Respuesta")
    var answer: String?

    init() {}
    init(answer: String?) { self.answer = answer }

    func perform() async throws -> some IntentResult {
        await EstimateActions.run(.reestimate(answer: answer))
        return .result()
    }
}

struct DiscardEstimateIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Descartar estimación"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await EstimateActions.run(.discard)
        return .result()
    }
}
