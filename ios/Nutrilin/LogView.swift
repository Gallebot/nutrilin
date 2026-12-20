import PhotosUI
import SwiftUI
import UIKit

/// Registrar por foto y/o texto → estimación (Gemini o tabla local de bebidas) → confirmar y guardar.
/// La comida se estima con `EstimateCenter`: sigue aunque salgas de la app y se ve en la Live Activity.
struct LogView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var center = EstimateCenter.shared
    @Environment(\.dismiss) private var dismiss
    var startWithCamera = false
    var alcohol = false
    var resumeEstimate = false

    @State private var text = ""
    @State private var image: UIImage?
    @State private var photoItem: PhotosPickerItem?
    @State private var kind: EntryKind = .comida
    @State private var meal: Meal = .forTime(Date())
    @State private var moment = Date()
    @State private var proposal: Proposal?
    @State private var answer = ""
    @State private var busy = false
    @State private var error: String?
    @State private var showCamera = false
    /// Estimación de `EstimateCenter` que muestra esta pantalla, y la última consulta ya volcada en `proposal`.
    @State private var tracking: UUID?
    @State private var adoptedAttempt: UUID?
    @FocusState private var answerFocused: Bool

    private let drinkSuggestions = ["1 cerveza", "2 cervezas", "1 michelada", "1 tequila", "1 mezcal", "1 copa de vino", "1 mojito", "1 cuba"]

    var body: some View {
        NavigationStack {
            Form {
                if let job = estimatingJob { progress(job) }
                if let proposal { review(proposal) } else { compose }
                if let error { Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) } }
            }
            .navigationTitle(proposal == nil ? (kind == .alcohol ? "Registrar bebida" : "Registrar comida") : "Revisa la estimación")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") {
                        if tracking != nil { Task { await center.discard() } }  // también cierra la Live Activity
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy || estimatingJob?.phase == .estimating { ProgressView() }
                    else if estimatingJob?.phase == .queued { Button("Listo") { dismiss() } }
                    else if proposal != nil { Button("Guardar") { Task { await save() } }.bold() }
                    else { Button("Estimar") { Task { await estimate() } }.disabled(text.trimmingCharacters(in: .whitespaces).isEmpty && image == nil) }
                }
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraPicker(image: $image).ignoresSafeArea()
            }
            .onChange(of: photoItem) { _, item in
                Task {
                    if let data = try? await item?.loadTransferable(type: Data.self), let picked = UIImage(data: data) { image = picked }
                }
            }
            .onAppear {
                defer { state.reviewEstimate = false }
                if let job = center.job, !alcohol, resumeEstimate {
                    resume(job)
                } else {
                    #if DEBUG
                    // Solo para pruebas en el simulador: SIMCTL_CHILD_NUTRILIN_DEBUG_TEXT al lanzar.
                    if let debugText = ProcessInfo.processInfo.environment["NUTRILIN_DEBUG_TEXT"] { text = debugText }
                    #endif
                    if alcohol { kind = .alcohol }
                    if startWithCamera && UIImagePickerController.isSourceTypeAvailable(.camera) { showCamera = true }
                }
            }
            .onChange(of: center.job) { _, job in adopt(job) }
            .onChange(of: state.focusAnswer) { _, focus in
                if focus { answerFocused = proposal?.question?.isEmpty == false; state.focusAnswer = false }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    // MARK: Captura

    @ViewBuilder private var compose: some View {
        Section {
            Picker("Tipo", selection: $kind) {
                Text("Comida").tag(EntryKind.comida)
                Text("Bebida alcohólica").tag(EntryKind.alcohol)
            }
            .pickerStyle(.segmented)
        }
        if kind == .comida {
            Section {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().frame(maxHeight: 220).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(alignment: .topTrailing) {
                            Button { self.image = nil; photoItem = nil } label: {
                                Image(systemName: "xmark.circle.fill").font(.title2).symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.5))
                            }.padding(6).accessibilityLabel("Quitar foto")
                        }
                }
                HStack {
                    Button { showCamera = true } label: { Label("Cámara", systemImage: "camera") }
                        .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
                    Spacer()
                    PhotosPicker(selection: $photoItem, matching: .images) { Label("Fotos", systemImage: "photo.on.rectangle") }
                }
                .buttonStyle(.borderless)
            } header: { Text("Foto (opcional)") }
        }
        Section {
            TextField(kind == .alcohol ? "2 cervezas, 1 mojito…" : "3 tacos de pastor con piña y agua de horchata",
                      text: $text, axis: .vertical)
                .lineLimit(2...5)
            if kind == .alcohol {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(drinkSuggestions, id: \.self) { s in
                            Button(s) { text = s }.buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                }
            }
        } header: { Text(kind == .alcohol ? "¿Qué tomaste?" : "¿Qué comiste?") } footer: {
            Text(kind == .alcohol ? "Las bebidas comunes se calculan sin consultar a Gemini."
                 : "Agrega detalles que no se ven en la foto: «con crema», «solo la mitad», «tortillas de harina».")
        }
        Section {
            if kind == .comida {
                Picker("Momento", selection: $meal) { ForEach(Meal.allCases) { Text($0.label).tag($0) } }
            }
            DatePicker("Cuándo", selection: $moment, in: ...Date().addingTimeInterval(3600))
        }
        Section {
            Button { Task { await estimate() } } label: {
                HStack { Spacer(); Label("Estimar calorías", systemImage: "sparkles").bold(); Spacer() }
            }
            .disabled(busy || estimatingJob != nil || (text.trimmingCharacters(in: .whitespaces).isEmpty && image == nil))
        }
    }

    private var estimatingJob: EstimateCenter.Job? {
        guard let job = center.job, job.id == tracking, job.phase == .estimating || job.phase == .queued else { return nil }
        return job
    }

    private func progress(_ job: EstimateCenter.Job) -> some View {
        Section {
            if job.phase == .queued {
                Label("Guardado para estimarse al sincronizar", systemImage: "clock").foregroundStyle(.secondary)
            } else {
            ProgressView(timerInterval: job.startedAt...job.startedAt.addingTimeInterval(job.expectedSeconds), countsDown: false) {
                Label(job.hasPhoto ? "Gemini está analizando la foto…" : "Gemini está estimando…", systemImage: "sparkles")
            } currentValueLabel: { EmptyView() }
            }
        } footer: {
            Text("Puedes cerrar esta ventana. El resultado llegará a Hoy → Pendientes y a la isla dinámica.")
        }
    }

    // MARK: Revisión

    @ViewBuilder private func review(_ p: Proposal) -> some View {
        if let q = p.question, !q.isEmpty {
            Section {
                Label(q, systemImage: "questionmark.bubble").foregroundStyle(.orange)
                if let answers = p.answers, !answers.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(answers, id: \.self) { quick in
                                Button(quick) { reply(quick) }.buttonStyle(.bordered).controlSize(.small)
                            }
                        }
                    }
                }
                TextField("Tu respuesta", text: $answer).focused($answerFocused)
                Button("Responder y volver a estimar") { reply(answer) }.disabled(answer.isEmpty || busy)
            }
        }
        Section {
            TextField("Nombre", text: binding(\.title))
            HStack {
                Text("kcal")
                Spacer()
                TextField("kcal", value: binding(\.kcal), format: .number).keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing).font(.title3.bold()).frame(maxWidth: 120)
            }
            if p.kind == .alcohol {
                Stepper(value: Binding(get: { proposal?.drinks ?? 1 }, set: { newValue in
                    // Mantiene las kcal por bebida al cambiar la cantidad.
                    if let p = proposal, let old = p.drinks, old > 0 { proposal?.kcal = Int((Double(p.kcal) / old * newValue).rounded()) }
                    proposal?.drinks = newValue
                }), in: 0.5...30, step: 0.5) {
                    Text("Bebidas: \(Num.drinks(proposal?.drinks ?? 1))")
                }
            } else {
                Picker("Momento", selection: $meal) { ForEach(Meal.allCases) { Text($0.label).tag($0) } }
            }
            DatePicker("Cuándo", selection: $moment, in: ...Date().addingTimeInterval(3600))
        } footer: {
            HStack(spacing: 4) {
                Text("Confianza \(p.confidence ?? "media")")
                Text("·")
                Text(p.aiModel ?? "tabla local de bebidas")
            }
        }
        if !p.items.isEmpty {
            Section("Desglose estimado") {
                ForEach(p.items, id: \.self) { item in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.name)
                            if let portion = item.portion { Text(portion).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Text("\(Num.kcal(item.kcal)) kcal").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
        }
        Section {
            Button("Volver a editar la descripción") { proposal = nil }
        } footer: {
            if image != nil { Text("La foto se borra del servidor en 24 horas.") }
        }
    }

    private func binding<T>(_ key: WritableKeyPath<Proposal, T>) -> Binding<T> {
        Binding(get: { proposal![keyPath: key] }, set: { proposal![keyPath: key] = $0 })
    }

    // MARK: Acciones

    private func reply(_ response: String) {
        text = [text, response].filter { !$0.isEmpty }.joined(separator: ". ")
        answer = ""
        Task { await estimate() }
    }

    private func estimate() async {
        error = nil
        let description = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .comida {
            proposal = nil
            await center.start(text: description, photo: image.flatMap { ImageTools.jpeg($0) }, meal: meal, moment: moment, replacing: tracking != nil)
            tracking = center.job?.id
            state.reloadLocal()
            if center.job?.phase == .queued && !state.serverReachable { dismiss() }
            return
        }
        do {
            try state.queueEstimate(text: description, photo: image.flatMap { ImageTools.jpeg($0) }, kind: kind,
                                    meal: nil, at: moment, source: image != nil ? "foto" : "texto")
            dismiss()
        } catch { self.error = error.localizedDescription }
    }

    /// Retoma la estimación pendiente (al volver desde la Live Activity o reabrir el registro).
    private func resume(_ job: EstimateCenter.Job) {
        kind = .comida
        text = job.text
        meal = job.meal
        moment = job.moment
        image = center.photo
        tracking = job.id
        adopt(job)
        if state.focusAnswer {
            answerFocused = proposal?.question?.isEmpty == false
            state.focusAnswer = false
        }
    }

    private func adopt(_ job: EstimateCenter.Job?) {
        guard let tracking else { return }
        guard let job, job.id == tracking else {
            dismiss()  // se guardó o descartó desde la Live Activity
            return
        }
        guard job.attempt != adoptedAttempt else {
            if job.phase == .ready, let message = job.error { error = message }
            return
        }
        switch job.phase {
        case .ready:
            adoptedAttempt = job.attempt
            meal = job.meal
            proposal = job.proposal
            error = job.error
        case .failed:
            adoptedAttempt = job.attempt
            error = job.error
        default:
            break
        }
    }

    private func save() async {
        guard let p = proposal else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let input = EntryInput(proposal: p, at: moment, meal: meal, source: image != nil ? "foto" : "texto")
            if let id = center.job?.queueID, tracking != nil {
                try Outbox.confirm(id, input: input)
                state.reloadLocal()
                Task { await state.sync() }
            } else { try await state.save(input) }
            if tracking != nil {
                tracking = nil
                await center.complete()
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

enum ImageTools {
    /// 768 px por lado: Gemini cobra ~258 tokens por imagen de ese tamaño, suficiente para reconocer la comida.
    static func jpeg(_ image: UIImage, maxSide: CGFloat = 768, quality: CGFloat = 0.7) -> Data? {
        let size = image.size
        let scale = min(1, maxSide / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        return resized.jpegData(compressionQuality: quality)
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    @Binding var image: UIImage?
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            parent.image = info[.originalImage] as? UIImage
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
