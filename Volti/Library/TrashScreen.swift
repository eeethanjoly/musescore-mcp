import SwiftUI

/// Les partitions supprimées, récupérables pendant trente jours.
struct TrashScreen: View {
    @Environment(AppModel.self) private var app
    @State private var toErase: Set<UUID> = []

    private var scores: [Score] { app.library.trash.values.sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) } }

    var body: some View {
        List(scores) { score in
            HStack(spacing: 14) {
                ScoreThumbnail(score: score).frame(width: 42, height: 58)
                VStack(alignment: .leading, spacing: 2) {
                    Text(score.title).font(.engraved(.body)).lineLimit(1)
                    Text(remaining(score)).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button("Récupérer") {
                    app.library.restore([score.id])
                    app.say("« \(score.title) » est de retour", tone: .success)
                }
                .buttonStyle(.bordered)
            }
            .swipeActions { Button("Effacer", role: .destructive) { toErase = [score.id] } }
        }
        .listStyle(.plain)
        .overlay {
            if scores.isEmpty {
                ContentUnavailableView("La corbeille est vide", systemImage: "trash", description: Text("Une partition supprimée reste ici \(Library.trashDays) jours, avec ses annotations."))
            }
        }
        .navigationTitle("Corbeille")
        .toolbar {
            if !scores.isEmpty {
                Button("Vider", role: .destructive) { toErase = Set(scores.map(\.id)) }
            }
        }
        .confirmationDialog(toErase.count > 1 ? "Effacer \(toErase.count) partitions pour toujours ?" : "Effacer cette partition pour toujours ?",
                            isPresented: Binding(get: { !toErase.isEmpty }, set: { if !$0 { toErase = [] } }), titleVisibility: .visible) {
            Button("Effacer pour toujours", role: .destructive) { app.library.erase(toErase); toErase = [] }
        } message: { Text("Les annotations seront perdues, ici et sur tes autres appareils.") }
    }

    private func remaining(_ score: Score) -> String {
        let days = Library.trashDays - Int(Date().timeIntervalSince(score.deletedAt ?? Date()) / 86_400)
        return days > 1 ? "Effacée dans \(days) jours" : "Effacée demain"
    }
}

/// Fusionner : choisir l'ordre et le titre.
struct MergeSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let done: () -> Void

    @State private var ids: [UUID]
    @State private var title = ""
    @State private var working = false

    init(ids: [UUID], done: @escaping () -> Void) {
        _ids = State(initialValue: ids)
        self.done = done
    }

    var body: some View {
        NavigationStack {
            List {
                Section { TextField("Titre du recueil", text: $title).font(.engraved(.title3)) }
                Section {
                    ForEach(ids, id: \.self) { id in
                        if let score = app.library.scores[id] {
                            HStack(spacing: 14) {
                                ScoreThumbnail(score: score).frame(width: 36, height: 50)
                                Text(score.title).font(.engraved(.body)).lineLimit(1)
                            }
                        }
                    }
                    .onMove { ids.move(fromOffsets: $0, toOffset: $1) }
                } footer: { Text("Glisse pour changer l'ordre. Chaque morceau reçoit un signet, et tes annotations suivent. Les partitions d'origine restent dans ta bibliothèque.") }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Fusionner")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() } else { Button("Fusionner", action: merge).disabled(ids.count < 2) }
                }
            }
        }
    }

    private func merge() {
        working = true
        Task {
            defer { working = false }
            do {
                let clean = title.trimmingCharacters(in: .whitespaces)
                let new = try await Assembler(library: app.library).merge(ids, title: clean.isEmpty ? "Recueil" : clean)
                dismiss()
                done()
                app.say("« \(new.title) » : \(plural(new.pages.count, "page", "pages"))", tone: .success)
            } catch { app.say(error.localizedDescription, tone: .problem) }
        }
    }
}
