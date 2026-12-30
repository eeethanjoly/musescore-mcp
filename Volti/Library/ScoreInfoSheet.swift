import SwiftUI
import UniformTypeIdentifiers

struct ScoreInfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    let id: UUID

    var body: some View {
        NavigationStack {
            ScoreInfoForm(id: id)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
        }
    }
}

/// La fiche d'une partition. Chaque champ s'enregistre au fil de la saisie.
struct ScoreInfoForm: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let id: UUID

    @State private var replacing = false
    @State private var newTag = ""

    static let keys = ["Do majeur", "Do mineur", "Do♯ majeur", "Do♯ mineur", "Ré♭ majeur", "Ré majeur", "Ré mineur", "Mi♭ majeur", "Mi♭ mineur",
                       "Mi majeur", "Mi mineur", "Fa majeur", "Fa mineur", "Fa♯ majeur", "Fa♯ mineur", "Sol♭ majeur", "Sol majeur", "Sol mineur",
                       "La♭ majeur", "Sol♯ mineur", "La majeur", "La mineur", "Si♭ majeur", "Si♭ mineur", "Si majeur", "Si mineur"]

    private func field<T>(_ path: WritableKeyPath<Score, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { app.library.scores[id]?[keyPath: path] ?? fallback },
                set: { value in app.library.update(id) { $0[keyPath: path] = value } })
    }

    var body: some View {
        Group {
            if let score = app.library.scores[id] {
                form(score).navigationTitle("Fiche")
            } else {
                ContentUnavailableView("Partition supprimée", systemImage: "music.note")
            }
        }
        .fileImporter(isPresented: $replacing, allowedContentTypes: [.pdf]) { result in
            guard case let .success(url) = result else { return }
            Task {
                do {
                    try await Importer(library: app.library).replaceFile(of: id, with: url)
                    app.say("PDF remplacé, annotations gardées", tone: .success)
                } catch { app.say(error.localizedDescription, tone: .problem) }
            }
        }
    }

    private func form(_ score: Score) -> some View {
        Form {
            Section {
                TextField("Titre", text: field(\.title, ""), axis: .vertical).font(.engraved(.title3))
                SuggestingField(title: "Compositeur", text: field(\.composer, ""), suggestions: app.library.composers.map(\.name))
                SuggestingField(title: "Genre", text: field(\.genre, ""), suggestions: app.library.genres.map(\.name))
            }
            Section("Étiquettes") {
                TagEditor(tags: field(\.tags, []), known: app.library.tags.map(\.name))
            }
            Section {
                Picker("Tonalité", selection: field(\.key, "")) {
                    Text("Non précisée").tag("")
                    ForEach(Self.keys, id: \.self) { Text($0).tag($0) }
                }
                LabeledContent("Note") { Stars(rating: field(\.rating, 0)) }
                Picker("Difficulté", selection: field(\.difficulty, 0)) {
                    Text("Non précisée").tag(0)
                    Text("Facile").tag(1)
                    Text("Moyenne").tag(2)
                    Text("Difficile").tag(3)
                }
                DurationField(seconds: field(\.duration, nil))
                Toggle("Favori", isOn: field(\.isFavorite, false))
                Picker("Programme MIDI", selection: field(\.program, nil)) {
                    Text("Aucun").tag(Int?.none)
                    ForEach(1...128, id: \.self) { Text("\($0)").tag(Int?.some($0)) }
                }
            }
            Section("Notes personnelles") {
                TextField("Doigtés à revoir, conseils du prof…", text: field(\.notes, ""), axis: .vertical).lineLimit(3...10)
            }
            if !score.bookmarks.isEmpty {
                Section("Signets") {
                    ForEach(score.bookmarks) { mark in
                        Button { dismiss(); app.reader?.close(); app.open(score, bookmark: mark) } label: {
                            LabeledContent(mark.title, value: score.pageIndex(mark.page).map { "p. \($0 + 1)" } ?? "")
                        }
                    }
                    .onDelete { offsets in app.library.update(id) { $0.bookmarks.remove(atOffsets: offsets) } }
                }
            }
            Section {
                LabeledContent("Pages", value: "\(score.pages.count)")
                LabeledContent("Taille du PDF", value: ByteCountFormatter.string(fromByteCount: Int64(score.file.size), countStyle: .file))
                LabeledContent("Ajoutée le", value: score.addedAt.formatted(date: .long, time: .omitted))
                if let total = app.library.local[id]?.practice.values.reduce(0, +), total >= 60 {
                    LabeledContent("Temps passé dessus", value: total.clock)
                }
                Button("Remplacer le PDF…") { replacing = true }
            } footer: {
                Text("En remplaçant le PDF, tes annotations, signets et renvois restent en place.")
            }
        }
    }
}

/// Un champ texte qui propose les valeurs déjà utilisées.
struct SuggestingField: View {
    let title: String
    @Binding var text: String
    let suggestions: [String]
    @FocusState private var focused: Bool

    private var matches: [String] {
        let t = text.searchable
        return suggestions.filter { $0 != text && (t.isEmpty || $0.searchable.contains(t)) }.prefix(8).map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(title, text: $text).focused($focused).autocorrectionDisabled()
            if focused, !matches.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(matches, id: \.self) { m in
                            Button(m) { text = m; focused = false }.buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                }
            }
        }
    }
}

struct TagEditor: View {
    @Binding var tags: [String]
    let known: [String]
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !tags.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(tags, id: \.self) { tag in
                        Button { tags.removeAll { $0 == tag } } label: {
                            HStack(spacing: 5) { Text(tag); Image(systemName: "xmark").imageScale(.small) }
                                .font(.subheadline)
                                .padding(.horizontal, 11).padding(.vertical, 6)
                                .background(Color.crayonBleu.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Retirer l'étiquette \(tag)")
                    }
                }
            }
            HStack {
                TextField("Ajouter une étiquette", text: $draft).onSubmit(add).submitLabel(.done).autocorrectionDisabled()
                if !draft.isEmpty { Button("Ajouter", action: add) }
            }
            let ideas = known.filter { !tags.contains($0) && (draft.isEmpty || $0.searchable.contains(draft.searchable)) }.prefix(10)
            if !ideas.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack { ForEach(Array(ideas), id: \.self) { t in Button(t) { tags.append(t); draft = "" }.buttonStyle(.bordered).controlSize(.small) } }
                }
            }
        }
    }

    private func add() {
        let clean = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty, !tags.contains(where: { $0.searchable == clean.searchable }) { tags.append(clean) }
        draft = ""
    }
}

/// Range ses enfants à la ligne, comme des mots.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(in: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = place(in: bounds.width, subviews: subviews)
        for (view, origin) in zip(subviews, result.origins) {
            view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func place(in width: CGFloat, subviews: Subviews) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (origins, CGSize(width: widest, height: y + line))
    }
}

struct DurationField: View {
    @Binding var seconds: Int?

    var body: some View {
        LabeledContent("Durée") {
            HStack(spacing: 4) {
                number(value: Binding(get: { (seconds ?? 0) / 60 }, set: { seconds = $0 * 60 + (seconds ?? 0) % 60 }), label: "Minutes")
                Text("min").foregroundStyle(.secondary)
                number(value: Binding(get: { (seconds ?? 0) % 60 }, set: { seconds = ((seconds ?? 0) / 60) * 60 + min(max($0, 0), 59) }), label: "Secondes")
                Text("s").foregroundStyle(.secondary)
            }
        }
    }

    private func number(value: Binding<Int>, label: String) -> some View {
        TextField(label, value: value, format: .number)
            .keyboardType(.numberPad)
            .multilineTextAlignment(.trailing)
            .frame(width: 44)
            .accessibilityLabel(label)
    }
}

/// Modifier plusieurs partitions d'un coup : seuls les champs remplis sont appliqués.
struct BatchEditSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let ids: Set<UUID>
    let done: () -> Void

    @State private var composer = ""
    @State private var genre = ""
    @State private var tags: [String] = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SuggestingField(title: "Compositeur", text: $composer, suggestions: app.library.composers.map(\.name))
                    SuggestingField(title: "Genre", text: $genre, suggestions: app.library.genres.map(\.name))
                } footer: { Text("Un champ laissé vide ne change rien.") }
                Section("Étiquettes à ajouter") { TagEditor(tags: $tags, known: app.library.tags.map(\.name)) }
            }
            .navigationTitle("Modifier \(plural(ids.count, "partition", "partitions"))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Appliquer", action: apply).disabled(composer.isEmpty && genre.isEmpty && tags.isEmpty) }
            }
        }
    }

    private func apply() {
        for id in ids {
            app.library.update(id) { s in
                if !composer.isEmpty { s.composer = composer }
                if !genre.isEmpty { s.genre = genre }
                for t in tags where !s.tags.contains(t) { s.tags.append(t) }
            }
        }
        app.say("\(plural(ids.count, "partition modifiée", "partitions modifiées"))", tone: .success)
        done()
        dismiss()
    }
}

struct AddToSetlistSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let scores: [UUID]
    let done: () -> Void
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Nouvelle setlist") {
                    HStack {
                        TextField("Nom", text: $name)
                        Button("Créer") {
                            let list = Setlist(title: name.trimmingCharacters(in: .whitespaces))
                            app.library.save(list)
                            add(to: list)
                        }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if !app.library.setlists.isEmpty {
                    Section("Setlists") {
                        ForEach(app.library.sortedSetlists) { list in
                            Button { add(to: list) } label: { LabeledContent(list.title, value: "\(list.entries.count)") }
                        }
                    }
                }
            }
            .navigationTitle("Ajouter à une setlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func add(to list: Setlist) {
        // Dans l'ordre des titres, pas dans l'ordre des touchers.
        let sorted = scores.compactMap { app.library.scores[$0] }.sorted { $0.title.sortKey < $1.title.sortKey }.map(\.id)
        app.library.add(sorted, toSetlist: list.id)
        app.say("Ajouté à « \(list.title) »", tone: .success)
        done()
        dismiss()
    }
}
