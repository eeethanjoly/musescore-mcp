import SwiftUI

struct ReaderScreen: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: ReaderModel
    @State private var annotation: AnnotationModel?

    private var paper: Paper { app.preferences.value.paper }

    var body: some View {
        ZStack {
            Color(uiColor: paper.color).ignoresSafeArea()
                .sheet(isPresented: $model.isPickingTab) { ScorePicker { model.addTabs($0) }.environment(app).tint(.crayonBleu) }
            page
            if case .annotating = model.mode {} else { chrome }
        }
        .statusBarHidden(!model.isChromeVisible || model.isLocked)
        .persistentSystemOverlays(model.isChromeVisible ? .automatic : .hidden)
        .overlay { CountIn(count: model.guideCount) }
        .overlay { BeatFrame(metronome: app.metronome, isOn: app.preferences.value.visualBeat) }
        .sheet(item: $model.panel) { panel in
            NavigationStack {
                ToolPanel(panel: panel, reader: model)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { model.panel = nil } } }
            }
            .environment(app)
            .tint(.crayonBleu)
            .presentationDetents(detents(panel))
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .presentationBackground(Color(uiColor: .systemGroupedBackground))
            .presentationSizing(panel)
        }
        .onChange(of: model.mode) { _, mode in
            if case .annotating = mode, let score = model.score, annotation == nil {
                annotation = AnnotationModel(layer: score.layers.last(where: \.isVisible)?.id ?? score.layers[0].id)
            }
        }
    }

    private func detents(_ panel: ReaderPanel) -> Set<PresentationDetent> {
        switch panel {
        case .metronome, .link: [.height(560), .large]
        case .tuner, .keyboard, .audio: [.height(430), .large]
        default: [.medium, .large]
        }
    }

    // MARK: La page

    @ViewBuilder private var page: some View {
        if let images = model.images, let desk = model.desk {
            if case let .annotating(index) = model.mode, let annotation, model.pages.indices.contains(index) {
                AnnotationHost(reader: model, model: annotation, page: model.pages[index], images: images, desk: desk,
                               tool: annotation.tool, layer: annotation.layer, finger: annotation.fingerDraws)
                    .ignoresSafeArea()
                    .overlay(alignment: .top) { AnnotationBar(reader: model, model: annotation, page: index) }
                    .overlay(alignment: .bottom) { AnnotationPalette(model: annotation).padding(.bottom, 14) }
                    .modifier(AnnotationDialogs(reader: model, model: annotation, page: model.pages[index]))
            } else {
                StageHost(model: model, images: images, desk: desk, state: model.stageState)
                    // Une nouvelle partition ou un autre type d'affichage : une nouvelle scène.
                    .id("\(ObjectIdentifier(images))-\(model.layout.isRolling ? model.layout.rawValue : "pages")")
                    .ignoresSafeArea()
            }
        } else {
            interlude
        }
    }

    @ViewBuilder private var interlude: some View {
        ZStack {
            KeyListener { model.keyPressed($0) }
            VStack(spacing: 14) {
                switch model.loading {
                case .downloading:
                    ProgressView()
                    Text("Téléchargement de « \(model.title) »…")
                case let .missing(message):
                    Image(systemName: "exclamationmark.icloud").font(.largeTitle).foregroundStyle(Color.crayonRouge)
                    Text(message).multilineTextAlignment(.center)
                case .ready:
                    Text(model.title).font(.engraved(.largeTitle)).multilineTextAlignment(.center)
                    if model.itemIndex + 1 < model.items.count {
                        Text("Ensuite : \(nextTitle)").foregroundStyle(.secondary)
                    }
                }
            }
            .foregroundStyle(Color(uiColor: paper.inkColor))
            .padding(40)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.turn(1) }
    }

    private var nextTitle: String {
        let next = model.items[model.itemIndex + 1]
        if let s = next.score.flatMap({ app.library.scores[$0] }) {
            return next.bookmark.flatMap { b in s.bookmarks.first { $0.id == b }?.title } ?? s.title
        }
        return next.note.isEmpty ? "Pause" : next.note
    }

    // MARK: Les commandes

    @ViewBuilder private var chrome: some View {
        if model.isLocked {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    UnlockButton { withAnimation { model.isLocked = false; model.isChromeVisible = true } }
                }
            }
            .padding(18)
        } else if model.isChromeVisible {
            VStack(spacing: 0) {
                TopBar(model: model)
                if model.hasTabs { TabStrip(model: model).padding(.top, 8) }
                Spacer()
                if model.returnPage != nil { comeBack }
                if model.guide != nil { GuideBar(model: model).padding(.bottom, 8) }
                if model.isFollowing { FollowBar(model: model).padding(.bottom, 8) }
                if !model.pages.isEmpty { BottomBar(model: model) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .transition(.opacity)
        } else if model.returnPage != nil {
            VStack { Spacer(); comeBack }.padding(.bottom, 18)
        }
    }

    private var comeBack: some View {
        Button { model.comeBack() } label: {
            Label("Revenir au renvoi", systemImage: "arrow.uturn.backward").font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(height: 44)
        }
        .buttonStyle(PressedScale())
        .floatingBar(in: Capsule())
        .padding(.bottom, 10)
    }
}

private extension View {
    /// Sur iPad, les outils tiennent dans une petite feuille : la partition reste visible derrière.
    @ViewBuilder func presentationSizing(_ panel: ReaderPanel) -> some View {
        if #available(iOS 18.0, *) {
            self.presentationSizing(.form)
        } else { self }
    }
}

/// Le premier temps, vu du coin de l'œil : un liseré rouge, puis bleu sur les autres temps.
struct BeatFrame: View {
    let metronome: Metronome
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if isOn, let beat = metronome.current {
            GeometryReader { _ in
                Rectangle()
                    .strokeBorder(beat == 0 ? Color.crayonRouge : Color.crayonBleu, lineWidth: beat == 0 ? 10 : 5)
                    .opacity(reduceMotion ? 0.7 : 1)
                    .id(beat)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Sortir du mode concert demande un appui long : impossible par accident.
private struct UnlockButton: View {
    let action: () -> Void
    @State private var pressing = false

    var body: some View {
        Image(systemName: pressing ? "lock.open" : "lock")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 48, height: 48)
            .background { Circle().trim(from: 0, to: pressing ? 1 : 0).stroke(Color.crayonBleu, lineWidth: 3).rotationEffect(.degrees(-90)).animation(.linear(duration: pressing ? 0.8 : 0.15), value: pressing) }
            .contentShape(Circle())
            .opacity(pressing ? 1 : 0.35)
            .onLongPressGesture(minimumDuration: 0.8, maximumDistance: 40, perform: action) { pressing = $0 }
            .accessibilityLabel("Quitter le mode concert")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

private struct TopBar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsWindows
    @Bindable var model: ReaderModel

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 0) {
                BarButton(title: "Fermer la partition", systemImage: "chevron.left") { model.close() }
                    .accessibilityIdentifier("fermer")
                Button { model.panel = model.isSetlist ? .setlist : .info } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(model.title).font(.engraved(.headline)).lineLimit(1)
                        if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    .padding(.trailing, 16)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressedScale())
            }
            .floatingBar(in: Capsule())
            Spacer(minLength: 8)
            if model.score != nil {
                HStack(spacing: 0) {
                    if !model.isMain { EmptyView() } else if model.guide != nil || model.timedTrack == nil {
                        BarButton(title: model.guide == nil ? "Suivre au métronome" : "Arrêter le suivi", systemImage: model.guide == nil ? "play.fill" : "stop.fill", isOn: model.guide != nil) { model.toggleGuide() }
                            .accessibilityIdentifier("suivre-metronome")
                    } else {
                        BarButton(title: "Suivre la musique", systemImage: model.isFollowing && app.player.isPlaying ? "pause.fill" : "play.fill", isOn: model.isFollowing) { model.toggleFollow() }
                            .accessibilityIdentifier("suivre")
                    }
                    BarButton(title: "Annoter", systemImage: "pencil.tip.crop.circle", tint: .crayonRouge) { model.annotate(pageAt: model.position.page) }
                        .accessibilityIdentifier("annoter")
                    if model.isMain {
                        BarButton(title: "Métronome", systemImage: "metronome", isOn: app.metronome.isRunning) { model.panel = .metronome }
                            .accessibilityIdentifier("metronome")
                        toolsMenu
                    }
                    BarButton(title: "Affichage", systemImage: "book.pages") { model.panel = .display }
                        .accessibilityIdentifier("affichage")
                    moreMenu
                }
                .floatingBar(in: Capsule())
            }
        }
    }

    private var subtitle: String? {
        var parts: [String] = []
        if model.isSetlist { parts.append("\(model.itemIndex + 1) sur \(model.items.count)") }
        if let c = model.score?.composer, !c.isEmpty { parts.append(c) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var toolsMenu: some View {
        Menu {
            Button("Accordeur", systemImage: "tuningfork") { model.panel = .tuner }
            Button("Clavier et diapason", systemImage: "pianokeys") { model.panel = .keyboard }
            Button("Enregistrements", systemImage: "waveform") { model.panel = .audio }
            Button("Tourner sans les mains", systemImage: "face.smiling") { model.panel = .handsFree }
            Button("Relier des iPad", systemImage: "ipad.landscape.and.ipad") { model.panel = .link }
        } label: { menuIcon("music.note") }
        .accessibilityLabel("Outils")
        .accessibilityIdentifier("outils")
    }

    private var moreMenu: some View {
        Menu {
            Button("Fiche de la partition", systemImage: "info.circle") { model.panel = .info }
            Button("Pages, signets, ordre", systemImage: "square.grid.2x2") { model.panel = .pages }
            if model.isSetlist { Button("Setlist", systemImage: "list.number") { model.panel = .setlist } }
            if !model.isSetlist { Button("Ouvrir une autre partition à côté…", systemImage: "plus.square.on.square") { model.isPickingTab = true } }
            if model.isMain, supportsWindows, let id = model.score?.id { Button("Ouvrir dans une nouvelle fenêtre", systemImage: "macwindow.badge.plus") { openWindow(id: SecondWindow.id, value: id) } }
            Divider()
            Button("Mode concert", systemImage: "lock") {
                withAnimation { model.isChromeVisible = false; model.isLocked = true }
                app.say("Mode concert : garde le doigt sur le cadenas pour en sortir")
            }
            ShareAnnotatedButton(model: model)
        } label: { menuIcon("ellipsis") }
        .accessibilityLabel("Plus")
        .accessibilityIdentifier("plus")
    }

    private func menuIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 19, weight: .medium)).frame(width: 44, height: 44).foregroundStyle(Color.primary).contentShape(Rectangle())
    }
}

private struct ShareAnnotatedButton: View {
    @Environment(AppModel.self) private var app
    let model: ReaderModel

    var body: some View {
        Button("Partager avec mes annotations", systemImage: "square.and.arrow.up") {
            guard let score = model.score else { return }
            model.persist()
            Task {
                do {
                    let url = try await Exporter(library: app.library).annotated(score)
                    Self.present(url)
                } catch { app.say(error.localizedDescription, tone: .problem) }
            }
        }
    }

    /// La feuille de partage se présente depuis l'écran du dessus, quel qu'il soit.
    @MainActor static func present(_ url: URL) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
              var top = scene.keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = top.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.maxX - 60, y: 60, width: 1, height: 1)
        top.present(sheet, animated: true)
    }
}

/// En bas : le crayon bicolore. Bleu jusqu'à la page en cours, rouge pour ce qui reste à jouer.
private struct BottomBar: View {
    @Environment(AppModel.self) private var app
    let model: ReaderModel
    @State private var dragging: Int?

    private var count: Int { model.pages.count }
    private var shown: Int { dragging ?? model.position.page }

    var body: some View {
        HStack(spacing: 6) {
            if model.isSetlist {
                BarButton(title: "Morceau précédent", systemImage: "backward.end") { model.go(toItem: model.itemIndex - 1) }.disabled(model.itemIndex == 0)
            }
            if model.layout.isRolling {
                BarButton(title: "Défilement automatique", systemImage: model.autoScroll ? "pause.fill" : (model.layout == .ribbon ? "arrow.right.to.line" : "arrow.down.to.line"), isOn: model.autoScroll) { model.autoScroll.toggle() }
            }
            GeometryReader { g in
                let w = max(g.size.width - 20, 1)
                let x = count > 1 ? w * CGFloat(shown) / CGFloat(count - 1) : w
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.crayonRouge.opacity(0.75)).frame(height: 5)
                    Capsule().fill(Color.crayonBleu).frame(width: x + 10, height: 5)
                    Circle().fill(Color.crayonBleu).overlay(Circle().stroke(.background, lineWidth: 3)).frame(width: 22, height: 22).offset(x: x - 1)
                        .scaleEffect(dragging == nil ? 1 : 1.15)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in dragging = index(at: v.location.x, width: w) }
                    .onEnded { v in
                        model.go(toPage: index(at: v.location.x, width: w))
                        dragging = nil
                    })
                .overlay(alignment: .topLeading) {
                    if let dragging { PagePreview(model: model, index: dragging).offset(x: min(max(x - 60, -10), g.size.width - 130), y: -196) }
                }
            }
            .frame(height: 44)
            .accessibilityElement()
            .accessibilityLabel("Page")
            .accessibilityValue("\(shown + 1) sur \(count)")
            .accessibilityAdjustableAction { model.go(toPage: model.position.page + ($0 == .increment ? 1 : -1)) }
            Button { model.panel = .pages } label: {
                Text("\(shown + 1) / \(count)").font(.subheadline.weight(.semibold)).monospacedDigit().padding(.horizontal, 10).frame(minWidth: 58, minHeight: 44)
            }
            .buttonStyle(PressedScale())
            .accessibilityIdentifier("compteur")
            if model.isSetlist {
                BarButton(title: "Morceau suivant", systemImage: "forward.end") { model.go(toItem: model.itemIndex + 1) }.disabled(model.itemIndex + 1 >= model.items.count)
            }
        }
        .padding(.leading, model.isSetlist || model.layout.isRolling ? 4 : 16)
        .padding(.trailing, 4)
        .frame(maxWidth: 720)
        .floatingBar(in: Capsule())
    }

    private func index(at x: CGFloat, width: CGFloat) -> Int {
        guard count > 1 else { return 0 }
        return min(max(Int((x / width * CGFloat(count - 1)).rounded()), 0), count - 1)
    }
}

/// Les partitions ouvertes côte à côte.
private struct TabStrip: View {
    @Environment(AppModel.self) private var app
    let model: ReaderModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                    let isCurrent = index == model.itemIndex
                    HStack(spacing: 0) {
                        Button { model.go(toItem: index) } label: {
                            Text(item.score.flatMap { app.library.scores[$0]?.title } ?? "Partition").font(.subheadline.weight(isCurrent ? .semibold : .regular)).lineLimit(1)
                                .frame(maxWidth: 220).padding(.leading, 14).frame(minHeight: 40).contentShape(Rectangle())
                        }
                        .buttonStyle(PressedScale())
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        Button { model.closeTab(index) } label: { Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).frame(width: 34, height: 40).contentShape(Rectangle()) }
                            .buttonStyle(PressedScale())
                            .accessibilityLabel("Fermer cet onglet")
                    }
                    .background(isCurrent ? Color.crayonBleu.opacity(0.16) : .clear, in: Capsule())
                }
            }
            .padding(3)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 720)
        .floatingBar(in: Capsule())
    }
}

/// Le décompte, en grand, avant la première mesure.
private struct CountIn: View {
    let count: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let count {
                Text("\(count)")
                    .font(.system(size: 220, weight: .semibold, design: .serif))
                    .monospacedDigit()
                    .foregroundStyle(count == 1 ? Color.crayonRouge : .crayonBleu)
                    .shadow(color: Color(uiColor: .systemBackground), radius: 24)
                    .id(count)
                    .transition(reduceMotion ? .opacity : .asymmetric(insertion: .scale(scale: 1.12).combined(with: .opacity), removal: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.16), value: count)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Les commandes du suivi au métronome : tempo, ligne en boucle.
private struct GuideBar: View {
    @Environment(AppModel.self) private var app
    let model: ReaderModel

    var body: some View {
        HStack(spacing: 2) {
            BarButton(title: "Plus lent", systemImage: "minus") { app.metronome.nudge(-2) }
            Button { model.panel = .metronome } label: {
                Text("♩ = \(Int(app.metronome.beat.bpm))").font(.subheadline.weight(.semibold)).monospacedDigit().frame(minWidth: 72, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(PressedScale())
            .accessibilityLabel("Tempo \(Int(app.metronome.beat.bpm)). Ouvrir le métronome.")
            BarButton(title: "Plus vite", systemImage: "plus") { app.metronome.nudge(2) }
            Divider().frame(height: 24).padding(.horizontal, 4)
            BarButton(title: "Répéter cette ligne", systemImage: "repeat", isOn: model.isLooping) { model.toggleGuideLoop() }
                .accessibilityIdentifier("boucle-metronome")
            BarButton(title: "Arrêter le suivi", systemImage: "xmark") { model.stopGuide() }
                .accessibilityIdentifier("fin-suivi-metronome")
        }
        .padding(.horizontal, 4)
        .floatingBar(in: Capsule())
    }
}

/// Les commandes du suivi : vitesse, ligne en boucle, son coupé.
private struct FollowBar: View {
    @Environment(AppModel.self) private var app
    let model: ReaderModel

    var body: some View {
        HStack(spacing: 2) {
            BarButton(title: "Plus lent", systemImage: "minus") { change(-0.05) }.disabled(app.player.rate <= 0.5)
            Button { app.player.rate = 1 } label: {
                Text("\(Int((app.player.rate * 100).rounded())) %").font(.subheadline.weight(.semibold)).monospacedDigit().frame(minWidth: 58, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(PressedScale())
            .accessibilityLabel("Vitesse \(Int((app.player.rate * 100).rounded())) pour cent. Toucher pour revenir à la normale.")
            BarButton(title: "Plus vite", systemImage: "plus") { change(0.05) }.disabled(app.player.rate >= 1.5)
            Divider().frame(height: 24).padding(.horizontal, 4)
            BarButton(title: "Répéter cette ligne", systemImage: "repeat", isOn: app.player.loop != nil) { model.toggleLineLoop() }
                .accessibilityIdentifier("boucle-ligne")
            BarButton(title: app.player.isMuted ? "Remettre le son" : "Couper le son", systemImage: app.player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", isOn: app.player.isMuted) { app.player.isMuted.toggle() }
            BarButton(title: "Arrêter le suivi", systemImage: "xmark") { model.stopFollow() }
                .accessibilityIdentifier("fin-suivi")
        }
        .padding(.horizontal, 4)
        .floatingBar(in: Capsule())
    }

    private func change(_ step: Double) { app.player.rate = min(max(((app.player.rate + step) * 20).rounded() / 20, 0.5), 1.5) }
}

private struct PagePreview: View {
    let model: ReaderModel
    let index: Int

    var body: some View {
        if model.pages.indices.contains(index), let images = model.images {
            PageThumbnail(images: images, page: model.pages[index], width: 120)
                .frame(width: 120, height: 170)
                .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
        }
    }
}

/// Une page en petit : l'aperçu du curseur, la grille des pages.
struct PageThumbnail: View {
    let images: PageImages
    let page: PageRef
    let width: CGFloat
    @State private var image: UIImage?
    @Environment(\.displayScale) private var scale

    private var request: ScoreDocument.Request {
        .init(source: page.source, rotation: page.rotation, region: page.crop ?? .full, pixelWidth: Int(width * scale), paper: .white)
    }

    var body: some View {
        ZStack {
            Color.white
            if let image = image ?? images.cached(request) { Image(uiImage: image).resizable().aspectRatio(contentMode: .fit) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.primary.opacity(0.12), lineWidth: 0.5))
        .task(id: request) { image = await images.image(request) }
    }
}
