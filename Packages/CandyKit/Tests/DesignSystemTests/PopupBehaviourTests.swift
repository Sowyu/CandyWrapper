import AppKit
import Testing
@testable import DesignSystem

/// Positioning (base-ui flip, shift and collision padding) and keyboard behaviour of the popup family.
@MainActor
struct PopupBehaviourTests {
    let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
    let size = CGSize(width: 160, height: 120)

    // MARK: Positioning

    /// #29017: the docked model picker keeps the top side in a short window and slides over its trigger,
    /// offered the whole window height instead of the sliver above the composer.
    @Test func shiftCollisionKeepsTheSideAndOffersTheWholeHeight() {
        let p = PopupPlacement(side: .top, align: .end, sideOffset: 4, fallbackAxisSide: .none, collision: .shift)
        let anchor = CGRect(x: 600, y: 120, width: 120, height: 28)
        let tall = CGSize(width: 300, height: 346)
        let r = PopupPositioner.place(size: tall, anchor: anchor, in: bounds, p)
        #expect(r.side == .top)
        #expect(r.frame.minY == 5)
        #expect(r.frame.maxX == anchor.maxX)
        #expect(r.available == CGSize(width: 790, height: 590))
        // With room above, it sits on the trigger as before.
        let roomy = PopupPositioner.place(size: tall, anchor: anchor.offsetBy(dx: 0, dy: 400), in: bounds, p)
        #expect(roomy.frame.maxY == anchor.minY + 400 - 4)
        // The flip default still moves the same popup below.
        var flip = p; flip.collision = .flip
        #expect(PopupPositioner.place(size: tall, anchor: anchor, in: bounds, flip).side == .bottom)
    }

    @Test func menuOpensBelowCentred() {
        let anchor = CGRect(x: 300, y: 100, width: 80, height: 32)
        let r = PopupPositioner.place(size: size, anchor: anchor, in: bounds, .menu)
        #expect(r.side == .bottom)
        #expect(r.frame == CGRect(x: 260, y: 136, width: 160, height: 120))
        #expect(r.transformOrigin == CGPoint(x: 80, y: -4))
    }

    @Test func flipsAboveAtTheBottomEdge() {
        let anchor = CGRect(x: 300, y: 500, width: 80, height: 32)
        let r = PopupPositioner.place(size: size, anchor: anchor, in: bounds, .menu)
        #expect(r.side == .top)
        #expect(r.frame.maxY == 496)
    }

    @Test func flipUsesPaddingPlusOne() {
        // Bottom edge of the popup lands at 600 - 6 exactly: fits. One point more: flips.
        let fits = PopupPositioner.place(size: size, anchor: CGRect(x: 300, y: 438, width: 80, height: 32), in: bounds, .menu)
        #expect(fits.side == .bottom)
        let flips = PopupPositioner.place(size: size, anchor: CGRect(x: 300, y: 439, width: 80, height: 32), in: bounds, .menu)
        #expect(flips.side == .top)
    }

    /// base-ui flips the alignment before shifting: the sidebar's bottom-end snooze menu opens bottom-start.
    @Test func flipsAlignmentAtTheLeftEdge() {
        let end = PopupPlacement(side: .bottom, align: .end, sideOffset: 4, fallbackAxisSide: .none)
        let r = PopupPositioner.place(size: size, anchor: CGRect(x: 140, y: 100, width: 20, height: 20), in: bounds, end)
        #expect(r.side == .bottom)
        #expect(r.frame.minX == 140)
        let room = PopupPositioner.place(size: size, anchor: CGRect(x: 400, y: 100, width: 20, height: 20), in: bounds, end)
        #expect(room.frame.maxX == 420)
    }

    @Test func shiftsInsideCollisionPadding() {
        let right = PopupPositioner.place(size: size, anchor: CGRect(x: 770, y: 100, width: 28, height: 28), in: bounds, .menu)
        #expect(right.frame.maxX == 795)
        let left = PopupPositioner.place(size: size, anchor: CGRect(x: 0, y: 100, width: 28, height: 28), in: bounds, .menu)
        #expect(left.frame.minX == 5)
        #expect(left.transformOrigin.x == 9) // trigger centre 14, popup at 5
    }

    @Test func popupStyleFallsBackToTheCrossAxis() {
        // A tall popup next to a trigger in the middle: neither top nor bottom fits.
        let tall = CGSize(width: 100, height: 400)
        let anchor = CGRect(x: 100, y: 280, width: 40, height: 40)
        let q2 = PopupPositioner.place(size: tall, anchor: anchor, in: bounds, .tooltip)
        #expect(q2.side == .right)
        let z2 = PopupPositioner.place(size: tall, anchor: anchor, in: bounds, .menu)
        #expect(z2.side == .bottom || z2.side == .top)
    }

    @Test func submenuOpensInlineEndAndFlipsLeft() {
        let row = CGRect(x: 100, y: 100, width: 150, height: 28)
        let r = PopupPositioner.place(size: size, anchor: row, in: bounds, .submenu)
        #expect(r.side == .right)
        #expect(r.frame.origin == CGPoint(x: 250, y: 95))
        let nearEdge = PopupPositioner.place(size: size, anchor: row.offsetBy(dx: 520, dy: 0), in: bounds, .submenu)
        #expect(nearEdge.side == .left)
        #expect(nearEdge.frame.maxX == 620)
    }

    // MARK: Keyboard and state

    func window() -> (NSWindow, DSView) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        let root = DSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        w.contentView = root
        return (w, root)
    }

    @Test func menuKeyboardNavigation() throws {
        let (w, root) = window()
        let button = ButtonView("Open")
        button.frame = NSRect(x: 100, y: 100, width: 80, height: 32)
        root.addSubview(button)
        let items: [MenuItem] = [.label("Group"), MenuItem("Copy"), MenuItem("Cut", disabled: true), MenuItem("Paste"), .separator, MenuItem("Delete")]
        let menu = try #require(MenuPopupView.show(items, from: button))
        let host = PopupHost.host(for: w)
        #expect(button.isPopupOpen)
        #expect(menu.highlightedIndex == nil)

        host.handleKey(.down)
        #expect(menu.highlightedIndex == 1)  // skips the label
        host.handleKey(.down)
        #expect(menu.highlightedIndex == 3)  // skips the disabled item
        host.handleKey(.down)
        #expect(menu.highlightedIndex == 5)  // skips the separator
        host.handleKey(.down)
        #expect(menu.highlightedIndex == 1)  // loops
        host.handleKey(.up)
        #expect(menu.highlightedIndex == 5)
        host.handleKey(.home)
        #expect(menu.highlightedIndex == 1)
        host.handleKey(.end)
        #expect(menu.highlightedIndex == 5)
        host.handleKey(.character("p"))
        #expect(menu.highlightedIndex == 3)  // typeahead

        host.handleKey(.escape)
        #expect(host.popups.isEmpty)
        #expect(!button.isPopupOpen)
    }

    /// Screen pass 3, item 1: a dialog opened from a menu owns Return and Escape. The menu kept them, so the
    /// Unrestricted confirm opened from the access menu ignored both.
    @Test func aDialogOverAnOpenMenuOwnsTheKeys() throws {
        let (w, root) = window()
        let button = ButtonView("Open")
        button.frame = NSRect(x: 100, y: 100, width: 80, height: 32)
        root.addSubview(button)
        _ = try #require(MenuPopupView.show([MenuItem("Copy"), MenuItem("Paste")], from: button))
        let host = PopupHost.host(for: w)
        let modal = ModalHost.present(DialogView(kind: .alertDialog, title: "Sure?"), in: w, blurBackdrop: false)
        #expect(!host.handleKey(.escape))
        #expect(!host.handleKey(.enter))
        #expect(!host.handleMouseDown(at: CGPoint(x: 400, y: 300)))
        #expect(host.popups.count == 1)
        modal.close(animated: false)
        #expect(host.handleKey(.escape))
        #expect(host.popups.isEmpty)
    }

    /// The menu tracks only its own bounds. Tracking its visible rect, which reaches over the whole popup host, put
    /// the pointer inside from the start, so AppKit sent no moves and rows never highlighted on hover.
    @Test func menuTracksItsOwnBounds() throws {
        let (_, root) = window()
        let button = ButtonView("Open")
        button.frame = NSRect(x: 100, y: 100, width: 80, height: 32)
        root.addSubview(button)
        let menu = try #require(MenuPopupView.show([MenuItem("Copy"), MenuItem("Paste")], from: button))
        menu.superview?.layoutSubtreeIfNeeded()
        menu.updateTrackingAreas()
        let area = try #require(menu.trackingAreas.first { $0.options.contains(.mouseMoved) })
        #expect(!area.options.contains(.inVisibleRect))
        #expect(area.rect == menu.bounds && !menu.bounds.isEmpty)
    }

    @Test func enterRunsTheActionAndCloses() throws {
        let (w, root) = window()
        let button = ButtonView("Open")
        button.frame = NSRect(x: 100, y: 100, width: 80, height: 32)
        root.addSubview(button)
        var ran = false
        var toggled: Bool?
        let menu = try #require(MenuPopupView.show([.checkbox("Wrap", checked: false) { toggled = $0 }, MenuItem("Run") { ran = true }], from: button))
        let host = PopupHost.host(for: w)
        host.handleKey(.down)
        host.handleKey(.space)
        #expect(toggled == true)
        #expect(host.popups.count == 1) // checkbox items keep the menu open
        host.handleKey(.down)
        host.handleKey(.enter)
        #expect(ran)
        #expect(host.popups.isEmpty)
        _ = menu
    }

    @Test func submenuOpensWithRightAndClosesWithLeft() throws {
        let (w, root) = window()
        let button = ButtonView("Open")
        button.frame = NSRect(x: 100, y: 100, width: 80, height: 32)
        root.addSubview(button)
        let menu = try #require(MenuPopupView.show([.submenu("More", [MenuItem("Inner")]), MenuItem("Other")], from: button))
        let host = PopupHost.host(for: w)
        host.handleKey(.down)
        host.handleKey(.right)
        #expect(host.popups.count == 2)
        let sub = try #require(host.popups.last?.content as? MenuPopupView)
        #expect(sub.highlightedIndex == 0)
        #expect(host.popups.last?.result?.side == .right)
        host.handleKey(.left)
        #expect(host.popups.count == 1)
        #expect(menu.highlightedIndex == 0)
        host.handleKey(.right)
        host.handleKey(.escape) // Escape closes the whole tree
        #expect(host.popups.isEmpty)
    }

    @Test func outsidePressClosesAndModalMenusSwallowIt() throws {
        let (w, root) = window()
        let button = ButtonView("Open")
        button.frame = NSRect(x: 100, y: 100, width: 80, height: 32)
        root.addSubview(button)
        _ = try #require(MenuPopupView.show([MenuItem("A")], from: button))
        let host = PopupHost.host(for: w)
        #expect(host.handleMouseDown(at: CGPoint(x: 700, y: 500)))
        #expect(host.popups.isEmpty)
        let popover = PopoverView(content: popoverTitle("Hi"))
        popover.show(from: button)
        #expect(!host.handleMouseDown(at: CGPoint(x: 700, y: 500))) // popovers let the click through
        #expect(host.popups.isEmpty)
    }

    @Test func tooltipsDoNotCloseMenusOrTakeKeys() throws {
        let (w, root) = window()
        let button = ButtonView("Open")
        button.frame = NSRect(x: 100, y: 100, width: 80, height: 32)
        root.addSubview(button)
        let menu = try #require(MenuPopupView.show([MenuItem("A"), MenuItem("B")], from: button))
        let tip = TooltipController.attach(to: button, text: "Hint")
        tip.show(instant: true)
        let host = PopupHost.host(for: w)
        #expect(host.popups.count == 2)
        host.handleKey(.down)
        #expect(menu.highlightedIndex == 0)
    }

    /// A menu trigger whose press disables it (a menu that loads first) does not stay pressed.
    @Test func triggerDisabledByItsPressReleases() {
        let (_, root) = window()
        let button = ButtonView("Open").menuTrigger()
        button.frame = NSRect(x: 100, y: 100, width: 80, height: 32)
        root.addSubview(button)
        button.action = { [weak button] in button?.isEnabled = false }
        let at = button.convert(NSPoint(x: 10, y: 10), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0,
                                           windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            type == .leftMouseDown ? button.mouseDown(with: event) : button.mouseUp(with: event)
        }
        #expect(!button.isEnabled)
        #expect(!button.state.active)
    }

    /// floating-ui's `hide`:a scroll that takes the trigger out of the window closes its popup.
    @Test func popupClosesWhenItsTriggerLeavesOnScroll() throws {
        let (w, root) = window()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let doc = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 1000))
        scroll.documentView = doc
        root.addSubview(scroll)
        let button = ButtonView("Open")
        button.frame = NSRect(x: 20, y: 20, width: 80, height: 32)
        doc.addSubview(button)
        let popover = PopoverView(content: popoverTitle("Hi"))
        popover.show(from: button)
        let host = PopupHost.host(for: w)
        #expect(host.popups.count == 1)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 10))
        #expect(host.popups.count == 1)
        button.removeFromSuperview()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 20))
        #expect(host.popups.isEmpty)
    }

    /// #42603: the citation comment box keeps its place and stays open when its cited row scrolls out.
    @Test func aPopupThatOutlivesItsTriggerStaysWhereItWas() throws {
        let (w, root) = window()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let doc = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 1000))
        scroll.documentView = doc
        root.addSubview(scroll)
        let button = ButtonView("Open")
        button.frame = NSRect(x: 20, y: 20, width: 80, height: 32)
        doc.addSubview(button)
        let host = PopupHost.host(for: w)
        let popup = host.open(PopoverView(content: popoverTitle("Hi")), trigger: button, placement: PopupPlacement(side: .bottom, align: .start),
                              motion: .none)
        popup.staysWhenTriggerLeaves = true
        let frame = popup.container.frame
        button.removeFromSuperview()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 20))
        #expect(host.popups.count == 1)
        host.reposition(popup)
        #expect(popup.container.frame == frame)
    }

    @Test func selectAlignsTheSelectedItemWithTheTrigger() throws {
        let (w, root) = window()
        let select = SelectView(options: ["One", "Two", "Three"], selected: 1)
        select.frame = NSRect(x: 200, y: 300, width: 200, height: 32)
        root.addSubview(select)
        select.performAction()
        let host = PopupHost.host(for: w)
        let popup = try #require(host.popups.first)
        // Row 1's text sits on the trigger's text: same baseline row, x 13 into the popup vs 12 into the trigger.
        #expect(popup.container.frame.minX == 199)
        #expect(popup.container.frame.minY + 5 + 28 + 14 == 316)
        #expect(popup.container.frame.width == 230)
        host.handleKey(.down)
        host.handleKey(.enter)
        #expect(select.selectedIndex == 2)
        #expect(host.popups.isEmpty)
    }

    /// A select as wide as its value: a settings row moves it when a longer value is picked.
    @Test func aSettingsRowWidensItsSelectForALongerValue() {
        let select = SelectView(options: ["Off", "System voices"], selected: 0, size: .sm)
        select.fitsContent = true
        let row = SettingsRowView(title: "Speech provider", control: select)
        row.frame = NSRect(x: 0, y: 0, width: 800, height: 60)
        row.layoutSubtreeIfNeeded()
        let before = select.frame.width
        select.selectedIndex = 1
        row.layoutSubtreeIfNeeded()
        #expect(select.frame.width > before)
        #expect(select.frame.width == select.intrinsicContentSize.width)
    }

    /// Release check 1.16.0, M2: picking a track opened the Switch dialog while the list was still open, and the
    /// default themes' blurred backdrop froze the list into it. `onChange` now runs after the list closes, and a
    /// modal ends the list's exit fade before it takes its snapshot.
    @Test func selectChangeRunsAfterItsListClosesAndAModalEndsTheFade() throws {
        let (w, root) = window()
        let select = SelectView(options: ["Stable", "Nightly"], selected: 0)
        select.frame = NSRect(x: 200, y: 300, width: 160, height: 28)
        root.addSubview(select)
        let host = PopupHost.host(for: w)
        var openAtChange: Int?
        var modal: ModalHost?
        select.onChange = { _ in
            openAtChange = host.popups.count
            modal = ModalHost.present(DialogView(kind: .alertDialog, title: "Switch", message: "Checking"), in: w)
        }
        select.performAction()
        host.handleKey(.down)
        host.handleKey(.enter)
        #expect(select.selectedIndex == 1)
        #expect(openAtChange == 0)
        #expect(!host.subviews.contains { $0 is PopupContainer })
        modal?.close(animated: false)
    }

    @Test func comboboxFilters() {
        #expect(ComboboxView.filter(["Claude Haiku", "Claude Opus", "GPT"], "cla") == [0, 1])
        #expect(ComboboxView.filter(["Claude Haiku", "Claude Opus", "GPT"], "OPUS") == [1])
        #expect(ComboboxView.filter(["A", "B"], " ") == [0, 1])
    }

    @Test func comboboxAcceptsOptionsWhileItsListIsOpen() throws {
        let (w, root) = window()
        let picker = ComboboxView(options: [])
        picker.frame = NSRect(x: 100, y: 100, width: 200, height: 32)
        root.addSubview(picker)
        picker.setValue("Menlo")
        picker.showList(filter: false)
        let host = PopupHost.host(for: w)
        picker.options = ["Helvetica", "Menlo", "Monaco"]
        #expect(picker.selectedIndex == 1)
        #expect(host.popups.count == 1)
        host.handleKey(.down)
        host.handleKey(.enter)
        #expect(picker.input.text == "Monaco")
        #expect(picker.selectedIndex == 2)
    }

    @Test func safeTriangle() {
        let sub = CGRect(x: 200, y: 0, width: 100, height: 200)
        #expect(MenuPopupView.inSafeTriangle(CGPoint(x: 150, y: 100), from: CGPoint(x: 100, y: 100), toward: sub))
        #expect(!MenuPopupView.inSafeTriangle(CGPoint(x: 110, y: 190), from: CGPoint(x: 100, y: 100), toward: sub))
    }
}

@MainActor
struct MenuRadioCloseTests {
    /// base-ui `closeOnClick`: a radio item that closes on click runs its action; without it,
    /// only the radio state and `onToggle` change (the diff panel's turn picker used `action`
    /// and did nothing).
    @Test func radioItemsRunTheirActionWhenTheyCloseOnClick() {
        var ran: [String] = []
        var closing = MenuItem("Turn 2", kind: .radio(false))
        closing.closesOnClick = true
        closing.action = { ran.append("closing") }
        var staying = MenuItem("Turn 1", kind: .radio(true))
        staying.action = { ran.append("staying") }
        let menu = MenuPopupView(items: [staying, closing])
        menu.activate(1)
        menu.activate(0)
        #expect(ran == ["closing"])
    }

    /// `width="content"` drops the 10rem menu floor (menu.tsx:58, the approval "more" menu).
    @Test func contentWidthMenuSkipsFloor() {
        let menu = MenuPopupView(items: [MenuItem("Deny")])
        #expect(menu.intrinsicContentSize.width == 160)
        menu.fitsContent = true
        #expect(menu.intrinsicContentSize.width < 160)
    }

    /// A "\n" stacks two lines in a box as wide as the wider line, like the compact pill's two `<div>`s.
    @Test func tooltipHardBreakStacksLines() {
        let one = TooltipView("Next send keeps all 120k tokens.")
        let two = TooltipView("Next send keeps all 120k tokens.\nClick to compact first")
        #expect(abs(two.intrinsicContentSize.width - one.intrinsicContentSize.width) < 1)
        #expect(two.intrinsicContentSize.height == 16.5 * 2 + 10)
    }
}
