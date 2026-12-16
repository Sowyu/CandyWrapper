import AppKit
import DesignSystem
import Features

/// F6 and Shift+F6 (`workspace.focusNext`, `workspace.focusPrevious`): keyboard focus moves between a window's areas in
/// T3's order (`workspaceAreaProps` orders, lib/workspaceFocus.ts at 6316): sidebar, conversation, composer, thread
/// details, right panel, terminal. Hidden areas drop out, and an area gets back the control it last had while that
/// control still shows. Nothing runs until the key is pressed.
@MainActor
final class WorkspaceFocus {
    struct Area {
        let name: String
        let view: NSView
        let focus: () -> Bool
    }

    private final class WeakView { weak var view: NSView?; init(_ view: NSView) { self.view = view } }

    private let window: () -> NSWindow?
    private let areas: () -> [Area]
    private var last: [String: WeakView] = [:]
    private var lastArea: String?

    init(window: @escaping () -> NSWindow?, areas: @escaping () -> [Area]) {
        self.window = window
        self.areas = areas
    }

    /// `move`: a dialog or sheet keeps focus, so the key does nothing there.
    @discardableResult
    func move(_ direction: Int) -> Bool {
        guard let window = window(), window.attachedSheet == nil, !ModalHost.isPresented(in: window) else { return false }
        let all = areas().filter { area in
            area.view.window === window && !area.view.isHiddenOrHasHiddenAncestor && !area.view.visibleRect.isEmpty
        }
        guard !all.isEmpty else { return false }
        var responder = window.firstResponder as? NSView
        if let editor = responder as? NSTextView, editor.isFieldEditor { responder = editor.delegate as? NSView ?? editor }
        // The innermost area wins: a side chat's input sits inside the panel.
        let focused = responder.flatMap { r in all.lastIndex { r === $0.view || r.isDescendant(of: $0.view) } }
        if let focused, let responder { last[all[focused].name] = WeakView(responder) }
        let current = focused ?? lastArea.flatMap { name in all.firstIndex { $0.name == name } }
        let index = current.map { ($0 + direction + all.count) % all.count } ?? (direction > 0 ? 0 : all.count - 1)
        let area = all[index]
        lastArea = area.name
        if let previous = last[area.name]?.view, previous !== responder, previous.window === window,
           !previous.isHiddenOrHasHiddenAncestor, previous.isDescendant(of: area.view), previous.acceptsFirstResponder,
           window.makeFirstResponder(previous) {
            return true
        }
        return area.focus()
    }

    /// The first control under `view` that takes focus, depth first, skipping hidden and disabled ones.
    static func firstFocusable(in view: NSView) -> NSView? {
        guard !view.isHiddenOrHasHiddenAncestor else { return nil }
        if let control = view as? ControlView, !control.isEnabled { return nil }
        if view.acceptsFirstResponder { return view }
        for sub in view.subviews { if let found = firstFocusable(in: sub) { return found } }
        return nil
    }

    /// The areas of a thread window: the main window passes its sidebar, a pop-out has none.
    static func threadAreas(panel: ThreadPanelView, sidebar: NSView?, sidebarFocus: (() -> Bool)?, focusComposer: @escaping () -> Void,
                            terminal: TerminalController) -> [Area] {
        var areas: [Area] = []
        if let sidebar, let sidebarFocus { areas.append(Area(name: "sidebar", view: sidebar, focus: sidebarFocus)) }
        if panel.workspaceChatVisible {
            areas.append(Area(name: "conversation", view: panel.timeline) { [weak panel] in
                guard let panel, let window = panel.window else { return false }
                panel.timeline.takesKeyboardFocus = true
                if window.makeFirstResponder(panel.timeline) { return true }
                panel.timeline.takesKeyboardFocus = false
                return false
            })
            if !panel.composer.isHiddenOrHasHiddenAncestor {
                areas.append(Area(name: "composer", view: panel.composer) { [weak panel] in
                    focusComposer()
                    return panel?.composer.isEditorFocused ?? false
                })
            }
            if let details = panel.lazyDetailsCard.loaded, !details.isHiddenOrHasHiddenAncestor {
                areas.append(Area(name: "details", view: details) { [weak details] in
                    guard let details, let target = firstFocusable(in: details) else { return false }
                    return details.window?.makeFirstResponder(target) ?? false
                })
            }
        }
        if let rightPanel = panel.workspacePanelArea {
            areas.append(Area(name: "panel", view: rightPanel) { [weak panel] in panel?.focusRightPanelArea() ?? false })
        }
        if panel.terminalOpen, let drawer = panel.lazyTerminalDrawer.loaded {
            areas.append(Area(name: "terminal", view: drawer) { [weak terminal] in terminal?.focusDrawer() ?? false })
        }
        return areas
    }
}
