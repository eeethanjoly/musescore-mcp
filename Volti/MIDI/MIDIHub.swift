import CoreAudioKit
import CoreMIDI
import Observation
import SwiftUI

/// Écoute tous les appareils MIDI branchés (USB, Bluetooth, réseau) et leur envoie le programme de la partition ouverte.
@MainActor @Observable
final class MIDIHub {
    private(set) var isRunning = false
    private(set) var devices: [String] = []
    private(set) var last: MIDIMessage?
    private(set) var failure: String?

    /// Canal d'envoi, 1 à 16.
    @ObservationIgnored var channel = 1
    @ObservationIgnored var onMessage: (MIDIMessage) -> Void = { _ in }
    /// Prend la main sur le prochain geste, le temps de l'associer à une action.
    @ObservationIgnored var learn: ((MIDIMessage) -> Void)?

    @ObservationIgnored private var client = MIDIClientRef()
    @ObservationIgnored private var input = MIDIPortRef()
    @ObservationIgnored private var output = MIDIPortRef()
    @ObservationIgnored private var connected: Set<MIDIEndpointRef> = []
    @ObservationIgnored private var announced: Int?

    func start() {
        guard !isRunning else { refresh(); return }
        let changed: MIDINotifyBlock = { [weak self] note in
            guard note.pointee.messageID == .msgSetupChanged else { return }
            Task { @MainActor in self?.refresh() }
        }
        guard MIDIClientCreateWithBlock("Volti" as CFString, &client, changed) == noErr else { failure = "Le MIDI n'est pas disponible."; return }
        // Appelé par le fil MIDI : on ne garde que les mots utiles, le reste se passe sur le fil principal.
        let received: MIDIReceiveBlock = { [weak self] list, _ in
            var found: [MIDIMessage] = []
            for packet in list.unsafeSequence() {
                for word in MIDIEventPacket.WordCollection(packet) { if let m = MIDIMessage(word: word) { found.append(m) } }
            }
            guard !found.isEmpty else { return }
            Task { @MainActor in found.forEach { self?.handle($0) } }
        }
        guard MIDIInputPortCreateWithProtocol(client, "Entrée" as CFString, ._1_0, &input, received) == noErr,
              MIDIOutputPortCreate(client, "Sortie" as CFString, &output) == noErr else { failure = "Le MIDI n'est pas disponible."; return }
        isRunning = true
        refresh()
    }

    private func handle(_ message: MIDIMessage) {
        last = message
        if let learn { self.learn = nil; learn(message) } else { onMessage(message) }
    }

    private func refresh() {
        let sources = (0..<MIDIGetNumberOfSources()).map(MIDIGetSource).filter { $0 != 0 }
        for s in sources where !connected.contains(s) { if MIDIPortConnectSource(input, s, nil) == noErr { connected.insert(s) } }
        connected.formIntersection(sources)
        let names = (sources + destinations).compactMap(Self.name)
        devices = Set(names).sorted()
        // Un synthé branché après l'ouverture de la partition reçoit aussi son programme.
        if let announced { send(announced) }
    }

    private var destinations: [MIDIEndpointRef] { (0..<MIDIGetNumberOfDestinations()).map(MIDIGetDestination).filter { $0 != 0 } }

    private static func name(_ endpoint: MIDIEndpointRef) -> String? {
        var value: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    /// À l'ouverture d'une partition : choisit le son du clavier.
    func announce(_ program: Int?) {
        announced = program
        guard let program else { return }
        if !isRunning { start() }
        send(program)
    }

    private func send(_ program: Int) {
        guard isRunning else { return }
        var list = MIDIEventList()
        var word = MIDIMessage.programChange(program, channel: channel)
        let first = MIDIEventListInit(&list, ._1_0)
        _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, first, 0, 1, &word)
        for d in destinations { MIDISendEventList(output, d, &list) }
    }
}

/// Associer un clavier ou un pédalier : on touche une action, puis on appuie sur la touche MIDI.
struct MIDIPanel: View {
    @Environment(AppModel.self) private var app
    @State private var learning: PedalAction?
    @State private var pairing = false

    var body: some View {
        @Bindable var preferences = app.preferences
        Form {
            Section {
                if app.midi.devices.isEmpty {
                    Text("Aucun appareil MIDI branché.").foregroundStyle(.secondary)
                } else {
                    ForEach(app.midi.devices, id: \.self) { Label($0, systemImage: "pianokeys") }
                }
                Button("Associer un appareil Bluetooth…") { pairing = true }
                if let failure = app.midi.failure { Text(failure).foregroundStyle(Color.crayonRouge) }
            } header: { Text("Appareils") } footer: { Text(app.midi.last.map { "Dernier geste reçu : \($0.label)." } ?? "Branche ton clavier en USB, ou associe-le en Bluetooth.") }
            Section {
                ForEach([PedalAction.next, .previous, .nextPiece, .previousPiece, .firstPage, .guide, .metronome, .playPause]) { action in
                    HStack {
                        Button { learn(action) } label: {
                            HStack {
                                Text(action.label).foregroundStyle(Color.primary)
                                Spacer()
                                if learning == action { Text("Appuie sur la touche…").foregroundStyle(Color.crayonRouge) }
                                else { Text(gestures(action)).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if learning != action, app.preferences.value.midi.values.contains(action) {
                            Button { app.preferences.value.midi = app.preferences.value.midi.filter { $0.value != action } } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                                .buttonStyle(.plain).accessibilityLabel("Retirer")
                        }
                    }
                }
            } header: { Text("Commandes") } footer: { Text("Touche une action, puis joue la note ou appuie sur la pédale qui doit la déclencher.") }
            Section {
                Stepper("Canal d'envoi : \(preferences.value.midiChannel)", value: $preferences.value.midiChannel, in: 1...16)
            } footer: { Text("Dans la fiche d'une partition, tu peux choisir un numéro de programme : Volti l'envoie au clavier à l'ouverture, et ouvre cette partition quand le clavier l'envoie.") }
        }
        .navigationTitle("MIDI")
        .onAppear { app.midi.start() }
        .onDisappear { app.midi.learn = nil }
        .onChange(of: preferences.value.midiChannel) { _, c in app.midi.channel = c }
        .sheet(isPresented: $pairing) { BluetoothMIDI().ignoresSafeArea() }
    }

    private func gestures(_ action: PedalAction) -> String {
        let keys = app.preferences.value.midi.filter { $0.value == action }.keys.compactMap(MIDIMessage.init(key:)).map(\.label).sorted()
        return keys.isEmpty ? "Aucune" : keys.joined(separator: ", ")
    }

    private func learn(_ action: PedalAction) {
        guard learning != action else { learning = nil; app.midi.learn = nil; return }
        learning = action
        app.midi.learn = { message in
            app.preferences.value.midi[message.key] = action
            learning = nil
            app.say("\(message.label) : \(action.label)", tone: .success)
        }
    }
}

private struct BluetoothMIDI: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UINavigationController { UINavigationController(rootViewController: CABTMIDICentralViewController()) }
    func updateUIViewController(_ controller: UINavigationController, context: Context) {}
}
