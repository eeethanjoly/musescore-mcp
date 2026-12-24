import UIKit

/// Une vue qui écoute la pédale Bluetooth, vue par l'iPad comme un clavier.
class PedalController: UIViewController {
    /// Renvoie `true` si la touche sert à quelque chose.
    func pedal(_ code: Int) -> Bool { false }

    private var last: (code: Int, time: TimeInterval)?

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let handled = presses.contains { press in
            guard let key = press.key, key.modifierFlags.isDisjoint(with: [.command, .control, .alternate]) else { return false }
            return receive(key.keyCode.rawValue)
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    /// Le système garde ces deux touches pour faire défiler ; beaucoup de pédales n'envoient qu'elles.
    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand.inputPageDown, UIKeyCommand.inputPageUp].map {
            let c = UIKeyCommand(input: $0, modifierFlags: [], action: #selector(paged))
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
    }

    @objc private func paged(_ c: UIKeyCommand) {
        let key: UIKeyboardHIDUsage = c.input == UIKeyCommand.inputPageDown ? .keyboardPageDown : .keyboardPageUp
        _ = receive(key.rawValue)
    }

    /// Le même coup peut arriver par les deux chemins à la fois : il ne compte qu'une fois.
    private func receive(_ code: Int) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if let last, last.code == code, now - last.time < 0.02 { return true }
        last = (code, now)
        #if DEBUG
        view.accessibilityValue = "touche \(code)"
        #endif
        return pedal(code)
    }
}
