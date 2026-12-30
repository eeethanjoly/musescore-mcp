import SwiftUI

struct SetlistScreen: View {
    @Environment(AppModel.self) private var app
    let id: UUID

    @State private var adding = false
    @State private var editing = false
    @State private var share: SharePackage?
    @State private var note: SetlistEntry?
    @State private var working = false

    var body: some View {
        if let list = app.library.setlists[id] {
            content(list)
        } else {
            ContentUnavailableView("Setlist supprimée", systemImage: "list.number")
        }
    }

    private func total(_ list: Setlist) -> Int { list.entries.compactMap { $0.score.flatMap { app.library.scores[$0]?.duration } }.reduce(0, +) }

    private func content(_ list: Setlist) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text(list.title).font(.engraved(.largeTitle))
                    HStack(spacing: 14) {
                        if let date = list.date { Label(date.formatted(date: .long, time: .omitted), systemImage: "calendar") }
                        Label(plural(list.entries.filter { $0.score != nil }.count, "morceau", "morceaux"), systemImage: "music.note")
                        if total(list) > 0 { Label(total(list).clock, systemImage: "clock") }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    if !list.notes.isEmpty { Text(list.notes).font(.subheadline) }
                    Button { app.play(list) } label: { Label("Jouer du début", systemImage: "play.fill").padding(.horizontal, 10) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(list.entries.isEmpty)
                        .accessibilityIdentifier("jouer")
                }
                .padding(.vertical, 6)
                .listRowSeparator(.hidden)
            }
            Section {
                ForEach(Array(list.entries.enumerated()), id: \.element.id) { index, entry in
                    row(entry, index: index, in: list)
                }
                .onMove { from, to in app.library.update(setlist: id) { $0.entries.move(fromOffsets: from, toOffset: to) } }
                .onDelete { offsets in app.library.update(setlist: id) { $0.entries.remove(atOffsets: offsets) } }
                if list.entries.isEmpty {
                    ContentUnavailableView("Setlist vide", systemImage: "music.note.list", description: Text("Ajoute les morceaux dans l'ordre où tu les joues."))
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(list.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Actions", systemImage: "ellipsis.circle") {
                    Button("Nom, date et notes…", systemImage: "square.and.pencil") { editing = true }
                    Button("Dupliquer", systemImage: "plus.square.on.square") {
                        var copy = Setlist(title: list.title + " (copie)", date: list.date, entries: list.entries.map { SetlistEntry(score: $0.score, bookmark: $0.bookmark, note: $0.note) })
                        copy.notes = list.notes
                        app.library.save(copy)
                    }
                    Button("Partager en un seul PDF", systemImage: "square.and.arrow.up") { export(list) }.disabled(working)
                    Divider()
                    Button("Supprimer la setlist", systemImage: "trash", role: .destructive) { app.library.delete(setlist: id) }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Ajouter", systemImage: "plus") {
                    Button("Des morceaux…", systemImage: "music.note") { adding = true }
                    Button("Une pause ou un rappel", systemImage: "pause.circle") { note = SetlistEntry(score: nil, note: "") }
                }
            }
        }
        .sheet(isPresented: $adding) { ScorePicker { ids in app.library.add(ids, toSetlist: id) } }
        .sheet(isPresented: $editing) { SetlistEditor(id: id) }
        .sharing($share)
        .alert("Pause ou rappel", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } }), presenting: note) { entry in
            TextField("Accorder, saluer, changer de siège…", text: Binding(get: { note?.note ?? "" }, set: { note?.note = $0 }))
            Button("Annuler", role: .cancel) {}
            Button("OK") {
                guard let done = note else { return }
                app.library.update(setlist: id) { l in
                    if let i = l.entries.firstIndex(where: { $0.id == entry.id }) { l.entries[i].note = done.note } else { l.entries.append(done) }
                }
            }
        }
    }

    @ViewBuilder private func row(_ entry: SetlistEntry, index: Int, in list: Setlist) -> some View {
        if let score = entry.score.flatMap({ app.library.scores[$0] }) {
            let mark = entry.bookmark.flatMap { b in score.bookmarks.first { $0.id == b } }
            Button { app.play(list, from: index) } label: {
                HStack(spacing: 14) {
                    Text("\(index + 1)").font(.engraved(.title3, weight: .regular)).monospacedDigit().foregroundStyle(.secondary).frame(width: 30, alignment: .trailing)
                    ScoreThumbnail(score: score).frame(width: 36, height: 50)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mark?.title ?? score.title).font(.engraved(.body)).lineLimit(1)
                        Text(mark == nil ? score.composer : score.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if let d = score.duration, d > 0 { Text(d.clock).font(.subheadline).monospacedDigit().foregroundStyle(.secondary) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            Button { note = entry } label: {
                HStack(spacing: 14) {
                    Image(systemName: entry.score == nil ? "pause.circle" : "questionmark.circle").foregroundStyle(Color.crayonRouge).frame(width: 30, alignment: .trailing)
                    Text(entry.score == nil ? (entry.note.isEmpty ? "Pause" : entry.note) : (entry.score.map { app.library.trash[$0] != nil } == true ? "À la corbeille" : "Partition absente de cet appareil")).italic()
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(entry.score != nil)
        }
    }

    private func export(_ list: Setlist) {
        working = true
        app.say("Préparation du PDF…")
        Task {
            defer { working = false }
            do {
                let scores = list.entries.compactMap { $0.score.flatMap { app.library.scores[$0] } }
                share = SharePackage(urls: [try await Exporter(library: app.library).annotated(scores, name: list.title)])
            } catch { app.say(error.localizedDescription, tone: .problem) }
        }
    }
}

struct SetlistEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let id: UUID

    private func field<T>(_ path: WritableKeyPath<Setlist, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { app.library.setlists[id]?[keyPath: path] ?? fallback }, set: { v in app.library.update(setlist: id) { $0[keyPath: path] = v } })
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Nom", text: field(\.title, "")).font(.engraved(.title3))
                Toggle("Date", isOn: Binding(get: { app.library.setlists[id]?.date != nil }, set: { on in app.library.update(setlist: id) { $0.date = on ? Date() : nil } }))
                if app.library.setlists[id]?.date != nil {
                    DatePicker("Le", selection: Binding(get: { app.library.setlists[id]?.date ?? Date() }, set: { d in app.library.update(setlist: id) { $0.date = d } }), displayedComponents: .date)
                }
                Section("Notes") { TextField("Lieu, tenue, contacts…", text: field(\.notes, ""), axis: .vertical).lineLimit(3...8) }
            }
            .navigationTitle("Setlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Choisir des partitions, dans l'ordre où on les touche.
struct ScorePicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let done: ([UUID]) -> Void

    @State private var search = ""
    @State private var chosen: [UUID] = []

    var body: some View {
        NavigationStack {
            List(app.library.find(.all, text: search, sort: .title)) { score in
                Button { if let i = chosen.firstIndex(of: score.id) { chosen.remove(at: i) } else { chosen.append(score.id) } } label: {
                    HStack {
                        ScoreRow(score: score, isSelected: nil)
                        if let i = chosen.firstIndex(of: score.id) {
                            Text("\(i + 1)").font(.footnote.bold()).monospacedDigit().foregroundStyle(.white)
                                .frame(minWidth: 26, minHeight: 26).background(Color.crayonBleu, in: Circle())
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .searchable(text: $search, prompt: "Titre, compositeur…")
            .navigationTitle(chosen.isEmpty ? "Choisir des morceaux" : plural(chosen.count, "choisi", "choisis"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Ajouter") { done(chosen); dismiss() }.disabled(chosen.isEmpty) }
            }
        }
    }
}
