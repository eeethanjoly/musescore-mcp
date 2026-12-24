import ARKit
import Observation

/// Tourne les pages d'un geste du visage, avec la caméra avant. Rien n'est enregistré ni envoyé.
@MainActor @Observable
final class FaceTurner: NSObject {
    static var isSupported: Bool { ARFaceTrackingConfiguration.isSupported }

    private(set) var isRunning = false
    private(set) var failure: String?
    /// Force des deux gestes, pour régler la sensibilité en se voyant faire.
    private(set) var right = 0.0
    private(set) var left = 0.0

    @ObservationIgnored var onTurn: (FaceTurnDetector.Turn) -> Void = { _ in }
    @ObservationIgnored private let session = ARSession()
    @ObservationIgnored private var detector = FaceTurnDetector()
    @ObservationIgnored private var gesture: FaceGesture = .off

    func start(_ gesture: FaceGesture, sensitivity: Double) {
        guard gesture != .off else { stop(); return }
        guard Self.isSupported else { failure = "Cet iPad ne sait pas suivre un visage."; return }
        self.gesture = gesture
        // Sensibilité 0 → il faut un geste franc ; 1 → un geste léger suffit.
        detector = FaceTurnDetector(threshold: 0.7 - 0.45 * min(max(sensitivity, 0), 1))
        guard !isRunning else { return }
        failure = nil
        session.delegate = self
        session.delegateQueue = .main
        let configuration = ARFaceTrackingConfiguration()
        configuration.isLightEstimationEnabled = false
        configuration.maximumNumberOfTrackedFaces = 1
        session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        session.pause()
        isRunning = false
        right = 0
        left = 0
    }

    private func read(_ shapes: [ARFaceAnchor.BlendShapeLocation: NSNumber], transform: simd_float4x4, camera: simd_float4x4?, at time: TimeInterval) {
        func value(_ key: ARFaceAnchor.BlendShapeLocation) -> Double { shapes[key]?.doubleValue ?? 0 }
        switch gesture {
        case .off: return
        case .mouth:
            right = value(.mouthRight)
            left = value(.mouthLeft)
        case .wink:
            // Un clin d'œil, pas un clignement : l'autre œil doit rester ouvert.
            right = max(value(.eyeBlinkRight) - value(.eyeBlinkLeft) * 1.2, 0)
            left = max(value(.eyeBlinkLeft) - value(.eyeBlinkRight) * 1.2, 0)
        case .tilt:
            let local = camera.map { simd_mul($0.inverse, transform) } ?? transform
            let roll = Double(atan2(local.columns.0.y, local.columns.0.x))
            let amount = min(abs(roll) / 0.6, 1)
            right = roll < 0 ? amount : 0
            left = roll > 0 ? amount : 0
        }
        if let turn = detector.feed(right: right, left: left, at: time) { onTurn(turn) }
    }
}

extension FaceTurner: ARSessionDelegate {
    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        guard let face = anchors.compactMap({ $0 as? ARFaceAnchor }).first else { return }
        let shapes = face.blendShapes, transform = face.transform
        let frame = session.currentFrame
        let camera = frame?.camera.transform, time = frame?.timestamp ?? ProcessInfo.processInfo.systemUptime
        MainActor.assumeIsolated { read(shapes, transform: transform, camera: camera, at: time) }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        let message = (error as? ARError)?.code == .cameraUnauthorized
            ? "Volti n'a pas accès à la caméra. Autorise-la dans Réglages, Confidentialité, Caméra."
            : "La caméra ne répond pas."
        MainActor.assumeIsolated {
            failure = message
            isRunning = false
        }
    }
}
