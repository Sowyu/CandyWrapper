import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// Settings > Appearance > Sidebar thread rows and its dialog (6316 web/components/settings/SidebarRowLayoutRow.tsx): a
/// live preview drawn by the sidebar's own card, the four lines to drag items between, Add spacer, each item's form
/// and the row height. Every change saves at once, as T3's does. The default themes only: Redesign keeps its own rows.
@MainActor
enum SidebarRowLayoutEditor {
    static func layout(_ c: ClientSettings) -> SidebarRowLayout {
        SidebarRowLayouts.resolve(SidebarRowLayouts.stored(c["sidebarRowLayout"]))
    }

    /// `saveLayout` (:111-116): `{}` for the default, stamped no older than the last agent set.
    static func patch(_ layout: SidebarRowLayout, _ c: ClientSettings, now: Date = Date()) -> [String: JSONValue] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return ["sidebarRowLayout": SidebarRowLayouts.json(SidebarRowLayouts.stored(layout)),
                "sidebarRowLayoutSetAt": .string(SidebarRowLayouts.editedAt(localSetAt: c.string("sidebarRowLayoutSetAt"), now: iso.string(from: now)))]
    }

    static func make(context: SettingsPageContext) -> DialogView {
        let dialog = DialogView(kind: .dialog, title: "Sidebar thread rows", message: "Choose what each thread row shows, and where.")
        dialog.maxWidth = 768  // `max-w-3xl`
        let editor = EditorView(context: context)
        editor.onHeightChange = { [weak dialog] in
            dialog?.invalidateIntrinsicContentSize()
            dialog?.needsLayout = true
            dialog?.superview?.needsLayout = true
        }
        dialog.panelContent = [editor]
        let reset = ButtonView("Reset", variant: .ghost)
        let done = ButtonView("Done")
        reset.action = { [weak done] in
            context.writeClient?(patch(SidebarRowLayouts.default, context.client))
            // Reset disables itself, which would drop focus out of the dialog.
            done?.window?.makeFirstResponder(done)
        }
        done.action = { [weak dialog] in dialog?.onClose?() }
        dialog.footerVariant = .bare
        dialog.footerButtons = [reset, done]
        let refresh = { [weak editor, weak reset, weak context] in
            guard let context else { return }
            editor?.refresh()
            reset?.isEnabled = !SidebarRowLayouts.isDefault(layout(context.client))
        }
        context.observe(refresh)
        refresh()
        return dialog
    }

    static let lineLabels: [SidebarRowLine: String] = [.top: "Top", .middle: "Middle", .bottom: "Bottom", .hidden: "Hidden"]

    /// `useFormLabel` (:552-563).
    static func formLabel(_ form: SidebarRowItemForm) -> String {
        switch form {
        case .compact: "Icon only"
        case .wide: "Icon and name"
        case .truncate: "One line"
        case .wrap: "Wrap to two lines"
        }
    }

    /// `ITEM_ICONS` (:849-861).
    static func icon(_ id: SidebarRowItemId) -> IconName {
        switch id {
        case .title: .type
        case .projectIcon: .square  // ponytail: lucide square-dashed isn't in the icon set; add it if the chip's look matters
        case .projectName: .folder
        case .environment: .laptop
        case .branch: .gitBranch
        case .terminals: .terminal
        case .subagents: .bot
        case .pullRequest: .gitPullRequestArrow
        case .issues: .circleDot
        case .agents: .cpu
        case .time: .clock
        case .spacer: .plus
        }
    }

    /// Where a drop lands: the line under the point and how many of its other items sit before it
    /// (`dropTargetAt`, :986-1005).
    struct Target: Equatable { var line: SidebarRowLine; var index: Int }

    static func target(lines: [(line: SidebarRowLine, rect: CGRect)], items: [(key: String, line: SidebarRowLine, rect: CGRect)],
                       key: String, id: SidebarRowItemId?, point: CGPoint) -> Target? {
        // Flipped coordinates: y grows down.
        guard let lane = lines.first(where: { point.y >= $0.rect.minY - 4 && point.y <= $0.rect.maxY + 4 }) else { return nil }
        if lane.line == .hidden && id == .title { return nil }
        let index = items.filter { item in
            item.line == lane.line && item.key != key
                && (item.rect.maxY < point.y || item.rect.minY <= point.y && item.rect.midX < point.x)
        }.count
        return Target(line: lane.line, index: index)
    }

    /// The arrow keys' move (`moveWithKey`, :295-340): left and right within the line, up and down to the next one.
    static func keyTarget(_ layout: SidebarRowLayout, key: String, direction: Direction) -> Target? {
        guard let found = SidebarRowLayouts.find(layout, key: key) else { return nil }
        let lines = SidebarRowLine.allCases
        switch direction {
        case .left: return found.index > 0 ? Target(line: found.line, index: found.index - 1) : nil
        case .right: return found.index < layout[found.line].count - 1 ? Target(line: found.line, index: found.index + 1) : nil
        case .up, .down:
            guard let i = lines.firstIndex(of: found.line) else { return nil }
            let j = i + (direction == .up ? -1 : 1)
            guard lines.indices.contains(j), !(lines[j] == .hidden && found.token.id == .title) else { return nil }
            return Target(line: lines[j], index: min(found.index, layout[lines[j]].count))
        }
    }

    enum Direction { case left, right, up, down }

    // MARK: The editor

    final class EditorView: DSView {
        let context: SettingsPageContext
        var onHeightChange: (() -> Void)?
        private(set) var rowLayout = SidebarRowLayouts.default
        let preview = PreviewView()
        private let layoutLabel = LabelView("Layout · drag items to move them", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        private let addSpacer = ButtonView("Spacer", variant: .ghostMuted, size: .xs)
        private(set) var lanes: [LaneView] = []
        private let note = TextBlockView()
        private let heightLabel = LabelView("Row height", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        private let fit = HeightChoiceView(same: false)
        private let same = HeightChoiceView(same: true)
        /// The polite live region (`aria-live`): the last move, read by VoiceOver.
        private(set) var announcement = ""
        // Drag state: nothing moves while dragging; an insertion mark shows the drop spot.
        private var drag: (key: String, origin: CGPoint, lines: [(line: SidebarRowLine, rect: CGRect)],
                           items: [(key: String, line: SidebarRowLine, rect: CGRect)], target: Target?)?
        private var lifted: NSImageView?
        private var focusKey: String?

        init(context: SettingsPageContext) {
            self.context = context
            super.init(frame: .zero)
            addSubview(preview)
            preview.onSelect = { [weak self] in self?.preview.rebuild(self?.rowLayout ?? .init()) }
            layoutLabel.lineHeight = 16
            addSubview(layoutLabel)
            addSpacer.icon = .plus
            addSpacer.action = { [weak self] in
                guard let self else { return }
                self.save(SidebarRowLayouts.insertSpacer(self.rowLayout, line: .bottom, at: .max).layout)
            }
            addSubview(addSpacer)
            for line in SidebarRowLine.allCases {
                let lane = LaneView(line: line, editor: self)
                lanes.append(lane)
                addSubview(lane)
            }
            note.text = "A thread's status, such as Working or Done, shows in place of its time. With the time hidden, the status stays at the end of the top line."
            note.font = DSFont.ui(12); note.lineHeight = 16; note.color = Themed.color(\.mutedForeground)
            addSubview(note)
            heightLabel.lineHeight = 16
            addSubview(heightLabel)
            for choice in [fit, same] {
                choice.action = { [weak self, weak choice] in
                    guard let self, let choice else { return }
                    self.save(SidebarRowLayouts.setSameHeight(self.rowLayout, choice.same))
                }
                addSubview(choice)
            }
        }

        func refresh() {
            let next = SidebarRowLayoutEditor.layout(context.client)
            let changed = next != rowLayout || lanes.contains { $0.chips.isEmpty && !next[$0.line].isEmpty }
            rowLayout = next
            fit.isChosen = !next.keepsHeight
            same.isChosen = next.keepsHeight
            guard changed else { return }
            for lane in lanes { lane.set(next[lane.line]) }
            preview.rebuild(next)
            if let key = focusKey, let chip = lanes.lazy.flatMap(\.chips).first(where: { $0.token.key == key }) {
                window?.makeFirstResponder(chip)
            }
            focusKey = nil
            needsLayout = true
            invalidateIntrinsicContentSize()
            onHeightChange?()
        }

        func save(_ next: SidebarRowLayout) {
            context.writeClient?(SidebarRowLayoutEditor.patch(next, context.client))
        }

        func announce(_ text: String) {
            announcement = text
            NSAccessibility.post(element: self, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }

        func label(_ key: String) -> String { SidebarRowLayouts.find(rowLayout, key: key)?.token.id.label ?? "Spacer" }

        // MARK: Keyboard and VoiceOver moves

        func move(_ key: String, _ direction: Direction) {
            guard let found = SidebarRowLayouts.find(rowLayout, key: key),
                  let target = SidebarRowLayoutEditor.keyTarget(rowLayout, key: key, direction: direction) else { return }
            let next = SidebarRowLayouts.move(rowLayout, key: key, to: target.line, at: target.index)
            let item = found.token.id.label
            // Saving renumbers spacers by position, so focus goes to the token now at the moved one's place.
            let saved = SidebarRowLayouts.resolve(SidebarRowLayouts.stored(next))
            if let moved = SidebarRowLayouts.find(next, key: key) {
                focusKey = saved[moved.line].indices.contains(moved.index) ? saved[moved.line][moved.index].key : key
                announce("\(item) moved to \(lineLabels[target.line] ?? ""), position \(moved.index + 1) of \(next[target.line].count).")
            } else {
                // A spacer moved to Hidden is removed: focus what now sits in its place.
                let line = saved[found.line]
                focusKey = (line.indices.contains(found.index) ? line[found.index] : line.last)?.key
                announce("Removed \(item).")
            }
            save(next)
        }

        // MARK: Pointer drags

        func beginDrag(_ chip: ChipView, at point: CGPoint) {
            let lines = lanes.map { (line: $0.line, rect: convert($0.bounds, from: $0)) }
            let items = lanes.flatMap { lane in lane.chips.map { (key: $0.token.key, line: lane.line, rect: convert($0.frameInLane, from: lane)) } }
            drag = (chip.token.key, point, lines, items, nil)
            let image = NSImageView(image: chip.snapshot())
            image.frame = convert(chip.bounds, from: chip)
            image.wantsLayer = true
            image.layer?.shadowOpacity = 0.15; image.layer?.shadowRadius = 6; image.layer?.shadowOffset = CGSize(width: 0, height: -2)
            addSubview(image)
            lifted = image
            for lane in lanes { lane.dragging(key: chip.token.key, refuses: lane.line == .hidden && chip.token.id == .title) }
            announce("Picked up \(chip.token.id.label).")
        }

        func continueDrag(to point: CGPoint) {
            guard var d = drag else { return }
            let start = d.items.first { $0.key == d.key }?.rect.origin ?? .zero
            lifted?.frame.origin = CGPoint(x: start.x + point.x - d.origin.x, y: start.y + point.y - d.origin.y)
            let id = SidebarRowLayouts.find(rowLayout, key: d.key)?.token.id
            let target = SidebarRowLayoutEditor.target(lines: d.lines, items: d.items, key: d.key, id: id, point: point)
            guard target != d.target else { return }
            d.target = target
            drag = d
            for lane in lanes { lane.insertAt = target?.line == lane.line ? target?.index : nil }
        }

        func endDrag(drop: Bool) {
            guard let d = drag else { return }
            lifted?.removeFromSuperview()
            lifted = nil
            drag = nil
            for lane in lanes { lane.insertAt = nil; lane.dragging(key: nil, refuses: false) }
            let item = label(d.key)
            if drop, let target = d.target {
                announce("Dropped \(item).")
                save(SidebarRowLayouts.move(rowLayout, key: d.key, to: target.line, at: target.index))
            } else {
                announce("Put \(item) back.")
            }
        }

        var isDragging: Bool { drag != nil }

        // MARK: Layout

        private struct Frames {
            var preview: CGRect, layoutLabel: CGRect, addSpacer: CGRect, lanes: [CGRect], note: CGRect
            var heightLabel: CGRect, fit: CGRect, same: CGRect, height: CGFloat
        }

        private func frames(width w: CGFloat) -> Frames {
            var y: CGFloat = 0
            let ph = preview.height(forWidth: w)
            let previewFrame = CGRect(x: 0, y: y, width: w, height: ph)
            y += ph + 20  // `gap-5`
            let spacerSize = addSpacer.intrinsicContentSize
            let addFrame = CGRect(x: w - spacerSize.width, y: y, width: spacerSize.width, height: spacerSize.height)
            let labelFrame = CGRect(x: 0, y: y + (spacerSize.height - 16) / 2, width: max(0, addFrame.minX - 8), height: 16)
            y += spacerSize.height + 8
            var laneFrames: [CGRect] = []
            for lane in lanes {
                let h = lane.height(forWidth: w)
                laneFrames.append(CGRect(x: 0, y: y, width: w, height: h))
                y += h + 6
            }
            y += 20 - 6 - 12  // `gap-5` then the note's `-mt-3`
            let nh = note.height(forWidth: w)
            let noteFrame = CGRect(x: 0, y: y, width: w, height: nh)
            y += nh + 20
            let labelH = CGRect(x: 0, y: y, width: w, height: 16)
            y += 16 + 8
            let half = (w - 8) / 2
            let fitFrame = CGRect(x: 0, y: y, width: half, height: fit.preferredHeight)
            let sameFrame = CGRect(x: half + 8, y: y, width: half, height: same.preferredHeight)
            y += fit.preferredHeight
            return Frames(preview: previewFrame, layoutLabel: labelFrame, addSpacer: addFrame, lanes: laneFrames, note: noteFrame,
                          heightLabel: labelH, fit: fitFrame, same: sameFrame, height: y)
        }

        func height(forWidth width: CGFloat) -> CGFloat { frames(width: width).height }

        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: height(forWidth: bounds.width > 0 ? bounds.width : 720))
        }

        override func layout() {
            super.layout()
            let f = frames(width: bounds.width)
            preview.frame = f.preview
            layoutLabel.frame = f.layoutLabel
            addSpacer.frame = f.addSpacer
            for (lane, frame) in zip(lanes, f.lanes) { lane.frame = frame }
            note.frame = f.note
            heightLabel.frame = f.heightLabel
            fit.frame = f.fit
            same.frame = f.same
        }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53, isDragging { endDrag(drop: false) } else { super.keyDown(with: event) }
        }
    }

    // MARK: Lines

    final class LaneView: DSView {
        let line: SidebarRowLine
        private weak var editor: EditorView?
        private let title: LabelView
        private(set) var chips: [ChipView] = []
        private let empty = LabelView("Drop an item here to hide it.", font: DSFont.ui(12), color: Themed.color(\.mutedForeground, 0.7))
        private let mark = CALayer()
        private var draggingKey: String?
        private var refuses = false
        var insertAt: Int? { didSet { if insertAt != oldValue { needsLayout = true; needsDisplay = true } } }

        init(line: SidebarRowLine, editor: EditorView) {
            self.line = line
            self.editor = editor
            title = LabelView(SidebarRowLayoutEditor.lineLabels[line] ?? "", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
            super.init(frame: .zero)
            title.lineHeight = 16
            empty.lineHeight = 16
            addSubview(title)
            addSubview(empty)
            layer?.cornerRadius = 8
            mark.cornerRadius = 1
            mark.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
            layer?.addSublayer(mark)
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel(title.text)
        }

        func set(_ tokens: [SidebarRowToken]) {
            let old = Dictionary(chips.map { ($0.token.key, $0) }, uniquingKeysWith: { a, _ in a })
            var next: [ChipView] = []
            for token in tokens {
                let chip = old[token.key].flatMap { $0.token.id == token.id ? $0 : nil } ?? ChipView(token: token)
                chip.token = token
                chip.line = line
                chip.editor = editor
                if chip.superview !== self { addSubview(chip) }
                next.append(chip)
            }
            for chip in chips where !next.contains(where: { $0 === chip }) { chip.removeFromSuperview() }
            chips = next
            needsLayout = true
        }

        func dragging(key: String?, refuses: Bool) {
            draggingKey = key
            self.refuses = refuses
            alphaValue = refuses ? 0.5 : 1
            for chip in chips { chip.alphaValue = chip.token.key == key ? 0.4 : 1 }
            needsDisplay = true
        }

        /// Chips flow left to right and wrap (`flex flex-wrap gap-1.5`); a spacer grows to fill its row.
        private func flow(width: CGFloat) -> [CGRect] {
            let x0: CGFloat = 12 + 56 + 12, x1 = width - 12
            var frames: [CGRect] = []
            var rowStart = 0, x = x0, y: CGFloat = 0
            func finishRow(_ end: Int) {
                let spacers = (rowStart..<end).filter { chips[$0].token.id == .spacer }
                let spare = max(0, x1 - (x - 6))
                guard !spacers.isEmpty, spare > 0 else { return }
                let each = spare / CGFloat(spacers.count)
                var shift: CGFloat = 0
                for i in rowStart..<end {
                    frames[i].origin.x += shift
                    if spacers.contains(i) { frames[i].size.width += each; shift += each }
                }
            }
            for (i, chip) in chips.enumerated() {
                let w = min(chip.preferredWidth, x1 - x0)
                if x > x0 && x + w > x1 {
                    finishRow(i)
                    rowStart = i; x = x0; y += 28 + 6
                }
                frames.append(CGRect(x: x, y: y, width: w, height: 28))
                x += w + 6
            }
            finishRow(chips.count)
            return frames
        }

        func height(forWidth width: CGFloat) -> CGFloat {
            let rows = flow(width: width).last.map { $0.maxY } ?? 28
            return max(44, 12 + rows)  // `min-h-11 py-1.5`
        }

        override func layout() {
            super.layout()
            let frames = flow(width: bounds.width)
            let top = (bounds.height - (frames.last?.maxY ?? 28)) / 2
            title.frame = NSRect(x: 12, y: (bounds.height - 16) / 2, width: 56, height: 16)
            for (chip, f) in zip(chips, frames) { chip.frame = f.offsetBy(dx: 0, dy: top) }
            empty.isHidden = !(line == .hidden && chips.isEmpty && insertAt == nil)
            empty.frame = NSRect(x: 80, y: (bounds.height - 16) / 2, width: max(0, bounds.width - 92), height: 16)
            // The insertion mark skips the dragged chip, as a move removes it first (`-mx-[4px] h-5 w-0.5`).
            mark.isHidden = insertAt == nil
            if let insertAt {
                let others = chips.filter { $0.token.key != draggingKey }
                let x: CGFloat, y: CGFloat
                if insertAt < others.count {
                    x = others[insertAt].frame.minX - 4; y = others[insertAt].frame.midY - 10
                } else if let last = others.last {
                    x = last.frame.maxX + 2; y = last.frame.midY - 10
                } else {
                    x = 80; y = bounds.height / 2 - 10
                }
                mark.frame = CGRect(x: x, y: y, width: 2, height: 20)
            }
        }

        /// `bg-muted/50`, Hidden `border-dashed`, and `bg-accent/50 ring-1 ring-ring/50` while a drop would land here.
        override func draw(_ dirtyRect: NSRect) {
            let active = insertAt != nil
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            if active {
                Themed.color(\.accent, 0.5).setFill(); path.fill()
                Themed.color(\.ring, 0.5).setStroke(); path.stroke()
            } else if line == .hidden {
                path.setLineDash([4, 3], count: 2, phase: 0)
                Themed.color(\.border).setStroke(); path.stroke()
            } else {
                Themed.color(\.muted, 0.5).setFill(); path.fill()
            }
            mark.backgroundColor = Themed.color(\.primary).cgColor(in: self)
        }
        override var wantsUpdateLayer: Bool { false }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    }

    // MARK: Items

    final class ChipView: ControlView {
        var token: SidebarRowToken { didSet { if token != oldValue { rebuild() } } }
        var line: SidebarRowLine = .top
        weak var editor: EditorView?
        private let grip = IconView(name: .gripVertical, size: 12)
        private var icon: IconView
        private let name = LabelView("", font: DSFont.ui(12), color: Themed.color(\.foreground))
        private let form = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground, 0.7))
        private var formButton: ButtonView?
        private var press: CGPoint?
        /// The chip's frame in its lane, read when a drag starts.
        var frameInLane: CGRect { frame }

        init(token: SidebarRowToken) {
            self.token = token
            icon = IconView(name: SidebarRowLayoutEditor.icon(token.id), size: 14)
            super.init(frame: .zero)
            scalesWhenPressed = false
            layer?.cornerRadius = 6
            name.lineHeight = 16; form.lineHeight = 16
            for v in [grip, icon, name, form] as [NSView] { addSubview(v) }
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            rebuild()
        }

        private func rebuild() {
            icon.removeFromSuperview()
            icon = IconView(name: SidebarRowLayoutEditor.icon(token.id), size: 14)
            addSubview(icon)
            let spacer = token.id == .spacer
            name.text = spacer ? "space" : token.id.label
            form.text = token.form.map(SidebarRowLayoutEditor.formLabel) ?? ""
            grip.isHidden = spacer; icon.isHidden = spacer; form.isHidden = token.form == nil
            if !token.id.forms.isEmpty, formButton == nil {
                let b = ButtonView("", variant: .ghostMuted, size: .iconXs).menuTrigger()
                b.icon = .chevronDown
                b.action = { [weak self] in self?.openFormMenu() }
                addSubview(b)
                formButton = b
            }
            formButton?.isHidden = token.id.forms.isEmpty
            formButton?.setAccessibilityLabel("Show \(token.id.label) as")
            setAccessibilityLabel("Move \(spacer ? "Spacer" : token.id.label)")
            setAccessibilityHelp("Use the arrow keys to move this item: left and right within its line, up and down to another line.")
            setAccessibilityCustomActions([
                NSAccessibilityCustomAction(name: "Move left") { [weak self] in self?.moveBy(.left) ?? false },
                NSAccessibilityCustomAction(name: "Move right") { [weak self] in self?.moveBy(.right) ?? false },
                NSAccessibilityCustomAction(name: "Move up a line") { [weak self] in self?.moveBy(.up) ?? false },
                NSAccessibilityCustomAction(name: "Move down a line") { [weak self] in self?.moveBy(.down) ?? false },
            ])
            if !spacer { setTooltip(token.id.label) }
            needsLayout = true
            needsDisplay = true
        }

        private func moveBy(_ direction: Direction) -> Bool {
            guard let editor else { return false }
            editor.move(token.key, direction)
            return true
        }

        private func openFormMenu() {
            guard let editor, let formButton else { return }
            let key = token.key
            let items: [MenuItem] = [.label("Show \(token.id.label) as")] + token.id.forms.map { f in
                var item = MenuItem.radio(SidebarRowLayoutEditor.formLabel(f), checked: token.form == f) { [weak editor] _ in
                    guard let editor else { return }
                    editor.save(SidebarRowLayouts.setForm(editor.rowLayout, key: key, f))
                }
                item.closesOnClick = true
                return item
            }
            MenuPopupView.show(items, from: formButton, placement: PopupPlacement(side: .bottom, align: .start, sideOffset: 4))
        }

        var preferredWidth: CGFloat {
            if token.id == .spacer { return 64 }  // `min-w-16 flex-1`
            var w: CGFloat = 4 + 12 + 6 + 14 + 6 + ceil(name.textWidth)
            if token.form != nil { w += 6 + ceil(form.textWidth) + 2 + 24 + 2 } else { w += 8 }
            return min(224, w + 2)  // `max-w-56`, the border
        }

        override func layout() {
            super.layout()
            let h = bounds.height
            if token.id == .spacer {
                name.frame = NSRect(x: 0, y: (h - 16) / 2, width: bounds.width, height: 16)
                name.alignment = .center
                return
            }
            name.alignment = .left
            var x: CGFloat = 5
            grip.frame = NSRect(x: x, y: (h - 12) / 2, width: 12, height: 12); x += 18
            icon.frame = NSRect(x: x, y: (h - 14) / 2, width: 14, height: 14); x += 20
            let trailing: CGFloat = formButton?.isHidden == false ? 2 + 24 + 2 : 9
            let formW = token.form == nil ? 0 : ceil(form.textWidth) + 1
            let nameW = max(0, min(ceil(name.textWidth) + 1, bounds.width - x - trailing - (formW > 0 ? formW + 6 : 0)))
            name.frame = NSRect(x: x, y: (h - 16) / 2, width: nameW, height: 16); x += nameW + 6
            form.frame = NSRect(x: x, y: (h - 16) / 2, width: max(0, min(formW, bounds.width - x - trailing)), height: 16)
            formButton?.frame = NSRect(x: bounds.width - 26, y: (h - 24) / 2, width: 24, height: 24)
        }

        /// `rounded-md border border-border bg-background`; a spacer is `border-dashed border-muted-foreground/35`.
        override func draw(_ dirtyRect: NSRect) {
            grip.strokeColor = Themed.color(\.mutedForeground, 0.5)
            icon.strokeColor = Themed.color(\.mutedForeground)
            name.color = token.id == .spacer ? Themed.color(\.mutedForeground, 0.6) : Themed.color(\.foreground)
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            if token.id == .spacer {
                path.setLineDash([4, 3], count: 2, phase: 0)
                Themed.color(\.mutedForeground, 0.35).setStroke()
                path.stroke()
            } else {
                Themed.color(\.background).setFill(); path.fill()
                Themed.color(\.border).setStroke(); path.stroke()
            }
            if state.focusVisible {
                let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
                ring.lineWidth = 2
                Themed.color(\.ring).setStroke()
                ring.stroke()
            }
        }
        override var wantsUpdateLayer: Bool { false }
        override func stateDidChange(from old: State) { super.stateDidChange(from: old); needsDisplay = true }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 123: _ = moveBy(.left)
            case 124: _ = moveBy(.right)
            case 126: _ = moveBy(.up)
            case 125: _ = moveBy(.down)
            case 53 where editor?.isDragging == true: editor?.endDrag(drop: false)
            default: super.keyDown(with: event)
            }
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            press = editor.map { $0.convert(event.locationInWindow, from: nil) }
            NSCursor.closedHand.push()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let editor, let start = press else { return }
            let point = editor.convert(event.locationInWindow, from: nil)
            if !editor.isDragging {
                guard hypot(point.x - start.x, point.y - start.y) >= 4 else { return }  // `distance: 4`
                editor.beginDrag(self, at: start)
            }
            editor.continueDrag(to: point)
        }

        override func mouseUp(with event: NSEvent) {
            NSCursor.pop()
            press = nil
            guard let editor, editor.isDragging else { return }
            // The drop aims at the release point itself.
            editor.continueDrag(to: editor.convert(event.locationInWindow, from: nil))
            editor.endDrag(drop: true)
        }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        func snapshot() -> NSImage {
            let rep = bitmapImageRepForCachingDisplay(in: bounds) ?? NSBitmapImageRep()
            cacheDisplay(in: bounds, to: rep)
            let image = NSImage(size: bounds.size)
            image.addRepresentation(rep)
            return image
        }
    }

    // MARK: Row height

    /// One of the two sketched choices (`RowHeightChoice`, :881-916): rows that fold empty lines, or rows that keep
    /// every line.
    final class HeightChoiceView: ControlView {
        let same: Bool
        var isChosen = false { didSet { if isChosen != oldValue { radio.isChecked = isChosen; needsDisplay = true; setAccessibilityValue(isChosen) } } }
        private let radio = RadioView(checked: false)
        private let label: LabelView
        /// `p-2.5` around the sketch: `p-1.5`, three cards `gap-1`, each `py-1.5` with three `h-1` lines `gap-1`.
        static let sketchHeight: CGFloat = 6 + 3 * (6 + 3 * 4 + 2 * 4 + 6) + 2 * 4 + 6
        let preferredHeight: CGFloat = 10 + HeightChoiceView.sketchHeight + 10

        init(same: Bool) {
            self.same = same
            label = LabelView(same ? "Same height" : "Fit each thread", font: DSFont.ui(14), color: Themed.color(\.foreground))
            super.init(frame: .zero)
            scalesWhenPressed = false
            label.lineHeight = 20
            radio.isEnabled = false
            addSubview(radio); addSubview(label)
            layer?.cornerRadius = 8
            setAccessibilityElement(true)
            setAccessibilityRole(.radioButton)
            setAccessibilityLabel(label.text)
        }

        override var acceptsFirstResponder: Bool { true }

        override func layout() {
            super.layout()
            let sketchW: CGFloat = 96
            radio.frame = NSRect(x: 10 + sketchW + 12, y: (bounds.height - 16) / 2, width: 16, height: 16)
            label.frame = NSRect(x: radio.frame.maxX + 12, y: (bounds.height - 20) / 2, width: max(0, bounds.width - radio.frame.maxX - 22), height: 20)
        }

        /// The card (`rounded-lg border p-2.5`, chosen `border-ring/60 bg-accent/40`), then `HeightSketch`: three
        /// sketched threads, one full, one with only a title, one without a last line.
        override func draw(_ dirtyRect: NSRect) {
            label.color = Themed.color(\.foreground)
            let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            if isChosen { Themed.color(\.accent, 0.4).setFill(); card.fill() }
            (isChosen ? Themed.color(\.ring, 0.6) : Themed.color(\.border)).setStroke()
            card.stroke()
            let box = NSRect(x: 10, y: (bounds.height - Self.sketchHeight) / 2, width: 96, height: Self.sketchHeight)
            Themed.color(\.muted).setFill()
            NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
            let rows: [[Bool]] = [[true, true, true], [false, true, false], [true, true, false]]
            let widths: [CGFloat] = [0.6, 1, 0.8]
            // Fit each thread's shorter cards sit at the top, as T3's column does.
            var y = box.minY + 6
            for lines in rows {
                let shown = lines.enumerated().filter { $0.element || same }
                let h = 12 + CGFloat(shown.count) * 4 + CGFloat(max(0, shown.count - 1)) * 4
                let card = NSRect(x: box.minX + 6, y: y, width: box.width - 12, height: h)
                Themed.color(\.background).setFill()
                NSBezierPath(roundedRect: card, xRadius: 3, yRadius: 3).fill()
                var ly = card.minY + 6
                for (i, has) in lines.enumerated() where has || same {
                    if has {
                        (i == 1 ? Themed.color(\.foreground, 0.7) : Themed.color(\.mutedForeground, 0.5)).setFill()
                        NSBezierPath(roundedRect: NSRect(x: card.minX + 8, y: ly, width: (card.width - 16) * widths[i], height: 4), xRadius: 2, yRadius: 2).fill()
                    }
                    ly += 8
                }
                y += h + 4
            }
            if state.focusVisible {
                let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
                ring.lineWidth = 2
                Themed.color(\.ring).setStroke()
                ring.stroke()
            }
        }
        override var wantsUpdateLayer: Bool { false }
        override func stateDidChange(from old: State) { super.stateDidChange(from: old); needsDisplay = true }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
        override func keyDown(with event: NSEvent) {
            if event.charactersIgnoringModifiers == " " || event.keyCode == 36 { performAction() } else { super.keyDown(with: event) }
        }
    }
}
