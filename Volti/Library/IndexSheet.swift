import SwiftUI

/// Transformer un sommaire en signets : on vérifie les pages avant d'ajouter.
struct IndexSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let reader: ReaderModel
    let entries: [IndexEntry]
    /// Un index de tableur suit les numéros imprimés, souvent décalés par rapport au PDF.
    let canShift: Bool
    @State private var offset = 0

    private var sample: [IndexEntry] { Array(entries.prefix(6)) }

    var body: some View {
        NavigationStack {
            Form {
                if canShift {
                    Section {
                        Stepper("Décalage : \(offset > 0 ? "+" : "")\(offset) pages", value: $offset, in: -400...400)
                    } footer: { Text("Les numéros imprimés commencent souvent après la couverture. Règle le décalage jusqu'à ce que la page montrée soit la bonne.") }
                }
                Section(plural(entries.count, "morceau trouvé", "morceaux trouvés")) {
                    ForEach(sample, id: \.self) { e in
                        HStack(spacing: 14) {
                            if let page = page(e), let images = reader.images { PageThumbnail(images: images, page: page, width: 64).frame(width: 64, height: 88) }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.title).font(.engraved(.body)).lineLimit(2)
                                Text(page(e) == nil ? "Hors du PDF" : "Page \(e.page + offset) du PDF").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                    if entries.count > sample.count { Text("Et \(entries.count - sample.count) autres.").foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Signets depuis un sommaire")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Ajouter", action: add) }
            }
        }
    }

    private func page(_ e: IndexEntry) -> PageRef? { reader.score?.pages.first { $0.source == e.page + offset - 1 } }

    private func add() {
        guard let id = reader.score?.id else { return }
        var added = 0
        app.library.update(id) { added = $0.addBookmarks(entries, offset: offset) }
        dismiss()
        app.say(added == 0 ? "Ces signets sont déjà là." : plural(added, "signet ajouté", "signets ajoutés"), tone: added == 0 ? .info : .success)
    }
}
