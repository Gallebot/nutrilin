import Foundation

/// Fechas como las guarda el servidor: AAAA-MM-DD y HH:MM en la hora local del iPhone.
enum DayFormat {
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = format
        return f
    }

    static func day(_ date: Date) -> String { formatter("yyyy-MM-dd").string(from: date) }
    static func time(_ date: Date) -> String { formatter("HH:mm").string(from: date) }
    static func parse(_ day: String) -> Date? { formatter("yyyy-MM-dd").date(from: day) }
    static func date(day: String, time: String) -> Date? { formatter("yyyy-MM-dd HH:mm").date(from: "\(day) \(time)") }

    static func pretty(_ day: String) -> String {
        guard let date = parse(day) else { return day }
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_MX")
        f.setLocalizedDateFormatFromTemplate("EEEE d MMMM")
        return f.string(from: date).capitalized(with: Locale(identifier: "es_MX"))
    }
}

enum Num {
    static func kcal(_ value: Int?) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.locale(Locale(identifier: "es_MX")))
    }

    static func drinks(_ value: Double?) -> String {
        guard let value else { return "0" }
        return value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
    }

    static func hours(_ minutes: Int?) -> String {
        guard let minutes, minutes > 0 else { return "—" }
        return "\(minutes / 60) h \(String(format: "%02d", minutes % 60))"
    }

    static func signed(_ value: Int?) -> String {
        guard let value else { return "—" }
        return (value > 0 ? "+" : "") + kcal(value)
    }

    static func liters(_ ml: Int) -> String {
        ml >= 1000 ? String(format: "%.1f L", Double(ml) / 1000) : "\(ml) ml"
    }
}
