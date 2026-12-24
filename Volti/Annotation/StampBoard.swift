import UIKit

/// La couche des symboles, en mode annotation : poser, déplacer, agrandir, tourner, supprimer.
/// Ses coordonnées sont celles de la page (points), le zoom est appliqué par une transformation.
final class StampBoard: UIView {
    enum Tap { case empty(CGPoint), stamp(Stamp) }

    var paper: Paper = .white { didSet { if paper != oldValue { rebuild() } } }
    var stamps: [Stamp] = [] { didSet { if stamps != oldValue { rebuild() } } }
    var selection: UUID? { didSet { if selection != oldValue { updateFrame(); onSelect(selection) } } }
    /// Un doigt couvre environ 44 points d'écran, quel que soit le zoom.
    var zoom: CGFloat = 1 { didSet { if zoom != oldValue { updateFrame() } } }

    var onTap: (Tap) -> Void = { _ in }
    var onChange: ([Stamp]) -> Void = { _ in }
    var onSelect: (UUID?) -> Void = { _ in }

    private var layers: [UUID: CAShapeLayer] = [:]
    private let frameLayer = CAShapeLayer()
    private let handle = CAShapeLayer()
    private var start: Stamp?
    private enum Grip { case move, resize }
    private var grip: Grip?
    let pan = UIPanGestureRecognizer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        frameLayer.fillColor = nil
        frameLayer.zPosition = 10
        handle.zPosition = 11
        layer.addSublayer(frameLayer)
        layer.addSublayer(handle)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        pan.addTarget(self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func rebuild() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let ids = Set(stamps.map(\.id))
        for (id, l) in layers where !ids.contains(id) { l.removeFromSuperlayer(); layers[id] = nil }
        for s in stamps {
            let l = layers[s.id] ?? {
                let new = CAShapeLayer()
                new.lineCap = .round
                new.lineJoin = .round
                layer.addSublayer(new)
                layers[s.id] = new
                return new
            }()
            let art = StampArt.art(s.kind, size: s.size)
            let color = StampArt.color(s, on: paper).cgColor
            l.path = art.path
            l.fillColor = art.strokeWidth == nil ? color : nil
            l.strokeColor = art.strokeWidth == nil ? nil : color
            l.lineWidth = art.strokeWidth ?? 0
            l.setAffineTransform(StampArt.placement(s))
        }
        if let selection, !ids.contains(selection) { self.selection = nil }
        updateFrame()
        CATransaction.commit()
    }

    private func updateFrame() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let s = stamps.first(where: { $0.id == selection }) else {
            frameLayer.path = nil
            handle.path = nil
            return
        }
        let unit = 1 / max(zoom, 0.01)
        let box = StampArt.bounds(s).insetBy(dx: -8 * unit, dy: -8 * unit)
        let t = StampArt.placement(s)
        frameLayer.path = CGPath(roundedRect: box, cornerWidth: 5 * unit, cornerHeight: 5 * unit, transform: nil)
        frameLayer.setAffineTransform(t)
        frameLayer.strokeColor = UIColor.crayonBleu.resolvedColor(with: traitCollection).cgColor
        frameLayer.lineWidth = 1.5 * unit
        frameLayer.lineDashPattern = [NSNumber(value: Double(5 * unit)), NSNumber(value: Double(4 * unit))]
        let r = 9 * unit
        handle.path = CGPath(ellipseIn: CGRect(x: box.maxX - r, y: box.maxY - r, width: 2 * r, height: 2 * r), transform: nil)
        handle.setAffineTransform(t)
        handle.fillColor = UIColor.crayonBleu.resolvedColor(with: traitCollection).cgColor
        handle.strokeColor = UIColor.systemBackground.resolvedColor(with: traitCollection).cgColor
        handle.lineWidth = 2 * unit
    }

    private func local(_ p: CGPoint, in s: Stamp) -> CGPoint { p.applying(StampArt.placement(s).inverted()) }

    private func stamp(at p: CGPoint) -> Stamp? {
        let reach = 14 / max(zoom, 0.01)
        return stamps.last { StampArt.bounds($0).insetBy(dx: -reach, dy: -reach).contains(local(p, in: $0)) }
    }

    private func isOnHandle(_ p: CGPoint) -> Bool {
        guard let s = stamps.first(where: { $0.id == selection }) else { return false }
        let unit = 1 / max(zoom, 0.01)
        let box = StampArt.bounds(s).insetBy(dx: -8 * unit, dy: -8 * unit)
        let q = local(p, in: s)
        return hypot(q.x - box.maxX, q.y - box.maxY) < 24 * unit
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        if let s = stamp(at: p) {
            if selection == s.id { onTap(.stamp(s)) } else { selection = s.id }
        } else if selection != nil {
            selection = nil
        } else {
            onTap(.empty(p))
        }
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            let t = g.translation(in: self)
            let origin = CGPoint(x: p.x - t.x, y: p.y - t.y)
            if isOnHandle(origin) { grip = .resize }
            else if let s = stamp(at: origin) { selection = s.id; grip = .move }
            else { grip = nil }
            start = stamps.first { $0.id == selection }
        case .changed:
            guard let grip, let start, let i = stamps.firstIndex(where: { $0.id == start.id }) else { return }
            let t = g.translation(in: self)
            var s = start
            switch grip {
            case .move:
                s.x = min(max(start.x + t.x, 0), bounds.width)
                s.y = min(max(start.y + t.y, 0), bounds.height)
            case .resize:
                // La poignée tourne et agrandit à la fois, autour du centre.
                let q0 = CGPoint(x: p.x - t.x - start.x, y: p.y - t.y - start.y)
                let q1 = CGPoint(x: p.x - start.x, y: p.y - start.y)
                let d0 = max(hypot(q0.x, q0.y), 1), d1 = hypot(q1.x, q1.y)
                s.size = min(max(start.size * d1 / d0, 6), 400)
                var angle = start.rotation + atan2(q1.y, q1.x) - atan2(q0.y, q0.x)
                let right = (angle / (.pi / 2)).rounded() * (.pi / 2)
                if abs(angle - right) < 0.07 { angle = right } // s'aimante aux angles droits
                s.rotation = angle
            }
            stamps[i] = s
        case .ended, .cancelled:
            if grip != nil { onChange(stamps) }
            grip = nil
            start = nil
        default: break
        }
    }

    /// Hors d'un symbole, un glissement à un doigt ne doit rien voler au défilement de la page.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === pan else { return true }
        let p = pan.location(in: self), t = pan.translation(in: self)
        let origin = CGPoint(x: p.x - t.x, y: p.y - t.y)
        return isOnHandle(origin) || stamp(at: origin) != nil
    }
}
