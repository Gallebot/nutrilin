import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// Estimación con Gemini en la isla dinámica, la pantalla bloqueada y el Smart Stack del Apple Watch.
struct EstimateLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: EstimateActivityAttributes.self) { context in
            EstimateActivityView(state: context.state)
                .environment(\.colorScheme, .dark)  // mismo aspecto que la isla, con tema claro u oscuro
                .activityBackgroundTint(Color.black.opacity(0.8))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(link(for: context.state))
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("Nutrilin", systemImage: "fork.knife")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let kcal = state.kcal, state.phase != .estimating {
                        Text("\(Num.kcal(kcal)) kcal")
                            .font(.caption.bold())
                            .monospacedDigit()
                            .fixedSize()
                            .padding(.trailing, 10)  // la esquina redondeada recortaba la «l» de kcal
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    EstimateBody(state: state, showsKcal: false)
                        .padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: "fork.knife").foregroundStyle(.green)
            } compactTrailing: {
                CompactStatus(state: state)
            } minimal: {
                CompactStatus(state: state)
            }
            .widgetURL(link(for: state))
            .keylineTint(.green)
        }
        .supplementalActivityFamilies([.small])
    }

    private func link(for state: EstimateActivityAttributes.ContentState) -> URL {
        state.question != nil ? EstimateLink.answer : EstimateLink.review
    }
}

private struct EstimateActivityView: View {
    let state: EstimateActivityAttributes.ContentState
    @Environment(\.activityFamily) private var family

    var body: some View {
        if family == .small {
            watch
        } else {
            EstimateBody(state: state, showsKcal: true)
                .padding(14)
        }
    }

    /// Apple Watch: solo lectura (los botones viven en el iPhone).
    private var watch: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Nutrilin", systemImage: "fork.knife").font(.caption2.bold()).foregroundStyle(.green)
            switch state.phase {
            case .estimating:
                Text("Estimando…").font(.headline)
                ProgressView(timerInterval: state.startedAt...state.expectedEnd, countsDown: false) {
                    EmptyView()
                } currentValueLabel: { EmptyView() }
                .tint(.green)
            case .queued:
                Text("Guardado para estimarse al sincronizar").font(.caption).lineLimit(3)
            case .failed:
                Text(state.detail ?? "No se pudo estimar").font(.caption).lineLimit(3)
            default:
                Text(state.title ?? "Comida").font(.caption).lineLimit(2)
                Text("\(Num.kcal(state.kcal)) kcal").font(.title3.bold()).monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(8)
    }
}

/// Contenido común a la pantalla bloqueada y a la isla expandida.
private struct EstimateBody: View {
    let state: EstimateActivityAttributes.ContentState
    let showsKcal: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch state.phase {
            case .queued: status("Guardado en el iPhone", subtitle: "Se estimará al sincronizar", symbol: "clock")
            case .estimating: estimating
            case .ready: ready
            case .saving: status(state.title ?? "Comida", subtitle: "Guardando…", symbol: nil)
            case .saved: status("Guardado: \(state.title ?? "Comida")", subtitle: state.detail, symbol: "checkmark.circle.fill")
            case .failed: failed
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var estimating: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if showsKcal { Image(systemName: "fork.knife").foregroundStyle(.green) }
                Text(state.hasPhoto ? "Gemini está analizando la foto…" : "Gemini está estimando…")
                    .font(.subheadline.bold())
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button(intent: DiscardEstimateIntent()) { Pill(symbol: "xmark") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Descartar")
            }
            ProgressView(timerInterval: state.startedAt...state.expectedEnd, countsDown: false) {
                EmptyView()
            } currentValueLabel: { EmptyView() }
            .tint(.green)
            if let detail = state.detail {
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    @ViewBuilder private var ready: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(state.title ?? "Comida").font(.headline).lineLimit(1)
            Spacer(minLength: 6)
            if showsKcal, let kcal = state.kcal {
                Text(Num.kcal(kcal)).font(.title2.bold()).monospacedDigit()
                Text("kcal").font(.caption).foregroundStyle(.secondary)
            }
        }
        if let question = state.question {
            Label(question, systemImage: "questionmark.bubble")
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(2)
            HStack(spacing: 6) {
                ForEach(state.answers.prefix(3), id: \.self) { answer in
                    Button(intent: ReestimateIntent(answer: answer)) { Pill(text: answer) }
                        .buttonStyle(.plain)
                }
                Link(destination: EstimateLink.answer) { Pill(text: state.answers.isEmpty ? "Responder" : "Otra", symbol: "keyboard") }
            }
        } else if let detail = state.detail {
            HStack(spacing: 4) {
                Text(detail).lineLimit(1)
                if let confidence = state.confidence { Text("· confianza \(confidence)").layoutPriority(1) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        HStack(spacing: 6) {
            Button(intent: SaveEstimateIntent()) { Pill(text: "Guardar", symbol: "checkmark", prominent: true) }
                .buttonStyle(.plain)
            Button(intent: ReestimateIntent(answer: nil)) { Pill(text: "Repetir", symbol: "arrow.clockwise") }
                .buttonStyle(.plain)
            Link(destination: EstimateLink.review) { Pill(text: "Editar", symbol: "pencil") }
            Spacer(minLength: 0)
            Button(intent: DiscardEstimateIntent()) { Pill(symbol: "xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel("Descartar")
        }
    }

    @ViewBuilder private var failed: some View {
        Label(state.detail ?? "No se pudo estimar.", systemImage: "exclamationmark.triangle")
            .font(.subheadline)
            .foregroundStyle(.orange)
            .lineLimit(2)
        HStack(spacing: 6) {
            Button(intent: ReestimateIntent(answer: nil)) { Pill(text: "Reintentar", symbol: "arrow.clockwise", prominent: true) }
                .buttonStyle(.plain)
            Link(destination: EstimateLink.review) { Pill(text: "Abrir", symbol: "arrow.up.forward.app") }
            Spacer(minLength: 0)
            Button(intent: DiscardEstimateIntent()) { Pill(symbol: "xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel("Descartar")
        }
    }

    private func status(_ title: String, subtitle: String?, symbol: String?) -> some View {
        HStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol).font(.title2).foregroundStyle(.green)
            } else {
                ProgressView()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(1)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if showsKcal, let kcal = state.kcal {
                Text("\(Num.kcal(kcal)) kcal").font(.headline).monospacedDigit()
            }
        }
    }
}

/// Lado derecho de la isla compacta: progreso circular, kcal o estado.
private struct CompactStatus: View {
    let state: EstimateActivityAttributes.ContentState

    var body: some View {
        switch state.phase {
        case .estimating:
            ProgressView(timerInterval: state.startedAt...state.expectedEnd, countsDown: false) {
                EmptyView()
            } currentValueLabel: { EmptyView() }
            .progressViewStyle(.circular)
            .tint(.green)
        case .ready:
            Text(state.kcal.map { Num.kcal($0) } ?? "?")
                .font(.caption.bold())
                .monospacedDigit()
                .foregroundStyle(.green)
        case .saving:
            ProgressView().tint(.green)
        case .queued:
            Image(systemName: "clock").foregroundStyle(.secondary)
        case .saved:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

/// Botón con forma de cápsula (los estilos de botón del sistema no se ven bien en la isla).
private struct Pill: View {
    var text: String?
    var symbol: String?
    var prominent = false

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol) }
            if let text { Text(text).lineLimit(1) }
        }
        .font(.caption.bold())
        .padding(.horizontal, text == nil ? 8 : 10)
        .padding(.vertical, 6)
        .foregroundStyle(prominent ? Color.black : Color.primary)
        .background(prominent ? AnyShapeStyle(Color.green) : AnyShapeStyle(.white.opacity(0.15)), in: Capsule())
    }
}
