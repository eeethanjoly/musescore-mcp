import SwiftUI
import UIKit

// L'identité de Volti tient dans un objet : le crayon bicolore, bleu d'un côté, rouge de l'autre,
// que les chefs et les musiciens d'orchestre gardent sur le pupitre.
// Bleu = lire et avancer. Rouge = écrire, enregistrer, premier temps.

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    /// Couleur « RRGGBB » d'un symbole.
    convenience init(hexString: String) {
        self.init(hex: UInt32(hexString, radix: 16) ?? 0xD8402B)
    }

    static func adaptive(light: UInt32, dark: UInt32) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) }
    }

    static let crayonBleu = adaptive(light: 0x2A4B9B, dark: 0x9DB4F5)
    static let crayonRouge = adaptive(light: 0xD8402B, dark: 0xFF8069)
}

extension Color {
    static let crayonBleu = Color(uiColor: .crayonBleu)
    static let crayonRouge = Color(uiColor: .crayonRouge)
}

/// La teinte du papier dans le lecteur.
enum Paper: String, Codable, CaseIterable, Identifiable, Sendable {
    case white, cream, night

    var id: String { rawValue }

    var label: String {
        switch self {
        case .white: "Blanc"
        case .cream: "Crème"
        case .night: "Nuit"
        }
    }

    var color: UIColor {
        switch self {
        case .white: UIColor(hex: 0xFFFFFF)
        case .cream: UIColor(hex: 0xF7EEDA)
        case .night: UIColor(hex: 0x17181B)
        }
    }

    var inkColor: UIColor { self == .night ? UIColor(hex: 0xE9E6DF) : UIColor(hex: 0x1A1D24) }

    /// L'encre noire du stylet devient claire sur papier de nuit : PencilKit s'en charge avec ce style.
    var interfaceStyle: UIUserInterfaceStyle { self == .night ? .dark : .light }
}

extension Font {
    /// Les titres de partitions, dans l'esprit des titres gravés.
    static func engraved(_ style: Font.TextStyle, weight: Font.Weight = .semibold) -> Font {
        .system(style, design: .serif, weight: weight)
    }
}

// MARK: - Barres flottantes

extension View {
    /// Verre sur iPadOS 26, matière translucide avant.
    @ViewBuilder
    func floatingBar<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            // Un fond sous le verre : sans lui, le titre et les portées se lisent à travers les boutons.
            self.background(Color(uiColor: .systemBackground).opacity(0.8), in: shape).glassEffect(.regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
                .overlay(shape.stroke(.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 14, y: 4)
        }
    }
}

/// Bouton rond des barres du lecteur : 44 points, au moins, partout.
struct BarButton: View {
    let title: String
    let systemImage: String
    var isOn = false
    var tint: Color = .crayonBleu
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44)
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .background { if isOn { Circle().fill(tint).padding(3) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressedScale())
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .hoverEffect(.highlight)
    }
}

struct PressedScale: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Petits messages

struct Toast: Equatable, Identifiable {
    enum Tone { case info, success, problem }
    var id = UUID()
    var text: String
    var tone: Tone = .info
}

struct ToastView: View {
    let toast: Toast

    private var icon: String {
        switch toast.tone {
        case .info: "info.circle"
        case .success: "checkmark.circle.fill"
        case .problem: "exclamationmark.triangle.fill"
        }
    }

    var body: some View {
        Label {
            Text(toast.text).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
        } icon: {
            Image(systemName: icon).foregroundStyle(toast.tone == .problem ? Color.crayonRouge : Color.crayonBleu)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: 480)
        .fixedSize(horizontal: false, vertical: true)
        .floatingBar(in: Capsule())
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Passerelles UIKit

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Un ou plusieurs fichiers prêts à partager.
struct SharePackage: Identifiable {
    let id = UUID()
    let urls: [URL]
}

extension View {
    func sharing(_ package: Binding<SharePackage?>) -> some View {
        sheet(item: package) { p in
            ShareSheet(items: p.urls)
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
    }
}

extension Int {
    /// Durée en secondes → « 3:05 » ou « 1 h 02 ».
    var clock: String {
        if self >= 3600 { return String(format: "%d h %02d", self / 3600, (self % 3600) / 60) }
        return String(format: "%d:%02d", self / 60, self % 60)
    }
}

extension Double {
    var clock: String { Int(self.isFinite ? self.rounded(.down) : 0).clock }
}

func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n > 1 ? many : one)" }
