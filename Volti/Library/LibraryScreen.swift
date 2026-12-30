import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum LibrarySection: Hashable {
    case scores(LibraryFilter)
    case composers, genres, tags, practice, trash
    case setlist(UUID)
}

struct LibraryScreen: View {
    @Environment(AppModel.self) private var app
    @State private var section: LibrarySection? = .scores(.all)
    @State private var columns: NavigationSplitViewVisibility = .automatic
    @State private var showsSettings = false
    @State private var tool: ReaderPanel?
    @State private var newSetlist = false
    @State private var setlistName = ""

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
                .navigationTitle("Volti")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Réglages", systemImage: "gearshape") { showsSettings = true }
                    }
                }
        } detail: {
            NavigationStack {
                detail
                    .navigationDestination(for: LibraryFilter.self) { ScoreCollection(filter: $0) }
            }
            .id(section)
        }
        .sheet(isPresented: $showsSettings) { SettingsScreen() }
        .sheet(item: $tool) { panel in
            NavigationStack {
                ToolPanel(panel: panel, reader: nil)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { tool = nil } } }
            }
            .presentationDetents([.medium, .large])
        }
        .alert("Nouvelle setlist", isPresented: $newSetlist) {
            TextField("Nom du concert ou de la répétition", text: $setlistName)
            Button("Annuler", role: .cancel) {}
            Button("Créer") {
                let clean = setlistName.trimmingCharacters(in: .whitespaces)
                let list = Setlist(title: clean.isEmpty ? "Setlist" : clean)
                app.library.save(list)
                section = .setlist(list.id)
            }
        }
    }

    private var sidebar: some View {
        List(selection: $section) {
            Section {
                row(.scores(.all), "Partitions", "music.note.list", count: app.library.scores.count)
                row(.scores(.recent), "Récentes", "clock")
                row(.scores(.favorites), "Favoris", "heart")
                row(.practice, "Mon travail", "chart.bar")
            }
            Section("Setlists") {
                ForEach(app.library.sortedSetlists) { list in
                    NavigationLink(value: LibrarySection.setlist(list.id)) {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(list.title).lineLimit(1)
                                if let date = list.date {
                                    Text(date, format: .dateTime.day().month().year()).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } icon: { Image(systemName: "list.number") }
                    }
                    .contextMenu {
                        Button("Supprimer", systemImage: "trash", role: .destructive) { remove(list) }
                    }
                }
                Button("Nouvelle setlist", systemImage: "plus") {
                    setlistName = ""
                    newSetlist = true
                }
                .foregroundStyle(.tint)
            }
            Section("Parcourir") {
                row(.composers, "Compositeurs", "person.2")
                row(.genres, "Genres", "square.stack")
                row(.tags, "Étiquettes", "tag")
                if !app.library.trash.isEmpty { row(.trash, "Corbeille", "trash", count: app.library.trash.count) }
            }
            Section("Outils") {
                Button("Métronome", systemImage: "metronome") { tool = .metronome }
                Button("Accordeur", systemImage: "tuningfork") { tool = .tuner }
                Button("Clavier et diapason", systemImage: "pianokeys") { tool = .keyboard }
            }
            .foregroundStyle(.primary)
            if app.sync.isOn { Section { SyncBadge() } }
        }
        .listStyle(.sidebar)
    }

    private func row(_ value: LibrarySection, _ title: String, _ icon: String, count: Int? = nil) -> some View {
        NavigationLink(value: value) { Label(title, systemImage: icon) }
            .badge(count ?? 0)
    }

    private func remove(_ list: Setlist) {
        if section == .setlist(list.id) { section = .scores(.all) }
        app.library.delete(setlist: list.id)
    }

    @ViewBuilder private var detail: some View {
        switch section ?? .scores(.all) {
        case let .scores(filter): ScoreCollection(filter: filter)
        case .composers: FacetList(title: "Compositeurs", facets: app.library.composers, icon: "person") { .composer($0) }
        case .genres: FacetList(title: "Genres", facets: app.library.genres, icon: "square.stack") { .genre($0) }
        case .tags: FacetList(title: "Étiquettes", facets: app.library.tags, icon: "tag") { .tag($0) }
        case let .setlist(id): SetlistScreen(id: id)
        case .practice: PracticeScreen()
        case .trash: TrashScreen()
        }
    }
}

struct SyncBadge: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Button { app.sync.syncNow() } label: {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
            } icon: {
                if case .working = app.sync.status { ProgressView().controlSize(.small) }
                else { Image(systemName: icon).foregroundStyle(isProblem ? Color.crayonRouge : Color.crayonBleu) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Synchronise maintenant")
    }

    private var isProblem: Bool { if case .failed = app.sync.status { true } else { false } }
    private var icon: String { isProblem ? "exclamationmark.icloud" : "checkmark.icloud" }

    private var title: String {
        switch app.sync.status {
        case .off: "Synchronisation arrêtée"
        case .idle: "Synchronisé"
        case let .working(text): text
        case .failed: "Synchronisation en attente"
        }
    }

    private var detail: String? {
        if case let .failed(message) = app.sync.status { return message }
        guard let date = app.sync.lastSync else { return nil }
        return "Dernière fois : " + date.formatted(.relative(presentation: .named))
    }
}

struct FacetList: View {
    let title: String
    let facets: [Library.Facet]
    let icon: String
    let filter: (String) -> LibraryFilter

    var body: some View {
        List(facets) { facet in
            NavigationLink(value: filter(facet.name)) {
                Label(facet.name, systemImage: icon).badge(facet.count)
            }
        }
        .overlay {
            if facets.isEmpty {
                ContentUnavailableView("Rien ici pour l'instant", systemImage: icon,
                                       description: Text("Remplis ce champ dans la fiche d'une partition pour la retrouver ici."))
            }
        }
        .navigationTitle(title)
    }
}

/// Les partitions, en vignettes ou en liste.
struct ScoreCollection: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsWindows
    let filter: LibraryFilter

    @State private var search = ""
    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var sheet: CollectionSheet?
    @State private var picksFiles = false
    @State private var picksPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var share: SharePackage?
    @State private var toDelete: Set<UUID> = []
    @State private var isTargeted = false

    private var scores: [Score] { app.library.find(filter, text: search, sort: app.preferences.value.librarySort) }

    var body: some View {
        content
            .navigationTitle(selecting ? plural(selection.count, "sélectionnée", "sélectionnées") : filter.title)
            .searchable(text: $search, prompt: "Titre, compositeur, étiquette…")
            .toolbar { toolbar }
            .sheet(item: $sheet) { SheetContent(sheet: $0, selection: $selection, selecting: $selecting) }
            .sharing($share)
            .fileImporter(isPresented: $picksFiles, allowedContentTypes: Importer.types, allowsMultipleSelection: true) { result in
                switch result {
                case let .success(urls): Task { await app.add(urls) }
                case let .failure(error): app.say(error.localizedDescription, tone: .problem)
                }
            }
            .photosPicker(isPresented: $picksPhotos, selection: $photos, matching: .images)
            .onChange(of: photos) { _, new in importPhotos(new) }
            .dropDestination(for: DroppedFile.self) { items, _ in
                Task { await app.add(items.map(\.url)) }
                return true
            } isTargeted: { isTargeted = $0 }
            .overlay { if isTargeted { RoundedRectangle(cornerRadius: 18).strokeBorder(Color.crayonBleu, lineWidth: 4).padding(6).allowsHitTesting(false) } }
            .confirmationDialog(deleteTitle, isPresented: Binding(get: { !toDelete.isEmpty }, set: { if !$0 { toDelete = [] } }), titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) {
                    app.library.delete(scores: toDelete)
                    selection.subtract(toDelete)
                    toDelete = []
                    if selection.isEmpty { selecting = false }
                }
            } message: { Text("Tu pourras \(toDelete.count > 1 ? "les" : "la") récupérer pendant \(Library.trashDays) jours dans la corbeille.") }
    }

    private var deleteTitle: String { toDelete.count > 1 ? "Supprimer \(toDelete.count) partitions ?" : "Supprimer cette partition ?" }

    @ViewBuilder private var content: some View {
        let list = scores
        if app.library.scores.isEmpty {
            EmptyLibrary(pickFiles: { picksFiles = true }, fromComputer: { sheet = .computer })
        } else if list.isEmpty {
            if search.isEmpty {
                ContentUnavailableView(emptyTitle, systemImage: "music.note", description: Text(emptyText))
            } else {
                ContentUnavailableView.search(text: search)
            }
        } else if app.preferences.value.libraryAsList {
            List(list) { score in
                ScoreRow(score: score, isSelected: selecting ? selection.contains(score.id) : nil)
                    .contentShape(Rectangle())
                    .onTapGesture { tapped(score) }
                    .contextMenu { menu(score) }
                    .swipeActions(edge: .trailing) { Button("Supprimer", role: .destructive) { toDelete = [score.id] } }
                    .swipeActions(edge: .leading) {
                        Button(score.isFavorite ? "Retirer" : "Favori", systemImage: "heart") { app.library.update(score.id) { $0.isFavorite.toggle() } }
                            .tint(.crayonRouge)
                    }
            }
            .listStyle(.plain)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 22, alignment: .top)], spacing: 26) {
                    ForEach(list) { score in
                        Button { tapped(score) } label: {
                            ScoreCard(score: score, isSelected: selecting ? selection.contains(score.id) : nil)
                        }
                        .buttonStyle(PressedScale())
                        .contextMenu { menu(score) }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
        }
    }

    private var emptyTitle: String {
        switch filter {
        case .recent: "Rien de joué récemment"
        case .favorites: "Pas encore de favori"
        default: "Aucune partition"
        }
    }

    private var emptyText: String {
        switch filter {
        case .recent: "Les partitions que tu ouvres apparaîtront ici."
        case .favorites: "Garde le doigt sur une partition, puis choisis Favori."
        default: "Aucune partition ne correspond."
        }
    }

    private func tapped(_ score: Score) {
        if selecting {
            if selection.contains(score.id) { selection.remove(score.id) } else { selection.insert(score.id) }
        } else {
            app.open(score)
        }
    }

    // MARK: Barre d'outils

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        @Bindable var preferences = app.preferences
        if selecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(selection.count == scores.count ? "Aucune" : "Toutes") {
                    selection = selection.count == scores.count ? [] : Set(scores.map(\.id))
                }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button("Setlist", systemImage: "text.badge.plus") { sheet = .addToSetlist(Array(selection)) }.disabled(selection.isEmpty)
                Spacer()
                Button("Modifier", systemImage: "square.and.pencil") { sheet = .batch(selection) }.disabled(selection.isEmpty)
                Spacer()
                Button("Fusionner", systemImage: "rectangle.stack.badge.plus") { sheet = .merge(scores.map(\.id).filter(selection.contains)) }.disabled(selection.count < 2)
                Spacer()
                Button("Partager", systemImage: "square.and.arrow.up") { shareOriginals(selection) }.disabled(selection.isEmpty)
                Spacer()
                Button("Supprimer", systemImage: "trash", role: .destructive) { toDelete = selection }.disabled(selection.isEmpty)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("OK") { selecting = false; selection = [] }
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Affichage", systemImage: "arrow.up.arrow.down") {
                    Picker("Trier par", selection: $preferences.value.librarySort) {
                        ForEach(LibrarySort.allCases) { Text($0.label).tag($0) }
                    }
                    Divider()
                    Picker("Présentation", selection: $preferences.value.libraryAsList) {
                        Label("Vignettes", systemImage: "square.grid.2x2").tag(false)
                        Label("Liste", systemImage: "list.bullet").tag(true)
                    }
                    Divider()
                    Button("Sélectionner", systemImage: "checkmark.circle") { selecting = true }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Ajouter", systemImage: "plus") {
                    Button("Fichiers…", systemImage: "folder") { picksFiles = true }
                    Button("Depuis un ordinateur…", systemImage: "laptopcomputer.and.arrow.down") { sheet = .computer }
                    if DocumentScanner.isSupported {
                        Button("Scanner du papier…", systemImage: "doc.viewfinder") { sheet = .scanner }
                    }
                    Button("Photos…", systemImage: "photo") { picksPhotos = true }
                    Divider()
                    Button("Trouver des partitions libres…", systemImage: "globe") { sheet = .catalog }
                    Button("Ajouter les exemples", systemImage: "gift") { Task { await app.addExamples() } }
                }
                .accessibilityIdentifier("ajouter")
            }
        }
    }

    @ViewBuilder private func menu(_ score: Score) -> some View {
        Button("Ouvrir", systemImage: "book") { app.open(score) }
        if supportsWindows { Button("Ouvrir dans une nouvelle fenêtre", systemImage: "macwindow.badge.plus") { openWindow(id: SecondWindow.id, value: score.id) } }
        Button("Fiche", systemImage: "info.circle") { sheet = .info(score.id) }
        Button(score.isFavorite ? "Retirer des favoris" : "Favori", systemImage: score.isFavorite ? "heart.slash" : "heart") {
            app.library.update(score.id) { $0.isFavorite.toggle() }
        }
        Button("Ajouter à une setlist…", systemImage: "text.badge.plus") { sheet = .addToSetlist([score.id]) }
        Divider()
        Button("Partager le PDF", systemImage: "square.and.arrow.up") { shareOriginals([score.id]) }
        Button("Partager avec mes annotations", systemImage: "pencil.and.outline") { shareAnnotated(score) }
        Button("Dupliquer", systemImage: "plus.square.on.square") { app.library.duplicate(score.id) }
        Divider()
        Button("Supprimer", systemImage: "trash", role: .destructive) { toDelete = [score.id] }
    }

    // MARK: Actions

    private func shareOriginals(_ ids: Set<UUID>) {
        do {
            share = SharePackage(urls: try ids.compactMap { app.library.scores[$0] }.map { try Exporter(library: app.library).original($0) })
        } catch { app.say(error.localizedDescription, tone: .problem) }
    }

    private func shareAnnotated(_ score: Score) {
        Task {
            do { share = SharePackage(urls: [try await Exporter(library: app.library).annotated(score)]) }
            catch { app.say(error.localizedDescription, tone: .problem) }
        }
    }

    private func importPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        photos = []
        Task {
            var images: [UIImage] = []
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) { images.append(image) }
            }
            let title = "Photos du " + Date().formatted(.dateTime.day().month().hour().minute())
            do {
                if let id = try await Importer(library: app.library).add(images: images, title: title) { sheet = .info(id) }
                else { app.say("Aucune image lisible.", tone: .problem) }
            } catch { app.say(error.localizedDescription, tone: .problem) }
        }
    }
}

/// Fichier glissé depuis une autre app : on en garde une copie le temps de l'importer.
struct DroppedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .pdf) { try copy($0) }
        FileRepresentation(importedContentType: .volti) { try copy($0) }
        FileRepresentation(importedContentType: .image) { try copy($0) }
    }

    private static func copy(_ received: ReceivedTransferredFile) throws -> DroppedFile {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(received.file.lastPathComponent)
        try FileManager.default.copyItem(at: received.file, to: target)
        return DroppedFile(url: target)
    }
}

enum CollectionSheet: Identifiable {
    case info(UUID), addToSetlist([UUID]), batch(Set<UUID>), merge([UUID]), computer, scanner, catalog

    var id: String {
        switch self {
        case let .info(id): "info-\(id)"
        case .addToSetlist: "setlist"
        case .batch: "batch"
        case .merge: "fusion"
        case .computer: "ordinateur"
        case .scanner: "scanner"
        case .catalog: "catalogue"
        }
    }
}

private struct SheetContent: View {
    @Environment(AppModel.self) private var app
    let sheet: CollectionSheet
    @Binding var selection: Set<UUID>
    @Binding var selecting: Bool

    var body: some View {
        switch sheet {
        case let .info(id): ScoreInfoSheet(id: id)
        case let .addToSetlist(ids): AddToSetlistSheet(scores: ids) { selecting = false; selection = [] }
        case let .batch(ids): BatchEditSheet(ids: ids) { selecting = false; selection = [] }
        case let .merge(ids): MergeSheet(ids: ids) { selecting = false; selection = [] }
        case .computer: ComputerSheet()
        case .scanner: DocumentScanner()
        case .catalog: CatalogSheet()
        }
    }
}

private struct EmptyLibrary: View {
    @Environment(AppModel.self) private var app
    let pickFiles: () -> Void
    let fromComputer: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                TurningPage().frame(width: 132, height: 168).padding(.bottom, 6)
                Text("Ton pupitre est vide").font(.engraved(.largeTitle))
                Text("Ajoute tes PDF. Ils restent sur cet iPad, prêts à jouer, même sans réseau.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                VStack(spacing: 10) {
                    Button(action: pickFiles) { Label("Choisir des fichiers", systemImage: "folder").frame(maxWidth: 280) }
                        .buttonStyle(.borderedProminent)
                    Button(action: fromComputer) { Label("Envoyer depuis un ordinateur", systemImage: "laptopcomputer.and.arrow.down").frame(maxWidth: 280) }
                        .buttonStyle(.bordered)
                    Button("Essayer avec trois exemples") { Task { await app.addExamples() } }
                        .padding(.top, 6)
                        .accessibilityIdentifier("exemples")
                }
                .controlSize(.large)
                .padding(.top, 6)
            }
            .padding(40)
            .frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical, alignment: .center) { length, _ in max(length - 40, 0) }
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// L'emblème : une page qu'on tourne, bleue d'un côté, rouge de l'autre.
struct TurningPage: View {
    var body: some View {
        Canvas { c, size in
            let w = size.width, h = size.height, fold = w * 0.42
            var page = Path()
            page.move(to: .zero)
            page.addLine(to: CGPoint(x: w, y: 0))
            page.addLine(to: CGPoint(x: w, y: h - fold))
            page.addLine(to: CGPoint(x: w - fold, y: h))
            page.addLine(to: CGPoint(x: 0, y: h))
            page.closeSubpath()
            c.fill(page, with: .color(.crayonBleu))
            for i in 0..<5 {
                let y = h * 0.26 + CGFloat(i) * h * 0.045
                c.stroke(Path { $0.move(to: CGPoint(x: w * 0.14, y: y)); $0.addLine(to: CGPoint(x: w * 0.86, y: y)) },
                         with: .color(Color(uiColor: .systemBackground).opacity(0.9)), lineWidth: 1.6)
            }
            var corner = Path()
            corner.move(to: CGPoint(x: w, y: h - fold))
            corner.addQuadCurve(to: CGPoint(x: w - fold, y: h), control: CGPoint(x: w - fold * 0.86, y: h - fold * 0.86))
            corner.closeSubpath()
            c.fill(corner, with: .color(.crayonRouge))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Une partition

struct ScoreCard: View {
    let score: Score
    let isSelected: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScoreThumbnail(score: score)
                .aspectRatio(0.72, contentMode: .fit)
                .overlay(alignment: .topTrailing) {
                    if let isSelected {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundStyle(isSelected ? Color.white : .secondary, Color.crayonBleu)
                            .padding(8)
                    } else if score.isFavorite {
                        Image(systemName: "heart.fill").foregroundStyle(Color.crayonRouge).padding(8)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(score.title).font(.engraved(.subheadline)).lineLimit(2).multilineTextAlignment(.leading)
                if !score.composer.isEmpty {
                    Text(score.composer).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([score.title, score.composer, score.isFavorite ? "favori" : ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected == true ? [.isButton, .isSelected] : .isButton)
    }
}

struct ScoreRow: View {
    let score: Score
    let isSelected: Bool?

    var body: some View {
        HStack(spacing: 14) {
            if let isSelected {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.crayonBleu : .secondary)
            }
            ScoreThumbnail(score: score).frame(width: 42, height: 58)
            VStack(alignment: .leading, spacing: 2) {
                Text(score.title).font(.engraved(.body)).lineLimit(1)
                Text([score.composer, score.genre].filter { !$0.isEmpty }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if score.rating > 0 { Stars(rating: .constant(score.rating), size: 11).allowsHitTesting(false) }
            if score.isFavorite { Image(systemName: "heart.fill").foregroundStyle(Color.crayonRouge).imageScale(.small) }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

struct ScoreThumbnail: View {
    @Environment(AppModel.self) private var app
    let score: Score
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white)
            if let image = image ?? app.thumbnails.cached(score) {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
            } else if !app.library.isAvailable(score) {
                Image(systemName: "icloud.and.arrow.down").font(.title2).foregroundStyle(Color.crayonBleu)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.13), radius: 5, y: 2)
        .task(id: "\(score.file.hash)-\(score.pages.first?.id.uuidString ?? "")-\(app.sync.lastSync?.timeIntervalSince1970 ?? 0)") {
            if app.library.isAvailable(score) { image = await app.thumbnails.image(score) }
        }
    }
}

struct Stars: View {
    @Binding var rating: Int
    var size: CGFloat = 20

    var body: some View {
        HStack(spacing: size * 0.2) {
            ForEach(1...5, id: \.self) { n in
                Image(systemName: n <= rating ? "star.fill" : "star")
                    .font(.system(size: size))
                    .foregroundStyle(n <= rating ? Color.crayonBleu : .secondary.opacity(0.5))
                    .onTapGesture { rating = rating == n ? 0 : n }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Note")
        .accessibilityValue("\(rating) sur 5")
        .accessibilityAdjustableAction { direction in
            if direction == .increment { rating = min(rating + 1, 5) } else { rating = max(rating - 1, 0) }
        }
    }
}
