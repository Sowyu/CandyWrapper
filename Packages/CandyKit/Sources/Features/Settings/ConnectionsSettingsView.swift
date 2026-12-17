import AppKit
import DesignSystem
import T3Protocol

/// What Settings > Connections shows. The app fills it from its environments; strings are final.
public struct ConnectionsPageModel: Equatable {
    /// "This machine": the local (primary) environment (ConnectionsSettings.tsx:3609-3734). Rows in T3
    /// desktop's order: Local environment, Version, Network access, Tailscale HTTPS, the T3 Connect rows,
    /// then the Permissions disclosure.
    public struct Machine: Equatable {
        public var label: String
        public var machine: String
        public var rows: [HostRow]
        public var permissions: Permissions?
        /// The header's ⋯ menu (`More actions for this machine`): Pin, the Icon submenu, Rename… (ConnectionsSettings.tsx:1337-1376).
        public var iconMenu: IconMenu?
        /// Pinned state when this machine is a saved environment, nil when it isn't, which leaves Pin out.
        public var pinned: Bool?
        /// Why `Rename…` can't save, or nil.
        public var renameBlocked: String?
        /// The environment's managed policy: "This environment is managed by …" heads the section (ConnectionsSettings.tsx:1380-1384).
        public var policy: ManagedPolicy?
        public init(label: String, machine: String, rows: [HostRow], permissions: Permissions? = nil, iconMenu: IconMenu? = nil) {
            self.label = label; self.machine = machine; self.rows = rows; self.permissions = permissions; self.iconMenu = iconMenu
        }
        /// Only the Version row (`<serverVersion> · <displayUrl>`, or "Loading…").
        public init(label: String, machine: String, versionLine: String, upToDate: Bool) {
            self.init(label: label, machine: machine, rows: [.version(versionLine, upToDate: upToDate)])
        }
    }

    public struct Route: Equatable {
        public var url: URL
        public var label: String
        public var address: String
        public var inUse: Bool
        public init(url: URL, label: String, address: String, inUse: Bool) {
            self.url = url; self.label = label; self.address = address; self.inUse = inUse
        }
    }

    /// One saved machine (`SavedBackendListRow`).
    public struct Environment: Equatable {
        public var id: String
        public var label: String
        public var machine: String
        public var enabled: Bool
        public var unsupported: Bool
        /// `<transport> · <status>`.
        public var subtitle: String
        public var statusIsError: Bool
        public var tooltip: String
        public var routes: [Route]
        public var traceId: String?
        public var mcpURL: String?
        public var removing: Bool
        /// The `Permissions` disclosure's panel (`SessionPermissions` with `routeContext`).
        public var permissions: Permissions
        public var iconMenu: IconMenu?
        /// `ServerUpdateAction appearance="icon"` before the switch, for a connected machine behind this client.
        public var updateAction: UpdateAction?
        /// `ServerUpdateProgress` under the subtitle while an update runs or after it failed.
        public var updateProgress: ServerUpdateState = .idle
        /// The restarted server's database upgrade step: "Finishing update" in place of "Restarting…".
        public var updateMigration: DatabaseMigrationProgress?
        /// What failed on the way, while switched on and neither connected nor unsupported (`useConnectionDiagnosis`).
        public var diagnosis: ConnectionDiagnosis?
        /// The supervisor's next retry while it backs off, and its attempt number.
        public var retryAt: Date?
        public var attempt = 0
        /// Reached only through T3 Connect: the diagnosis offers "Add direct route".
        public var relayOnly = false
        /// Pinned on this device: listed first, under "Pinned" (SavedEnvironmentRows.tsx:440-505).
        public var pinned = false
        /// Why `Rename…` can't save, shown in its dialog (`EnvironmentRenameDialog.blocked`), or nil.
        public var renameBlocked: String?
        public init(id: String, label: String, machine: String, enabled: Bool, unsupported: Bool = false, subtitle: String,
                    statusIsError: Bool, tooltip: String, routes: [Route], traceId: String? = nil, mcpURL: String? = nil, removing: Bool = false,
                    permissions: Permissions = Permissions(routeContext: true, grants: nil), iconMenu: IconMenu? = nil) {
            self.id = id; self.label = label; self.machine = machine; self.enabled = enabled; self.unsupported = unsupported
            self.subtitle = subtitle; self.statusIsError = statusIsError; self.tooltip = tooltip; self.routes = routes
            self.traceId = traceId; self.mcpURL = mcpURL; self.removing = removing; self.permissions = permissions; self.iconMenu = iconMenu
        }
    }

    /// One machine from the T3 Connect account that is not saved here (`CloudEnvironmentConnectRows`).
    public struct CloudMachine: Equatable {
        public enum Dot: Equatable { case success, warning, destructive, idle }
        public enum Action: Equatable {
            /// `Add`, or `Add route` for a machine saved over another route.
            case add(String)
            case adding
            /// Disabled `Add` with the reason as tooltip (client not supported).
            case unsupported(String)
        }
        public var id: String
        public var label: String
        public var machine: String
        /// `T3 Connect · Not added · Relay online`, or the offline reason.
        public var status: String
        public var statusIsError: Bool
        public var dot: Dot
        public var dotTooltip: String
        public var action: Action
        public init(id: String, label: String, machine: String, status: String, statusIsError: Bool, dot: Dot, dotTooltip: String, action: Action) {
            self.id = id; self.label = label; self.machine = machine; self.status = status; self.statusIsError = statusIsError
            self.dot = dot; self.dotTooltip = dotTooltip; self.action = action
        }
    }

    /// T3 Connect discovery for the signed-in account.
    public enum Cloud: Equatable {
        /// Signed out, or no cloud config: no rows.
        case idle
        case loading
        case machines([CloudMachine])
        /// `Could not load T3 Connect environments` with the reason.
        case failed(String)
    }

    public var thisMachine: Machine?
    /// The Access page's environment picker (5258 ConnectionsSettings.tsx:201-247), with two or more candidates.
    public struct AccessPicker: Equatable {
        public var candidates: [AccessEnvironment.Candidate]
        public var selected: String
        public init(candidates: [AccessEnvironment.Candidate], selected: String) { self.candidates = candidates; self.selected = selected }
    }
    public var accessPicker: AccessPicker?
    /// "Authorized clients", shown with `access:read` or `access:write` on this machine.
    public var access: Access?
    /// "T3 Connect devices", under Authorized clients on a 4928 server that has a request or a trusted device.
    public var connectDevices: ConnectDevices?
    public var environments: [Environment]
    /// T3 Connect configured: the empty state mentions connecting from it.
    public var cloudEnabled: Bool
    public var cloud: Cloud = .idle
    /// Load balancing, with two or more machines switched on.
    public var loadBalancing: LoadBalancing?
    /// One "Linked environments" section per connected environment that offers links (3814).
    public var linkedEnvironments: [LinkedEnvironments] = []
    /// `ServerUpdatesAction` ("Update all") in the Environments header: some machine can take a remote update.
    public var canUpdateAll = false
    /// The Environments map (5258 EnvironmentsMap.tsx). Nil keeps the list only.
    public var map: EnvironmentsMapModel?

    /// A saved machine's update control.
    public enum UpdateAction: Equatable {
        /// The circle-arrow-up button with "Update" or "Retry update" as its tooltip.
        case update(String, enabled: Bool)
        case copy(ServerUpdateCopy.Manual)
        /// A desktop app too old for the remote trigger: only the instruction.
        case desktopManual
        /// `OutdatedServerUpdateAction`: an outline "Update" or "Retry update" for a host too old to connect.
        case outdated(String)
    }

    public init(thisMachine: Machine? = nil, environments: [Environment] = [], cloudEnabled: Bool = true) {
        self.thisMachine = thisMachine; self.environments = environments; self.cloudEnabled = cloudEnabled
    }
}

/// What the Connections page asks the app to do.
@MainActor
public struct ConnectionsActions {
    public var addEnvironment: () -> Void = {}
    /// The map's link handle: pressed (target nil) or dropped on a machine. Node ids, `env:<environmentId>`.
    public var mapLink: (_ sourceId: String, _ targetId: String?, _ ticked: [String]) -> Void = { _, _, _ in }
    /// The map's "Link several…": the source environment, when one is chosen, and the ticked environments.
    public var linkSeveral: (_ sourceEnvironmentId: String?, _ environmentIds: [String]) -> Void = { _, _ in }
    /// `requestOneLink`: one link from a node to a node, whatever is ticked (the details' "Link back…").
    public var mapLinkOne: (_ sourceId: String, _ targetId: String) -> Void = { _, _ in }
    /// "Add environment" from a machine known only through a link, its address filled in, paired only if the server
    /// is that machine (ConnectionsSettings.tsx `openAddEnvironment`, #46604).
    public var addEnvironmentAt: (_ host: String?, _ environmentId: String) -> Void = { _, _ in }
    public var addRoute: (String) -> Void = { _ in }
    /// The diagnosis's "Retry now" (`environmentCatalog.retryNow`).
    public var retryNow: (String) -> Void = { _ in }
    public var setEnabled: (String, Bool) -> Void = { _, _ in }
    public var remove: (String) -> Void = { _ in }
    public var removeRoute: (String, ConnectionsPageModel.Route) -> Void = { _, _ in }
    /// Copies text and shows T3's toast: (text, toast title, toast description).
    public var copy: (String, String, String) -> Void = { _, _, _ in }
    /// The same for a pairing credential, which clipboard managers should skip.
    public var copySecret: (String, String, String) -> Void = { _, _, _ in }

    /// Puts `text` on the pasteboard with the nspasteboard.org concealed and transient markers, which
    /// clipboard managers read as "don't record this".
    @MainActor
    public static func copySecret(_ text: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, .init("org.nspasteboard.ConcealedType"), .init("org.nspasteboard.TransientType")], owner: nil)
        pasteboard.setString(text, forType: .string)
        pasteboard.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        pasteboard.setString("", forType: .init("org.nspasteboard.TransientType"))
    }
    /// A T3 Connect row's `Add` or `Add route`.
    public var addCloud: (String) -> Void = { _ in }
    /// `Try again` after a failed discovery.
    public var retryCloud: () -> Void = {}
    /// A "This machine" switch changed: (row id, on).
    public var setHostSwitch: (String, Bool) -> Void = { _, _ in }
    /// The Access page's environment picker chose an environment.
    public var pickAccessEnvironment: (String) -> Void = { _ in }
    /// The Icon submenu picked a kind: (environment id, kind).
    public var setIcon: (String, String) -> Void = { _, _ in }
    /// Pin or Unpin a saved environment: (environment id, pinned).
    public var setPinned: (String, Bool) -> Void = { _, _ in }
    /// The rename dialog's Save: (environment id, trimmed name, done with whether the server took it).
    public var rename: (String, String, @escaping @MainActor (Bool) -> Void) -> Void = { _, _, done in done(false) }
    /// A route was dragged to a new place: (environment id, routes preferred first).
    public var reorderRoutes: (String, [URL]) -> Void = { _, _ in }
    public var createPairingLink: () -> Void = {}
    public var revokePairingLink: (String) -> Void = { _ in }
    public var revokeClient: (String) -> Void = { _ in }
    public var revokeOtherClients: () -> Void = {}
    /// Opens "Use T3 Code in another app (MCP)" on this machine.
    public var useInAnotherApp: () -> Void = {}
    /// A pending T3 Connect device, by its pairing link id.
    public var approveConnectDevice: (String) -> Void = { _ in }
    public var denyConnectDevice: (String) -> Void = { _ in }
    /// A trusted T3 Connect device, by its key thumbprint.
    public var revokeConnectDevice: (String) -> Void = { _ in }
    /// Load balancing switched on or off, and one machine's preference weight.
    public var setLoadBalancing: (Bool) -> Void = { _ in }
    public var setLoadPreference: (String, Int) -> Void = { _, _ in }
    /// A Linked environments section's "Link" (host environment id), and a link's "Forget" (host id, linked id).
    public var linkEnvironment: (String) -> Void = { _ in }
    public var forgetLink: (String, String) -> Void = { _, _ in }
    /// A machine's "Update" (`ServerUpdateAction`) by environment id, and "Update all".
    public var updateServer: (String) -> Void = { _ in }
    /// "Get more tunnels", "Link T3 Chat", "Upgrade on T3 Chat" (true) or "Manage tunnels" (false).
    public var manageTunnels: (_ chat: Bool) -> Void = { _ in }
    public var updateAll: () -> Void = {}
    public init() {}
}

/// Settings > Connections (ConnectionsSettings.tsx `ConnectionsSettings`): "This machine", then
/// "Environments" with one row per saved machine or the empty state.
public final class ConnectionsSettingsView: DSView, SettingsGroupRow {
    public var actions = ConnectionsActions()
    public private(set) var model = ConnectionsPageModel()
    /// ConnectionsSettings.tsx:155,1468-1476 (3814). Nil keeps the combined preview used by older captures.
    public var showsAccess: Bool? { didSet { relayout() } }
    private let thisAppSection = SettingsSectionView(title: "This app", rows: [])
    private lazy var accessPicker: AccessEnvironmentPickerView = {
        let picker = AccessEnvironmentPickerView()
        picker.onPick = { [weak self] id in self?.actions.pickAccessEnvironment(id) }
        return picker
    }()
    private let localSettingRow = SettingsRowView(title: "Local environment")
    private(set) var machineSection: SettingsSectionView?
    private var hostRows: [String: SettingsRowView] = [:]
    private lazy var machineMore: ButtonView = {
        let b = ButtonView(nil, icon: .ellipsis, variant: .ghostMuted, size: .iconXs).menuTrigger()
        b.iconSize = 14
        b.setAccessibilityLabel("More actions for this machine")
        b.action = { [weak self, weak b] in
            guard let self, let b, let machine = self.model.thisMachine, let id = self.primaryId else { return }
            var items: [MenuItem] = []
            if let pinned = machine.pinned {
                items.append(MenuItem(pinned ? "Unpin" : "Pin", icon: pinned ? .pinOff : .pin) { [weak self] in
                    self?.actions.setPinned(id, !pinned)
                })
            }
            if let menu = machine.iconMenu {
                items.append(Self.iconMenuItem(menu) { [weak self] kind in self?.actions.setIcon(id, kind) })
            }
            let label = machine.label, blocked = machine.renameBlocked
            items.append(MenuItem("Rename…", icon: .pencil) { [weak self] in
                guard let self else { return }
                self.presentRename(id: id, label: label, blocked: blocked)
            })
            MenuPopupView.show(items, from: b, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4))
        }
        return b
    }()
    private lazy var managedNotice = ManagedNoticeRow()
    private lazy var machinePermissions: PermissionsDisclosureRow = {
        let row = PermissionsDisclosureRow()
        row.onHeightChange = { [weak self] in self?.relayout() }
        return row
    }()
    private(set) lazy var accessSection: AuthorizedClientsSectionView = {
        let section = AuthorizedClientsSectionView()
        section.onHeightChange = { [weak self] in self?.relayout() }
        return section
    }()
    private(set) lazy var connectDevicesSection = SettingsSectionView(title: "T3 Connect devices", rows: [])
    private var connectDeviceRows: [String: ConnectDeviceRowView] = [:]
    private(set) lazy var loadBalancingSection: LoadBalancingSectionView = {
        let section = LoadBalancingSectionView()
        section.onHeightChange = { [weak self] in self?.relayout() }
        return section
    }()
    private var linkedSections: [String: (section: SettingsSectionView, link: ButtonView, rows: [String: LinkedEnvironmentRowView], note: SettingsRowView)] = [:]
    /// The primary environment's id, for the Icon submenu of This machine.
    /// The environment the machine section shows: the primary, or the Access page's picked environment.
    public var primaryId: String?
    private var openPermissions: Set<String> = []
    private var openDiagnoses: Set<String> = []
    private let environmentsSection: SettingsSectionView
    /// `ToggleGroup aria-label="Show environments as"` (ConnectionsSettings.tsx:1839-1852): map by default, not stored.
    let viewSwitch = ToggleGroupView(variant: .default, items: [("Map", nil), ("List", nil)], selected: 0)
    public private(set) lazy var mapView: EnvironmentsMapView = {
        let map = EnvironmentsMapView()
        map.onLink = { [weak self] source, target, ticked in self?.actions.mapLink(source, target, ticked) }
        map.onLinkOne = { [weak self] source, target in self?.actions.mapLinkOne(source, target) }
        map.onLinkSeveral = { [weak self] source, ids in self?.actions.linkSeveral(source, ids) }
        map.onHeightChange = { [weak self] in self?.environmentsSection.needsLayout = true; self?.relayout() }
        map.details.onHeightChange = { [weak self] in self?.environmentsSection.needsLayout = true; self?.relayout() }
        var details = EnvironmentsMapDetailsActions()
        // `renderSavedEnvironment` (ConnectionsSettings.tsx:1880-1894): the list's row, its routes open.
        details.savedRow = { [weak self] id in
            guard let self, let row = self.rows[id] else { return nil }
            if !self.openRoutes.contains(id) { self.openRoutes.insert(id); row.routesOpen = true }
            return row
        }
        details.connectRow = { [weak self] id in self?.cloudRows[id] }
        details.linkFrom = { [weak map] id in map?.requestLink(id, nil) }
        details.linkBack = { [weak self] source, target in self?.actions.mapLinkOne(source, target) }
        details.forget = { [weak self] host, peer in self?.actions.forgetLink(host, peer) }
        details.reconnect = { [weak self] id in self?.actions.retryNow(id) }
        details.addEnvironment = { [weak self] host, id in self?.actions.addEnvironmentAt(host, id) }
        details.retryConnect = { [weak self] in self?.actions.retryCloud() }
        map.details.actions = details
        return map
    }()
    /// The list was picked over the map.
    var showsList = false
    /// The sidebar's server update notice opens the rows: only they carry each server's version and its update control.
    public func showList() {
        guard !showsList else { return }
        viewSwitch.selectedIndex = 1
        showsList = true
        set(model)
    }

    /// A saved environment's row in the list, for the notice's click to scroll to.
    public func environmentRow(_ id: String) -> NSView? { rows[id] }
    private let addButton = ButtonView("Add environment", icon: .plus, variant: .ghostMuted, size: .xs)
    /// `ServerUpdatesAction variant="ghost-muted"`, before "Add environment" (`flex items-center gap-1`).
    let updateAllButton = ButtonView("Update all", variant: .ghostMuted, size: .xs)
    private let headerButtons = HeaderButtonsView()
    private var rows: [String: EnvironmentRowView] = [:]
    private var openRoutes: Set<String> = []
    private var empty: (message: String, view: EmptyView)?
    private var cloudRows: [String: CloudMachineRowView] = [:]
    private lazy var cloudSkeleton = CloudSkeletonRowView()
    private lazy var pinnedHeading = EnvironmentListHeadingView("Pinned")
    private lazy var otherHeading = EnvironmentListHeadingView("Other environments")
    private lazy var cloudFailure = CloudFailureRowView()
    /// After a change of height, for the page to lay out again.
    public var onHeightChange: (() -> Void)?

    public override init(frame frameRect: NSRect) {
        environmentsSection = SettingsSectionView(title: "Environments", rows: [])
        super.init(frame: frameRect)
        addButton.iconSize = 12
        addButton.setAccessibilityLabel("Add environment")
        let tip = TooltipController.attach(to: addButton, text: "Add environment")
        addButton.action = { [weak self, weak tip] in
            tip?.hide()
            self?.actions.addEnvironment()
        }
        updateAllButton.action = { [weak self] in self?.actions.updateAll() }
        updateAllButton.isHidden = true
        headerButtons.buttons = [updateAllButton, addButton]
        environmentsSection.headerAction = headerButtons
        viewSwitch.setAccessibilityLabel("Show environments as")
        viewSwitch.onChange = { [weak self] index in
            guard let self, let index else { return }
            self.showsList = index == 1
            self.set(self.model)
        }
        addSubview(environmentsSection)
        set(model)
    }

    public func set(_ model: ConnectionsPageModel) {
        self.model = model
        if let picker = model.accessPicker {
            accessPicker.configure(picker)
            if accessPicker.superview == nil { addSubview(accessPicker) }
        } else if accessPicker.superview != nil {
            accessPicker.removeFromSuperview()
        }
        // This machine.
        if let m = model.thisMachine {
            let section = machineSection ?? SettingsSectionView(title: m.label, rows: [])
            if machineSection == nil {
                machineSection = section
                addSubview(section)
            }
            section.title = m.label
            let glyph = (section.icon as? EnvironmentMachineGlyphView) ?? EnvironmentMachineGlyphView(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
            glyph.color = Themed.color(\.foreground, 0.7)
            glyph.kind = m.machine
            if section.icon !== glyph { section.icon = glyph }
            section.headerAction = primaryId == nil ? nil : machineMore
            var next: [String: SettingsRowView] = [:]
            var rows: [any SettingsGroupRow] = []
            if let policy = m.policy {
                managedNotice.configure(policy)
                rows.append(managedNotice)
            }
            for r in m.rows {
                let row = hostRows[r.id] ?? SettingsRowView(title: r.title)
                configure(row, r)
                next[r.id] = row
                rows.append(row)
            }
            hostRows = next
            if let p = m.permissions {
                machinePermissions.panel.configure(p)
                rows.append(machinePermissions)
            }
            section.group.rows = rows
            section.group.rowFilter = { [weak self] row in
                guard let self else { return true }
                return self.showsAccess == nil || row !== self.hostRows["local-environment"]
            }
            if let local = m.rows.first(where: { $0.id == "local-environment" }) {
                configure(localSettingRow, local)
                thisAppSection.group.rows = [localSettingRow]
                if thisAppSection.superview == nil { addSubview(thisAppSection) }
            }
        } else {
            machineSection?.removeFromSuperview()
            machineSection = nil
        }
        // Authorized clients, between This machine and Environments.
        if let access = model.access {
            if accessSection.superview == nil { addSubview(accessSection) }
            accessSection.actions = actions
            accessSection.configure(access)
        } else if accessSection.superview != nil {
            accessSection.removeFromSuperview()
        }
        applyConnectDevices(model.connectDevices)
        // Environments, pinned first, each part in catalog order. With any pinned, "Pinned" and "Other environments"
        // head the parts (ConnectionsSettings.tsx:1930-1947).
        var next: [String: EnvironmentRowView] = [:]
        var groupRows: [any SettingsGroupRow] = []
        let listed = model.environments.filter(\.pinned) + model.environments.filter { !$0.pinned }
        let headed = listed.first?.pinned == true
        for (i, env) in listed.enumerated() {
            if headed, i == 0 { groupRows.append(pinnedHeading) }
            if headed, !env.pinned, listed[i - 1].pinned { groupRows.append(otherHeading) }
            let row = rows[env.id] ?? EnvironmentRowView()
            row.diagnosisOpen = openDiagnoses.contains(env.id)
            row.routesOpen = openRoutes.contains(env.id)
            row.permissionsOpen = openPermissions.contains(env.id)
            row.configure(env)
            wire(row, env)
            next[env.id] = row
            groupRows.append(row)
        }
        rows = next
        if updateAllButton.isHidden == model.canUpdateAll {
            updateAllButton.isHidden = !model.canUpdateAll
            headerButtons.invalidateIntrinsicContentSize()
            environmentsSection.needsLayout = true
        }
        openRoutes = openRoutes.filter { next[$0] != nil }
        openPermissions = openPermissions.filter { next[$0] != nil }
        openDiagnoses = openDiagnoses.filter { id in model.environments.contains { $0.id == id && $0.diagnosis != nil } }
        // The T3 Connect rows (`CloudRemoteEnvironmentRows`) follow the saved ones. With nothing saved
        // they stand alone: a skeleton while loading, the failure, or the empty state.
        var nextCloud: [String: CloudMachineRowView] = [:]
        let standalone = model.environments.isEmpty
        var machines: [ConnectionsPageModel.CloudMachine] = []
        if case .machines(let list) = model.cloud { machines = list }
        for machine in machines {
            let row = cloudRows[machine.id] ?? CloudMachineRowView()
            row.configure(machine)
            let id = machine.id
            row.onAdd = { [weak self] in self?.actions.addCloud(id) }
            nextCloud[id] = row
            groupRows.append(row)
        }
        cloudRows = nextCloud
        if standalone, machines.isEmpty, model.cloud == .loading {
            groupRows.append(cloudSkeleton)
        } else if standalone, machines.isEmpty, case .failed(let reason) = model.cloud {
            cloudFailure.reason = reason
            cloudFailure.onRetry = { [weak self] in self?.actions.retryCloud() }
            groupRows.append(cloudFailure)
        } else if standalone, machines.isEmpty {
            let message = model.cloudEnabled
                ? "Click “Add environment” to pair another environment, or connect one from T3 Connect."
                : "Click “Add environment” to pair another environment."
            if empty?.message != message {
                let view = EmptyView(title: "No saved remote environments", message: message, icon: .chevronsLeftRightEllipsis)
                view.minimumHeight = 208  // `min-h-52`
                empty = (message, view)
            }
            groupRows.append(empty!.view)
        }
        // The map stands for the whole list where there is room (`useMediaQuery("md")`, 768 wide).
        environmentsSection.titleAction = roomForMap ? viewSwitch : nil
        if let map = model.map, roomForMap, !showsList {
            mapView.wide = (window?.frame.width ?? 1024) >= 1024
            mapView.set(map)
            groupRows = [mapView, mapView.details]
        }
        environmentsSection.group.rows = groupRows
        applyLinkedEnvironments(model.linkedEnvironments)
        // Load balancing, under the environments list (ConnectionsSettings.tsx:4169).
        if let balancing = model.loadBalancing {
            if loadBalancingSection.superview == nil { addSubview(loadBalancingSection) }
            loadBalancingSection.onEnabled = { [weak self] on in self?.actions.setLoadBalancing(on) }
            loadBalancingSection.onPreference = { [weak self] id, weight in self?.actions.setLoadPreference(id, weight) }
            loadBalancingSection.configure(balancing)
        } else if loadBalancingSection.superview != nil {
            loadBalancingSection.removeFromSuperview()
        }
        needsLayout = true
        onHeightChange?()
    }

    /// `ConnectDeviceApprovalSettings` (ConnectDeviceApprovalSettings.tsx:67-180): requests first, then trusted devices.
    private func applyConnectDevices(_ m: ConnectionsPageModel.ConnectDevices?) {
        guard let m, !m.rows.isEmpty else {
            connectDevicesSection.removeFromSuperview()
            connectDeviceRows = [:]
            return
        }
        if connectDevicesSection.superview == nil { addSubview(connectDevicesSection) }
        var next: [String: ConnectDeviceRowView] = [:]
        var groupRows: [any SettingsGroupRow] = []
        for r in m.rows {
            let key = (r.pending ? "request:" : "device:") + r.id
            let row = connectDeviceRows[key] ?? ConnectDeviceRowView()
            row.configure(r, canWrite: m.canWrite)
            let id = r.id
            row.onApprove = { [weak self] in self?.actions.approveConnectDevice(id) }
            row.onDeny = { [weak self] in self?.actions.denyConnectDevice(id) }
            row.onRevoke = { [weak self] in self?.actions.revokeConnectDevice(id) }
            next[key] = row
            groupRows.append(row)
        }
        connectDeviceRows = next
        connectDevicesSection.group.rows = groupRows
    }

    /// `LinkedEnvironmentsSettings`, under Environments and above Load balancing (ConnectionsSettings.tsx:1529-1536 at 3814).
    private func applyLinkedEnvironments(_ sections: [ConnectionsPageModel.LinkedEnvironments]) {
        var next: [String: (section: SettingsSectionView, link: ButtonView, rows: [String: LinkedEnvironmentRowView], note: SettingsRowView)] = [:]
        for m in sections {
            var entry = linkedSections[m.hostId] ?? {
                let section = SettingsSectionView(title: m.title, rows: [])
                let link = ButtonView("Link", icon: .plus, variant: .default, size: .xs)
                link.iconSize = 12
                addSubview(section)
                return (section, link, [:], SettingsRowView(title: ""))
            }()
            let hostId = m.hostId
            entry.section.title = m.title
            entry.link.action = { [weak self] in self?.actions.linkEnvironment(hostId) }
            entry.section.headerAction = m.canLink ? entry.link : nil
            var rows: [String: LinkedEnvironmentRowView] = [:]
            var groupRows: [any SettingsGroupRow] = []
            switch m.state {
            case .loading:
                entry.note.title = "Loading linked environments…"
                entry.note.detail = nil
                groupRows = [entry.note]
            case .failed(let reason):
                entry.note.title = "Could not load linked environments"
                entry.note.detail = reason
                groupRows = [entry.note]
            case .links(let links) where links.isEmpty:
                entry.note.title = "No linked environments"
                entry.note.detail = "Link another machine running T3 Code, such as a VPS, so agents here can launch and drive threads there."
                groupRows = [entry.note]
            case .links(let links):
                for l in links {
                    let row = entry.rows[l.id] ?? LinkedEnvironmentRowView()
                    row.configure(l)
                    let peerId = l.id
                    row.onForget = { [weak self] in self?.actions.forgetLink(hostId, peerId) }
                    rows[l.id] = row
                    groupRows.append(row)
                }
            }
            entry.rows = rows
            entry.section.group.rows = groupRows
            next[m.hostId] = entry
        }
        for (id, old) in linkedSections where next[id] == nil { old.section.removeFromSuperview() }
        linkedSections = next
    }

    private func configure(_ row: SettingsRowView, _ r: ConnectionsPageModel.HostRow) {
        row.title = r.title
        if let progress = r.progress, progress != .idle {
            let view = (row.detailView as? ServerUpdateProgressView) ?? ServerUpdateProgressView(frame: NSRect(x: 0, y: 0, width: 0, height: 16))
            view.state = progress
            row.detail = nil
            if row.detailView !== view { row.detailView = view }
        } else {
            if row.detailView is ServerUpdateProgressView { row.detailView = nil }
            row.detail = r.detail
        }
        row.status = r.status
        row.statusIsError = r.statusIsError
        row.statusLink = r.statusMoreInfoURL.flatMap(URL.init(string:)).map { url in ("More info", { NSWorkspace.shared.open(url) }) }
        if let tunnel = r.tunnel, !tunnel.isEmpty {
            let view = (row.footer as? TunnelUsageView) ?? TunnelUsageView()
            view.configure(tunnel)
            view.onAction = { [weak self] chat in self?.actions.manageTunnels(chat) }
            if row.footer !== view { row.footer = view } else { row.invalidateIntrinsicContentSize(); row.needsLayout = true }
        } else if row.footer is TunnelUsageView {
            row.footer = nil
        }
        switch r.control {
        case .none:
            row.control = nil
        case .text(let text):
            let label = (row.control as? LabelView) ?? LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
            label.lineHeight = 16
            label.text = text
            label.frame.size = NSSize(width: ceil(label.textWidth) + 1, height: 16)
            if row.control !== label { row.control = label }
        case .copyCommand(let manual):
            let button = ButtonView(manual.label, variant: .outline, size: .sm)
            button.action = { [weak self] in self?.actions.copy(manual.command, manual.toastTitle, manual.toastDescription) }
            row.control = button
        case .update(let label, let enabled):
            let button = (row.control as? ButtonView).flatMap { $0.title == label ? $0 : nil } ?? ButtonView(label, variant: .outline, size: .sm)
            button.action = { [weak self] in
                guard let self, let id = self.primaryId else { return }
                self.actions.updateServer(id)
            }
            button.isEnabled = enabled
            if row.control !== button { row.control = button }
        case .toggle(let s):
            let view = (row.control as? HostSwitchView) ?? HostSwitchView()
            view.configure(s)
            let id = r.id
            view.onChange = { [weak self] on in self?.actions.setHostSwitch(id, on) }
            if row.control !== view { row.control = view }
        }
        row.needsLayout = true
    }

    private func relayout() {
        needsLayout = true
        onHeightChange?()
    }

    private func wire(_ row: EnvironmentRowView, _ env: ConnectionsPageModel.Environment) {
        let id = env.id
        row.onToggleRoutes = { [weak self] in self?.toggleRoutes(id) }
        row.onTogglePermissions = { [weak self] in self?.togglePermissions(id) }
        row.onToggleDiagnosis = { [weak self] in
            guard let self else { return }
            if self.openDiagnoses.remove(id) == nil { self.openDiagnoses.insert(id) }
            self.set(self.model)
        }
        row.onRetry = { [weak self] in self?.actions.retryNow(id) }
        row.onCopyDiagnostics = { [weak self] in
            guard let self, let env = self.model.environments.first(where: { $0.id == id }), let d = env.diagnosis else { return }
            self.actions.copy(d.text(hostLabel: env.label), "Diagnostics copied", "")
        }
        row.onReorder = { [weak self] urls in self?.actions.reorderRoutes(id, urls) }
        row.onSwitch = { [weak self] on in self?.actions.setEnabled(id, on) }
        row.onPin = { [weak self] in
            guard let self, let env = self.model.environments.first(where: { $0.id == id }) else { return }
            self.actions.setPinned(id, !env.pinned)
        }
        row.onAddRoute = { [weak self] in self?.actions.addRoute(id) }
        row.onUpdate = { [weak self] in
            guard let self, let action = self.model.environments.first(where: { $0.id == id })?.updateAction else { return }
            if case .copy(let manual) = action { self.actions.copy(manual.command, manual.toastTitle, manual.toastDescription) } else { self.actions.updateServer(id) }
        }
        row.onRemoveRoute = { [weak self] route in self?.actions.removeRoute(id, route) }
        row.menuItems = { [weak self] in
            guard let self, let env = self.model.environments.first(where: { $0.id == id }) else { return [] }
            // Pin, Icon, Rename… lead the menu (SavedEnvironmentRows.tsx:490-510).
            var items: [MenuItem] = [MenuItem(env.pinned ? "Unpin" : "Pin", icon: env.pinned ? .pinOff : .pin) { [weak self] in
                self?.actions.setPinned(id, !env.pinned)
            }]
            if let menu = env.iconMenu {
                items.append(Self.iconMenuItem(menu) { [weak self] kind in self?.actions.setIcon(id, kind) })
            }
            items.append(MenuItem("Rename…", icon: .pencil) { [weak self] in self?.presentRename(env) })
            items.append(MenuItem(self.openRoutes.contains(id) ? "Hide routes" : "Routes", icon: .route, action: { [weak row] in
                row?.onToggleRoutes?()
            }))
            if let url = env.mcpURL {
                items.append(MenuItem("Copy MCP URL", action: { [weak self] in
                    self?.actions.copy(url, "MCP URL copied", "Add it to an agent, e.g. claude mcp add --transport http t3 \(url)")
                }))
            }
            if let trace = env.traceId {
                items.append(MenuItem("Copy trace ID", action: { [weak self] in self?.actions.copy(trace, "Trace ID copied", trace) }))
            }
            items.append(.separator)
            items.append(MenuItem(env.removing ? "Removing…" : "Remove from this device…", destructive: true,
                                  action: { [weak self] in self?.actions.remove(id) }))
            return items
        }
    }

    func presentRename(_ env: ConnectionsPageModel.Environment) {
        presentRename(id: env.id, label: env.label, blocked: env.renameBlocked)
    }

    func presentRename(id: String, label: String, blocked: String?) {
        guard let window else { return }
        EnvironmentRenameDialog.present(in: window, label: label, blocked: blocked) { [weak self] name, done in
            guard let self else { return done(false) }
            self.actions.rename(id, name, done)
        }
    }

    func toggleRoutes(_ id: String) {
        if openRoutes.contains(id) { openRoutes.remove(id) } else { openRoutes.insert(id) }
        set(model)
    }

    func togglePermissions(_ id: String) {
        if openPermissions.contains(id) { openPermissions.remove(id) } else { openPermissions.insert(id) }
        set(model)
    }

    /// Opens the folded parts for a reference capture.
    func open(permissions: Bool = false, access: Bool = false) {
        if permissions { machinePermissions.isOpen = true }
        if access { accessSection.isOpen = true }
    }

    private var visibleSections: [NSView & SettingsGroupRow] {
        var parts: [NSView & SettingsGroupRow] = []
        if showsAccess != false {
            if showsAccess == true, accessPicker.superview != nil { parts.append(accessPicker) }
            if let machineSection { parts.append(machineSection) }
            if accessSection.superview != nil { parts.append(accessSection) }
            if connectDevicesSection.superview != nil { parts.append(connectDevicesSection) }
        }
        if showsAccess != true {
            if showsAccess == false, thisAppSection.superview != nil { parts.append(thisAppSection) }
            parts.append(environmentsSection)
            parts += model.linkedEnvironments.compactMap { linkedSections[$0.hostId]?.section }
            if loadBalancingSection.superview != nil { parts.append(loadBalancingSection) }
        }
        return parts
    }

    /// T3 asks the window for md (768); the settings column here is narrower than the window by the nav.
    var roomForMap: Bool { model.map != nil && (window?.frame.width ?? 1024) >= 768 }

    public func searchAnchor(_ id: String) -> NSView? {
        switch id {
        case "remote-environments": environmentsSection
        case "linked-environments": model.linkedEnvironments.first.flatMap { linkedSections[$0.hostId]?.section }
        case "load-balancing": loadBalancingSection
        case "connections-environment": machineSection
        case "connect-devices": connectDevicesSection.superview == nil ? nil : connectDevicesSection
        default: hostRows[id]
        }
    }

    public func height(forWidth width: CGFloat) -> CGFloat {
        let parts = visibleSections
        return parts.reduce(0) { $0 + $1.height(forWidth: width) } + CGFloat(max(0, parts.count - 1)) * 32
    }

    public override func layout() {
        super.layout()
        let shown = visibleSections
        let all: [NSView] = [thisAppSection, environmentsSection, accessSection, connectDevicesSection, loadBalancingSection, accessPicker]
            + (machineSection.map { [$0] } ?? []) + linkedSections.values.map(\.section)
        for part in all { part.isHidden = !shown.contains(where: { $0 === part }) }
        var y: CGFloat = 0
        for part in shown {
            let h = part.height(forWidth: bounds.width)
            part.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
            part.needsLayout = true
            (part as? SettingsSectionView)?.group.needsLayout = true
            y += h + 32
        }
    }

}

extension EmptyView: SettingsGroupRow {}

/// A T3 Connect machine that is not saved (CloudEnvironmentConnectList.tsx:420-470): status dot, glyph and
/// name, the status line, and `Add` on the right. `px-4 py-3`.
// ponytail: the dot doesn't ping while checking; add the `animate-status-ping` ring if users miss it
final class CloudMachineRowView: DSView, SettingsGroupRow {
    private let dot = CALayer()
    private let dotHit = DSView()
    private let glyph = EnvironmentMachineGlyphView(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
    private let title = LabelView("", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.foreground))
    private let status = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let add = ButtonView("Add", variant: .default, size: .sm)
    private var dotTip: TooltipController?
    private var addTip: TooltipController?
    private var dotKind: ConnectionsPageModel.CloudMachine.Dot = .idle
    var onAdd: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        dot.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull()]
        dot.cornerRadius = 4
        layer?.addSublayer(dot)
        glyph.color = Themed.color(\.mutedForeground)
        title.lineHeight = 20
        title.truncates = true
        status.lineHeight = 16
        status.truncates = true
        for v in [dotHit, glyph, title, status, add] as [NSView] { addSubview(v) }
        add.action = { [weak self] in self?.onAdd?() }
        dotTip = TooltipController.attach(to: dotHit, text: "")
    }

    func configure(_ m: ConnectionsPageModel.CloudMachine) {
        glyph.kind = m.machine
        title.text = m.label
        status.text = m.status
        status.color = m.statusIsError ? Themed.color(\.destructive) : Themed.color(\.mutedForeground)
        dotTip?.text = m.dotTooltip
        dotHit.setAccessibilityLabel(m.dotTooltip)
        dotKind = m.dot
        switch m.action {
        case .add(let title):
            add.title = title
            add.isEnabled = true
        case .adding:
            add.title = "Adding…"
            add.isEnabled = false
        case .unsupported(let reason):
            add.title = "Add"
            add.isEnabled = false
            if addTip == nil { addTip = TooltipController.attach(to: add, text: reason) } else { addTip?.text = reason }
        }
        needsDisplay = true
        needsLayout = true
    }

    func height(forWidth width: CGFloat) -> CGFloat { 12 + 20 + 4 + 16 + 12 }

    override func updateLayer() {
        let color: NSColor = switch dotKind {
        case .success: Themed.color(\.success)
        case .warning: Themed.color(\.warning)
        case .destructive: Themed.color(\.destructive)
        case .idle: Themed.color(\.mutedForeground, 0.35)
        }
        dot.backgroundColor = color.cgColor(in: self)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let s = add.intrinsicContentSize
        add.frame = NSRect(x: w - 16 - s.width, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
        let right = add.frame.minX - 12
        // `flex items-center gap-2`: the `size-3` dot box, the glyph, the name.
        dotHit.frame = NSRect(x: 16, y: 12 + 4, width: 12, height: 12)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        dot.frame = CGRect(x: 18, y: 12 + 6, width: 8, height: 8)
        CATransaction.commit()
        glyph.frame = NSRect(x: 36, y: 12 + 2, width: 16, height: 16)
        title.frame = NSRect(x: 60, y: 12, width: max(0, right - 60), height: 20)
        status.frame = NSRect(x: 16, y: 36, width: max(0, right - 16), height: 16)
    }
}

/// `RemoteEnvironmentRowsSkeleton`: two pills and a button-sized block while discovery runs.
/// "Pinned" and "Other environments" over the saved rows: `bg-muted/20 px-4 py-1.5 text-xs font-medium
/// text-muted-foreground` (ConnectionsSettings.tsx:1938-1947).
final class EnvironmentListHeadingView: DSView, SettingsGroupRow {
    let label: LabelView

    init(_ text: String) {
        label = LabelView(text, font: DSFont.ui(12, weight: .medium), color: Themed.color(\.mutedForeground))
        super.init(frame: .zero)
        label.lineHeight = 16
        addSubview(label)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func height(forWidth width: CGFloat) -> CGFloat { 6 + 16 + 6 }

    override func updateLayer() {
        layer?.backgroundColor = Themed.color(\.muted, 0.2).cgColor(in: self)
    }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 16, y: 6, width: bounds.width - 32, height: 16)
    }
}

final class CloudSkeletonRowView: DSView, SettingsGroupRow {
    private let name = SkeletonView(shape: .pill)
    private let line = SkeletonView(shape: .pill)
    private let button = SkeletonView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for v in [name, line, button] { addSubview(v) }
    }

    func height(forWidth width: CGFloat) -> CGFloat { 12 + 16 + 8 + 12 + 12 }

    override func layout() {
        super.layout()
        name.frame = NSRect(x: 16, y: 12, width: 128, height: 16)
        line.frame = NSRect(x: 16, y: 36, width: 80, height: 12)
        button.frame = NSRect(x: bounds.width - 16 - 64, y: (bounds.height - 28) / 2, width: 64, height: 28)
    }
}

/// A failed discovery (CloudEnvironmentConnectList.tsx:293-312), never shown as "no environments".
final class CloudFailureRowView: DSView, SettingsGroupRow {
    private let title = LabelView("Could not load T3 Connect environments", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.destructive))
    private let detail = TextBlockView()
    private let retry = ButtonView("Try again", variant: .outline, size: .sm)
    var onRetry: (() -> Void)?
    var reason = "" { didSet { detail.text = reason; needsLayout = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.lineHeight = 20
        detail.font = DSFont.ui(12)
        detail.lineHeight = 16
        detail.color = Themed.color(\.mutedForeground)
        for v in [title, detail, retry] as [NSView] { addSubview(v) }
        retry.action = { [weak self] in self?.onRetry?() }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        12 + 20 + 4 + detail.height(forWidth: max(0, width - 32)) + 12 + retry.intrinsicContentSize.height + 12
    }

    override func layout() {
        super.layout()
        let tw = max(0, bounds.width - 32)
        title.frame = NSRect(x: 16, y: 12, width: tw, height: 20)
        let dh = detail.height(forWidth: tw)
        detail.frame = NSRect(x: 16, y: 36, width: tw, height: dh)
        let s = retry.intrinsicContentSize
        retry.frame = NSRect(x: 16, y: 36 + dh + 12, width: s.width, height: s.height)
    }
}

/// One saved machine (`EnvironmentRow` in `SavedBackendListRow`): machine glyph, name, one subtitle line
/// (`<transport> · <status> · Routes · Permissions`), the on/off switch and the row menu; the route list
/// and the session's permissions open below.
final class EnvironmentRowView: DSView, SettingsGroupRow {
    private let glyph = EnvironmentMachineGlyphView(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
    private let title = LabelView("", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.foreground))
    private let status = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let dot = LabelView("·", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let dot2 = LabelView("·", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    let routesButton = InlineDisclosureButton()
    let permissionsButton = InlineDisclosureButton()
    let toggle = SwitchView(size: .sm)
    let more = ButtonView(nil, icon: .ellipsis, variant: .ghostMuted, size: .iconXs).menuTrigger()
    /// Pin or Unpin before the switch (SavedEnvironmentRows.tsx:435-462).
    // ponytail: a pinned row keeps the pin under the pointer where T3 swaps in pin-off; add the swap if it's missed.
    let pin = ButtonView(nil, icon: .pin, variant: .ghostMuted, size: .iconXs)
    var onPin: (() -> Void)?
    private var pinTip: TooltipController?
    private let routesList = EnvironmentRoutesListView()
    private let permissionsRule = CALayer()
    private let permissions = SessionPermissionsView()
    private var statusTip: TooltipController?
    private var switchTip: TooltipController?
    private var isError = false
    /// `ServerUpdateAction appearance="icon"`: `icon-xs`, `ghost-muted`, a 14pt circle-arrow-up.
    private lazy var updateButton: ButtonView = {
        let b = ButtonView(nil, icon: .circleArrowUp, variant: .ghostMuted, size: .iconXs)
        b.iconSize = 14
        b.action = { [weak self] in self?.onUpdate?() }
        updateTip = TooltipController.attach(to: b, text: "")
        return b
    }()
    private var updateTip: TooltipController?
    private lazy var updateText = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private lazy var progress = ServerUpdateProgressView(frame: NSRect(x: 0, y: 0, width: 0, height: 16))
    private var showsProgress = false
    private var outdatedButton: ButtonView?
    var onUpdate: (() -> Void)?

    private let diagnosisSummary = ConnectionDiagnosisSummaryView()
    private let diagnosisPanel = ConnectionDiagnosisPanelView()
    private var hasDiagnosis = false
    var diagnosisOpen = false { didSet { needsLayout = true } }
    var onToggleDiagnosis: (() -> Void)?
    var onRetry: (() -> Void)? { didSet { diagnosisPanel.onRetry = onRetry } }
    var onCopyDiagnostics: (() -> Void)? { didSet { diagnosisPanel.onCopy = onCopyDiagnostics } }
    var routesOpen = false { didSet { routesList.isHidden = !routesOpen; routesButton.isOpen = routesOpen; needsLayout = true } }
    var permissionsOpen = false {
        didSet { permissions.isHidden = !permissionsOpen; permissionsRule.isHidden = !permissionsOpen; permissionsButton.isOpen = permissionsOpen; needsLayout = true }
    }
    var onToggleRoutes: (() -> Void)?
    var onTogglePermissions: (() -> Void)?
    var onSwitch: ((Bool) -> Void)?
    var onAddRoute: (() -> Void)? { didSet { routesList.onAddRoute = onAddRoute; diagnosisPanel.onAddRoute = onAddRoute } }
    var onRemoveRoute: ((ConnectionsPageModel.Route) -> Void)? { didSet { routesList.onRemove = onRemoveRoute } }
    var onReorder: (([URL]) -> Void)? { didSet { routesList.onReorder = onReorder } }
    var menuItems: (() -> [MenuItem])?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        glyph.color = Themed.color(\.mutedForeground)
        title.lineHeight = 20
        status.lineHeight = 16
        dot.lineHeight = 16
        dot2.lineHeight = 16
        permissionsButton.title = "Permissions"
        for v in [glyph, title, status, dot, routesButton, dot2, permissionsButton, pin, toggle, more, routesList, permissions] as [NSView] { addSubview(v) }
        pin.iconSize = 14
        pin.action = { [weak self] in self?.onPin?() }
        pinTip = TooltipController.attach(to: pin, text: "Pin")
        permissionsRule.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(permissionsRule)
        routesList.isHidden = true
        permissions.isHidden = true
        permissionsRule.isHidden = true
        more.iconSize = 14
        diagnosisSummary.details.action = { [weak self] in self?.onToggleDiagnosis?() }
        routesButton.action = { [weak self] in self?.onToggleRoutes?() }
        permissionsButton.action = { [weak self] in self?.onTogglePermissions?() }
        toggle.onChange = { [weak self] on in self?.onSwitch?(on) }
        more.action = { [weak self] in
            guard let self, let items = self.menuItems?() else { return }
            MenuPopupView.show(items, from: self.more, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4))
        }
        statusTip = TooltipController.attach(to: status, text: "", placement: PopupPlacement(side: .top, align: .center, sideOffset: 4))
        switchTip = TooltipController.attach(to: toggle, text: "")
    }

    func configure(_ env: ConnectionsPageModel.Environment) {
        glyph.kind = env.machine
        title.text = env.label
        status.text = env.subtitle
        isError = env.enabled && env.statusIsError
        status.color = isError ? Themed.color(\.destructive) : Themed.color(\.mutedForeground)
        statusTip?.text = env.tooltip
        routesButton.title = env.routes.count == 1 ? "Routes" : "\(env.routes.count) routes"
        toggle.isOn = env.enabled && !env.unsupported
        toggle.isEnabled = !env.removing && !env.unsupported
        toggle.setAccessibilityLabel("\(toggle.isOn ? "Switch off" : "Switch on") \(env.label)")
        switchTip?.text = env.unsupported ? "Client not supported" : toggle.isOn ? "Switch off" : "Switch on"
        more.isEnabled = !env.removing
        pin.isEnabled = !env.removing
        // Pinned: the pin in the foreground; else muted/55 (SavedEnvironmentRows.tsx:456-462).
        pin.iconColor = env.pinned ? Themed.color(\.foreground) : Themed.color(\.mutedForeground, 0.55)
        pin.setAccessibilityLabel(env.pinned ? "Unpin \(env.label)" : "Pin \(env.label)")
        pinTip?.text = env.pinned ? "Unpin" : "Pin"
        more.setAccessibilityLabel("More actions for \(env.label)")
        routesList.set(env.routes, label: env.label)
        permissions.configure(env.permissions)
        // `opacity-60` on the whole row while switched off.
        alphaValue = env.enabled && !env.unsupported ? 1 : 0.6
        hasDiagnosis = env.diagnosis != nil
        if let d = env.diagnosis {
            diagnosisSummary.configure(d, retryAt: env.retryAt, attempt: env.attempt, expanded: diagnosisOpen)
            diagnosisPanel.configure(d, canAddRoute: env.relayOnly)
            install(diagnosisSummary)
            if diagnosisOpen { install(diagnosisPanel) } else { diagnosisPanel.removeFromSuperview() }
        } else {
            diagnosisSummary.removeFromSuperview()
            diagnosisPanel.removeFromSuperview()
        }
        configureUpdate(env)
        needsLayout = true
    }

    private func configureUpdate(_ env: ConnectionsPageModel.Environment) {
        switch env.updateAction {
        case .update(let label, let enabled)?:
            install(updateButton)
            updateButton.isEnabled = enabled
            updateButton.setAccessibilityLabel("\(label) for \(env.label) server")
            updateTip?.text = label
            updateText.removeFromSuperview()
        case .copy(let manual)?:
            install(updateButton)
            updateButton.isEnabled = true
            updateButton.setAccessibilityLabel("\(manual.label) for \(env.label) server")
            updateTip?.text = manual.label
            updateText.removeFromSuperview()
        case .desktopManual?:
            updateButton.removeFromSuperview()
            updateText.lineHeight = 16
            updateText.text = ServerUpdateCopy.desktopManual
            install(updateText)
        case .outdated?, nil:
            updateButton.removeFromSuperview()
            updateText.removeFromSuperview()
        }
        if case .outdated(let label)? = env.updateAction {
            if outdatedButton?.title != label {
                outdatedButton?.removeFromSuperview()
                let b = ButtonView(label, variant: .outline, size: .xs)
                b.action = { [weak self] in self?.onUpdate?() }
                outdatedButton = b
            }
            install(outdatedButton!)
        } else {
            outdatedButton?.removeFromSuperview()
            outdatedButton = nil
        }
        showsProgress = env.updateProgress != .idle
        if showsProgress {
            progress.state = env.updateProgress
            progress.migration = env.updateMigration
            install(progress)
        } else {
            progress.state = .idle
            progress.removeFromSuperview()
        }
    }

    private func install(_ view: NSView) { if view.superview !== self { addSubview(view) } }

    /// The detail column (`col-span-2 col-start-2`): the text column plus the controls.
    private func detailWidth(_ width: CGFloat) -> CGFloat { max(0, width - 44 - 16) }

    /// `mt-2 border-t border-border/50` above `SessionPermissions`.
    private func permissionsHeight(_ width: CGFloat) -> CGFloat { permissionsOpen ? 8 + 1 + permissions.height(forWidth: detailWidth(width)) : 0 }

    /// `px-4 py-2.5`, the 36pt text column; the routes list spans the text and control columns.
    func height(forWidth width: CGFloat) -> CGFloat {
        10 + 36 + summaryHeight(width) + progressHeight + diagnosisHeight(width) + (routesOpen ? routesList.height(forWidth: detailWidth(width)) : 0)
            + permissionsHeight(width) + 10
    }

    /// The text column's width: the row less the glyph column and the controls, as `layout` places them.
    private func textColumnWidth(_ width: CGFloat) -> CGFloat {
        var controls: CGFloat = 16 + 24 + 4 + toggle.intrinsicContentSize.width
        if let b = outdatedButton, b.superview === self {
            controls += 4 + b.intrinsicContentSize.width
        } else if updateButton.superview === self {
            controls += 4 + 24
        } else if updateText.superview === self {
            controls += 4 + ceil(updateText.textWidth) + 1
        }
        return max(0, width - controls - 12 - 44)
    }
    /// `below`: the failure headline and the retry line, under the subtitle.
    private func summaryHeight(_ width: CGFloat) -> CGFloat { hasDiagnosis ? diagnosisSummary.height(forWidth: textColumnWidth(width)) : 0 }
    /// `detail`: the open panel, first of the detail parts.
    private func diagnosisHeight(_ width: CGFloat) -> CGFloat { hasDiagnosis && diagnosisOpen ? diagnosisPanel.height(forWidth: detailWidth(width)) : 0 }

    /// `below`: `mt-1` and one `text-xs` line.
    private var progressHeight: CGFloat { showsProgress ? 4 + 16 : 0 }

    override func updateLayer() { permissionsRule.backgroundColor = Themed.color(\.border, 0.5).cgColor(in: self) }

    override func layout() {
        super.layout()
        let w = bounds.width
        // `items-center`: the controls center on the text column, which the failure summary makes taller.
        let column = 36 + summaryHeight(w)
        let ts = toggle.intrinsicContentSize
        var x = w - 16 - 24
        more.frame = NSRect(x: x, y: 10 + (column - 24) / 2, width: 24, height: 24)
        x -= 4 + ts.width
        toggle.frame = NSRect(x: x, y: 10 + (column - ts.height) / 2, width: ts.width, height: ts.height)
        x -= 4 + 24
        pin.frame = NSRect(x: x, y: 10 + (column - 24) / 2, width: 24, height: 24)
        // The controls column (`flex items-center gap-1`): the update control comes before the switch.
        if let b = outdatedButton, b.superview === self {
            let s = b.intrinsicContentSize
            x -= 4 + s.width
            b.frame = NSRect(x: x, y: 10 + (column - s.height) / 2, width: s.width, height: s.height)
        } else if updateButton.superview === self {
            x -= 4 + 24
            updateButton.frame = NSRect(x: x, y: 10 + (column - 24) / 2, width: 24, height: 24)
        } else if updateText.superview === self {
            let w = ceil(updateText.textWidth) + 1
            x -= 4 + w
            updateText.frame = NSRect(x: x, y: 10 + (column - 16) / 2, width: w, height: 16)
        }
        let textRight = x - 12
        glyph.frame = NSRect(x: 16, y: 10 + (column - 16) / 2, width: 16, height: 16)
        let textX: CGFloat = 44
        let textWidth = max(0, textRight - textX)
        title.frame = NSRect(x: textX, y: 10, width: textWidth, height: 20)
        // `flex items-center gap-1`: the status truncates; the dots and both disclosures keep their size.
        let routesW = routesButton.intrinsicContentSize.width
        let permW = permissionsButton.intrinsicContentSize.width
        let dotW = ceil(dot.textWidth)
        let statusW = max(0, min(ceil(status.textWidth) + 1, textWidth - routesW - permW - 2 * dotW - 16))
        status.frame = NSRect(x: textX, y: 30, width: statusW, height: 16)
        dot.frame = NSRect(x: textX + statusW + 4, y: 30, width: dotW, height: 16)
        routesButton.frame = NSRect(x: dot.frame.maxX + 4, y: 30, width: routesW, height: 16)
        dot2.frame = NSRect(x: routesButton.frame.maxX + 4, y: 30, width: dotW, height: 16)
        permissionsButton.frame = NSRect(x: dot2.frame.maxX + 4, y: 30, width: permW, height: 16)
        let lw = detailWidth(w)
        var y: CGFloat = 46
        if hasDiagnosis {
            let h = summaryHeight(w)
            diagnosisSummary.frame = NSRect(x: textX, y: y, width: textWidth, height: h)
            y += h
        }
        if showsProgress {
            // `mt-1 max-w-md`.
            progress.frame = NSRect(x: textX, y: y + 4, width: min(448, textWidth), height: 16)
            y += progressHeight
        }
        if hasDiagnosis && diagnosisOpen {
            let h = diagnosisHeight(w)
            diagnosisPanel.frame = NSRect(x: textX, y: y, width: lw, height: h)
            y += h
        }
        if routesOpen {
            let h = routesList.height(forWidth: lw)
            routesList.frame = NSRect(x: textX, y: y, width: lw, height: h)
            y += h
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        permissionsRule.frame = CGRect(x: textX, y: y + 8, width: lw, height: 1)
        CATransaction.commit()
        if permissionsOpen {
            permissions.frame = NSRect(x: textX, y: y + 9, width: lw, height: permissions.height(forWidth: lw))
        }
    }
}

/// The subtitle's "Routes" and "Permissions" toggles: muted text with a `size-3` chevron that turns down when open.
final class InlineDisclosureButton: ControlView {
    private let label = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let chevron = IconView(name: .chevronRight, size: 12)
    var title: String { get { label.text } set { label.text = newValue; invalidateIntrinsicContentSize() } }
    /// `rotate-90` when open, `transition-transform duration-150` (ConnectionsSettings.tsx:1656-1681).
    var isOpen = false { didSet { chevron.setRotation(isOpen ? 90 : 0); setAccessibilityExpanded(isOpen) } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scalesWhenPressed = false
        label.lineHeight = 16
        addSubview(label)
        addSubview(chevron)
        setAccessibilityRole(.button)
        restyle()
    }

    override var intrinsicContentSize: NSSize { NSSize(width: ceil(label.textWidth) + 2 + 12, height: 16) }

    override func stateDidChange(from old: State) { super.stateDidChange(from: old); restyle() }

    private func restyle() {
        let color = state.hovered ? Themed.color(\.foreground) : Themed.color(\.mutedForeground)
        label.color = color
        chevron.strokeColor = color
    }

    override func layout() {
        super.layout()
        let lw = ceil(label.textWidth)
        label.frame = NSRect(x: 0, y: 0, width: lw, height: 16)
        chevron.frame = NSRect(x: lw + 2, y: 2, width: 12, height: 12)
    }
}

/// `EnvironmentRoutesList`: the ways this client reaches one machine, preferred first, then "Add route".
/// Drag a row by its grip to reorder; the new order shows until the catalog matches it.
final class EnvironmentRoutesListView: DSView {
    private var routes: [ConnectionsPageModel.Route] = []
    private var rowViews: [RouteRow] = []
    private let border = CALayer()
    private let add = ButtonView("Add route", icon: .plus, variant: .ghostMuted, size: .xs)
    private var drag: (index: Int, offset: CGFloat)?
    /// The dropped order, kept until `set` brings the same order (`pending` in EnvironmentRoutesList.tsx).
    private var pending: [URL]?
    var onAddRoute: (() -> Void)?
    var onRemove: ((ConnectionsPageModel.Route) -> Void)?
    var onReorder: (([URL]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        border.actions = ["position": NSNull(), "bounds": NSNull()]
        layer?.addSublayer(border)
        add.iconSize = 12
        add.action = { [weak self] in self?.onAddRoute?() }
        addSubview(add)
    }

    func set(_ saved: [ConnectionsPageModel.Route], label: String) {
        guard drag == nil else { return }
        var ordered = saved
        if let pending, pending.count == saved.count, pending != saved.map(\.url) {
            ordered = pending.compactMap { url in saved.first { $0.url == url } }
            if ordered.count != saved.count { ordered = saved; self.pending = nil }
        } else {
            pending = nil
        }
        routes = ordered
        rowViews.forEach { $0.removeFromSuperview() }
        // The last route goes with the machine ("Remove from this device"), so it has no remove button.
        rowViews = ordered.enumerated().map { i, route in
            let row = RouteRow(route, removable: ordered.count > 1, position: i + 1)
            row.remove.action = { [weak self] in self?.onRemove?(route) }
            row.grip.onDrag = { [weak self] phase, dy in self?.dragRow(i, phase, dy) }
            addSubview(row)
            return row
        }
        setAccessibilityLabel("Routes to \(label), preferred first")
        needsLayout = true
    }

    private func dragRow(_ index: Int, _ phase: GripHandle.Phase, _ dy: CGFloat) {
        switch phase {
        case .began:
            drag = (index, 0)
            rowViews[index].isDragging = true
        case .moved:
            // `restrictToVerticalAxis, restrictToParentElement`.
            let minY = -CGFloat(index) * RouteRow.height
            let maxY = CGFloat(rowViews.count - 1 - index) * RouteRow.height
            drag = (index, min(max(dy, minY), maxY))
        case .ended:
            let target = targetIndex()
            rowViews[index].isDragging = false
            drag = nil
            if target != index {
                var urls = routes.map(\.url)
                let moved = urls.remove(at: index)
                urls.insert(moved, at: target)
                pending = urls
                onReorder?(urls)
                set(routes, label: accessibilityLabel()?.replacingOccurrences(of: "Routes to ", with: "").replacingOccurrences(of: ", preferred first", with: "") ?? "")
            }
        }
        needsLayout = true
    }

    /// `closestCenter`: the slot nearest the dragged row's middle.
    private func targetIndex() -> Int {
        guard let drag else { return 0 }
        let center = CGFloat(drag.index) * RouteRow.height + drag.offset + RouteRow.height / 2
        return min(max(Int(center / RouteRow.height), 0), rowViews.count - 1)
    }

    /// `mt-2 border-t py-2`, rows of `py-2` text (16 + 16.5), then the `pt-1` button.
    func height(forWidth width: CGFloat) -> CGFloat {
        8 + 1 + 8 + CGFloat(routes.count) * RouteRow.height + 4 + 24 + 8
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        border.frame = CGRect(x: 0, y: 8, width: bounds.width, height: 1)
        CATransaction.commit()
        let target = drag.map { _ in targetIndex() }
        for (i, row) in rowViews.enumerated() {
            var slot = CGFloat(i)
            if let drag, let target, i != drag.index {
                // Rows between the origin and the target shift by one (`verticalListSortingStrategy`).
                if drag.index < i, i <= target { slot -= 1 }
                if target <= i, i < drag.index { slot += 1 }
            }
            var y = 17 + slot * RouteRow.height
            if let drag, i == drag.index { y = 17 + CGFloat(i) * RouteRow.height + drag.offset }
            row.frame = NSRect(x: 0, y: y, width: bounds.width, height: RouteRow.height)
        }
        if let drag { addSubview(rowViews[drag.index], positioned: .above, relativeTo: nil) }
        let s = add.intrinsicContentSize
        add.frame = NSRect(x: -6, y: 17 + CGFloat(rowViews.count) * RouteRow.height + 4, width: s.width, height: s.height)
    }

    override func updateLayer() { border.backgroundColor = Themed.color(\.border, 0.5).cgColor(in: self) }

    /// The `GripVerticalIcon` button: `size-6`, `text-muted-foreground/70`, `cursor-grab`.
    final class GripHandle: ControlView {
        enum Phase { case began, moved, ended }
        private let icon = IconView(name: .gripVertical, size: 14)
        private var start: NSPoint?
        var onDrag: ((Phase, CGFloat) -> Void)?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            scalesWhenPressed = false
            icon.strokeColor = Themed.color(\.mutedForeground, 0.7)
            addSubview(icon)
            setAccessibilityRole(.button)
        }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func stateDidChange(from old: State) {
            super.stateDidChange(from: old)
            icon.strokeColor = state.hovered ? Themed.color(\.foreground) : Themed.color(\.mutedForeground, 0.7)
        }
        override func layout() { super.layout(); icon.frame = NSRect(x: 5, y: 5, width: 14, height: 14) }

        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
            NSCursor.closedHand.push()
            onDrag?(.began, 0)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            // Window coordinates grow upward; the list is flipped.
            onDrag?(.moved, start.y - event.locationInWindow.y)
        }
        override func mouseUp(with event: NSEvent) {
            guard start != nil else { return }
            start = nil
            NSCursor.pop()
            onDrag?(.ended, 0)
        }
    }

    final class RouteRow: DSView {
        static let height: CGFloat = 8 + 16 + 16.5 + 8
        private let label = LabelView("", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.foreground))
        private let chip = InUseChip()
        private let address = LabelView("", font: DSFont.ui(11), color: Themed.color(\.mutedForeground))
        let grip = GripHandle()
        let remove = ButtonView(nil, icon: .x, variant: .ghostMuted, size: .iconXs)
        var isDragging = false {
            didSet {
                layer?.backgroundColor = isDragging ? Themed.color(\.background).cgColor(in: self) : nil
                layer?.cornerRadius = 6
                layer?.shadowOpacity = isDragging ? 0.12 : 0
                layer?.shadowRadius = 6
                layer?.shadowOffset = CGSize(width: 0, height: -2)
            }
        }

        init(_ route: ConnectionsPageModel.Route, removable: Bool, position: Int) {
            super.init(frame: .zero)
            label.text = route.label
            label.lineHeight = 16
            address.text = route.address
            address.lineHeight = 16.5
            address.truncates = true
            chip.isHidden = !route.inUse
            remove.iconSize = 12
            remove.isHidden = !removable
            remove.setAccessibilityLabel("Remove \(route.label) route")
            grip.setAccessibilityLabel("Reorder \(route.label), position \(position)")
            TooltipController.attach(to: remove, text: "Remove route")
            for v in [label, chip, address, grip, remove] as [NSView] { addSubview(v) }
        }

        override func layout() {
            super.layout()
            // `flex items-center gap-2`: text, the grip, the remove button.
            var right = bounds.width
            if !remove.isHidden {
                remove.frame = NSRect(x: right - 24, y: (bounds.height - 24) / 2, width: 24, height: 24)
                right -= 24 + 8
            }
            grip.frame = NSRect(x: right - 24, y: (bounds.height - 24) / 2, width: 24, height: 24)
            right -= 24 + 8
            let lw = min(ceil(label.textWidth) + 1, right)
            label.frame = NSRect(x: 0, y: 8, width: lw, height: 16)
            let cs = chip.intrinsicContentSize
            chip.frame = NSRect(x: lw + 6, y: 8 + (16 - cs.height) / 2, width: cs.width, height: cs.height)
            address.frame = NSRect(x: 0, y: 24, width: max(0, right), height: 16.5)
        }
    }

    /// `rounded-sm bg-success/12 px-1 text-2xs text-success-foreground`.
    final class InUseChip: DSView {
        private let text = LabelView("In use", font: DSFont.ui(11), color: Themed.color(\.successForeground))
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            text.lineHeight = 16.5
            layer?.cornerRadius = 4
            addSubview(text)
        }
        override var intrinsicContentSize: NSSize { NSSize(width: ceil(text.textWidth) + 8, height: 16.5) }
        override func layout() { super.layout(); text.frame = NSRect(x: 4, y: 0, width: bounds.width - 8, height: 16.5) }
        override func updateLayer() { layer?.backgroundColor = Themed.color(\.success, 0.12).cgColor(in: self) }
    }
}

