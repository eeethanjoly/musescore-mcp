import SwiftUI

// MARK: - Affichage

struct DisplayPanel: View {
    @Environment(AppModel.self) private var app
    @Bindable var reader: ReaderModel
    @State private var cropping = false

    var body: some View {
        @Bindable var preferences = app.preferences
        Form {
            Section {
                HStack(spacing: 10) {
                    ForEach(LayoutMode.allCases, id: \.self) { mode in
                        Button { reader.setLayout(mode) } label: {
                            VStack(spacing: 7) {
                                LayoutIcon(mode: mode).frame(width: 44, height: 40)
                                Text(mode.label).font(.caption).multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity, minHeight: 82)
                            .background(reader.layout == mode ? Color.crayonBleu.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressedScale())
                        .accessibilityAddTraits(reader.layout == mode ? .isSelected : [])
                        .accessibilityIdentifier("mode-\(mode.rawValue)")
                    }
                }
                if reader.layout == .double { Toggle("Première page seule", isOn: $preferences.value.coverAlone) }
                if reader.layout.isRolling {
                    HStack {
                        Text("Défilement automatique")
                        Slider(value: $preferences.value.scrollSpeed, in: 6...120) { Text("Vitesse") }.labelsHidden()
                    }
                    .onChange(of: preferences.value.scrollSpeed) { _, _ in if reader.autoScroll { reader.autoScroll = true } }
                }
            } header: { Text("Pages") } footer: {
                Text(reader.isLandscape ? "Réglage gardé pour l'iPad en paysage." : "Réglage gardé pour l'iPad en portrait.")
            }
            Section("Papier") {
                Picker("Papier", selection: $preferences.value.paper) { ForEach(Paper.allCases) { Text($0.label).tag($0) } }
                    .pickerStyle(.segmented)
            }
            if let score = reader.score {
                Section {
                    Picker("Nettoyer le scan", selection: Binding(get: { score.clean }, set: { reader.setClean($0) })) {
                        Text("Non").tag(0)
                        Text("Léger").tag(1)
                        Text("Moyen").tag(2)
                        Text("Fort").tag(3)
                    }
                    .pickerStyle(.segmented)
                } header: { Text("Nettoyer le scan") } footer: { Text("Pour une photocopie grise : papier plus blanc, encre plus noire. Le PDF d'origine reste intact.") }
            }
            Section {
                Toggle("Rogner les marges tout seul", isOn: $preferences.value.autoCrop)
                Button("Recadrer cette page…", systemImage: "crop") { cropping = true }
                if let page = current, page.crop != nil {
                    Button("Revenir au cadrage automatique", systemImage: "arrow.counterclockwise") { set(nil, on: [page.id]) }
                }
                if reader.layout == .half, let page = current {
                    HStack {
                        Text("Coupure")
                        Slider(value: Binding(get: { page.split ?? reader.stageState?.split(reader.position.page) ?? 0.5 }, set: { v in split(v, page: page.id) }), in: 0.2...0.8) { Text("Hauteur de la coupure") }.labelsHidden()
                    }
                    if page.split != nil {
                        Button("Placer la coupure entre deux systèmes", systemImage: "wand.and.stars") { split(nil, page: page.id) }
                    }
                }
            } header: { Text("Cadrage") }
            Section("Tourner") {
                Toggle("Animer les pages", isOn: $preferences.value.animateTurns)
                Toggle("Montrer les renvois", isOn: $preferences.value.showsLinks)
                HStack {
                    Text("Zones de toucher")
                    Slider(value: $preferences.value.tapZone, in: 0.1...0.5) { Text("Largeur des zones") }.labelsHidden()
                }
            }
        }
        .navigationTitle("Affichage")
        .fullScreenCover(isPresented: $cropping) {
            if let page = current, let images = reader.images {
                CropScreen(images: images, page: page, start: reader.crop(for: page)) { crop, everywhere in
                    set(crop, on: everywhere ? reader.pages.map(\.id) : [page.id])
                }
            }
        }
    }

    private var current: PageRef? { reader.pages.indices.contains(reader.position.page) ? reader.pages[reader.position.page] : nil }

    private func set(_ crop: CropRect?, on ids: [UUID]) {
        guard let id = reader.score?.id else { return }
        let wanted = Set(ids)
        app.library.update(id) { s in for i in s.pages.indices where wanted.contains(s.pages[i].id) { s.pages[i].crop = crop } }
        reader.refreshPages()
    }

    private func split(_ value: Double?, page: UUID) {
        guard let id = reader.score?.id else { return }
        app.library.update(id) { s in if let i = s.pageIndex(page) { s.pages[i].split = value } }
        reader.refreshPages()
    }
}

extension LayoutMode {
    var label: String {
        switch self {
        case .single: "Une page"
        case .half: "Demi-page"
        case .double: "Deux pages"
        case .scroll: "Défilement"
        case .ribbon: "Ruban"
        }
    }
}

private struct LayoutIcon: View {
    let mode: LayoutMode

    var body: some View {
        Canvas { c, size in
            let w = size.height * 0.72, h = size.height
            func page(_ r: CGRect, _ color: Color) { c.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(color)) }
            let blue = Color.crayonBleu, pale = Color.crayonBleu.opacity(0.35), red = Color.crayonRouge
            switch mode {
            case .single: page(CGRect(x: (size.width - w) / 2, y: 0, width: w, height: h), blue)
            case .half:
                page(CGRect(x: (size.width - w) / 2, y: 0, width: w, height: h / 2 - 1), red)
                page(CGRect(x: (size.width - w) / 2, y: h / 2 + 1, width: w, height: h / 2 - 1), blue)
            case .double:
                let v = min(w, size.width / 2 - 1)
                page(CGRect(x: size.width / 2 - v - 1, y: 0, width: v, height: h), blue)
                page(CGRect(x: size.width / 2 + 1, y: 0, width: v, height: h), blue)
            case .scroll:
                page(CGRect(x: (size.width - w) / 2, y: 0, width: w, height: h * 0.26), pale)
                page(CGRect(x: (size.width - w) / 2, y: h * 0.32, width: w, height: h * 0.42), blue)
                page(CGRect(x: (size.width - w) / 2, y: h * 0.8, width: w, height: h * 0.2), pale)
            case .ribbon:
                page(CGRect(x: 0, y: h * 0.32, width: size.width * 0.14, height: h * 0.36), pale)
                page(CGRect(x: size.width * 0.19, y: h * 0.32, width: size.width * 0.62, height: h * 0.36), blue)
                page(CGRect(x: size.width * 0.86, y: h * 0.32, width: size.width * 0.14, height: h * 0.36), pale)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Recadrer à la main : quatre coins à tirer.
struct CropScreen: View {
    @Environment(\.dismiss) private var dismiss
    let images: PageImages
    let page: PageRef
    let apply: (CropRect?, Bool) -> Void

    @State private var crop: CropRect
    @State private var image: UIImage?
    @State private var origin: CropRect?

    init(images: PageImages, page: PageRef, start: CropRect?, apply: @escaping (CropRect?, Bool) -> Void) {
        self.images = images
        self.page = page
        self.apply = apply
        _crop = State(initialValue: start ?? .full)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { g in
                let size = images.document.size(of: page)
                let scale = min((g.size.width - 48) / size.width, (g.size.height - 48) / size.height)
                let w = size.width * scale, h = size.height * scale
                ZStack(alignment: .topLeading) {
                    if let image { Image(uiImage: image).resizable().frame(width: w, height: h) } else { Color.white.frame(width: w, height: h) }
                    Path { p in
                        p.addRect(CGRect(x: 0, y: 0, width: w, height: h))
                        p.addRect(CGRect(x: crop.x * w, y: crop.y * h, width: crop.width * w, height: crop.height * h))
                    }
                    .fill(.black.opacity(0.45), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)
                    Rectangle().stroke(Color.crayonBleu, lineWidth: 2)
                        .background(Color.white.opacity(0.001))
                        .frame(width: crop.width * w, height: crop.height * h)
                        .offset(x: crop.x * w, y: crop.y * h)
                        .gesture(drag(w, h) { o, dx, dy in CropRect(x: o.x + dx, y: o.y + dy, width: o.width, height: o.height).clamped })
                    ForEach(0..<4, id: \.self) { corner in
                        let left = corner % 2 == 0, top = corner < 2
                        Circle().fill(Color.crayonBleu).overlay(Circle().stroke(.white, lineWidth: 3)).frame(width: 26, height: 26)
                            .frame(width: 60, height: 60).contentShape(Rectangle())
                            .offset(x: (left ? crop.x : crop.x + crop.width) * w - 30, y: (top ? crop.y : crop.y + crop.height) * h - 30)
                            .gesture(drag(w, h) { o, dx, dy in resized(o, left: left, top: top, dx: dx, dy: dy) })
                    }
                }
                .frame(width: w, height: h)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(uiColor: .secondarySystemBackground))
            .navigationTitle("Recadrer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .bottomBar) { Button("Page entière") { withAnimation { crop = .full } } }
                ToolbarItem(placement: .confirmationAction) {
                    Menu("Appliquer") {
                        Button("À cette page") { apply(crop, false); dismiss() }
                        Button("À toutes les pages") { apply(crop, true); dismiss() }
                    }
                }
            }
            .task { image = await images.image(.init(source: page.source, rotation: page.rotation, region: .full, pixelWidth: 1400, paper: .white)) }
        }
    }

    private func drag(_ w: CGFloat, _ h: CGFloat, _ change: @escaping (CropRect, Double, Double) -> CropRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let o = origin ?? crop
                origin = o
                crop = change(o, v.translation.width / w, v.translation.height / h)
            }
            .onEnded { _ in origin = nil }
    }

    private func resized(_ o: CropRect, left: Bool, top: Bool, dx: Double, dy: Double) -> CropRect {
        var x0 = o.x, x1 = o.x + o.width, y0 = o.y, y1 = o.y + o.height
        if left { x0 = min(max(x0 + dx, 0), x1 - 0.15) } else { x1 = max(min(x1 + dx, 1), x0 + 0.15) }
        if top { y0 = min(max(y0 + dy, 0), y1 - 0.15) } else { y1 = max(min(y1 + dy, 1), y0 + 0.15) }
        return CropRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

// MARK: - Pages, signets, ordre

struct PagesPanel: View {
    @Environment(AppModel.self) private var app
    let reader: ReaderModel
    @State private var tab = 0
    @State private var naming: PageRef?
    @State private var name = ""
    @State private var picksIndex = false
    @State private var index: FoundIndex?
    @State private var splitting = false
    @State private var working = false

    private struct FoundIndex: Identifiable { let id = UUID(); var entries: [IndexEntry]; var canShift: Bool }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Vue", selection: $tab) {
                Text("Pages").tag(0)
                Text("Signets").tag(1)
                Text("Organiser").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            switch tab {
            case 0: grid
            case 1: bookmarks
            default: PageOrganizer(reader: reader)
            }
        }
        .navigationTitle("Pages")
        .fileImporter(isPresented: $picksIndex, allowedContentTypes: [.commaSeparatedText, .tabSeparatedText, .plainText, .text]) { result in
            if case let .success(url) = result { readIndex(url) }
        }
        .sheet(item: $index) { IndexSheet(reader: reader, entries: $0.entries, canShift: $0.canShift).environment(app) }
        .alert("Découper ce recueil ?", isPresented: $splitting) {
            Button("Annuler", role: .cancel) {}
            Button("Créer \(plural(reader.score?.bookmarks.count ?? 0, "partition", "partitions"))") { extract(reader.score?.bookmarks ?? []) }
        } message: { Text("Chaque signet devient une partition à part, avec tes annotations. Le recueil reste tel quel.") }
        .alert("Nouveau signet", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { page in
            TextField("Trio, reprise, n° 12…", text: $name)
            Button("Annuler", role: .cancel) {}
            Button("Ajouter") { addBookmark(page) }
        } message: { page in Text("Page \((reader.score?.pageIndex(page.id) ?? 0) + 1)") }
    }

    private var grid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if let images = reader.images {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 16)], spacing: 16) {
                        ForEach(Array(reader.pages.enumerated()), id: \.element.id) { index, page in
                            let isCurrent = reader.flow.visiblePages(at: reader.position).contains(index)
                            Button { reader.go(toPage: index); reader.panel = nil } label: {
                                VStack(spacing: 5) {
                                    PageThumbnail(images: images, page: page, width: 104).aspectRatio(0.72, contentMode: .fit)
                                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.crayonBleu, lineWidth: isCurrent ? 3 : 0))
                                    Text("\(index + 1)").font(.footnote.weight(isCurrent ? .bold : .regular)).monospacedDigit()
                                }
                            }
                            .buttonStyle(PressedScale())
                            .accessibilityLabel("Page \(index + 1)")
                            .id(index)
                            .contextMenu { Button("Ajouter un signet ici", systemImage: "bookmark") { name = ""; naming = page } }
                        }
                    }
                    .padding(20)
                }
            }
            .onAppear { proxy.scrollTo(reader.position.page, anchor: .center) }
        }
    }

    private var bookmarks: some View {
        List {
            ForEach(reader.score?.bookmarks ?? []) { mark in
                Button {
                    if reader.pages.contains(where: { $0.id == mark.page }) { reader.go(toPageID: mark.page); reader.panel = nil }
                    else if let score = reader.score { reader.close(); app.open(score, page: mark.page) }
                } label: {
                    HStack {
                        Image(systemName: "bookmark.fill").foregroundStyle(Color.crayonRouge)
                        Text(mark.title)
                        Spacer()
                        Text(pages(of: mark)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if let score = reader.score, reader.pages.indices.contains(reader.position.page) {
                        let here = reader.pages[reader.position.page]
                        Button("Finit à la page affichée", systemImage: "arrow.down.to.line") {
                            app.library.update(score.id) { s in if let i = s.bookmarks.firstIndex(where: { $0.id == mark.id }) { s.bookmarks[i].endPage = here.id } }
                        }
                        Button("En faire une partition à part", systemImage: "doc.badge.plus") { extract([mark]) }.disabled(working)
                        Menu("Ajouter à une setlist") {
                            ForEach(app.library.sortedSetlists) { list in
                                Button(list.title) {
                                    app.library.update(setlist: list.id) { $0.entries.append(SetlistEntry(score: score.id, bookmark: mark.id)) }
                                    app.say("Ajouté à « \(list.title) »", tone: .success)
                                }
                            }
                        }
                    }
                }
            }
            .onDelete { offsets in if let id = reader.score?.id { app.library.update(id) { $0.bookmarks.remove(atOffsets: offsets) } } }
            Button("Ajouter un signet à cette page", systemImage: "plus") {
                name = ""
                if reader.pages.indices.contains(reader.position.page) { naming = reader.pages[reader.position.page] }
            }
            Section("Recueil") {
                Button("Lire le sommaire du PDF", systemImage: "list.bullet.indent") { readOutline() }
                Button("Importer un index (CSV ou texte)…", systemImage: "tablecells") { picksIndex = true }
                Button("Découper en partitions séparées…", systemImage: "scissors") { splitting = true }.disabled(working || (reader.score?.bookmarks.count ?? 0) < 2)
            }
        }
        .overlay(alignment: .bottom) {
            if reader.score?.bookmarks.isEmpty == true { Text("Dans un recueil, un signet peut couvrir plusieurs pages et s'ajouter seul à une setlist : garde le doigt dessus.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(20) }
        }
    }

    private func pages(of mark: Bookmark) -> String {
        guard let score = reader.score, let r = score.range(of: mark) else { return "" }
        return mark.endPage == nil ? "p. \(r.lowerBound + 1)" : "p. \(r.lowerBound + 1) à \(r.upperBound + 1)"
    }

    private func readOutline() {
        guard let file = reader.score?.file else { return }
        Task {
            let entries = await PDFOutlineReader.entries(at: app.library.blobs.url(file))
            if entries.isEmpty { app.say("Ce PDF n'a pas de sommaire. Tu peux importer un index à la place.") } else { index = FoundIndex(entries: entries, canShift: false) }
        }
    }

    private func readIndex(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else {
            app.say("Ce fichier est illisible.", tone: .problem)
            return
        }
        let entries = IndexFile.read(text)
        if entries.isEmpty { app.say("Aucun titre suivi d'un numéro de page dans ce fichier.", tone: .problem) } else { index = FoundIndex(entries: entries, canShift: true) }
    }

    private func extract(_ marks: [Bookmark]) {
        guard let id = reader.score?.id, !marks.isEmpty else { return }
        working = true
        reader.persist()
        Task {
            defer { working = false }
            do {
                for mark in marks { _ = try await Assembler(library: app.library).extract(mark, from: id) }
                app.say(marks.count == 1 ? "« \(marks[0].title) » est dans ta bibliothèque" : plural(marks.count, "partition créée", "partitions créées"), tone: .success)
            } catch { app.say(error.localizedDescription, tone: .problem) }
        }
    }

    private func addBookmark(_ page: PageRef) {
        guard let score = reader.score else { return }
        let clean = name.trimmingCharacters(in: .whitespaces)
        let title = clean.isEmpty ? "Page \((score.pageIndex(page.id) ?? 0) + 1)" : clean
        app.library.update(score.id) { s in
            s.bookmarks.append(Bookmark(title: title, page: page.id))
            let order = Dictionary(uniqueKeysWithValues: s.pages.enumerated().map { ($1.id, $0) })
            s.bookmarks.sort { (order[$0.page] ?? 0) < (order[$1.page] ?? 0) }
        }
    }
}

/// Changer l'ordre des pages, les tourner, en ajouter une blanche, en retirer. Le PDF d'origine n'est jamais touché.
struct PageOrganizer: View {
    @Environment(AppModel.self) private var app
    let reader: ReaderModel

    var body: some View {
        if let score = reader.score, let images = reader.images {
            List {
                Section {
                    ForEach(Array(score.pages.enumerated()), id: \.element.id) { index, page in
                        HStack(spacing: 14) {
                            PageThumbnail(images: images, page: page, width: 44).frame(width: 44, height: 60)
                            VStack(alignment: .leading) {
                                Text("Page \(index + 1)")
                                if let source = page.source { if source != index { Text("page \(source + 1) du PDF").font(.caption).foregroundStyle(.secondary) } }
                                else { Text("page blanche").font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Menu {
                                Button("Tourner d'un quart", systemImage: "rotate.right") { change { $0.pages[index].rotation = ($0.pages[index].rotation + 90) % 360 } }
                                Button("Dupliquer", systemImage: "plus.square.on.square") { change { s in
                                    var copy = s.pages[index]
                                    copy.id = UUID()
                                    s.pages.insert(copy, at: index + 1)
                                } }
                                Button("Ajouter une page blanche après", systemImage: "doc.badge.plus") { change { $0.pages.insert(PageRef(source: nil), at: index + 1) } }
                                Divider()
                                Button("Retirer", systemImage: "trash", role: .destructive) { remove([index]) }.disabled(score.pages.count < 2)
                            } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44) }
                                .accessibilityLabel("Actions pour la page \(index + 1)")
                        }
                    }
                    .onMove { from, to in change { $0.pages.move(fromOffsets: from, toOffset: to) } }
                    .onDelete { remove(Array($0)) }
                } footer: { Text("Le PDF d'origine reste intact.") }
                Section {
                    Button("Rétablir toutes les pages", systemImage: "arrow.counterclockwise") {
                        change { s in
                            // Les pages gardées conservent leurs annotations ; on remet seulement l'ordre et les absentes.
                            let known = Dictionary(uniqueKeysWithValues: s.pages.map { ($0.id, $0) })
                            s.pages = Score.originalPages(for: s.id, count: s.sourceCount).map { original in
                                var p = known[original.id] ?? original
                                p.rotation = 0
                                return p
                            }
                        }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
        }
    }

    private func remove(_ indices: [Int]) {
        change { s in
            guard s.pages.count > indices.count else { return }
            for i in indices.sorted(by: >) where s.pages.indices.contains(i) { s.pages.remove(at: i) }
        }
    }

    private func change(_ edit: @escaping (inout Score) -> Void) {
        guard let id = reader.score?.id else { return }
        app.library.update(id) { s in edit(&s); s.dropDanglingReferences() }
        reader.refreshPages()
    }
}

// MARK: - Fiche et file de la setlist

struct InfoPanel: View {
    let id: UUID
    var body: some View { ScoreInfoForm(id: id) }
}

struct QueuePanel: View {
    @Environment(AppModel.self) private var app
    let reader: ReaderModel

    var body: some View {
        List(Array(reader.items.enumerated()), id: \.element.id) { index, item in
            Button { reader.go(toItem: index); reader.panel = nil } label: {
                HStack(spacing: 12) {
                    Text("\(index + 1)").font(.engraved(.body, weight: .regular)).monospacedDigit().foregroundStyle(.secondary).frame(width: 28, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title(item)).font(.engraved(.body, weight: index == reader.itemIndex ? .bold : .regular))
                        if let c = item.score.flatMap({ app.library.scores[$0]?.composer }), !c.isEmpty { Text(c).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if index == reader.itemIndex { Image(systemName: "music.note").foregroundStyle(Color.crayonBleu) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .navigationTitle(reader.setlist.flatMap { app.library.setlists[$0]?.title } ?? "Setlist")
    }

    private func title(_ item: QueueItem) -> String {
        guard let score = item.score.flatMap({ app.library.scores[$0] }) else { return item.note.isEmpty ? "Pause" : item.note }
        return item.bookmark.flatMap { b in score.bookmarks.first { $0.id == b }?.title } ?? score.title
    }
}
