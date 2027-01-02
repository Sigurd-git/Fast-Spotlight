import AppKit
import QuartzCore
import OilFindCore

final class PanelSurface: FlippedView {
    private let effect = NSVisualEffectView()
    private let snapshot: Bool
    init(snapshot: Bool) {
        self.snapshot = snapshot
        super.init(frame: NSRect(origin: .zero, size: Theme.panelSize))
        wantsLayer = true; layer?.cornerRadius = Theme.corner; layer?.cornerCurve = .continuous; layer?.masksToBounds = true
        if !snapshot {
            effect.material = .popover; effect.blendingMode = .behindWindow; effect.state = .active
            let mask = NSImage(size: NSSize(width: 46, height: 46), flipped: false) { rect in
                NSColor.black.setFill(); NSBezierPath(roundedRect: rect, xRadius: 22, yRadius: 22).fill(); return true
            }
            mask.capInsets = NSEdgeInsets(top: 22, left: 22, bottom: 22, right: 22)
            mask.resizingMode = .stretch; effect.maskImage = mask
            addSubview(effect)
        }
        addSubview(SurfaceTint(snapshot: snapshot))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layout() {
        super.layout(); effect.frame = bounds
        subviews.first(where: { $0 is SurfaceTint })?.frame = bounds
    }
}

private final class SurfaceTint: NSView {
    let snapshot: Bool
    init(snapshot: Bool) { self.snapshot = snapshot; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let dark = Theme.dark(self)
        let path = NSBezierPath(roundedRect: bounds, xRadius: 22, yRadius: 22)
        if snapshot {
            NSColor(srgbRed: dark ? 35/255 : 244/255, green: dark ? 35/255 : 244/255, blue: dark ? 38/255 : 246/255, alpha: 1).setFill(); path.fill()
        }
        (dark ? NSColor.black.withAlphaComponent(0.18) : NSColor.white.withAlphaComponent(0.30)).setFill(); path.fill()
        let pixel = Theme.pixel(self)
        (dark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.10)).setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: pixel / 2, dy: pixel / 2), xRadius: 22 - pixel / 2, yRadius: 22 - pixel / 2)
        border.lineWidth = pixel; border.stroke()
    }
}

enum PanelSource: String {
    case hotkey, menu, reopen, welcome, settings, indexing, interaction, openResult
}

// NSWindow has no public presentation layer. NSAnimation keeps alphaValue at the
// displayed value, allowing a reversal to start from that exact alpha.
private final class WindowFade: NSAnimation, NSAnimationDelegate {
    weak var window: NSWindow?
    let startAlpha: CGFloat, endAlpha: CGFloat
    var completion: (() -> Void)?
    init(window: NSWindow, target: CGFloat, duration: Double, curve: NSAnimation.Curve, completion: (() -> Void)? = nil) {
        self.window = window; startAlpha = window.alphaValue; endAlpha = target; self.completion = completion
        super.init(duration: duration, animationCurve: curve)
        animationBlockingMode = .nonblocking; frameRate = 60; delegate = self
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var currentProgress: NSAnimation.Progress {
        get { super.currentProgress }
        set {
            super.currentProgress = newValue
            window?.alphaValue = startAlpha + (endAlpha - startAlpha) * CGFloat(currentValue)
        }
    }
    func animationDidEnd(_ animation: NSAnimation) { window?.alphaValue = endAlpha; completion?() }
}

private final class OpenFailureNotice: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class SearchPanel: NSPanel {
    let searchController: SearchViewController
    private(set) var hiding = false
    private var animationGeneration = 0
    private var fade: WindowFade?
    private var hideCompletions: [() -> Void] = []
    private(set) var openFailureNotice: NSPanel?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    init(snapshot: Bool = false, preferences: UserDefaults = .standard) {
        searchController = SearchViewController(snapshot: snapshot, preferences: preferences)
        super.init(contentRect: NSRect(origin: .zero, size: Theme.panelSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating; collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false; hidesOnDeactivate = false; isOpaque = false; backgroundColor = .clear; hasShadow = true
        isReleasedWhenClosed = false
        contentViewController = searchController; delegate = searchController
        searchController.hidePanel = { [weak self] in self?.hide(source: .interaction) }
        searchController.onOpenFailure = { [weak self] count in self?.showOpenFailure(count) }
        if let layer = contentView?.layer {
            let frame = layer.frame; layer.anchorPoint = CGPoint(x: 0.5, y: 0.5); layer.frame = frame
        }
        invalidateShadow()
    }
    func toggle(source: PanelSource = .hotkey) {
        if isVisible && isKeyWindow && !hiding { hide(source: source) } else { show(source: source) }
    }
    func show(source: PanelSource = .interaction) {
        openFailureNotice?.orderOut(nil); openFailureNotice = nil
        hideCompletions.removeAll()
        if !isVisible || hiding { searchController.pasteController.captureTarget() }
        let cold = !isVisible
        if cold {
            let mouse = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
            let size = NSSize(width: min(800, screen.visibleFrame.width - 80), height: min(560, screen.visibleFrame.height - 120))
            let frame = NSRect(x: (screen.frame.midX - size.width / 2).rounded(), y: (screen.frame.midY - size.height / 2).rounded(), width: size.width, height: size.height)
            setFrame(frame, display: false)
        }
        AppLog.logger.info("panel show source=\(source.rawValue, privacy: .public)")
        animationGeneration += 1; hiding = false; fade?.stop()
        contentView?.layoutSubtreeIfNeeded()
        if let layer = contentView?.layer {
            if cold {
                alphaValue = 0
                let transform = CATransform3DScale(CATransform3DMakeTranslation(0, Theme.Motion.panelInOffset, 0), Theme.Motion.panelInScale, Theme.Motion.panelInScale, 1)
                Theme.Motion.animate(layer, "transform", to: NSValue(caTransform3D: Theme.Motion.reduced ? CATransform3DIdentity : transform), using: nil)
            }
            Theme.Motion.animate(layer, "transform", to: NSValue(caTransform3D: CATransform3DIdentity), using: Theme.Motion.reduced ? nil : Theme.Motion.panelIn)
        }
        orderFrontRegardless(); makeKey()
        searchController.panelWillShow(); searchController.searchField.focus(selectAll: true)
        fade = WindowFade(window: self, target: 1, duration: Theme.Motion.reduced ? Theme.Motion.reducedFade : Theme.Motion.panelInFade, curve: .easeOut)
        fade?.start()
    }
    private func showOpenFailure(_ count: Int) {
        guard let frame = (screen ?? NSScreen.main)?.visibleFrame else { NSSound.beep(); return }
        let label = Theme.label(13, .medium, .labelColor)
        label.stringValue = count == 1 ? L10n.text("search.openFailed") : L10n.text("search.openFailedCount", Presentation.countText(count))
        label.sizeToFit()
        let width = min(frame.width - 32, label.frame.width + 36)
        let rect = NSRect(x: (frame.midX - width / 2).rounded(), y: frame.minY + 48, width: width, height: label.frame.height + 24)
        let notice = OpenFailureNotice(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        notice.level = .floating; notice.hidesOnDeactivate = false; notice.ignoresMouseEvents = true
        notice.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        notice.isOpaque = false; notice.backgroundColor = .clear
        let surface = NSVisualEffectView(frame: NSRect(origin: .zero, size: rect.size))
        surface.material = .popover; surface.state = .active; surface.wantsLayer = true
        surface.layer?.cornerRadius = 12; surface.layer?.masksToBounds = true
        label.frame = surface.bounds.insetBy(dx: 18, dy: 12)
        surface.addSubview(label); notice.contentView = surface
        openFailureNotice?.orderOut(nil); openFailureNotice = notice
        notice.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + Theme.Motion.toastStay) { [weak self, weak notice] in
            guard let self, let notice, self.openFailureNotice === notice else { return }
            notice.orderOut(nil); self.openFailureNotice = nil
        }
    }
    func hide(source: PanelSource = .interaction, completion: (() -> Void)? = nil) {
        guard isVisible else { completion?(); return }
        if let completion { hideCompletions.append(completion) }
        guard !hiding else { return }
        AppLog.logger.info("panel hide source=\(source.rawValue, privacy: .public)")
        animationGeneration += 1; let token = animationGeneration
        hiding = true; fade?.stop(); searchController.results.cancelPress()
        let finish = { [weak self] in
            guard let self, self.hiding, self.animationGeneration == token else { return }
            self.searchController.panelWillHide()
            self.orderOut(nil); self.searchController.panelDidHide(); self.hiding = false
            let callbacks = self.hideCompletions; self.hideCompletions.removeAll()
            callbacks.forEach { $0() }
        }
        // Release keyboard focus now, even if the target is already running.
        if source == .openResult { finish(); return }
        if let layer = contentView?.layer {
            let target = CATransform3DMakeScale(Theme.Motion.panelOutScale, Theme.Motion.panelOutScale, 1)
            Theme.Motion.animate(layer, "transform", to: NSValue(caTransform3D: Theme.Motion.reduced ? CATransform3DIdentity : target), using: Theme.Motion.reduced ? nil : Theme.Motion.basic(Theme.Motion.panelOut, .easeIn))
        }
        fade = WindowFade(window: self, target: 0, duration: Theme.Motion.reduced ? Theme.Motion.reducedFade : Theme.Motion.panelOut,
                          curve: .easeIn, completion: finish)
        fade?.start()
    }
    override func keyDown(with event: NSEvent) {
        if !searchController.handleKey(event) { super.keyDown(with: event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !searchController.searchField.editor.hasMarkedText(), searchController.handleKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }
}
