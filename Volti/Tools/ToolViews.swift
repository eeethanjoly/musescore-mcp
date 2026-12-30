import SwiftUI

/// L'aiguillage des panneaux : chaque outil s'ouvre depuis le lecteur comme depuis la bibliothèque.
struct ToolPanel: View {
    let panel: ReaderPanel
    let reader: ReaderModel?

    var body: some View {
        Group {
            switch panel {
            case .metronome: MetronomePanel(reader: reader)
            case .tuner: TunerPanel()
            case .keyboard: KeyboardPanel()
            case .handsFree: HandsFreePanel()
            case .link: LinkPanel()
            case .display: if let reader { DisplayPanel(reader: reader) }
            case .pages: if let reader { PagesPanel(reader: reader) }
            case .audio: if let reader { AudioPanel(reader: reader) }
            case .setlist: if let reader { QueuePanel(reader: reader) }
            case .info: if let id = reader?.item?.score { InfoPanel(id: id) }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Métronome

struct MetronomePanel: View {
    @Environment(AppModel.self) private var app
    let reader: ReaderModel?

    var body: some View {
        @Bindable var metronome = app.metronome
        @Bindable var preferences = app.preferences
        ScrollView {
            VStack(spacing: 20) {
                BeatDots(metronome: metronome)
                HStack(spacing: 22) {
                    nudge(-1, "minus")
                    VStack(spacing: 0) {
                        Text("\(Int(metronome.beat.bpm))").font(.system(size: 76, weight: .semibold, design: .serif)).monospacedDigit().contentTransition(.numericText())
                        Text(TempoName.italian(metronome.beat.bpm)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(minWidth: 150)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Tempo")
                    .accessibilityValue("\(Int(metronome.beat.bpm)) à la minute")
                    .accessibilityAdjustableAction { metronome.nudge($0 == .increment ? 1 : -1) }
                    nudge(1, "plus")
                }
                Slider(value: $metronome.beat.bpm, in: Beat.bpmRange, step: 1) { Text("Tempo") }.labelsHidden()
                HStack(spacing: 12) {
                    Button { metronome.toggle() } label: {
                        Label(metronome.isRunning ? "Arrêter" : "Démarrer", systemImage: metronome.isRunning ? "stop.fill" : "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(metronome.isRunning ? .crayonRouge : .crayonBleu)
                    .accessibilityIdentifier("metronome-marche")
                    Button { metronome.tap() } label: { Text("Taper le tempo").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
                }
                .controlSize(.large)
                if let reader, reader.isMain, reader.score != nil { GuideSection(reader: reader) }
                VStack(spacing: 12) {
                    Stepper("Mesure à \(metronome.beat.beatsPerBar) temps", value: $metronome.beat.beatsPerBar, in: 1...12)
                    Picker("Subdivision", selection: $metronome.beat.subdivision) {
                        Text("Temps").tag(1)
                        Text("Par 2").tag(2)
                        Text("Par 3").tag(3)
                        Text("Par 4").tag(4)
                    }
                    .pickerStyle(.segmented)
                    Picker("Son", selection: $metronome.sound) {
                        ForEach(Array(Metronome.sounds.enumerated()), id: \.offset) { i, name in Text(name).tag(i) }
                    }
                    .pickerStyle(.segmented)
                    HStack {
                        Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                        Slider(value: $metronome.volume, in: 0...1) { Text("Volume") }.labelsHidden()
                        Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                    }
                    Toggle("Liseré de couleur autour de la partition", isOn: $preferences.value.visualBeat)
                }
                if let id = reader?.item?.score {
                    if app.library.scores[id]?.beat == metronome.beat {
                        Label("Réglage gardé avec cette partition", systemImage: "checkmark").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Button("Garder ce tempo avec la partition") {
                            app.library.update(id) { $0.beat = metronome.beat }
                            app.say("Tempo enregistré", tone: .success)
                        }
                    }
                }
            }
            .padding(22)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Métronome")
        .onChange(of: metronome.sound) { _, v in preferences.value.clickSound = v }
        .onChange(of: metronome.volume) { _, v in preferences.value.clickVolume = v }
    }

    private func nudge(_ delta: Double, _ icon: String) -> some View {
        Button { app.metronome.nudge(delta) } label: { Image(systemName: icon).font(.title2.weight(.medium)).frame(width: 54, height: 54) }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .buttonRepeatBehavior(.enabled)
            .accessibilityLabel(delta > 0 ? "Plus vite" : "Plus lent")
    }
}

/// Suivre la partition au métronome : les mesures s'éclairent, les pages tournent seules.
private struct GuideSection: View {
    @Environment(AppModel.self) private var app
    let reader: ReaderModel

    private var page: PageRef? { reader.pages.indices.contains(reader.position.page) ? reader.pages[reader.position.page] : nil }

    var body: some View {
        @Bindable var preferences = app.preferences
        VStack(alignment: .leading, spacing: 12) {
            Button {
                if reader.guide == nil { reader.startGuide(); if reader.guide != nil { reader.panel = nil } } else { reader.stopGuide() }
            } label: {
                Label(reader.guide == nil ? "Suivre la partition" : "Arrêter de suivre", systemImage: reader.guide == nil ? "text.line.first.and.arrowtriangle.forward" : "stop.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityIdentifier("suivre-partition")
            Text("Volti éclaire chaque mesure et tourne les pages au tempo. Garde le doigt sur une mesure pour y reprendre.")
                .font(.footnote).foregroundStyle(.secondary)
            Picker("Décompte", selection: $preferences.value.countIn) {
                Text("Sans décompte").tag(0)
                Text("1 mesure pour rien").tag(1)
                Text("2 mesures pour rien").tag(2)
                Text("4 mesures pour rien").tag(4)
            }
            Toggle("Clics pendant le morceau", isOn: $preferences.value.clicksWhileGuiding)
            if reader.score?.timing == nil, reader.repeatCount > 0 {
                Toggle(isOn: $preferences.value.playRepeats) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Jouer les reprises")
                        Text("\(plural(reader.repeatCount, "trouvée", "trouvées")). Les 1re et 2e fois ne sont pas distinguées.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .onChange(of: preferences.value.playRepeats) { _, _ in reader.growGuide() }
            }
            if reader.score?.timing == nil, let page {
                let count = reader.measureCount(on: page)
                Stepper(value: Binding(get: { count }, set: { reader.setMeasureCount($0, on: page) }), in: 0...120) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(count) mesures sur cette page").monospacedDigit()
                        if reader.score?.bars[page.id.uuidString] != nil {
                            Button("Revenir au compte trouvé") { reader.setMeasureCount(nil, on: page) }.font(.footnote)
                        } else {
                            Text("Trouvées dans le PDF. Corrige si besoin.").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("mesures-page")
            }
        }
        .padding(16)
        .background(Color.crayonBleu.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
        .onChange(of: preferences.value.clicksWhileGuiding) { _, on in
            guard let guide = reader.guide else { return }
            app.metronome.silentFrom = on ? nil : guide.origin
        }
    }
}

private struct BeatDots: View {
    let metronome: Metronome

    var body: some View {
        HStack(spacing: 10) {
            ForEach(0..<metronome.beat.beatsPerBar, id: \.self) { i in
                Circle()
                    .fill(metronome.current == i ? (i == 0 ? Color.crayonRouge : .crayonBleu) : Color.primary.opacity(0.14))
                    .frame(width: i == 0 ? 18 : 14, height: i == 0 ? 18 : 14)
            }
        }
        .frame(height: 22)
        .accessibilityHidden(true)
    }
}

// MARK: - Accordeur

struct TunerPanel: View {
    @Environment(AppModel.self) private var app

    private var pitch: Pitch? { app.tuner.frequency.flatMap { Pitch(frequency: $0, a4: app.preferences.value.a4) } }

    var body: some View {
        @Bindable var preferences = app.preferences
        ScrollView {
            VStack(spacing: 18) {
                display
                TunerGauge(cents: pitch?.cents).frame(height: 78)
                switch app.tuner.state {
                case .denied:
                    VStack(spacing: 10) {
                        Text("Volti n'a pas accès au micro.")
                        Button("Ouvrir les réglages") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                    }
                case let .failed(message): Text(message).foregroundStyle(Color.crayonRouge)
                case .off, .listening: EmptyView()
                }
                Form2 {
                    Stepper("La = \(Int(preferences.value.a4)) Hz", value: $preferences.value.a4, in: 392...470, step: 1)
                    Picker("Instrument", selection: $preferences.value.transposition) { ForEach(Transposition.allCases, id: \.self) { Text($0.label).tag($0) } }
                    Picker("Noms des notes", selection: $preferences.value.naming) {
                        Text("Do Ré Mi").tag(NoteNaming.french)
                        Text("C D E").tag(NoteNaming.letters)
                    }
                    .pickerStyle(.segmented)
                }
            }
            .padding(22)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Accordeur")
        .task { await app.tuner.start() }
        .onDisappear { app.tuner.stop() }
    }

    @ViewBuilder private var display: some View {
        let naming = app.preferences.value.naming
        if let pitch {
            let written = Pitch(midi: pitch.midi + app.preferences.value.transposition.rawValue)
            let inTune = abs(pitch.cents) < 4
            VStack(spacing: 0) {
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text(written.name(naming)).font(.system(size: 84, weight: .semibold, design: .serif)).foregroundStyle(inTune ? Color.crayonBleu : .primary)
                    Text("\(written.octave(naming))").font(.title2).foregroundStyle(.secondary)
                }
                Text(inTune ? "Juste" : pitch.cents > 0 ? "Trop haut de \(Int(pitch.cents.rounded()))" : "Trop bas de \(Int(-pitch.cents.rounded()))")
                    .font(.headline)
                    .foregroundStyle(inTune ? Color.crayonBleu : .crayonRouge)
                Text(String(format: "%.1f Hz", app.tuner.frequency ?? 0)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }
            .frame(minHeight: 168)
            .accessibilityElement(children: .combine)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "waveform").font(.system(size: 44)).foregroundStyle(.secondary)
                Text("Joue une note").font(.engraved(.title2))
            }
            .frame(minHeight: 168)
        }
    }
}

/// Un bloc de réglages dans un panneau, sans la mécanique d'un vrai formulaire.
private struct Form2<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { VStack(alignment: .leading, spacing: 12) { content }.frame(maxWidth: .infinity, alignment: .leading) }
}

private struct TunerGauge: View {
    let cents: Double?

    var body: some View {
        Canvas { c, size in
            let mid = size.width / 2, scale = (size.width / 2 - 12) / 50
            for step in stride(from: -50, through: 50, by: 5) {
                let x = mid + CGFloat(step) * scale
                let h: CGFloat = step == 0 ? 40 : step % 10 == 0 ? 22 : 12
                c.stroke(Path { $0.move(to: CGPoint(x: x, y: size.height - h)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                         with: .color(step == 0 ? .primary : .secondary.opacity(0.5)), lineWidth: step == 0 ? 2.5 : 1.5)
            }
            if let cents {
                let x = mid + CGFloat(max(-50, min(50, cents))) * scale
                let color: Color = abs(cents) < 4 ? .crayonBleu : .crayonRouge
                c.stroke(Path { $0.move(to: CGPoint(x: x, y: 6)); $0.addLine(to: CGPoint(x: x, y: size.height)) }, with: .color(color), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                c.fill(Path(ellipseIn: CGRect(x: x - 7, y: 0, width: 14, height: 14)), with: .color(color))
            }
        }
        .animation(.linear(duration: 0.08), value: cents)
        .accessibilityHidden(true)
    }
}

// MARK: - Clavier et diapason

struct KeyboardPanel: View {
    @Environment(AppModel.self) private var app
    @State private var octave = 4
    @State private var drone = true

    var body: some View {
        let p = app.preferences.value
        VStack(spacing: 18) {
            Picker("Mode", selection: $drone) {
                Text("Diapason (son tenu)").tag(true)
                Text("Clavier").tag(false)
            }
            .pickerStyle(.segmented)
            Keyboard(first: 12 * (octave + 1), octaves: 2, held: app.tones.held, naming: p.naming) { midi, down in
                if drone { if down { app.tones.toggleDrone(midi, a4: p.a4) } }
                else if down { app.tones.press(midi, a4: p.a4) } else { app.tones.release(midi) }
            }
            .frame(height: 210)
            HStack {
                Button { octave = max(octave - 1, 1) } label: { Label("Plus grave", systemImage: "chevron.left") }
                Spacer()
                Button("La \(Int(p.a4)) Hz") { app.tones.toggleDrone(69, a4: p.a4) }.buttonStyle(.borderedProminent)
                Spacer()
                Button { octave = min(octave + 1, 6) } label: { Label("Plus aigu", systemImage: "chevron.right").labelStyle(TrailingIcon()) }
            }
            .buttonStyle(.bordered)
            Spacer(minLength: 0)
        }
        .padding(22)
        .navigationTitle(drone ? "Diapason" : "Clavier")
        .onChange(of: drone) { _, _ in app.tones.silence() }
        .onDisappear { app.tones.silence() }
    }

    private struct TrailingIcon: LabelStyle {
        func makeBody(configuration: Configuration) -> some View { HStack(spacing: 6) { configuration.title; configuration.icon } }
    }
}

private struct Keyboard: View {
    let first: Int
    let octaves: Int
    let held: Set<Int>
    let naming: NoteNaming
    let action: (Int, Bool) -> Void
    @State private var pressed: Int?

    private var notes: [Int] { Array(first..<(first + 12 * octaves)) }

    var body: some View {
        GeometryReader { g in
            let whites = notes.filter { !Pitch(midi: $0).isBlackKey }
            let w = g.size.width / CGFloat(max(whites.count, 1))
            ZStack(alignment: .topLeading) {
                ForEach(Array(whites.enumerated()), id: \.element) { i, midi in
                    key(midi, black: false).frame(width: w - 2, height: g.size.height).offset(x: CGFloat(i) * w + 1)
                }
                ForEach(notes.filter { Pitch(midi: $0).isBlackKey }, id: \.self) { midi in
                    let left = whites.filter { $0 < midi }.count
                    key(midi, black: true).frame(width: w * 0.62, height: g.size.height * 0.6).offset(x: CGFloat(left) * w - w * 0.31)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let midi = note(at: v.location, size: g.size, whites: whites, width: w)
                if midi != pressed {
                    if let pressed { action(pressed, false) }
                    pressed = midi
                    if let midi { action(midi, true) }
                }
            }.onEnded { _ in
                if let pressed { action(pressed, false) }
                pressed = nil
            })
        }
    }

    private func note(at p: CGPoint, size: CGSize, whites: [Int], width: CGFloat) -> Int? {
        guard CGRect(origin: .zero, size: size).contains(p) else { return nil }
        if p.y < size.height * 0.6 {
            for midi in notes where Pitch(midi: midi).isBlackKey {
                let x = CGFloat(whites.filter { $0 < midi }.count) * width
                if abs(p.x - x) < width * 0.31 { return midi }
            }
        }
        let i = Int(p.x / width)
        return whites.indices.contains(i) ? whites[i] : nil
    }

    private func key(_ midi: Int, black: Bool) -> some View {
        let isOn = held.contains(midi)
        return UnevenRoundedRectangle(bottomLeadingRadius: black ? 5 : 8, bottomTrailingRadius: black ? 5 : 8, style: .continuous)
            .fill(isOn ? Color.crayonBleu : black ? Color(uiColor: UIColor(hex: 0x1A1D24)) : .white)
            .overlay(UnevenRoundedRectangle(bottomLeadingRadius: black ? 5 : 8, bottomTrailingRadius: black ? 5 : 8, style: .continuous).stroke(.black.opacity(0.25), lineWidth: 0.7))
            .overlay(alignment: .bottom) {
                if !black { Text(Pitch(midi: midi).name(naming)).font(.caption2.weight(.medium)).foregroundStyle(isOn ? Color.white : Color(uiColor: UIColor(hex: 0x5C6270))).padding(.bottom, 8).minimumScaleFactor(0.6).lineLimit(1) }
            }
            .accessibilityElement()
            .accessibilityLabel(Pitch(midi: midi).name(naming))
            .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { action(midi, true); action(midi, false) }
    }
}

// MARK: - Enregistrements

struct AudioPanel: View {
    @Environment(AppModel.self) private var app
    let reader: ReaderModel
    @State private var picking = false
    @State private var renaming: AudioTrack?
    @State private var name = ""

    private var score: Score? { reader.score }

    var body: some View {
        List {
            if let track = app.player.track, app.player.score == score?.id { PlayerControls(track: track, reader: reader) }
            Section {
                ForEach(score?.audio ?? []) { track in
                    Button { play(track) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: app.player.track?.id == track.id && app.player.isPlaying ? "speaker.wave.2.fill" : "play.circle").font(.title3)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(track.title)
                                if !track.turns.isEmpty { Text(plural(track.turns.count, "tourne automatique", "tournes automatiques")).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Text(track.duration.clock).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button("Supprimer", role: .destructive) { remove(track) }
                        Button("Renommer") { name = track.title; renaming = track }.tint(.crayonBleu)
                    }
                }
                Button("Ajouter un fichier audio…", systemImage: "plus") { picking = true }
                recordButton
            } footer: {
                if score?.audio.isEmpty ?? true { Text("Ajoute un accompagnement, l'original à travailler, ou enregistre-toi.") }
            }
        }
        .navigationTitle("Enregistrements")
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio]) { result in
            if case let .success(url) = result { add(url) }
        }
        .alert("Renommer", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { track in
            TextField("Nom", text: $name)
            Button("Annuler", role: .cancel) {}
            Button("OK") { update(track.id) { $0.title = name.isEmpty ? track.title : name } }
        }
    }

    @ViewBuilder private var recordButton: some View {
        if app.recorder.isRecording {
            Button { finishRecording() } label: {
                Label("Arrêter l'enregistrement (\(app.recorder.elapsed.clock))", systemImage: "stop.circle.fill").foregroundStyle(Color.crayonRouge).monospacedDigit()
            }
        } else {
            Button("M'enregistrer", systemImage: "record.circle") {
                Task {
                    app.player.pause()
                    do { try await app.recorder.start() } catch { app.say(error.localizedDescription, tone: .problem) }
                }
            }
        }
    }

    private func update(_ id: UUID, _ change: @escaping (inout AudioTrack) -> Void) {
        guard let score else { return }
        app.library.update(score.id) { s in if let i = s.audio.firstIndex(where: { $0.id == id }) { change(&s.audio[i]) } }
    }

    private func play(_ track: AudioTrack) {
        guard let score else { return }
        if app.player.track?.id == track.id, app.player.score == score.id { app.player.toggle(); return }
        guard app.library.blobs.contains(track.file) else { app.say("Ce fichier audio n'est pas encore sur cet appareil."); app.sync.syncNow(); return }
        app.player.load(track, score: score.id, url: app.library.blobs.url(track.file))
        app.player.play()
        if let failure = app.player.failure { app.say(failure, tone: .problem) }
    }

    private func add(_ url: URL, title: String? = nil) {
        guard let score else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let file = try app.library.blobs.add(fileAt: url)
            let duration = try AudioLength.seconds(of: app.library.blobs.url(file))
            let track = AudioTrack(title: title ?? (url.lastPathComponent as NSString).deletingPathExtension, file: file, duration: duration)
            app.library.update(score.id) { $0.audio.append(track) }
        } catch { app.say("Ce fichier audio ne peut pas être lu.", tone: .problem) }
    }

    private func finishRecording() {
        guard let take = app.recorder.stop() else { return }
        add(take.url, title: "Prise du " + Date().formatted(.dateTime.day().month().hour().minute()))
        try? FileManager.default.removeItem(at: take.url)
    }

    private func remove(_ track: AudioTrack) {
        guard let score else { return }
        if app.player.track?.id == track.id { app.player.unload() }
        app.library.update(score.id) { $0.audio.removeAll { $0.id == track.id } }
        app.library.purgeUnusedFiles()
    }
}

private struct PlayerControls: View {
    @Environment(AppModel.self) private var app
    let track: AudioTrack
    let reader: ReaderModel
    @State private var scrubbing: Double?

    var body: some View {
        @Bindable var player = app.player
        Section {
            VStack(spacing: 12) {
                Slider(value: Binding(get: { scrubbing ?? player.time }, set: { scrubbing = $0 }), in: 0...max(player.duration, 0.1)) { Text("Position") } onEditingChanged: { editing in
                    if !editing, let t = scrubbing { player.seek(to: t); scrubbing = nil }
                }
                .labelsHidden()
                HStack {
                    Text((scrubbing ?? player.time).clock)
                    Spacer()
                    Text(player.duration.clock)
                }
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                HStack(spacing: 30) {
                    Button { player.seek(to: player.time - 10) } label: { Image(systemName: "gobackward.10") }.accessibilityLabel("Reculer de 10 secondes")
                    Button { player.toggle() } label: { Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 52)) }
                        .accessibilityLabel(player.isPlaying ? "Pause" : "Lecture")
                    Button { player.seek(to: player.time + 10) } label: { Image(systemName: "goforward.10") }.accessibilityLabel("Avancer de 10 secondes")
                }
                .font(.title2)
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
            }
            .padding(.vertical, 6)
            HStack {
                Text("Vitesse")
                Slider(value: $player.rate, in: 0.5...1.5, step: 0.05) { Text("Vitesse") }.labelsHidden()
                Text("\(Int((player.rate * 100).rounded())) %").monospacedDigit().frame(width: 56, alignment: .trailing)
            }
            Stepper("Transposer : \(player.semitones > 0 ? "+" : "")\(player.semitones) \(abs(player.semitones) > 1 ? "demi-tons" : "demi-ton")", value: $player.semitones, in: -12...12)
            loopRow
            turnsRow
        } header: { Text(track.title) }
    }

    private var loopRow: some View {
        HStack {
            Text("Boucle")
            Spacer()
            if let loop = app.player.loop {
                Text("\(loop.lowerBound.clock) à \(loop.upperBound.clock)").monospacedDigit().foregroundStyle(.secondary)
                Button("Arrêter") { app.player.loop = nil; mark = nil }.buttonStyle(.bordered)
            } else if let mark {
                Text("depuis \(mark.clock)").monospacedDigit().foregroundStyle(.secondary)
                Button("Fin ici") {
                    let end = app.player.time
                    if end > mark + 0.3 { app.player.loop = mark...end } else { app.say("La fin doit venir après le début.") }
                    self.mark = nil
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Début ici") { mark = app.player.time }.buttonStyle(.bordered)
            }
        }
    }

    @State private var mark: Double?

    @ViewBuilder private var turnsRow: some View {
        if app.player.isRecordingTurns {
            Button { saveTurns() } label: { Label("Garder les tournes (\(app.player.recorded.count))", systemImage: "stop.circle.fill").foregroundStyle(Color.crayonRouge) }
        } else {
            Button("Enregistrer mes tournes de page", systemImage: "book.pages") {
                app.player.seek(to: 0)
                app.player.isRecordingTurns = true
                app.player.play()
                app.say("Tourne les pages en suivant la musique, puis reviens ici.")
            }
            if !track.turns.isEmpty {
                Button("Oublier les tournes automatiques", systemImage: "xmark", role: .destructive) { save([]) }
            }
        }
    }

    private func saveTurns() {
        let turns = app.player.recorded
        app.player.isRecordingTurns = false
        app.player.pause()
        guard !turns.isEmpty else { app.say("Aucune tourne enregistrée."); return }
        save(turns)
        app.say("Les pages suivront la musique", tone: .success)
    }

    private func save(_ turns: [TurnCue]) {
        guard let id = reader.score?.id else { return }
        app.library.update(id) { s in if let i = s.audio.firstIndex(where: { $0.id == track.id }) { s.audio[i].turns = turns } }
        if let t = app.library.scores[id]?.audio.first(where: { $0.id == track.id }) { app.player.load(t, score: id, url: app.library.blobs.url(t.file)) }
    }
}
