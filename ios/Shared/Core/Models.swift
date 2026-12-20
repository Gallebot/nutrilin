import Foundation

enum EntryKind: String, Codable, CaseIterable, Sendable {
    case comida, alcohol, agua
}

enum Meal: String, Codable, CaseIterable, Identifiable, Sendable {
    case desayuno, almuerzo, comida, cena, colacion
    var id: String { rawValue }
    var label: String {
        switch self {
        case .desayuno: return "Desayuno"
        case .almuerzo: return "Almuerzo"
        case .comida: return "Comida"
        case .cena: return "Cena"
        case .colacion: return "Colación"
        }
    }
    var symbol: String {
        switch self {
        case .desayuno: return "sunrise"
        case .almuerzo: return "cup.and.saucer"
        case .comida: return "fork.knife"
        case .cena: return "moon.stars"
        case .colacion: return "carrot"
        }
    }
    /// Momento sugerido según la hora. Los horarios vienen del servidor (`/status`), que es la única fuente;
    /// sin conexión se usan los últimos recibidos (o los predeterminados, iguales a los del servidor).
    static func forTime(_ date: Date, calendar: Calendar = .current, schedule: MealSchedule = .current) -> Meal {
        let hour = calendar.component(.hour, from: date)
        return schedule.windows.first { $0.startHour <= hour && hour < $0.endHour }?.meal ?? schedule.fallback
    }
}

struct MealSchedule: Codable, Hashable, Sendable {
    struct Window: Codable, Hashable, Sendable {
        var meal: Meal
        var label: String
        var startHour: Int
        var endHour: Int
    }
    var windows: [Window]
    var fallback: Meal

    static let standard = MealSchedule(windows: [
        Window(meal: .desayuno, label: "Desayuno", startHour: 5, endHour: 11),
        Window(meal: .almuerzo, label: "Almuerzo", startHour: 11, endHour: 13),
        Window(meal: .comida, label: "Comida", startHour: 13, endHour: 18),
        Window(meal: .cena, label: "Cena", startHour: 18, endHour: 24),
    ], fallback: .colacion)

    private static let key = "mealSchedule"

    /// Los últimos horarios recibidos del servidor, compartidos con Atajos y el widget por el App Group.
    static var current: MealSchedule {
        guard let data = SharedStore.defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode(MealSchedule.self, from: data), !saved.windows.isEmpty else { return .standard }
        return saved
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { SharedStore.defaults.set(data, forKey: MealSchedule.key) }
    }
}

struct FoodItem: Codable, Hashable, Sendable {
    var name: String
    var portion: String?
    var kcal: Int
    var proteinG: Double?
    var carbsG: Double?
    var fatG: Double?
}

struct Entry: Codable, Identifiable, Hashable, Sendable {
    var uid: String
    var kind: EntryKind
    var meal: Meal?
    var title: String
    var description: String?
    var date: String
    var time: String
    var kcal: Int
    var proteinG: Double?
    var carbsG: Double?
    var fatG: Double?
    var drinks: Double?
    var waterMl: Int?
    var items: [FoodItem]?
    var source: String
    var confidence: String?
    var aiModel: String?
    var revision: Int
    var changeSeq: Int
    var deleted: Bool
    var photoId: String?
    var id: String { uid }
    var receiptKey: String { "\(uid):\(revision)" }

    /// Fecha y hora local del registro (para Apple Salud).
    var moment: Date { DayFormat.date(day: date, time: time) ?? Date() }
}

/// Lo que se envía para crear o editar. Los campos nulos se omiten.
struct EntryInput: Codable, Sendable {
    var uid: String
    var kind: EntryKind
    var meal: Meal?
    var title: String
    var description: String?
    var date: String
    var time: String
    var kcal: Int?
    var proteinG: Double?
    var carbsG: Double?
    var fatG: Double?
    var drinks: Double?
    var waterMl: Int?
    var items: [FoodItem]?
    var source: String
    var confidence: String?
    var aiModel: String?
    var photoId: String?

    init(uid: String = UUID().uuidString, kind: EntryKind, meal: Meal? = nil, title: String, description: String? = nil,
         at moment: Date = Date(), kcal: Int? = nil, proteinG: Double? = nil, carbsG: Double? = nil, fatG: Double? = nil,
         drinks: Double? = nil, waterMl: Int? = nil, items: [FoodItem]? = nil, source: String,
         confidence: String? = nil, aiModel: String? = nil, photoId: String? = nil) {
        self.uid = uid; self.kind = kind; self.meal = meal; self.title = title; self.description = description
        self.date = DayFormat.day(moment); self.time = DayFormat.time(moment)
        self.kcal = kcal; self.proteinG = proteinG; self.carbsG = carbsG; self.fatG = fatG
        self.drinks = drinks; self.waterMl = waterMl; self.items = items; self.source = source
        self.confidence = confidence; self.aiModel = aiModel; self.photoId = photoId
    }

    init(proposal p: Proposal, at moment: Date, meal: Meal?, source: String) {
        self.init(kind: p.kind == .alcohol ? .alcohol : .comida, meal: p.kind == .alcohol ? nil : (meal ?? p.meal ?? Meal.forTime(moment)),
                  title: p.title, description: p.description, at: moment, kcal: p.kcal, proteinG: p.proteinG,
                  carbsG: p.carbsG, fatG: p.fatG, drinks: p.kind == .alcohol ? (p.drinks ?? 1) : nil, items: p.items,
                  source: source, confidence: p.confidence, aiModel: p.aiModel, photoId: p.photoId)
    }
}

/// Estimación de Gemini (o de la tabla local de bebidas). Se confirma antes de guardar.
struct Proposal: Codable, Hashable, Sendable {
    var title: String
    var kind: EntryKind
    var items: [FoodItem]
    var kcal: Int
    var proteinG: Double?
    var carbsG: Double?
    var fatG: Double?
    var drinks: Double?
    var meal: Meal?
    var confidence: String?
    var question: String?
    /// Respuestas rápidas a `question` (servidor desde oct 2026; uno anterior no las envía).
    var answers: [String]?
    var source: String?
    var aiModel: String?
    var photoId: String?
    var description: String?
}

struct EntryPage: Codable, Sendable {
    var items: [Entry]
    var cursor: Int?
    var hasMore: Bool?
}

struct Totals: Codable, Hashable, Sendable {
    var kcal: Int
    var foodKcal: Int
    var alcoholKcal: Int
    var proteinG: Double
    var carbsG: Double
    var fatG: Double
    var drinks: Double
    var waterMl: Int
    var entries: Int
}

struct Averages: Codable, Hashable, Sendable {
    var kcal: Int?
    var drinksPerWeek: Double?
    var waterMl: Int?
    var balanceKcal: Int?
}

struct HealthSummary: Codable, Hashable, Sendable {
    var steps: Int?
    var activeKcal: Int?
    var basalKcal: Int?
    var exerciseMin: Int?
    var sleepMin: Int?
    var sleepDeepMin: Int?
    var sleepRemMin: Int?
    var sleepCoreMin: Int?
    var awakeMin: Int?
    var restingHr: Double?
    var weightKg: Double?
    var weightChangeKg: Double?
    var burnedKcal: Int?
    var balanceKcal: Int?
}

struct SeriesPoint: Codable, Hashable, Identifiable, Sendable {
    var date: String
    var label: String
    var kcal: Int
    var foodKcal: Int?
    var alcoholKcal: Int?
    var drinks: Double
    var waterMl: Int
    var steps: Int?
    var activeKcal: Int?
    var basalKcal: Int?
    var sleepMin: Int?
    var weightKg: Double?
    var kcalAvg: Int?
    var alcoholDays: Int?
    var loggedDays: Int?
    var logged: Bool?
    var id: String { date }
    var day: Date { DayFormat.parse(date) ?? Date() }
}

struct NamedCount: Codable, Hashable, Sendable {
    var title: String
    var drinks: Double?
    var times: Int?
    var kcalAvg: Int?
}

enum Period: String, Codable, CaseIterable, Identifiable, Sendable {
    case day, week, month, year
    var id: String { rawValue }
    var label: String {
        switch self { case .day: return "Día"; case .week: return "Semana"; case .month: return "Mes"; case .year: return "Año" }
    }
}

struct Summary: Codable, Hashable, Sendable {
    var period: Period
    var date: String
    var start: String
    var end: String
    var label: String
    var prev: String
    var next: String
    var totals: Totals
    var averages: Averages
    var loggedDays: Int
    var daysInPeriod: Int
    var alcoholDays: Int
    var alcoholDates: [String]
    var byMeal: [String: Int]
    var drinksByType: [NamedCount]
    var topFoods: [NamedCount]
    var health: HealthSummary
    var series: [SeriesPoint]
    var entries: [Entry]?
}

struct FrequentItem: Codable, Hashable, Identifiable, Sendable {
    var title: String
    var kind: EntryKind
    var meal: Meal?
    var kcal: Int
    var proteinG: Double?
    var carbsG: Double?
    var fatG: Double?
    var drinks: Double?
    var items: [FoodItem]?
    var times: Int
    var id: String { kind.rawValue + title }
}

/// Resumen diario de Apple Salud que el iPhone envía al servidor.
struct HealthDay: Codable, Hashable, Sendable {
    var date: String
    var steps: Int?
    var activeKcal: Int?
    var basalKcal: Int?
    var exerciseMin: Int?
    var sleepMin: Int?
    var sleepDeepMin: Int?
    var sleepRemMin: Int?
    var sleepCoreMin: Int?
    var awakeMin: Int?
    var restingHr: Double?
    var weightKg: Double?
}

struct AIUsage: Codable, Hashable, Sendable {
    var requests: Int
    var promptTokens: Int
    var outputTokens: Int
}

struct ServerStatus: Codable, Hashable, Sendable {
    var apiVersion: Int
    var aiConfigured: Bool
    var estimateModel: String
    var chatModel: String
    var aiUsageToday: AIUsage
    var photoHours: Int
    var today: String
    var mealSchedule: MealSchedule?  // opcional: un servidor anterior no lo envía
}

struct ChatMessage: Codable, Hashable, Identifiable, Sendable {
    enum Role: String, Codable, Sendable { case user, model }
    var id = UUID()
    var role: Role
    var text: String
    var engine: String?
}
