import PencilKit
import UIKit

/// Ce qu'un écran complet montre : une page, deux pages, ou une page dont le haut est déjà la suivante.
struct SpreadContent: Equatable {
    var displays: [PageDisplay]
    /// Hauteur de la coupure (0...1) quand la page suivante occupe déjà le haut.
    var split: Double?
}

/// Un écran de lecture, agrandissable à deux doigts.
final class SpreadView: UIView, UIScrollViewDelegate {
    private(set) var content: SpreadContent?
    private(set) var pages: [PageView] = []
    var onLink: (UUID) -> Void = { _ in }
    var onZoom: (Bool) -> Void = { _ in }
    var tool: PKTool? { didSet { if let tool { pages.forEach { $0.tool = tool } } } }

    private let images: PageImages
    private let desk: InkDesk
    private let scroll = UIScrollView()
    private let board = UIView()
    private let curtain = UIView()
    private let divider = UIView()

    init(images: PageImages, desk: InkDesk) {
        self.images = images
        self.desk = desk
        super.init(frame: .zero)
        clipsToBounds = true
        scroll.delegate = self
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.allowsKeyboardScrolling = false
        scroll.scrollsToTop = false
        // Le stylet écrit, les doigts déplacent.
        scroll.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scroll.panGestureRecognizer.isEnabled = false
        addSubview(scroll)
        scroll.addSubview(board)
        curtain.clipsToBounds = true
        divider.backgroundColor = .crayonBleu
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var isZoomed: Bool { scroll.zoomScale > 1.02 }

    func show(_ new: SpreadContent) {
        guard new != content else { return }
        let shape = new.displays.count
        if shape != pages.count || (new.split == nil) != (content?.split == nil) { rebuild(count: shape, halved: new.split != nil) }
        content = new
        for (view, display) in zip(pages, new.displays) { view.show(display) }
        backgroundColor = new.displays.first?.paper.color
        setNeedsLayout()
        layoutIfNeeded()
    }

    private func rebuild(count: Int, halved: Bool) {
        pages.forEach { $0.detachCanvas(); $0.removeFromSuperview() }
        curtain.removeFromSuperview()
        divider.removeFromSuperview()
        pages = (0..<count).map { index in
            let v = PageView(images: images, desk: desk)
            if let tool { v.tool = tool }
            v.onLink = { [weak self] in self?.onLink($0) }
            if halved && index == 1 {
                curtain.addSubview(v)
                board.addSubview(curtain)
                board.addSubview(divider)
            } else {
                board.addSubview(v)
            }
            if !halved && count == 2 { v.side = index == 0 ? .trailing : .leading }
            return v
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1 else { return }
        if scroll.frame != bounds {
            scroll.zoomScale = 1
            scroll.frame = bounds
            board.frame = bounds
            scroll.contentSize = bounds.size
        }
        guard let content, scroll.zoomScale == 1 else { return }
        if let split = content.split, pages.count == 2 {
            pages[0].frame = board.bounds
            let y = (board.bounds.height * split).rounded()
            curtain.frame = CGRect(x: 0, y: 0, width: board.bounds.width, height: y)
            pages[1].frame = board.bounds
            divider.frame = CGRect(x: 0, y: y - 1, width: board.bounds.width, height: 2)
        } else if pages.count == 2 {
            let half = board.bounds.width / 2
            pages[0].frame = CGRect(x: 0, y: 0, width: half, height: board.bounds.height)
            pages[1].frame = CGRect(x: half, y: 0, width: half, height: board.bounds.height)
        } else {
            pages.first?.frame = board.bounds
        }
    }

    func light(_ mark: FollowMark?) { pages.forEach { $0.light(mark) } }

    /// Page et position touchées. En demi-page, le haut appartient à la page suivante.
    func place(at point: CGPoint) -> (page: UUID, position: CGPoint)? {
        guard let i = pageIndex(at: point), let id = pages[i].display?.page.id, let p = pages[i].position(at: convert(point, to: pages[i])) else { return nil }
        return (id, p)
    }

    func attachCanvases() { if !isZoomed { pages.forEach { $0.attachCanvas() } } }
    func flush() { pages.forEach { $0.flush() } }

    func hasLink(at point: CGPoint) -> Bool { pages.contains { $0.hasLink(at: convert(point, to: $0)) } }

    /// Page touchée et position dans cette page, pour ouvrir le mode annotation au bon endroit.
    func pageIndex(at point: CGPoint) -> Int? {
        pages.lastIndex { view in
            let host: UIView = view.superview === curtain ? curtain : view
            return host.bounds.contains(convert(point, to: host))
        }
    }

    // MARK: Zoom

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { board }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        pages.forEach { $0.detachCanvas() }
        onZoom(true)
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        scroll.panGestureRecognizer.isEnabled = isZoomed
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { settleZoom() }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settleZoom() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { settleZoom() } }

    private func settleZoom() {
        if isZoomed {
            for page in pages { page.sharpen(visible: page.convert(bounds, from: self), zoom: scroll.zoomScale) }
        } else {
            scroll.setZoomScale(1, animated: false)
            pages.forEach { $0.endSharpening() }
            attachCanvases()
            onZoom(false)
        }
    }

    func resetZoom(animated: Bool) {
        guard scroll.zoomScale != 1 else { return }
        scroll.setZoomScale(1, animated: animated)
        if !animated { scrollViewDidZoom(scroll); settleZoom() }
    }

    // MARK: Rideau (demi-page)

    /// Découvre cette vue de haut en bas, entre deux hauteurs.
    func reveal(from a: CGFloat, to b: CGFloat, duration: TimeInterval, completion: @escaping () -> Void) {
        let mask = CALayer()
        mask.backgroundColor = UIColor.black.cgColor
        mask.anchorPoint = .zero
        mask.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height * b)
        layer.mask = mask
        let animation = CABasicAnimation(keyPath: "bounds.size.height")
        animation.fromValue = bounds.height * a
        animation.toValue = bounds.height * b
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            self?.layer.mask = nil
            completion()
        }
        mask.add(animation, forKey: "rideau")
        CATransaction.commit()
    }
}
