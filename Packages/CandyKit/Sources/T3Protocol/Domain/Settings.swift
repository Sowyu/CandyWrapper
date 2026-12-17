import Foundation

// T3's two settings stores (packages/contracts/src/settings.ts):
// - client settings (`ClientSettingsSchema`, :300-508) live on this device. T3 desktop keeps them in its own
//   settings file through the desktop bridge (apps/web/src/hooks/useSettings.ts:140-176); CandyWrapper keeps
//   them in its defaults. They never go on the wire.
// - server settings (`ServerSettings`, :1116-1450) live in the environment's settings.json. `server.getConfig`
//   and `subscribeServerConfig` `settingsUpdated` send the whole object with defaults filled in;
//   `server.updateSettings {patch}` changes them (docs/protocol.md 9.6).

/// One settings key: what values decode, and the default an absent or invalid value falls back to
/// (`Schema.withDecodingDefault`).
public struct SettingSpec: Sendable {
    public enum Kind: Sendable {
        case bool
        case literals([String])
        case int(ClosedRange<Int>)
        /// A number in range, or null (`Schema.NullOr`).
        case nullableNumber(ClosedRange<Double>)
        case string(maxLength: Int)
        /// A nested value the client passes through (objects, model selections).
        case any
    }

    public let kind: Kind
    public let defaultValue: JSONValue

    public init(_ kind: Kind, _ defaultValue: JSONValue) { self.kind = kind; self.defaultValue = defaultValue }

    public func accepts(_ value: JSONValue) -> Bool {
        switch (kind, value) {
        case (.bool, .bool): true
        case (.literals(let allowed), .string(let s)): allowed.contains(s)
        case (.int(let range), _): value.intValue.map(range.contains) ?? false
        case (.nullableNumber, .null): true
        case (.nullableNumber(let range), .number(let n)): range.contains(n)
        case (.string(let max), .string(let s)): s.count <= max
        case (.any, _): true
        default: false
        }
    }
}

/// The client settings this app reads and writes, by T3's key names.
public struct ClientSettings: Equatable, Sendable {
    public private(set) var values: [String: JSONValue]

    public static let fields: [String: SettingSpec] = [
        "notificationMode": SettingSpec(.literals(["off", "notifications", "sound", "notifications-and-sound"]), .string("off")),
        "inAppNotificationsEnabled": SettingSpec(.bool, .bool(false)),
        "diffColorScheme": SettingSpec(.literals(["red-green", "blue-orange"]), .string("red-green")),
        "effortDisplay": SettingSpec(.literals(["label", "bars"]), .string("label")),
        "chatWidth": SettingSpec(.literals(["comfortable", "wide", "full"]), .string("comfortable")),
        // 5258 contracts settings.ts:356, :425 (#41120 family): how wide inline HTML previews may grow.
        "htmlPreviewWidth": SettingSpec(.literals(["chat", "wide", "full"]), .string("chat")),
        "appearanceContrast": SettingSpec(.int(50...200), .number(100)),
        "panelAnimationDurationMs": SettingSpec(.int(0...400), .number(0)),
        "confirmQuit": SettingSpec(.literals(["direct", "hold", "double-click"]), .string("hold")),
        "confirmThreadArchive": SettingSpec(.bool, .bool(false)),
        "confirmThreadDelete": SettingSpec(.bool, .bool(true)),
        "confirmTerminalClose": SettingSpec(.bool, .bool(true)),  // 4928 settings.ts:472
        "language": SettingSpec(.string(maxLength: 32), .string("en")),  // 4928 settings.ts:585
        "confirmThreadUnpin": SettingSpec(.bool, .bool(false)),
        "diffFilesCollapsed": SettingSpec(.bool, .bool(true)),
        "diffIgnoreWhitespace": SettingSpec(.bool, .bool(true)),
        "diffLayout": SettingSpec(.literals(["stacked", "split"]), .string("stacked")),
        "environmentIdentificationMode": SettingSpec(.literals(["artwork", "nightly-artwork", "dev-artwork", "pill", "none"]), .string("artwork")),
        "glassOpacity": SettingSpec(.int(10...100), .number(80)),
        "ditherBackgroundDim": SettingSpec(.int(0...90), .number(35)),  // CandyWrapper only: Redesign's dim over the art in threads  // T3 stops at 40 (settings.ts:94); CandyWrapper goes to 10, the value stays local
        "redesignReadingWidth": SettingSpec(.int(520...1100), .number(864)),  // CandyWrapper only: Redesign's "Reading width", the thread column's maximum under Comfortable
        "redesignTextDim": SettingSpec(.int(0...100), .number(70)),  // CandyWrapper only: Redesign's "Dim behind text" for Picture and Flower; Blur keeps ditherBackgroundDim
        "ignoreReduceTransparency": SettingSpec(.bool, .bool(false)),  // CandyWrapper only: Redesign ignores macOS's Reduce Transparency
        "ditherAccent": SettingSpec(.string(maxLength: 32), .string("teal")),  // CandyWrapper only: Redesign's accent, a DitherAccent id
        "redesignBackground": SettingSpec(.literals(["dither", "blur", "gradient", "flower"]), .string("dither")),  // CandyWrapper only: Redesign's background before 2026-11-27, read by nothing since Gradient became the only one. It and the Picture, Blur and Flower keys around it stay so saved files load and keep their values
        "redesignProjectAvatars": SettingSpec(.literals(["sprites", "letters"]), .string("sprites")),  // CandyWrapper only: Redesign's generated project and account avatars, pixel sprites or T3's letters
        "redesignGradientAnimate": SettingSpec(.bool, .bool(true)),  // CandyWrapper only: Redesign's Gradient background moves ("Animate background")
        "redesignThreadFlower": SettingSpec(.literals(["large", "small"]), .string("large")),  // CandyWrapper only: Redesign's Flower on a thread, the whole lotus beside the column or the smaller one from before (LotusArt.ThreadLook)
        "redesignTintFromPicture": SettingSpec(.bool, .bool(true)),  // CandyWrapper only: Redesign's surfaces lean toward the picture's color
        "redesignInsetPanel": SettingSpec(.bool, .bool(true)),  // CandyWrapper only: Redesign's content as one rounded card inset from the window, with a top row in place of the floating header pills
        "redesignInk": SettingSpec(.literals(["auto", "accent", "custom"]), .string("auto")),  // CandyWrapper only: where Redesign's Picture takes its two inks
        "redesignDotSize": SettingSpec(.literals(["fine", "medium", "coarse"]), .string("medium")),  // CandyWrapper only: the size of Redesign's Picture dots
        "redesignInkColor": SettingSpec(.string(maxLength: 9), .string("#86cdff")),  // CandyWrapper only: Picture's light ink when Ink is Custom, #rrggbb
        "redesignSidebarRows": SettingSpec(.literals(["two", "one"]), .string("two")),  // CandyWrapper only: Redesign's sidebar thread rows on two lines or one
        "redesignStackedPicker":SettingSpec(.bool, .bool(false)),  // CandyWrapper only: Redesign's docked model picker as one column; off shows a details pane
        "redesignPickerAccount": SettingSpec(.bool, .bool(false)),  // CandyWrapper only: Redesign's account and limits card in the model picker
        "redesignSubagentsPanel": SettingSpec(.bool, .bool(true)),  // CandyWrapper only: Redesign opens the Subagents panel when a subagent starts ("Open subagents on the side")
        "redesignLegacyCompactSend": SettingSpec(.bool, .bool(false)),  // CandyWrapper only: Redesign's old Compact and send split button in place of the Compact toggle
        "redesignPickerPaneWidth": SettingSpec(.nullableNumber(120...800), .null),  // CandyWrapper only: the width dragged on Redesign's model details pane; null is the default
        "appIcon": SettingSpec(.literals(["sticker", "pink", "grape", "mint", "lemon", "orange", "classic"]), .string("sticker")),  // CandyWrapper only: the Dock icon (AppIconChoice)
        "appIconAppearance": SettingSpec(.literals(["auto", "light", "dark"]), .string("auto")),  // CandyWrapper only: the Dock icon's light or dark variant (AppIconChoice)
        "fontSizeInterface": SettingSpec(.int(12...20), .number(16)),
        "fontSizePrompt": SettingSpec(.int(12...20), .number(14)),
        "fontSizeCode": SettingSpec(.int(10...18), .number(13)),
        "fontSizeTerminal": SettingSpec(.int(8...20), .number(12)),
        "fontFamilyCode": SettingSpec(.string(maxLength: 200), .string("")),
        "fontFamilyComposer": SettingSpec(.string(maxLength: 200), .string("")),
        "fontFamilySans": SettingSpec(.string(maxLength: 200), .string("")),
        "fontFamilyTerminal": SettingSpec(.string(maxLength: 200), .string("")),
        "fontSmoothing": SettingSpec(.bool, .bool(true)),
        "persistComposerContextStrip": SettingSpec(.bool, .bool(false)),
        "planModeEnabled": SettingSpec(.bool, .bool(false)),
        "contextWindowMeterEnabled": SettingSpec(.bool, .bool(false)),
        "composerRichTextEnabled": SettingSpec(.bool, .bool(true)),
        "sendShortcut": SettingSpec(.literals(["enter", "mod-enter-multiline", "mod-enter"]), .string("enter")),
        "followUpBehavior": SettingSpec(.literals(["queue", "steer"]), .string("steer")),
        // 5258 contracts settings.ts:322-324, :542 (#39515): where a click opens a subagent or side chat.
        "sideThreadOpenTarget": SettingSpec(.literals(["panel", "main"]), .string("panel")),
        "proactivePanelsEnabled": SettingSpec(.bool, .bool(false)),
        "showSkillsInSlashMenu": SettingSpec(.bool, .bool(true)),
        "boringSidebarEnabled": SettingSpec(.bool, .bool(false)),
        // #26463 (contracts settings.ts at 4928): folder threads on two lines in the boring sidebar.
        "boringSidebarMultilineRows": SettingSpec(.bool, .bool(false)),
        // 6316 Labs (contracts/settings.ts:542, :574, :607): the one-time warning (#54902), thread pop-out windows and
        // the group color background. Per device, all off.
        "labsWarningAccepted": SettingSpec(.bool, .bool(false)),
        "threadPopoutWindowsEnabled": SettingSpec(.bool, .bool(false)),
        "sidebarThreadGroupTint": SettingSpec(.bool, .bool(false)),
        // Settings > Chat > Resize image attachments (6316 hooks/useResizeImageAttachments.ts, #52130): T3 keeps it in
        // local storage, `t3code.resizeImageAttachments`, default on. Per device here too.
        "resizeImageAttachments": SettingSpec(.bool, .bool(true)),
        // 6316 contracts/settings.ts:447 (#49835): usage limit bars count up from 0% used instead of down.
        "usageLimitsShowUsed": SettingSpec(.bool, .bool(false)),
        // 6316 hooks/useHiddenNavigationEntries.ts (#45136): sidebar links hidden on this device,
        // of `pullRequests`, `issues` and `usage`.
        "hiddenNavigationEntries": SettingSpec(.any, .array([])),
        // 6316 contracts/settings.ts (#54974), MessagesTimeline.tsx:505: open a thread with the last message you
        // sent at the top instead of at the end.
        "openThreadsAtLastUserMessage": SettingSpec(.bool, .bool(false)),
        // T3 3814 packages/contracts/src/settings.ts:476: absent preferences use the new default.
        "sidebarWorkingShelfEnabled": SettingSpec(.bool, .bool(true)),
        "sidebarProjectGroupingMode": SettingSpec(.literals(["repository", "repository_path", "separate"]), .string("repository")),
        "sidebarProjectGroupingOverrides": SettingSpec(.any, .object([:])),
        // The thread details card's items (4928 settings.ts:541-547, #26904): only choices that differ from
        // the default, and the retired Labs flag that still defaults Usage and Context.
        "threadDetailsItems": SettingSpec(.any, .object([:])),
        "threadDetailsUsageEnabled": SettingSpec(.bool, .bool(false)),
        // 6360 contracts/settings.ts:596-598 (314b013673): the card's block ids, top first; [] is the default order.
        "threadDetailsOrder": SettingSpec(.any, .array([])),
        // 6316 contracts/settings.ts:599-605 (#42576): sidebar thread row items per line, {} for the default, and when
        // it last changed here or by an agent (T3Store SidebarRowLayouts).
        "sidebarRowLayout": SettingSpec(.any, .object([:])),
        "sidebarRowLayoutSetAt": SettingSpec(.string(maxLength: 256), .string("")),
        "sidebarProjectSortOrder": SettingSpec(.literals(["updated_at", "created_at", "manual"]), .string("manual")),  // T3 defaults to updated_at (settings.ts:59); CandyWrapper keeps sections where the user put them
        "sidebarThreadSortOrder": SettingSpec(.literals(["updated_at", "created_at"]), .string("updated_at")),
        "sidebarThreadPreviewCount": SettingSpec(.int(1...15), .number(6)),
        "timestampFormat": SettingSpec(.literals(["locale", "12-hour", "24-hour"]), .string("locale")),
        "wordWrap": SettingSpec(.bool, .bool(true)),
        // Opt-in TeX typesetting in messages (settings.ts:475-477, T3 #18735).
        "mathRenderingEnabled": SettingSpec(.bool, .bool(false)),
        // Tool calls in chat (settings.ts:352-353, 534-536 at 4928, #30000).
        // Leads the window title with the open thread's status (4928 settings.ts:540, #34697).
        "screenReaderWindowTitle": SettingSpec(.bool, .bool(false)),
        "toolCallVisibility": SettingSpec(.literals(["showAll", "hideSuccessful", "hideAll", "zen"]), .string("showAll")),
        // Settings > SnapShots (settings.ts:493-505).
        "onboardingCompletedAt": SettingSpec(.any, .null),
        "snapShotEnabled": SettingSpec(.bool, .bool(false)),
        "snapShotIncludeAccessibility": SettingSpec(.bool, .bool(true)),
        "snapShotShortcut": SettingSpec(.any, .object(["kind": .string("both-shift-keys")])),
        // 6316 contracts/readAloud.ts:24-62; `ReadAloudSettings` reads it.
        "readAloud": SettingSpec(.any, ReadAloudSettings().encoded),
        // Dictation (6316 contracts settings.ts:624-643).
        "voiceShortcutMode": SettingSpec(.literals(["auto", "hold", "toggle"]), .string("auto")),
        "voiceMicrophones": SettingSpec(.any, .array([])),
        "voiceMicrophone": SettingSpec(.string(maxLength: 512), .string("")),  // legacy single choice, settings.ts:625
        "speechLanguage": SettingSpec(.string(maxLength: 16), .string("auto")),
        "speechTranslateToEnglish": SettingSpec(.bool, .bool(false)),
        "speechCustomWords": SettingSpec(.any, .array([])),
        "speechSilenceFiltering": SettingSpec(.bool, .bool(true)),
        "speechStreaming": SettingSpec(.bool, .bool(true)),
        "speechRemoveFillerWords": SettingSpec(.bool, .bool(true)),
        "speechPostProcessingPrompt": SettingSpec(.any, .object(["mode": .string("default"), "customInstructions": .string("")])),
        "speechCorrectionWord": SettingSpec(.string(maxLength: 50), .string("")),
        // T3 keeps these three device grants in their own localStorage keys (apps/web/src/speech/voiceConsent.ts:14-16):
        // where audio goes (`{id, destination}`, "off", or null before the first choice), the cleanup grant id, and
        // the Raw audio choice (null, true or false). CandyWrapper keeps them with the client settings, on this Mac only.
        "voiceAudioGrant": SettingSpec(.any, .null),
        "voiceCleanupGrant": SettingSpec(.any, .null),
        "voiceRawAudio": SettingSpec(.any, .null),
        "snapShotPlaySound": SettingSpec(.bool, .bool(true)),
        "snapShotSound": SettingSpec(.literals(["soft-pop", "camera-shutter"]), .string("soft-pop")),
        "snapShotFlash": SettingSpec(.bool, .bool(true)),
        "snapShotAnimations": SettingSpec(.bool, .bool(true)),
        // Settings > Integrations > Browser (settings.ts:319-364).
        "browserProfiles": SettingSpec(.any, .array([])),
        "browserDefaultProfileId": SettingSpec(.string(maxLength: 64), .string("default")),
        "browserDefaultViewport": SettingSpec(.any, .object(["_tag": .string("fill")])),
        "pullRequestLinksOpenInApp": SettingSpec(.bool, .bool(true)),
        "browserDefaultZoomFactor": SettingSpec(.any, .number(1)),
        "browserDefaultAppearance": SettingSpec(.literals(["system", "light", "dark"]), .string("system")),
        "browserRecordingFrameRate": SettingSpec(.any, .number(30)),
        "browserRecordingShowKeyPresses": SettingSpec(.bool, .bool(false)),
        "browserRecordingShowMousePresses": SettingSpec(.bool, .bool(false)),
        "browserLinkTarget": SettingSpec(.literals(["system", "app"]), .string("system")),
        "browserAutoShowFloatingPreview": SettingSpec(.bool, .bool(true)),
        "browserSearchEngine": SettingSpec(.literals(["duckduckgo", "google", "bing", "brave", "kagi", "ecosia", "custom"]), .string("duckduckgo")),
        "browserCustomSearchUrl": SettingSpec(.string(maxLength: 2048), .string("")),
        // Settings > Providers: favorites, visibility and order per instance (client settings).
        "providerModelPreferences": SettingSpec(.any, .object([:])),
        // Settings > Connections > Load balancing (contracts settings.ts:289-310): stored per client.
        "loadBalancingEnabled": SettingSpec(.bool, .bool(false)),
        "loadBalancingWeights": SettingSpec(.any, .object([:])),
        // CandyWrapper only: the menu bar item (Capy's `tray.enabled`, default on), the value stays local.
        "menuBarItemEnabled": SettingSpec(.bool, .bool(true)),
        // CandyWrapper only: Force Touch trackpad taps on rail ticks, divider limits, zoom levels and drop slots (Haptics).
        "trackpadHaptics": SettingSpec(.bool, .bool(true)),
        // CandyWrapper only: the model Rewrite title runs on, {instanceId, model}; empty uses DeeperRename.model(for:).
        "titleRewriteModel": SettingSpec(.any, .object([:])),
        // CandyWrapper only: Rewrite title's model options, [{id, value}]; empty uses DeeperRename.defaultOptions.
        "titleRewriteOptions": SettingSpec(.any, .array([])),
        // CandyWrapper only: how the message rail ticks as the pointer moves along it (MessageRailHaptic).
        "messageRailHaptic": SettingSpec(.literals(["off", "light", "medium", "strong"]), .string("light")),
        // CandyWrapper only: when the in-app tooltips open (Tooltips.mode).
        "tooltips": SettingSpec(.literals(["on", "delayed", "off"]), .string("on")),
    ]

    public static let defaults = ClientSettings(values: fields.mapValues(\.defaultValue))

    private init(values: [String: JSONValue]) { self.values = values }

    /// Decodes a stored document: a missing or invalid key takes its default, unknown keys drop
    /// (`Schema.decodeSync(ClientSettingsSchema)`). `confirmQuit` also accepts the old boolean.
    public init(decoding json: JSONValue?) {
        var values: [String: JSONValue] = [:]
        for (key, spec) in Self.fields {
            var stored = json?[key]
            if key == "confirmQuit", case .bool(let on)? = stored { stored = .string(on ? "hold" : "direct") }
            if let number = stored?.doubleValue, number.isFinite {
                switch (key, spec.kind) {
                case ("redesignReadingWidth", .int(let range)), ("redesignTextDim", .int(let range)):
                    stored = .number(min(Double(range.upperBound), max(Double(range.lowerBound), number)))
                case ("redesignPickerPaneWidth", .nullableNumber(let range)):
                    stored = .number(min(range.upperBound, max(range.lowerBound, number)))
                default: break
                }
            }
            values[key] = stored.flatMap { spec.accepts($0) ? $0 : nil } ?? spec.defaultValue
        }
        self.values = values
    }

    public var encoded: JSONValue { .object(values) }

    /// Applies a patch; invalid values and unknown keys are ignored. Returns the keys that changed.
    @discardableResult
    public mutating func apply(_ patch: [String: JSONValue]) -> Set<String> {
        var changed: Set<String> = []
        for (key, value) in patch {
            guard let spec = Self.fields[key], spec.accepts(value), values[key] != value else { continue }
            values[key] = value
            changed.insert(key)
        }
        return changed
    }

    public subscript(key: String) -> JSONValue { values[key] ?? Self.fields[key]?.defaultValue ?? .null }
    public func bool(_ key: String) -> Bool { self[key].boolValue ?? false }
    public func string(_ key: String) -> String { self[key].stringValue ?? "" }
    public func int(_ key: String) -> Int { self[key].intValue ?? 0 }
    public func isDefault(_ key: String) -> Bool { self[key] == Self.fields[key]?.defaultValue }
}

/// Server settings as the server sent them, with `ServerSettings` defaults for the keys this client reads.
public struct ServerSettingsValues: Equatable, Sendable {
    public var raw: [String: JSONValue]

    /// `DEFAULT_SERVER_SETTINGS` for the keys the General page shows (settings.ts:1116-1450).
    public static let fields: [String: SettingSpec] = [
        "responseStreamingMode": SettingSpec(.literals(["turn", "paragraph"]), .string("paragraph")),
        "enableProviderUpdateChecks": SettingSpec(.bool, .bool(true)),
        "continueThreadsAfterServerUpdate": SettingSpec(.bool, .bool(true)),
        // 6316 contracts/settings.ts:1502 (#55152): Providers > Advanced, the server updates idle provider CLIs.
        "autoUpdateProviders": SettingSpec(.bool, .bool(false)),
        // 6316 contracts/settings.ts:1661-1667: a row layout an agent set, which each client adopts once. 5258 has neither.
        "defaultSidebarRowLayout": SettingSpec(.any, .object([:])),
        "defaultSidebarRowLayoutSetAt": SettingSpec(.string(maxLength: 64), .string("")),
        "sidebarAutoSettleAfterDays": SettingSpec(.nullableNumber(1...90), .number(7)), // 7 since T3 4928 #32325 (contracts/settings.ts)
        "snoozePresets": SettingSpec(.any, .array(SnoozePresetSetting.defaults.map(\.json))),
        "snoozeLimitedThreads": SettingSpec(.bool, .bool(false)),
        "autoResumeLimitedThreads": SettingSpec(.bool, .bool(false)),
        "sidebarAutoSettleKeepPullRequests": SettingSpec(.bool, .bool(false)),
        "sidebarAutoSettleOnMerge": SettingSpec(.bool, .bool(true)),
        // A boolean, or the mode string a server from d13fc84670 kept there (settings.ts:1163-1166).
        "compactIdleThreads": SettingSpec(.any, .bool(false)),
        // Settings > Beta's Guest links (settings.ts:1166 at 3669); servers before 3669 don't send it.
        "guestSharingEnabled": SettingSpec(.bool, .bool(false)),
        // Settings > Beta's Linked environments (settings.ts:1209 at 3814); servers before 3814 don't send it, and 6316
        // dropped it: links are always on there (#52140, PeerLinks.offered).
        "linkedEnvironmentsEnabled": SettingSpec(.bool, .bool(false)),
        "backgroundActivity": SettingSpec(.any, BackgroundActivity.defaultSettings),
        "backgroundActivityProfile": SettingSpec(.literals(["balanced", "performance", "battery-saver"]), .string("balanced")),
        "automaticGitFetchInterval": SettingSpec(.any, .number(30_000)),
        "providerHealthRefreshInterval": SettingSpec(.any, .number(300_000)),
        "newWorktreesStartFromOrigin": SettingSpec(.bool, .bool(true)),
        "addProjectBaseDirectory": SettingSpec(.string(maxLength: 4096), .string("")),
        // 6316 settings.ts:1684 and 1507.
        "ghqCloneLayout": SettingSpec(.bool, .bool(false)),
        "keepAwakeWhileAgentsWork": SettingSpec(.bool, .bool(true)),
        "defaultRuntimeMode": SettingSpec(.literals(["approval-required", "auto-accept-edits", "auto", "full-access"]), .string("full-access")),
        // `OmittedWhenNull`: absent on the wire means null (inherit t3.json, then local).
        "defaultThreadEnvMode": SettingSpec(.any, .null),
        "worktreeSubmodules": SettingSpec(.any, .null),
        "defaultModelSelection": SettingSpec(.any, .null),
        "fallbackModelSelection": SettingSpec(.any, .null),  // 4928 settings.ts, #26164
        // 4928 settings.ts, #28047. The server default is true since 6316 (#55495), but a server that omits the key reads
        // as off (`ServerSettingsFullWire`, 6316 contracts/settings.ts:1770-1777); Threads' reset writes true.
        "promptSuggestionsEnabled": SettingSpec(.bool, .bool(false)),
        // 5258 settings.ts:1390-1394, :1535-1539: Labs > Workflows and its skipped-runs history (e414cfd4be, c6162da7ec).
        "workflowsEnabled": SettingSpec(.bool, .bool(false)),
        "workflowSkippedRunsKept": SettingSpec(.int(0...10_000), .number(500)),
        // 6316 Labs (contracts/settings.ts:1490, :1577, :1608, :1618-1622), all off. Servers before 6316 don't store them,
        // so each row waits for one that does.
        "threadGroupsEnabled": SettingSpec(.bool, .bool(false)),
        "backgroundCompactionEnabled": SettingSpec(.bool, .bool(false)),
        "mcpGatewayEnabled": SettingSpec(.bool, .bool(false)),
        "simlockDeviceHostsEnabled": SettingSpec(.bool, .bool(false)),
        "fastWorktreeCheckout": SettingSpec(.bool, .bool(false)),
        // 5258 contracts settings.ts:1172, :1431-1433: `{mode: "off" | "on-request" | "auto"}`, default off.
        "agentFeedback": SettingSpec(.any, .object(["mode": .string("off")])),
        "textGenerationModelSelection": SettingSpec(.any, .object([
            "instanceId": .string("codex"), "model": .string("gpt-6-luna"),
            "options": .array([.object(["id": .string("reasoningEffort"), "value": .string("low")])]),
        ])),
        // Settings > Project, Source Control, Integrations, Storage and Providers (WP7.7b).
        "defaultAutoPull": SettingSpec(.bool, .bool(false)),
        "removeAgentCreditsOnMerge": SettingSpec(.bool, .bool(false)),
        "pullRequestMergeMethod": SettingSpec(.any, .null),
        "branchNamingMode": SettingSpec(.literals(["static", "semantic", "custom"]), .string("static")),
        "branchNamePrefix": SettingSpec(.string(maxLength: 4096), .string("t3")),
        "branchNameInstructions": SettingSpec(.string(maxLength: 65_536), .string("")),
        // Appended to the thread title prompt (settings.ts, 51273020db).
        "threadTitleInstructions": SettingSpec(.string(maxLength: 65_536), .string("")),
        "sourceControlWritingStyle": SettingSpec(.any, .object([
            "mode": .string("repo_conventions"), "customInstructions": .string(""), "followChangeRequestTemplates": .bool(true),
        ])),
        "sourceControlWriterModelSelection": SettingSpec(.any, .null),
        // Voice (6316 contracts settings.ts:1529-1533): the shared dictionary and the cleanup model.
        "speechProjectCustomWords": SettingSpec(.any, .array([])),
        "speechPostProcessingModelSelection": SettingSpec(.any, .null),
        // Review guides, a server beta (settings.ts:1286-1302).
        "reviewGuidesEnabled": SettingSpec(.bool, .bool(false)),
        "reviewGuideModelSelection": SettingSpec(.any, .null),
        "reviewGuideInstructions": SettingSpec(.string(maxLength: 65_536), .string("")),
        "enableAgentBrowserAccess": SettingSpec(.bool, .bool(true)),
        "enableAgentDeviceAccess": SettingSpec(.bool, .bool(false)),
        "enableDeviceSupport": SettingSpec(.bool, .bool(false)),
        "worktreesDirectory": SettingSpec(.string(maxLength: 4096), .string("")),
        "storageCleanup": SettingSpec(.any, .object([
            "worktreeAfterDays": .null, "worktreeSettledAfterDays": .null, "worktreeOnMerge": .bool(false), "worktreeOnDelete": .bool(false), "worktreeUnchanged": .bool(false),
            "browserArtifactsAfterDays": .null, "logsAfterDays": .null,
        ])),
        "worktreeCleanup": SettingSpec(.any, .null),
        "defaultProjectScripts": SettingSpec(.any, .array([])),
        "projectSettingsOverrides": SettingSpec(.any, .object([:])),
        "projectSettingsFolded": SettingSpec(.bool, .bool(false)),
        "providerInstances": SettingSpec(.any, .object([:])),
    ]

    public init(_ json: JSONValue?) { raw = json?.objectValue ?? [:] }

    public subscript(key: String) -> JSONValue {
        if let v = raw[key], Self.fields[key]?.accepts(v) ?? true { return v }
        return Self.fields[key]?.defaultValue ?? .null
    }
    public func bool(_ key: String) -> Bool { self[key].boolValue ?? false }
    public func string(_ key: String) -> String { self[key].stringValue ?? "" }
    /// Differs from `DEFAULT_SERVER_SETTINGS` (the row's reset arrow and "Set on the environment").
    public func isDefault(_ key: String) -> Bool { self[key] == (Self.fields[key]?.defaultValue ?? .null) }
}

/// Idle compaction (contracts settings.ts:638-660,1328-1372). Servers store the mode in `idleCompaction`,
/// in `compactIdleThreads` as a string, or only as the old boolean switch.
extension ServerSettingsValues {
    /// `IDLE_COMPACTION_MODES`.
    public static let idleCompactionModes: [(value: String, label: String)] = [
        ("onReturn", "When you return"), ("beforeCacheExpires", "Before the cache expires (beta)"), ("off", "Never"),
    ]
    /// `INSTANCE_IDLE_COMPACTION_MODES`.
    public static let instanceIdleCompactionModes: [(value: String, label: String)] = [("default", "Use default")] + idleCompactionModes

    private static func idleMode(_ value: JSONValue?) -> String? {
        value?.stringValue.flatMap { s in idleCompactionModes.contains { $0.value == s } ? s : nil }
    }

    /// `globalIdleCompaction`.
    public var globalIdleCompaction: String {
        if let mode = Self.idleMode(raw["idleCompaction"]) { return mode }
        if let mode = Self.idleMode(raw["compactIdleThreads"]) { return mode }
        return raw["compactIdleThreads"]?.boolValue == true ? "beforeCacheExpires" : "onReturn"
    }

    /// `readsIdleCompactionModes`: false for a server from before modes, which cannot store "Never".
    public var readsIdleCompactionModes: Bool {
        Self.idleMode(raw["idleCompaction"]) != nil || Self.idleMode(raw["compactIdleThreads"]) != nil
    }

    /// `idleCompactionPatch`: the mode in the form this server reads.
    public func idleCompactionPatch(_ mode: String) -> [String: JSONValue] {
        if Self.idleMode(raw["idleCompaction"]) != nil { return ["idleCompaction": .string(mode)] }
        if readsIdleCompactionModes { return ["compactIdleThreads": .string(mode)] }
        return ["compactIdleThreads": .bool(mode == "beforeCacheExpires")]
    }

    /// `resolveIdleCompaction`: the Claude instance's override unless it is `default`, else the global mode.
    public func resolveIdleCompaction(instanceId: String) -> String {
        Self.idleMode(raw["providerInstances"]?[instanceId]?["config"]?["idleCompaction"]) ?? globalIdleCompaction
    }
}

extension ServerThreadDefaults {
    /// Servers from 2994 on keep `github` and `bitbucket` under `sourceControlHosts.<kind>` and drop
    /// the old top-level keys (4f63275ac, contracts settings.ts:1304). Each server sends the key
    /// it has with a decoding default, so its presence tells the shapes apart.
    public var usesSourceControlHosts: Bool { raw.objectValue?["sourceControlHosts"] != nil }

    /// One host kind's saved settings, `{hosts, tokens}` for GitHub and `{email, accessToken, apiToken}` for Bitbucket.
    public func sourceControlHost(_ kind: String) -> JSONValue? {
        usesSourceControlHosts ? raw["sourceControlHosts"]?[kind] : raw[kind]
    }

    /// The `server.updateSettings` patch for some of one host kind's fields. 2994 replaces each
    /// patched field and keeps the others (settings.ts:1600-1605), like the old per-kind keys did.
    public func sourceControlHostPatch(_ kind: String, _ fields: [String: JSONValue]) -> JSONValue {
        usesSourceControlHosts ? .object(["sourceControlHosts": .object([kind: .object(fields)])]) : .object([kind: .object(fields)])
    }
}

/// T3's background activity profiles (packages/shared/src/backgroundActivitySettings.ts and
/// apps/web/src/components/settings/SettingsPanels.logic.ts:172-330). Durations are milliseconds,
/// as `Schema.DurationFromMillis` puts them on the wire.
public enum BackgroundActivity {
    public static let profiles = ["balanced", "performance", "battery-saver"]
    public static let defaultSettings: JSONValue = .object(["schemaVersion": .number(1), "profile": .string("balanced"), "overrides": .object([:])])

    public struct Resolved: Equatable, Sendable {
        public var profile: String
        public var automaticGitFetchInterval: Double
        public var providerHealthRefreshInterval: Double
        public var hostPowerMonitorActiveInterval: Double
        public var hostPowerMonitorIdleInterval: Double
        public var idleClientTtl: Double
        public var pauseWhenHostLocked: Bool
        public var pauseWhenHostLowPower: Bool
        public var pauseWhenClientLowPower: Bool
        public var pauseWhenOnBattery: Bool

        static let durationKeys = ["automaticGitFetchInterval", "providerHealthRefreshInterval", "hostPowerMonitorActiveInterval",
                                   "hostPowerMonitorIdleInterval", "idleClientTtl"]
        static let boolKeys = ["pauseWhenHostLocked", "pauseWhenHostLowPower", "pauseWhenClientLowPower", "pauseWhenOnBattery"]

        public var fields: [String: JSONValue] {
            ["automaticGitFetchInterval": .number(automaticGitFetchInterval), "providerHealthRefreshInterval": .number(providerHealthRefreshInterval),
             "hostPowerMonitorActiveInterval": .number(hostPowerMonitorActiveInterval), "hostPowerMonitorIdleInterval": .number(hostPowerMonitorIdleInterval),
             "idleClientTtl": .number(idleClientTtl), "pauseWhenHostLocked": .bool(pauseWhenHostLocked),
             "pauseWhenHostLowPower": .bool(pauseWhenHostLowPower), "pauseWhenClientLowPower": .bool(pauseWhenClientLowPower),
             "pauseWhenOnBattery": .bool(pauseWhenOnBattery)]
        }

        func with(_ overrides: [String: JSONValue]) -> Resolved {
            var r = self
            func d(_ k: String, _ v: Double) -> Double { overrides[k]?.doubleValue ?? v }
            func b(_ k: String, _ v: Bool) -> Bool { overrides[k]?.boolValue ?? v }
            r.automaticGitFetchInterval = d("automaticGitFetchInterval", r.automaticGitFetchInterval)
            r.providerHealthRefreshInterval = d("providerHealthRefreshInterval", r.providerHealthRefreshInterval)
            r.hostPowerMonitorActiveInterval = d("hostPowerMonitorActiveInterval", r.hostPowerMonitorActiveInterval)
            r.hostPowerMonitorIdleInterval = d("hostPowerMonitorIdleInterval", r.hostPowerMonitorIdleInterval)
            r.idleClientTtl = d("idleClientTtl", r.idleClientTtl)
            r.pauseWhenHostLocked = b("pauseWhenHostLocked", r.pauseWhenHostLocked)
            r.pauseWhenHostLowPower = b("pauseWhenHostLowPower", r.pauseWhenHostLowPower)
            r.pauseWhenClientLowPower = b("pauseWhenClientLowPower", r.pauseWhenClientLowPower)
            r.pauseWhenOnBattery = b("pauseWhenOnBattery", r.pauseWhenOnBattery)
            return r
        }

        func sameValues(_ o: Resolved) -> Bool { var a = self; a.profile = o.profile; return a == o }
    }

    /// `PRESET_SETTINGS`.
    public static let presets: [String: Resolved] = [
        "performance": Resolved(profile: "performance", automaticGitFetchInterval: 15_000, providerHealthRefreshInterval: 60_000,
                                hostPowerMonitorActiveInterval: 30_000, hostPowerMonitorIdleInterval: 120_000, idleClientTtl: 45_000,
                                pauseWhenHostLocked: true, pauseWhenHostLowPower: false, pauseWhenClientLowPower: false, pauseWhenOnBattery: false),
        "balanced": Resolved(profile: "balanced", automaticGitFetchInterval: 30_000, providerHealthRefreshInterval: 300_000,
                             hostPowerMonitorActiveInterval: 30_000, hostPowerMonitorIdleInterval: 300_000, idleClientTtl: 45_000,
                             pauseWhenHostLocked: true, pauseWhenHostLowPower: true, pauseWhenClientLowPower: true, pauseWhenOnBattery: false),
        "battery-saver": Resolved(profile: "battery-saver", automaticGitFetchInterval: 0, providerHealthRefreshInterval: 900_000,
                                  hostPowerMonitorActiveInterval: 60_000, hostPowerMonitorIdleInterval: 600_000, idleClientTtl: 45_000,
                                  pauseWhenHostLocked: true, pauseWhenHostLowPower: true, pauseWhenClientLowPower: true, pauseWhenOnBattery: true),
    ]

    static func validProfile(_ s: String?) -> String? { s.flatMap { profiles.contains($0) ? $0 : nil } }

    /// `getBackgroundActivityBaseProfile`.
    public static func baseProfile(_ settings: JSONValue) -> String {
        let profile = settings["profile"]?.stringValue
        if profile == "custom" { return validProfile(settings["baseProfile"]?.stringValue) ?? "balanced" }
        return validProfile(profile) ?? "balanced"
    }

    /// `resolveBackgroundActivitySettings`.
    public static func resolve(_ settings: JSONValue) -> Resolved {
        let base = baseProfile(settings)
        let overrides = settings["profile"]?.stringValue == "custom" ? settings["overrides"]?.objectValue ?? [:] : [:]
        return presets[base]!.with(overrides)
    }

    /// `normalizeBackgroundActivitySettings`: a custom selection that matches a preset collapses to it.
    public static func normalize(_ settings: JSONValue) -> JSONValue {
        guard settings["profile"]?.stringValue == "custom" else {
            return .object(["schemaVersion": .number(1), "profile": .string(validProfile(settings["profile"]?.stringValue) ?? "balanced"), "overrides": .object([:])])
        }
        let resolved = resolve(settings)
        let base = baseProfile(settings)
        for profile in [base, "balanced", "performance", "battery-saver"] where resolved.sameValues(presets[profile]!) {
            return .object(["schemaVersion": .number(1), "profile": .string(profile), "overrides": .object([:])])
        }
        let preset = presets[base]!.fields
        let overrides = resolved.fields.filter { preset[$0.key] != $0.value }
        return .object(["schemaVersion": .number(1), "profile": .string("custom"), "baseProfile": .string(base), "overrides": .object(overrides)])
    }

    /// `resolveServerBackgroundActivitySettings`: the legacy flat fields count while `backgroundActivity` is default.
    public static func resolveServer(_ s: ServerSettingsValues) -> Resolved {
        let ba = s["backgroundActivity"]
        let isDefault = ba["profile"]?.stringValue == "balanced" && ba["baseProfile"] == nil && (ba["overrides"]?.objectValue ?? [:]).isEmpty
        let legacy = validProfile(s.string("backgroundActivityProfile")) ?? "balanced"
        let git = s["automaticGitFetchInterval"].doubleValue ?? 30_000
        let health = s["providerHealthRefreshInterval"].doubleValue ?? 300_000
        let hasLegacy = legacy != "balanced" || git != 30_000 || health != 300_000
        if isDefault && hasLegacy {
            let preset = presets[legacy]!
            var overrides: [String: JSONValue] = [:]
            if git != preset.automaticGitFetchInterval { overrides["automaticGitFetchInterval"] = .number(git) }
            if health != preset.providerHealthRefreshInterval { overrides["providerHealthRefreshInterval"] = .number(health) }
            return resolve(.object(["schemaVersion": .number(1), "profile": .string(overrides.isEmpty ? legacy : "custom"),
                                    "baseProfile": .string(legacy), "overrides": .object(overrides)]))
        }
        return resolve(ba)
    }

    /// `resolveBackgroundActivityProfileOption`: a preset name, or "advanced" for custom intervals.
    public static func profileOption(_ s: ServerSettingsValues) -> String {
        let r = resolveServer(s)
        let normalized = normalize(.object(["schemaVersion": .number(1), "profile": .string("custom"), "baseProfile": .string(r.profile),
                                            "overrides": .object(r.fields)]))
        let profile = normalized["profile"]?.stringValue ?? "balanced"
        return profile == "custom" ? "advanced" : profile
    }

    /// `backgroundActivityProfileSettings`: picking a preset clears the overrides.
    public static func profileSettings(_ profile: String) -> JSONValue {
        .object(["schemaVersion": .number(1), "profile": .string(profile), "overrides": .object([:])])
    }

    /// `backgroundActivitySharedPolicySettings`: a new shared policy that keeps the custom intervals.
    public static func sharedPolicySettings(_ s: ServerSettingsValues, profile: String) -> JSONValue {
        let r = resolveServer(s)
        let normalized = normalize(.object(["schemaVersion": .number(1), "profile": .string("custom"), "baseProfile": .string(r.profile),
                                            "overrides": .object(r.fields)]))
        let overrides = normalized["profile"]?.stringValue == "custom" ? normalized["overrides"] ?? .object([:]) : .object([:])
        return .object(["schemaVersion": .number(1), "profile": .string("custom"), "baseProfile": .string(profile), "overrides": overrides])
    }

    /// `backgroundActivityOverrideSettings`: every resolved value as an override, with `changes` on top.
    public static func overrideSettings(_ s: ServerSettingsValues, _ changes: [String: JSONValue]) -> JSONValue {
        var overrides = resolveServer(s).fields
        // 3814 drops this unused override (contracts/src/settings.ts:924-935). Preserve an
        // older host's explicit value, without adding the removed key to a modern host's patch.
        if s.raw["backgroundActivity"]?["overrides"]?["idleClientTtl"] == nil { overrides["idleClientTtl"] = nil }
        for (k, v) in changes { overrides[k] = v }
        return .object(["schemaVersion": .number(1), "profile": .string("custom"), "baseProfile": .string(baseProfile(s["backgroundActivity"])),
                        "overrides": .object(overrides)])
    }

    /// `hasChangedBackgroundActivitySettings`.
    public static func isChanged(_ s: ServerSettingsValues) -> Bool {
        !s.isDefault("backgroundActivity") || !s.isDefault("backgroundActivityProfile")
            || !s.isDefault("automaticGitFetchInterval") || !s.isDefault("providerHealthRefreshInterval")
    }

    /// `normalizeIntervalSeconds`.
    public static func normalizeIntervalSeconds(_ value: Double?, minimum: Double = 0) -> Double {
        guard let value, value.isFinite else { return minimum }
        return max(minimum, value.rounded())
    }
}
