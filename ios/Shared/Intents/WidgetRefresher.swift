import Foundation
import WidgetKit

enum WidgetRefresher {
    static let kind = "NutrilinToday"

    /// Pide al servidor el resumen de hoy, lo guarda para el widget y lo redibuja.
    @discardableResult
    static func refresh(using client: APIClient? = SharedStore.client()) async -> SharedStore.Snapshot? {
        let beganAt = Date()
        if let client, let summary = try? await client.withTimeout(4).summary(.day) { SharedStore.save(summary: summary, fetchedAt: beganAt) }
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
        return SharedStore.localSnapshot
    }
}
