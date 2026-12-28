import AppKit

@MainActor
final class MenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    private let surface: NSView
    private var originX: CGFloat = 0
    private var pendingHide: Task<Void, Never>?

    init(content: NSViewController) {
        let bounds = NSRect(origin: .zero, size: content.preferredContentSize)
        surface = NSView(frame: bounds)
        super.init(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        level = .statusBar
        animationBehavior = .none
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)
        title = "Let It Cook"

        let container = NSViewController()
        container.view = NSView(frame: bounds)
        container.view.wantsLayer = true
        surface.wantsLayer = true
        container.addChild(content)
        container.view.addSubview(surface)
        content.view.frame = bounds
        surface.addSubview(content.view)
        contentViewController = container
        container.view.layoutSubtreeIfNeeded()
        surface.alphaValue = 0
    }

    static func placement(for item: NSRect, size: NSSize, visible: NSRect, scale: CGFloat) -> NSRect {
        let x = min(max(item.midX - size.width / 2, visible.minX + 6), visible.maxX - size.width - 6)
        let y = max(visible.minY, min(item.minY, visible.maxY) - size.height - 5)
        func aligned(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        return NSRect(origin: NSPoint(x: aligned(x), y: aligned(y)), size: size)
    }

    func present(below item: NSRect, on screen: NSScreen) {
        let target = Self.placement(for: item, size: frame.size, visible: screen.visibleFrame,
                                    scale: screen.backingScaleFactor)
        pendingHide?.cancel()
        pendingHide = nil
        ignoresMouseEvents = false
        setFrameOrigin(target.origin)
        originX = min(max(0, item.midX - frame.minX), frame.width)
        contentView?.layoutSubtreeIfNeeded()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            surface.layer?.removeAnimation(forKey: "menu")
        } else {
            animate(opening: true, duration: 0.44)
        }
        surface.alphaValue = 1
        makeKeyAndOrderFront(nil)
    }

    func dismiss(animated: Bool) {
        // Release input immediately, even when the last few frames are still fading.
        ignoresMouseEvents = true
        pendingHide?.cancel()
        guard animated, isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            hidePanel()
            return
        }
        let duration = 0.30
        animate(opening: false, duration: duration)
        pendingHide = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(duration)) } catch { return }
            self?.hidePanel()
        }
    }

    private func hidePanel() {
        // A reused window can show its last backing store before the next animation commits.
        surface.alphaValue = 0
        orderOut(nil)
        surface.layer?.removeAnimation(forKey: "menu")
        pendingHide = nil
    }

    // Animate the card around the menu bar icon without moving its window or relaying out text.
    private func animate(opening: Bool, duration: TimeInterval) {
        guard let layer = surface.layer else { return }
        let size = layer.bounds.size
        let dx = originX - layer.anchorPoint.x * size.width
        let dy = ((layer.isGeometryFlipped ? 0 : 1) - layer.anchorPoint.y) * size.height
        let collapsed = CATransform3DMakeAffineTransform(
            CGAffineTransform(a: 0.9, b: 0, c: 0, d: 0.9, tx: dx * 0.1, ty: dy * 0.1)
        )
        // Reverse an in-flight transition from what is actually on screen.
        let current = isVisible ? layer.presentation() : nil
        func spring(_ key: String, from: Any, to: Any) -> CASpringAnimation {
            let motion = CASpringAnimation(keyPath: key)
            let frequency: CGFloat = opening ? 17.5 : 23
            motion.stiffness = frequency * frequency
            motion.damping = 2 * frequency
            motion.duration = duration
            motion.fromValue = from
            motion.toValue = to
            return motion
        }
        let animation = CAAnimationGroup()
        animation.animations = [
            spring("transform", from: current?.transform ?? collapsed, to: opening ? CATransform3DIdentity : collapsed),
            spring("opacity", from: current?.opacity ?? 0, to: opening ? 1 : 0)
        ]
        animation.duration = duration
        animation.fillMode = .both
        animation.isRemovedOnCompletion = opening
        layer.add(animation, forKey: "menu")
    }
}
