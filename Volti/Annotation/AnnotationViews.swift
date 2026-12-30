import SwiftUI

/// La barre du haut en mode annotation.
struct AnnotationBar: View {
    @Environment(AppModel.self) private var app
    let reader: ReaderModel
    @Bindable var model: AnnotationModel
    let page: Int

    @State private var confirmClear = false
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                Button { reader.stopAnnotating() } label: { Text("OK").fontWeight(.semibold).padding(.horizontal, 18).frame(height: 44) }
                    .buttonStyle(PressedScale())
                    .accessibilityIdentifier("fin-annotation")
                BarButton(title: "Annuler", systemImage: "arrow.uturn.backward") { model.stage?.undo() }.disabled(!model.canUndo).opacity(model.canUndo ? 1 : 0.35)
                BarButton(title: "Rétablir", systemImage: "arrow.uturn.forward") { model.stage?.redo() }.disabled(!model.canRedo).opacity(model.canRedo ? 1 : 0.35)
            }
            .floatingBar(in: Capsule())
            Spacer(minLength: 4)
            HStack(spacing: 0) {
                ForEach(AnnotationTool.allCases) { tool in
                    BarButton(title: tool.label, systemImage: tool.icon, isOn: model.tool == tool, tint: .crayonRouge) { model.tool = tool }
                        .accessibilityIdentifier("outil-\(tool.rawValue)")
                }
            }
            .floatingBar(in: Capsule())
            Spacer(minLength: 4)
            HStack(spacing: 0) {
                BarButton(title: "Page précédente", systemImage: "chevron.left") { reader.annotate(pageAt: page - 1) }.disabled(page == 0).opacity(page == 0 ? 0.35 : 1)
                Text("\(page + 1)").font(.subheadline.weight(.semibold)).monospacedDigit().frame(minWidth: 22)
                BarButton(title: "Page suivante", systemImage: "chevron.right") { reader.annotate(pageAt: page + 1) }
                    .disabled(page + 1 >= reader.pages.count).opacity(page + 1 >= reader.pages.count ? 0.35 : 1)
                layerMenu
            }
            .floatingBar(in: Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .alert("Effacer toutes les annotations de cette page ?", isPresented: $confirmClear) {
            Button("Annuler", role: .cancel) {}
            Button("Tout effacer", role: .destructive) { model.stage?.clearPage() }
        } message: { Text("Seulement sur le calque « \(layerName) ».") }
        .alert("Nouveau calque", isPresented: $naming) {
            TextField("Cours, concert, orchestre…", text: $name)
            Button("Annuler", role: .cancel) {}
            Button("Créer") {
                guard let id = reader.score?.id else { return }
                let clean = name.trimmingCharacters(in: .whitespaces)
                let layer = AnnotationLayer(name: clean.isEmpty ? "Calque" : clean)
                app.library.update(id) { $0.layers.append(layer) }
                model.layer = layer.id
            }
        }
    }

    private var layers: [AnnotationLayer] { reader.score?.layers ?? [] }
    private var layerName: String { layers.first { $0.id == model.layer }?.name ?? "" }

    private var layerMenu: some View {
        Menu {
            Section("Écrire sur") {
                ForEach(layers) { layer in
                    Button { select(layer) } label: { Label(layer.name, systemImage: layer.id == model.layer ? "checkmark" : "square.stack.3d.up") }
                }
                Button("Nouveau calque…", systemImage: "plus") { name = ""; naming = true }
            }
            Section("Montrer") {
                ForEach(layers) { layer in
                    Toggle(layer.name, isOn: Binding(get: { layer.isVisible }, set: { on in show(layer, on) })).disabled(layer.id == model.layer)
                }
            }
            Section {
                Toggle("Dessiner au doigt", isOn: $model.fingerDraws)
                Button("Copier les annotations de la page", systemImage: "doc.on.doc") { model.stage?.copyPage(); app.say("Annotations copiées") }
                Button("Coller sur cette page", systemImage: "doc.on.clipboard") { model.stage?.pastePage() }.disabled(AnnotationModel.copied?.isEmpty ?? true)
                if layers.count > 1 {
                    Button("Supprimer « \(layerName) »", systemImage: "trash", role: .destructive, action: removeLayer)
                }
                Button("Effacer la page…", systemImage: "eraser", role: .destructive) { confirmClear = true }
            }
        } label: {
            Image(systemName: "square.3.layers.3d").font(.system(size: 19, weight: .medium)).frame(width: 44, height: 44).foregroundStyle(Color.primary).contentShape(Rectangle())
        }
        .accessibilityLabel("Calques")
        .accessibilityIdentifier("calques")
    }

    private func select(_ layer: AnnotationLayer) {
        if !layer.isVisible { show(layer, true) }
        model.layer = layer.id
    }

    private func show(_ layer: AnnotationLayer, _ on: Bool) {
        guard let id = reader.score?.id else { return }
        app.library.update(id) { s in if let i = s.layers.firstIndex(where: { $0.id == layer.id }) { s.layers[i].isVisible = on } }
    }

    private func removeLayer() {
        guard let score = reader.score, score.layers.count > 1 else { return }
        let gone = model.layer
        for page in score.pages { reader.desk?.save(LayerContent(), page: page.id, layer: gone) }
        app.library.update(score.id) { $0.layers.removeAll { $0.id == gone } }
        if let first = app.library.scores[score.id]?.layers.first {
            if !first.isVisible { show(first, true) }
            model.layer = first.id
        }
    }
}

/// La palette du bas : symboles à poser, couleurs, et réglage du symbole choisi.
struct AnnotationPalette: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: AnnotationModel
    @State private var drawing = false
    private static let mine = "Les miens"

    private var shown: [Symbol] {
        guard model.family == Self.mine else { return SymbolFamily.all.first { $0.name == model.family }?.symbols ?? [] }
        return app.preferences.value.stamps.map { Symbol(id: $0.id.uuidString, name: "Mon tampon", kind: .shape($0.key), size: $0.size) }
    }

    var body: some View {
        if model.tool != .pencil {
            VStack(spacing: 8) {
                switch model.tool {
                case .symbols: symbols
                case .text: hint("Touche la page pour écrire. Touche un texte pour le modifier.")
                case .links: hint("Touche la page à l'endroit de la reprise, puis choisis où aller.")
                case .pencil: EmptyView()
                }
                if model.tool != .links { colors }
            }
            .padding(.vertical, 10)
            .frame(maxWidth: 660)
            .floatingBar(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(.horizontal, 14)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 20).padding(.vertical, 4)
    }

    private var symbols: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(SymbolFamily.all.map(\.name) + [Self.mine], id: \.self) { family in
                        Button { model.family = family } label: {
                            Text(family).font(.subheadline.weight(model.family == family ? .semibold : .regular))
                                .padding(.horizontal, 13).frame(height: 34)
                                .background(model.family == family ? Color.primary.opacity(0.1) : .clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    if model.family == Self.mine {
                        Button { drawing = true } label: {
                            Label("Dessiner", systemImage: "plus").font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(height: 44)
                                .background(Color.crayonRouge.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(PressedScale())
                        .accessibilityIdentifier("dessiner-tampon")
                    }
                    ForEach(shown) { symbol in
                        Button { model.symbol = symbol } label: {
                            SymbolTile(symbol: symbol)
                                .frame(width: 50, height: 50)
                                .background(model.symbol == symbol ? Color.crayonRouge.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(PressedScale())
                        .accessibilityLabel(symbol.name)
                        .accessibilityAddTraits(model.symbol == symbol ? .isSelected : [])
                        .contextMenu {
                            if model.family == Self.mine {
                                Button("Supprimer ce tampon", systemImage: "trash", role: .destructive) { app.preferences.value.stamps.removeAll { $0.id.uuidString == symbol.id } }
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 50)
        }
        .sheet(isPresented: $drawing) {
            StampMaker { stamp in
                app.preferences.value.stamps.append(stamp)
                model.symbol = Symbol(id: stamp.id.uuidString, name: "Mon tampon", kind: .shape(stamp.key), size: stamp.size)
            }
            .tint(.crayonBleu)
        }
    }

    private var colors: some View {
        HStack(spacing: 12) {
            ForEach(AnnotationModel.colors, id: \.self) { hex in
                Button { model.color = hex; model.stage?.recolorSelection(hex) } label: {
                    Circle().fill(Color(uiColor: UIColor(hexString: hex))).frame(width: 26, height: 26)
                        .overlay(Circle().stroke(.primary, lineWidth: model.color == hex ? 2.5 : 0).padding(-4))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressedScale())
                .accessibilityLabel(Self.names[hex] ?? "Couleur")
                .accessibilityAddTraits(model.color == hex ? .isSelected : [])
            }
            if model.selection != nil {
                Divider().frame(height: 26)
                Button { model.stage?.duplicateSelection() } label: { Image(systemName: "plus.square.on.square").frame(width: 44, height: 40) }
                    .accessibilityLabel("Dupliquer la sélection")
                Button(role: .destructive) { model.stage?.deleteSelection() } label: { Image(systemName: "trash").frame(width: 44, height: 40) }
                    .accessibilityLabel("Supprimer la sélection")
            }
        }
    }

    private static let names = ["D8402B": "Rouge", "2A4B9B": "Bleu", "1A1D24": "Noir", "1E8A5A": "Vert", "8A3FB0": "Violet", "E08A00": "Orange"]
}

/// Un symbole dans la palette, à une taille qui tient toujours dans sa case.
struct SymbolTile: View {
    let symbol: Symbol

    var body: some View {
        Canvas { c, size in
            let art = StampArt.art(symbol.kind, size: 26)
            let box = art.path.boundingBoxOfPath
            guard box.width > 0 || box.height > 0 else { return }
            let scale = min((size.width - 14) / max(box.width, 1), (size.height - 14) / max(box.height, 1), 1.5)
            c.translateBy(x: size.width / 2, y: size.height / 2)
            c.scaleBy(x: scale, y: scale)
            c.translateBy(x: -box.midX, y: -box.midY)
            if let w = art.strokeWidth {
                c.stroke(Path(art.path), with: .color(.primary), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
            } else {
                c.fill(Path(art.path), with: .color(.primary))
            }
        }
    }
}

/// Les saisies qui interrompent le geste : un texte à écrire, une page à viser.
struct AnnotationDialogs: ViewModifier {
    @Environment(AppModel.self) private var app
    let reader: ReaderModel
    @Bindable var model: AnnotationModel
    let page: PageRef
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .alert(model.editing?.isNew == false ? "Modifier le texte" : "Texte", isPresented: Binding(get: { model.editing != nil }, set: { if !$0 { model.editing = nil } }), presenting: model.editing) { edit in
                TextField("Ton texte", text: $text)
                Button("Annuler", role: .cancel) {}
                Button("OK") { model.stage?.apply(edit, text: text) }
            }
            .onChange(of: model.editing?.id) { _, _ in
                if let stamp = model.editing?.stamp, case let .text(t) = stamp.kind { text = t }
            }
            .sheet(item: $model.newLink) { spot in
                PagePicker(reader: reader, title: "Aller à quelle page ?") { target in
                    model.newLink = nil
                    guard let id = reader.score?.id else { return }
                    app.library.update(id) { $0.links.append(JumpLink(page: page.id, x: spot.x, y: spot.y, target: target.id)) }
                    model.stage?.rebuildLinks()
                    app.say("Renvoi posé. En lecture, touche-le pour sauter.", tone: .success)
                }
                .environment(app)
            }
    }
}

struct PagePicker: View {
    @Environment(\.dismiss) private var dismiss
    let reader: ReaderModel
    let title: String
    let choose: (PageRef) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                if let images = reader.images {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 16)], spacing: 16) {
                        ForEach(Array(reader.pages.enumerated()), id: \.element.id) { index, page in
                            Button { dismiss(); choose(page) } label: {
                                VStack(spacing: 5) {
                                    PageThumbnail(images: images, page: page, width: 104).aspectRatio(0.72, contentMode: .fit)
                                    Text("\(index + 1)").font(.footnote).monospacedDigit()
                                }
                            }
                            .buttonStyle(PressedScale())
                            .accessibilityLabel("Page \(index + 1)")
                        }
                    }
                    .padding(20)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }
}
