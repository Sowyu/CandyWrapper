import AppKit

/// Base for every custom-drawn component. Layer-backed, top-left origin like the web
/// layout it copies, and it only redraws when a property it owns changes.
open class DSView: NSView {
    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    open override var isFlipped: Bool { true }

    // A view that names its role (a dialog, a list, a slider) is an accessibility element; AppKit ignores views
    // unless told otherwise. Unnamed groups stay transparent: they only lay out their children. The setters
    // record what was set, so `isAccessibilityElement` reads no AppKit getters.
    private var namedRole: NSAccessibility.Role?
    private var elementIsSet = false
    private var groupIsNamed = false
    open override func setAccessibilityRole(_ role: NSAccessibility.Role?) {
        super.setAccessibilityRole(role)
        namedRole = role
    }
    open override func setAccessibilityRoleDescription(_ description: String?) {
        super.setAccessibilityRoleDescription(description)
        if description != nil { groupIsNamed = true }
    }
    open override func setAccessibilityLabel(_ label: String?) {
        super.setAccessibilityLabel(label)
        if !(label ?? "").isEmpty { groupIsNamed = true }
    }
    open override func setAccessibilityElement(_ element: Bool) {
        super.setAccessibilityElement(element)
        elementIsSet = true
    }
    open override func isAccessibilityElement() -> Bool {
        guard !elementIsSet, let namedRole else { return super.isAccessibilityElement() }
        return namedRole != .group || groupIsNamed
    }

    // A press this view doesn't take goes up to its superview, as in a browser. AppKit's own default (measured on macOS
    // 27.2) hands it to the view drawn behind instead, so a click on the empty part of the thread header opened or
    // closed the work row scrolled under it.
    open override func mouseDown(with event: NSEvent) { nextResponder?.mouseDown(with: event) }
    open override func mouseDragged(with event: NSEvent) { nextResponder?.mouseDragged(with: event) }
    open override func mouseUp(with event: NSEvent) { nextResponder?.mouseUp(with: event) }
    open override func rightMouseDown(with event: NSEvent) {
        if menu(for: event) != nil { super.rightMouseDown(with: event) } else { nextResponder?.rightMouseDown(with: event) }
    }
    open override func rightMouseUp(with event: NSEvent) { nextResponder?.rightMouseUp(with: event) }
    open override func otherMouseDown(with event: NSEvent) { nextResponder?.otherMouseDown(with: event) }
    open override func otherMouseUp(with event: NSEvent) { nextResponder?.otherMouseUp(with: event) }

    /// Frame-based layout: any size change re-runs `layout()`.
    open override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        guard changed else { return }
        needsLayout = true
        // Drawn content depends on the size (truncation, centering), and the redraw policy is
        // onSetNeedsDisplay: without this a label that grew kept its old truncated image.
        if !wantsUpdateLayer, redrawsOnResize { needsDisplay = true }
    }

    /// False for views that redraw the parts a resize changes themselves (a streaming message grows
    /// at its bottom; redrawing all of it per delta is what the spec forbids).
    open var redrawsOnResize: Bool { true }

    /// True for small drawn views that clip to their box and always draw all of it. AppKit remembers
    /// the visible rect it clipped a drawn view to, and whenever an ancestor's visible rect changes
    /// (each scroll step, document resize and window resize) it displays every such layer again,
    /// hidden ones included (`-[CALayer(NSViewVisibleRect) NS_viewVisibleRectDidChange]`, which
    /// only checks that the contents are AppKit's): 280 layer displays per window resize step, 183
    /// of them labels. These views answer `visibleRect` without asking AppKit, so it never
    /// remembers one for them. A view that is partly scrolled out then draws its whole box, which
    /// the layer's clip shows exactly as before. A hidden one draws too: nothing would mark it for
    /// display when it shows (labels displayed while hidden came up blank).
    open var drawsWholeBounds: Bool { false }

    open override var visibleRect: NSRect {
        drawsWholeBounds && window != nil ? bounds : super.visibleRect
    }

    /// Subclasses that only set layer properties override `updateLayer` and keep this true.
    /// Subclasses that draw text or paths return false and override `draw(_:)`.
    open override var wantsUpdateLayer: Bool { true }

    /// Re-resolve dynamic colors stored on layers (CGColor does not follow appearance).
    open override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        themeGeneration = ThemeRuntime.generation
        needsDisplay = true
        // A light and dark switch keeps every box style equal, so nothing else repaints a decoration's contents.
        for sub in layer?.sublayers ?? [] where sub is ThemeRedrawingLayer { sub.setNeedsDisplay() }
    }

    /// Detached and recycled views catch up when they return to a window.
    private var fontGeneration = FontRuntime.generation
    open func fontRuntimeDidChange() {
        fontGeneration = FontRuntime.generation
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    private var themeGeneration = ThemeRuntime.generation

    open override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { HoverSync.install(in: window) }
        if window != nil, fontGeneration != FontRuntime.generation { fontRuntimeDidChange() }
        if window != nil, themeGeneration != ThemeRuntime.generation { viewDidChangeEffectiveAppearance() }
    }

    // A view that leaves, hides or shows changes what lies under the pointer; HoverSync re-checks.
    open override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow !== window { HoverSync.setNeedsSync(window) }
    }

    open override func viewDidHide() {
        super.viewDidHide()
        HoverSync.setNeedsSync(window)
    }

    open override func viewDidUnhide() {
        super.viewDidUnhide()
        HoverSync.setNeedsSync(window)
    }


    /// Runs `body` with the view's appearance current so dynamic NSColors resolve for it.
    public func resolving<T>(_ body: () -> T) -> T {
        var result: T?
        effectiveAppearance.performAsCurrentDrawingAppearance { result = body() }
        return result!
    }
}

public extension NSColor {
    /// The CGColor for this color under the given view's appearance.
    @MainActor
    func cgColor(in view: NSView) -> CGColor {
        var color = cgColor
        view.effectiveAppearance.performAsCurrentDrawingAppearance { color = self.cgColor }
        return color
    }
}
