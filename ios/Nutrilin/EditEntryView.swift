import SwiftUI

struct EditEntryView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let entry: Entry
    @State private var title = ""
    @State private var kcal = 0
    @State private var drinks = 1.0
    @State private var water = 250
    @State private var meal: Meal = .comida
    @State private var moment = Date()
    @State private var photo: UIImage?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if let photo {
                    Section { Image(uiImage: photo).resizable().scaledToFill().frame(maxHeight: 220).clipped().clipShape(RoundedRectangle(cornerRadius: 12)) }
                }
                Section {
                    TextField("Nombre", text: $title)
                    switch entry.kind {
                    case .agua:
                        Stepper("Agua: \(water) ml", value: $water, in: 50...5000, step: 50)
                    case .alcohol:
                        kcalField
                        Stepper("Bebidas: \(Num.drinks(drinks))", value: $drinks, in: 0.5...30, step: 0.5)
                    case .comida:
                        kcalField
                        Picker("Momento", selection: $meal) { ForEach(Meal.allCases) { Text($0.label).tag($0) } }
                    }
                    DatePicker("Cuándo", selection: $moment)
                } footer: {
                    Text("Origen: \(entry.source)\(entry.aiModel.map { " · \($0)" } ?? "")")
                }
                if let items = entry.items, !items.isEmpty {
                    Section("Desglose estimado") {
                        ForEach(items, id: \.self) { item in
                            HStack { Text(item.name); Spacer(); Text("\(Num.kcal(item.kcal)) kcal").foregroundStyle(.secondary) }
                        }
                    }
                }
                if let description = entry.description, !description.isEmpty {
                    Section("Descripción") { Text(description) }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                Section {
                    Button("Eliminar registro", role: .destructive) {
                        Task { await state.delete(entry); dismiss() }
                    }
                } footer: { Text("También se quita de Apple Salud.") }
            }
            .navigationTitle("Editar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else { Button("Guardar") { Task { await save() } }.bold() }
                }
            }
            .onAppear {
                title = entry.title; kcal = entry.kcal; drinks = entry.drinks ?? 1; water = entry.waterMl ?? 250
                meal = entry.meal ?? .forTime(entry.moment); moment = entry.moment
            }
            .task {
                if let id = entry.photoId, let data = try? await state.client?.photo(id) { photo = UIImage(data: data) }
            }
        }
    }

    private var kcalField: some View {
        HStack {
            Text("kcal"); Spacer()
            TextField("kcal", value: $kcal, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(maxWidth: 120)
        }
    }

    private func save() async {
        busy = true; defer { busy = false }
        var input = EntryInput(uid: entry.uid, kind: entry.kind, meal: entry.kind == .comida ? meal : entry.meal, title: title,
                               description: entry.description, at: moment, kcal: entry.kind == .agua ? 0 : kcal,
                               proteinG: entry.proteinG, carbsG: entry.carbsG, fatG: entry.fatG,
                               drinks: entry.kind == .alcohol ? drinks : nil, waterMl: entry.kind == .agua ? water : nil,
                               items: entry.items, source: entry.source, confidence: entry.confidence, aiModel: entry.aiModel)
        input.photoId = nil
        do { try await state.update(entry, with: input); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}
