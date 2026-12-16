# Nightly 6316 diff: settings pages and panels

Research for the catch-up from 5258 to v0.1.17-nightly.20261216.6316. T3 paths are in `~/CandyWrapper-research/t3code-6316`. Swift paths are in this repo. `web/` means `apps/web/src/`, `settings/` means `apps/web/src/components/settings/`, `contracts/` means `packages/contracts/src/`, `FS/` means `Packages/CandyKit/Sources/Features/Settings/`.

## Summary

- 1181 commits in the list. About 45 are features; most of the rest are `fix(web)`, many for file preview formats that CandyWrapper draws natively or not at all.
- T3's settings search grew from 169 to 184 entries: 17 added, 2 removed (Linked environments, and Suggest next prompt moved from Labs to Threads).
- Labs has 12 rows, one of them with a nested row, plus a one-time warning. Counting the nested row, CandyWrapper has 6 of 13 and no warning (S2).
- Break 1: a 6316 server reads no usage history until each agent is allowed. CandyWrapper has no way to allow it (P1).
- Break 2: `linkedEnvironmentsEnabled` is gone, so CandyWrapper would show no linked environments on a 6316 server (S3).
- Headline features: Settings > Tools with MCP servers and gateway (S1), Workflows redesign (P2), usage consent (P1), read aloud (S8), connect every T3 Connect machine by default (S5), multi-tab selection (P3), terminal find and about 50 terminal link fixes (P5, P6).
- Suggested order: S3, P1, S4, S2, S1, P2, P6, B1, S5, P4, S6, then the rest.
- One confirmed bug with the same cause here beyond the breaks: a failed commit forgets excluded files (B1).
- Much of B4 to B17 is not verified in Swift. See "Not checked".

## Settings > Labs, the whole page

Source: `settings/LabsSettingsPanel.tsx`. Titles come from `settings/settingsSearch.ts`. Keys and defaults come from `contracts/settings.ts`. Swift: `FS/BetaSettingsView.swift`.

### The one-time warning (missing)

`LabsSettingsPanel.tsx:48-119`, commit 985671cf74 (#54902).

- Client key `labsWarningAccepted`, boolean, default false (`contracts/settings.ts:542`). Per device.
- While it is false, the page draws the whole list behind the warning: inert, hidden from accessibility, 40% opacity, `blur-xs` (4 px). Over it sits a layer of `bg-background/40` with 16 px side and 40 px top and bottom padding, scrolling when the window is short.
- The card is centred, at most 448 px wide, radius `rounded-2xl`, 1 px border, `dialog-glass` material, 24 px padding. From top: the lucide `flask-conical` icon at 24 px in muted ink; 16 px gap; title `Labs features are not stable` (18 px semibold, tight leading); 8 px gap; two 14 px muted paragraphs 8 px apart:
  - `Everything in Labs is still being built. Features here can change, break, or go away in any update, and some act on your threads and machines.`
  - `Turn on only what you want to try. You can turn any of them off here later.`
- 24 px below, right aligned with an 8 px gap: outline button `Go back` (opens Settings > General) and primary button `I understand` (has focus when the card appears). A narrow window stacks them with `I understand` on top.
- `I understand` writes the key. A failed write shows the error toast `Couldn't save. Try again.`
- If a search result or deep link pointed at one Labs row (`#id`), the page keeps that target and jumps to it after the accept.
- Nothing renders until client settings have loaded, so the card never flashes for someone who accepted.
- One side effect outside the page: the command palette reads `boringSidebarEnabled` only after the accept (`web/components/CommandPalette.tsx:533`).

### Rows in order

One section titled `Beta`. "Server" means the value lives in the environment's server settings and follows the settings scope picker (`serverScoped`). "Device" means a client setting; at a project scope T3 shows it read only (`devicePreference`, which `BetaSettingsView.swift:56-58` already copies).

| # | Title | Control | Key | Default | Where | Visible when | CandyWrapper row | CandyWrapper feature |
|---|---|---|---|---|---|---|---|---|
| 1 | Boring sidebar (group by project) | switch | `boringSidebarEnabled` | false | device | always | yes | yes |
| 1a | Two-line folder rows | switch | `boringSidebarMultilineRows` | false | device | row 1 on | yes, old text | yes |
| 2 | Thread groups | switch | `threadGroupsEnabled` | false | server, environment defaults | always | **no** | **no** (sidebar agent) |
| 3 | Group color background | switch | `sidebarThreadGroupTint` | false | device | always | **no** | **no** (sidebar agent) |
| 4 | Thread pop-out windows | switch | `threadPopoutWindowsEnabled` | false | device | desktop app only | **no** | **no** (sidebar agent) |
| 5 | Guest links | switch, or `Sign in` | `guestSharingEnabled` | false | server, environment defaults | always | yes | yes (`App/Sources/GuestShareController.swift`) |
| 6 | Workflows | switch | `workflowsEnabled` | false | server, environment defaults | always | yes | yes (`App/Sources/WorkflowsPage.swift`) |
| 7 | Skipped runs kept | number field, 96 px | `workflowSkippedRunsKept` | 500, range 0 to 10,000 | server, environment defaults | row 6 on | yes | yes (server prunes) |
| 8 | Background compaction | switch | `backgroundCompactionEnabled` | false | server, environment defaults | always | **no** | server only, nothing to draw |
| 9 | MCP gateway | switch | `mcpGatewayEnabled` | false | server, environment defaults | always | **no** | **no** (item S1) |
| 10 | Simlock device hosts (alpha) | switch | `simlockDeviceHostsEnabled` | false | server, environment defaults | always | **no** | **no** (item S9) |
| 11 | Fast worktree checkout | switch | `fastWorktreeCheckout` | false | server, one environment or all, never project | every connected environment in scope has capability `fastWorktreeCheckout` | **no** | server only, nothing to draw |
| 12 | Agent feedback | select, 160 px | `agentFeedback.mode` | `off` | server, never project | every connected environment in scope has capability `agentFeedback` | yes | yes (hidden for servers CandyWrapper starts, on purpose) |

Gone from Labs since 5258:

- **Linked environments** is always on (#52140, 7eb91c3ad8). Delete the row. See item S3.
- **Suggest next prompt** moved to Settings > Threads and is on by default (#53066, 6c60e210c3). See item S4.

Order in Swift after the port: `[folders, multiline, groups, groupTint, popouts, guest, workflows, skippedRuns, compaction, gateway, simlock, fastCheckout, feedback]`. The "CandyWrapper experiments" section stays below.

### Exact descriptions

1. `Group sidebar threads into project folders. Pinned threads stay on top, and Snoozed and Settled stay below the folders.` (matches Swift)
2. 1a: `Show folder threads on two lines: the title, then the items you place on the sidebar thread card in Appearance.` Swift's default theme still says `In the boring sidebar, show ... then the branch, pull request, and agent.` (`BetaSettingsView.swift:50`). Use T3's new text in both themes once sidebar thread rows exist; until then keep the Redesign line.
3. Thread groups: `In the sidebar, choose Add to group… or Move to group… (under Organize if shown). Forks and agent-started threads join automatically. Subagents stay separate.`
4. Group color background: `Tint a thread group and its threads with the group's icon color.`
5. Pop-out windows: `Open a thread in its own window, from its title or right-click menu.`
6. Guest links, signed in: `Share a thread with a guest who watches it live in a browser and sends messages you approve. Needs T3 Connect: sign in and link this machine in Sharing & access. Turning it off stops every guest link.` Signed out: `Share a thread with a guest who watches it live in a browser and sends messages you approve. Sign in to T3 Connect to use guest links.` with an outline `Sign in` button (matches Swift).
7. Workflows: `Run multi-step workflows from files in the workflows folder of this server's T3 home. Open them from the command palette. While off, nothing in that folder runs; runs wait until it is on again.` (matches)
8. Skipped runs kept: `How many skipped runs each workflow keeps in its history. Older skipped runs are deleted; runs that did something are always kept.` (matches) Reset label `Reset skipped runs kept to default`. Mixed values show placeholder `Mixed`.
9. Background compaction (`packages/client-runtime/src/contractLabels.ts:197`): `Prepare context while the agent works with Codex, Claude, Pi, OpenCode 1.x. For OpenCode 2.3.1+, changes apply the next time T3 Code starts the server. In Codex tests, pauses fell from 7–8 seconds to about 20 ms. Codex requires remote compaction v2 and applies changes on the next turn.`
10. MCP gateway: `Agents reach HTTP MCP servers through T3 Code, which signs them in and keeps the sign-in out of the agent's config. Servers signed in elsewhere sign in again here. Open threads switch over when their agent restarts.`
11. Simlock: `Let the Device panel lease simulators and emulators from your own Simlock pool, added in Devices. An alpha that may change or break. T3 Code never installs Simlock.` `Simlock` links to `https://incubator.callstack.com/simlock/`, `Devices` to Settings > Devices.
12. Fast worktree checkout: `On a Mac, clone new worktrees from a checkout cached in the T3 home folder instead of writing every file. Uses Git’s normal checkout when it can’t. Turning it off deletes the cache.`
13. Agent feedback: options `Off`, `When I ask`, `Automatic`, each with the description Swift already has (`BetaSettingsView.swift:106-110`). Mixed: `The selected machines use different agent feedback modes.`

### What each new feature does

- **Thread groups, group tint, pop-out windows**: the sidebar agent specs them. Pop-outs are desktop only, so CandyWrapper counts as desktop.
- **Background compaction**: the provider harness prepares the compacted context while the turn still runs. The client only flips the flag. No new timeline item found in web code.
- **MCP gateway**: item S1.
- **Simlock hosts**: item S9.
- **Fast worktree checkout**: the macOS server clones a new worktree from a cached checkout (APFS copy on write). The client only flips the flag.

## Settings port list

Ranked. For every item: default themes copy T3's title, description and order; Redesign uses the same rows through `DitherSettingsLayout.swift`, in its own look, so add each new row id to the matching slice there (check `FS/ConcernSettingsView.swift` and `DitherSettingsLayout.swift` for where rows are listed). After the port run `scripts/gen-settings-search.py` against 6316 (it regenerates `SettingsSearchCatalog.generated.swift`) and update the script's hand-written entries. It needs the new flag `mcpGatewayOnly` in `FS/SettingsSearch.swift:12-20`.

### S1 (L): MCP servers in Settings > Tools, and the MCP gateway

- Now: no Tools page, no way to add an MCP server or sign one in from settings. T3 6316 has a new **Tools** page between Providers and Threads in the Agents group (`settings/settingsSearch.ts:144-215`). Commits be12c40832 (#47948), 8532924644 (#47943), a625014164 (#49729), 55a61b78bd (#53674), f19f5594bb (#52997).
- Nav and search show Tools when any environment has `mcpGatewayEnabled`, a non-empty `mcpServers` or `disabledAgentMcpServers`, or a provider reports `mcpStartupFailures` (`settings/useAvailableSettingsSearchItems.ts:30-45`). The sidebar of Settings also shows a warning row `{n} MCP server(s) need(s) attention` that opens Tools for that machine (`settings/SettingsSidebarNav.tsx:470-505`).
- Page sections, in order (`settings/ToolsSettingsPanel.tsx:150-370`):
  1. `Needs attention`: one row per startup failure, `{provider} needs a sign-in` with `Open thread`, or `Failed to start in {provider}`, with sign in, edit, remove or turn off.
  2. `This project's servers` (project scope only), subtitle `Only agents working in this project get these.`
  3. `MCP servers` with an `Add server` button. A table `Server`, `Address or command`, grouped `Signed in`, `Needs sign-in`, `Other servers` (`settings/toolsSettings.logic.ts:60-145`). Row actions: `Sign in`, `Sign out`, `Check again`, edit, remove. Loading `Checking your MCP servers…`, error `Couldn't check your MCP servers` + `Try again`, empty `No MCP servers` / `Add one here, or from the servers your agents use below.`. With the gateway off: a banner and `Open Labs` button (texts at `:586-625`).
  4. `Found in your agents` (`:1180-1400`): servers read from the agents' own configs with `Add` and a switch to turn them off for T3.
  5. A folded section of remembered tool approvals (`codexMcpToolApprovals`) with revoke.
- Row notes: exact strings at `ToolsSettingsPanel.tsx:1010-1060`.
- Add and edit dialog: `settings/McpServerDialog.tsx` (title `Add an MCP server`, name, `Command` or `URL`, arguments one per line, headers or environment variables with a `Secret` toggle, client registration `Automatic` or `Manual` with client ID, secret, issuer, token endpoint). Validation strings at `:450-480`.
- Wire: RPCs `mcpGateway.servers` `{projectId?}` → `{enabled, servers[{name, summary, unavailable?: "turned-off"|"labs-off"|"runs-locally"|"insecure-address", icon?, signIn: "signed-in"|"signed-out"|"no-sign-in"|"unreachable"}], projectId?}`, `mcpGateway.serverIcons`, `mcpGateway.signIn.start` `{server, projectId?}` → `{authorizationUrl}`, `mcpGateway.signIn.complete` `{server, projectId?, callbackUrl}`, `mcpGateway.signOut` `{server, projectId?, removingFrom?}` (`contracts/rpc.ts:571-575`, `contracts/provider.ts:93-165`). Server settings `mcpServers` (record name → `{enabled, transport: {type:"stdio", command, args, env[]} | {type:"http", url, headers[], oauth?}}`), patch value `null` removes; `disabledAgentMcpServers` (patch `setAgentMcpServerOff {name, off}`), `removeProjectMcpServer {projectId, name}`, `codexMcpToolApprovals` (`contracts/agentTools.ts:35-130`). Secrets come back empty with `valueRedacted`; send that back to keep them.
- Sign-in dialog (`chat/McpSignInDialog.tsx:95-180`): `Sign in to {server}`, `Approve access in your browser. It then opens a page that may not load: copy that page's address and paste it here.`, `Open sign-in page`, `Copy link`, field `Address of the page your browser opened`, `Finish sign-in`.
- Chat side (hand to the thread agent if not covered): the sign-in notice is now a card (`chat/McpSignInCard.tsx`) and an agent's own server gets `Turn off` (`chat/McpSignInAction.tsx`). CandyWrapper already has `McpSignInRPC` (`T3Protocol/Domain/ServerProviders.swift:637`).
- Port in two steps: the Labs switch plus a read and sign-in Tools page first, then add, edit and import.
- Test: reducer tests for grouping and notes from `toolsSettings.logic.ts`; a snapshot per state; end to end against a 6316 sandbox with a fake HTTP MCP server inside the sandbox folder.

### S2 (S): Labs rows and the warning

- Add rows 2, 3, 4, 8, 9, 10, 11 and the warning card from the table above; fix row 1a's text. Rows 2 to 4 ship with their features (sidebar agent). Rows 8 and 11 are settings-only and complete on their own.
- Keys to add in `T3Protocol/Domain/Settings.swift`: server `backgroundCompactionEnabled`, `mcpGatewayEnabled`, `threadGroupsEnabled`, `fastWorktreeCheckout`, `simlockDeviceHostsEnabled` (all bool false); client `labsWarningAccepted`, `sidebarThreadGroupTint`, `threadPopoutWindowsEnabled` (bool false).
- Hide each server row until the scope's servers store the key (`scope.allStore`, as the other rows do). Row 11 also hides on project scope and needs `scope.allSupport("fastWorktreeCheckout")`; set `hasFastWorktreeCheckoutEnvironment` in `App/Sources/SettingsPages.swift:390-407`, which never sets it today.
- Redesign: the same card as its own dialog style over the Labs rows; keep "CandyWrapper experiments" outside the warning's scope if that is simple, else inside.
- Test: snapshot of the card; unit test that the key defaults false and that `I understand` writes it.

### S3 (S): Linked environments is always on

- #52140 (7eb91c3ad8). The setting `linkedEnvironmentsEnabled` is gone. Servers now refuse only when a managed policy denies `linkedEnvironments`.
- Break: `T3Protocol/Domain/PeerLink.swift:77` offers links only when `settings["linkedEnvironmentsEnabled"] == true`. A 6316 server has no such key, so Connections shows no links at all. Offer them when the server has capability `peerLinks` and either lacks the key (new) or has it true (5258).
- Remove the Labs row (`BetaSettingsView.swift:79-87`) for servers that don't store the key, the text in `LinkedEnvironmentsViews` and the map line `turn on Linked environments in its Labs settings`, and drop `linked-environments-beta` from search. The `linked-environments` search entry stays on Environments.
- Test: update `Tests/T3ProtocolTests/PeerLinkTests.swift:20-52`.

### S4 (S): Suggest next prompt moved to Threads and is on by default

- #53066 (6c60e210c3), #55495. Row id `prompt-suggestions`, Settings > Threads, after the title rows (`settings/SettingsPanels.tsx:1915-1955`, placed at `:2405`).
- Text: `Show a predicted next message in the empty composer after a turn, for providers that support it. Tab uses it on web and desktop, Space on mobile. Each is an extra cached request on your plan. Open threads may need a restart to pick up a change.` Reset button label `Reset suggest next prompt to default`, default **true**.
- CandyWrapper: move from `BetaSettingsView.swift:88-96`, change the default in `Settings.swift:252` to true for servers that send no value (a 5258 server stores false as its default and keeps sending it). Also check `App/Sources/ComposerController.swift:3118-3120`, which uses the key's presence to prove the method exists.

### S5 (M): connect to every machine on your T3 Connect account

- #49797 (6ae7dc6141). T3 saves every compatible machine the account lists, without a click, as soon as discovery lists (`packages/client-runtime/src/connection/layer.ts`, `adoptDiscoveredEnvironments`). It skips machines already saved (no second route), incompatible ones, and ones removed on this device. Signing out forgets the removed list, so the next sign-in adds all again (`connection/registry.ts:597-670`).
- CandyWrapper: a machine joins only through `add(_:)` (`App/Sources/T3ConnectController.swift:340`). Missing. Adopt from the listing after `refreshMachines()` (`:314`) and keep a per-device removed set.
- Cost: more sockets and relay connections for a user with many machines. Zero idle CPU still holds if the existing reconnect backoff does. Ask the user before turning this on by default if their account lists dead machines.
- Test: `--fake-t3-connect` with two listed machines; remove one; relist; sign out and in.
- Related, not specced here: direct pairing over T3 Connect (#51174, capability `sessionKeyPairing`, `bindToSessionKey`) belongs to the wire agent.

### S6 (M): new rows on General, Chat, Appearance, Providers

| Row | Page, T3 location | Exact values | CandyWrapper |
|---|---|---|---|
| Navigation entries | General, `settings/SidebarNavigationSettings.tsx:25-100` (#45136) | menu of checkboxes `Pull requests`, `Issues`, `Usage`; button `{n} of 3 on`; `Choose which links appear in the sidebar. Settings always stays visible. Saved on this device.`; reset `Show all navigation entries`; device, key `t3code.hiddenNavigationEntries` (list of `pullRequests`, `issues`, `usage`) | missing row and feature (sidebar links) |
| Show usage consumed | General > Display, `SettingsPanels.tsx:1155-1185` (#49835) | `Fill usage limit bars from 0% to 100% used instead of draining the remaining allowance.`; client `usageLimitsShowUsed`, false | missing; also flips every usage limit bar, see U1 |
| Open subagents, pull requests, and changes panels proactively | General, `:1887-1910` | `Open active subagents and linked pull requests first. Otherwise, open Changes for edits to at least 3 files or 50 lines.` | rename at `FS/GeneralSettingsView.swift:305`; subagents panel is the thread agent's |
| Resize image attachments | Chat, `:1360-1390` (#52130) | `Scale attached images to at most 2000px on the longest edge. Turn off to keep original dimensions up to 10 MB; some providers reject oversized images in long threads. Saved on this device.`; device, default true | resize exists (`Features/Composer/ComposerAttachments.swift:339-343`), toggle missing |
| Open threads at your last message | Chat, new section `Opening threads` after `Subagents and side chats`, `:1516-1545` (#54974) | `Show your last message at the top with the reply below it, instead of jumping to the end.`; client `openThreadsAtLastUserMessage`, false | missing row and feature (thread agent) |
| Sync minimap to system audio | Appearance, `AppearanceSettingsPanel.tsx:400-418` (#55355), desktop only | `When the minimap is in view, automatically follow all audio on this device, including calls and alerts. Screen access is required to start. Video stops immediately. Audio stays on this device and is never saved.` | recommend not porting: it captures system audio and animates, against the idle budget. Ask the user |
| Sidebar thread rows | Appearance, `settings/SidebarRowLayoutRow.tsx` (#42576, #45791) | row with `Customize` button; dialog `Sidebar thread rows`, `Choose what each thread row shows, and where.` | missing; sidebar agent specs the feature |
| Thread details | Appearance, `settings/ThreadDetailsItemsRow.tsx:28` | description now `Choose what the thread details card shows. On the card, right-click for this list or drag an item to move it.` | update the text; the drag is the thread agent's |
| Automatically update provider CLIs | Providers, new `Advanced` section, `ProviderSettingsPanel.tsx:1184-1200` (#55152) | `Install newer provider CLIs when no agent is working. Needs provider update checks; pinned or manually installed CLIs are left alone.`; server `autoUpdateProviders`, false; disabled without `providers:manage` | missing; settings only, the server does the work |

Test: one snapshot per page and a key and default test for each.

### S7 (M): Voice page: less up front, Raw audio, Unload now

- #53099 (25c460d633), #52979, #28218e1b04 (#55091), c5ba8711d7 (#41501). `settings/VoiceSettingsPanel.tsx:1545-2060`.
- New order: section `Transcription` with `Transcribe with`, `Language`, `Your dictionary` (`Names and terms to spell your way, saved on this device.`), `Clean up transcripts` (`Off by default. Sends the transcript and nearby draft text, never audio, to the cleanup model.`), and `Raw audio` (`Attach a recording instead of transcribing it when the model supports audio.`, device). Then one folded `Advanced` with groups `Microphone` (microphone list, `Dictation shortcut`), `Recognition` (`Translate to English`, `Silence filtering`, `Remove filler words`, engine rows, `Model memory` with `Unload now` and states `The speech engine is busy.`, `No speech model is loaded.`, `Model memory status is unavailable.`, `The model reloads the next time you transcribe.`), `Models`, `Dictionary`, `Cleanup` (`Instructions`, `Correction cue`: `The phrase you say to fix a mistake, like “scratch that”.`). Then Read aloud (S8).
- Removed: the `Live preview` row. The streaming row now says `Transcribe while recording. Either way, the draft updates after you stop. Turn off to transcribe after stopping, which may help when transcription falls behind.`
- CandyWrapper: `FS/VoiceSettingsView.swift` has no fold, raw audio or unload row. The composer agent owns recording behaviour; raw audio also needs it to attach the clip.
- Test: snapshot folded and unfolded; search must unfold Advanced for its targets.

### S8 (L): Read aloud settings

- #35910 (66ff3db82e) and later fixes. Missing entirely in CandyWrapper (no `readAloud` anywhere). The composer and thread agents own playback; this is the settings half.
- Client setting `readAloud {provider: off|system|local|xai|openrouter|elevenlabs, environmentId?, model, voice, speed 0.7-1.5 (offers 0.75, 1, 1.25, 1.5), language "auto", skipCodeBlocks, backgroundPlayback true}` (`contracts/readAloud.ts:20-70`).
- Section `Read aloud` on Voice (`settings/ReadAloudSettingsSection.tsx:650-985`): `Speech provider` (`Read completed replies with the play button beside Copy. Hosted providers receive the response text through the selected environment; a local model runs on it.`), key button per cloud provider (`ReadAloudKeyDialog.tsx`), `Read-aloud model`, `Read-aloud voice` (`An empty value uses the provider’s default voice.`), `Playback speed.`, `Skip code blocks` (`Read the prose and inline identifiers without narrating fenced code blocks.`), `Play preview` speaking `This is T3 Code. Your agent’s response is ready to read aloud.`, model downloads and `Word timing` for local.
- Cheap first cut for CandyWrapper: `system` voices only, through `AVSpeechSynthesizer`, with provider, voice, speed and skip code blocks. It costs nothing when idle.

### S9 (M): Simlock pools (alpha)

- The switch and editor existed at 5258; CandyWrapper left both out (`FS/DeviceSourcesSettings.swift:9`). 6316 only adds phones and tablets to pools (#37363).
- To port: the Labs row, `settings/SimlockDeviceHostEditor.tsx` on Devices, server key `simlockDeviceHosts[{kind:"simlock", id, label, gatewayUrl, agentToken (secret), maxLeases 1-20 default 2, ...}]` (`contracts/device.ts:70-100`) and the lease flow in the Device panel. Recommend skipping until the user has a Simlock pool. Ship the Labs switch only with the editor.

### S10 (M): Environments page: rename, pin, MCP URL

- Rename (#31948, #49799): menu `Rename…`, dialog `Rename environment`, field `Machine name`; saves server setting `environmentName` (empty restores the machine's name), needs capability `environmentName` (`contracts/environment.ts:193`, `contracts/settings.ts:1672`). Messages `Connect to this environment to rename it.`, `Update T3 Code on this environment to rename it.` (`settings/RenameEnvironmentDialog.tsx`). The descriptor label follows live, so every place showing the label updates. CandyWrapper: missing.
- Pin (#49354): pin button and `Pin`/`Unpin` menu item on a saved environment; device-local flag `pinned`; pinned rows list first under `Pinned`, the rest under `Other environments` (`settings/SavedEnvironmentRows.tsx:440-505`, `ConnectionsSettings.tsx:310-360, 1940`). CandyWrapper: missing.
- MCP URL (#32135): a search entry `MCP URL` targets the local environment row in Sharing & access; CandyWrapper has `Copy MCP URL` (`FS/ConnectionsSettingsView.swift:642`), check the local environment's row offers it.

### S11 (S): Archive page search and empty state

- #55246. Search field `Search archived threads` above the groups (Escape clears), matching title, project or environment; no match `No matching archived threads` / `Try another title, project, or environment.`. Empty state: `No archived threads`, `Threads you archive stay here and can be restored at any time.` with tiles `Archive a thread` (`From its menu in the sidebar.`) and `Settled threads` (`Cleared from Settled.`) (`settings/ArchivedThreadsPanel.tsx:395-500`).
- CandyWrapper: no search; empty text still `Archived threads will appear here.` (`FS/ArchiveSettingsView.swift:118-124`).

### S12 (M): Scheduled tasks: gate script and examples

- Gate script (#50365): task field `gateScript?: string` (update sends `null` to clear, `contracts/scheduledTask.ts:296, 349`). Editor field `Gate script` `optional`, `Runs before each scheduled run. The agent starts only if it exits 0.` CandyWrapper drops it: an edit of a task that has one must not lose it. Check the update path keeps unknown fields.
- Empty page (#53221): `No scheduled tasks yet`, `A task runs a prompt on a schedule, in a project checkout or a new worktree, and shows up in the sidebar as a thread when it runs.`, three examples with `Use template` (`Nightly dependency check`, `Update outdated dependencies and open a PR if tests pass.`, daily 02:00; `Triage new issues`, `Label and summarize issues opened since yesterday.`, weekdays 09:30; `Watch flaky tests`, `Rerun the flaky suite and report tests that failed twice.`, every 6 hours) and `How a run works` (`On schedule`, `In its workspace`, `As a thread`) (`settings/ScheduledTasksSettings.tsx:240-260, 805-890`). CandyWrapper shows only `No scheduled tasks` (`Features/ScheduledTasks/ScheduledTasksSettingsView.swift:77`).
- A task now reads `Running` until its run's turn ends (`lastRunInProgress`, #56811); read the field.

### S13 (S): small wording

- Privacy text: `anonymous usage data` became `pseudonymous product usage data` (#44428). CandyWrapper has its own true text (`FS/WelcomePageView.swift:68`), so nothing to do.
- Managed policy updates text: `Nightly builds are not available; switch to Stable to keep getting updates.` and downloads before restart with `Open downloads` (#55829) apply to T3's desktop updater; CandyWrapper's Update controls only the server half. The wire agent should check for a new "download then restart" server update step.
- Welcome page installs and signs in Claude Code, Codex and Antigravity (#49783) and can sign in to T3 Connect first (#53061). CandyWrapper has a welcome page (`FS/WelcomePageView.swift`); not specced here, size L.
- Provider card: `Reinstall needed` / `This installation is missing files it needs to start. Reinstall it to fix it.` with `Reinstall`, and an inline update button in the status line (#44023). Check against `FS/ProviderVersionAdvisoryView.swift`.
- Source control account names are hidden until clicked for GitHub and now other hosts (#41180); CandyWrapper has a GitHub reveal (`FS/SourceControlCredentialsViews.swift:347`).

## Panel port list: features

Default themes copy T3. Redesign keeps its own look: put new controls where its matching panel already puts such actions, and reuse its popover and menu styles.

### P1 (M): ask before reading usage history and sign-in (also a break)

- #43948 (7fd04118be). A 6316 server reads an agent's usage history and sign-in only when `providerInstances[id].usageAccess == "allowed"`. There is no migration: every existing setup starts unanswered (`apps/server/src/usage/UsageService.ts:715-775`, `provider/ProviderInstanceRegistry.ts:384`). So against a 6316 server, CandyWrapper's Usage page, usage card and limit bars come up empty with no way to allow them.
- Wire: `usage` result gains `accessRequests[{instanceId, driver, provider, paths}]` (`contracts/usage.ts:162-184`); provider limits gain `needsUsageAccess: true` (`contracts/providerUsageLimits.ts`); `ProviderInstanceConfig.usageAccess?: "allowed"|"denied"` (`contracts/providerInstance.ts:75-95`). Save by writing `{...instance ?? {driver}, usageAccess}` into `providerInstances[instanceId]` through server settings (`usage/UsageAccessDialog.tsx:55-110`).
- UI: on the Usage page, until every listed agent has an answer, a question `Show agent usage?` / `T3 Code reads these from each agent, system-wide. Pick which agents to allow.` with per-agent switches and `Don't allow` / `Allow` (`UsageAccessDialog.tsx`, `UsagePage.tsx:242-250, 545`). The thread details usage row offers the same dialog for one agent (`chat/ThreadDetailsUsage.tsx:157-330`). Each provider card gets a `Usage access` switch (`settings/ProviderInstanceCard.tsx:1470-1485`).
- Per driver text (`usage/UsageAccessReads.tsx`): claudeAgent `Reads its session history, and its sign-in to match limits to your account and ask Anthropic for your reset credits.`; opencode `Reads its usage database, and its Go key to ask OpenCode for your Go limits.`; antigravity `Reads its conversation history, and its sign-in to ask Google for your limits.`; cursor `Asks Grok Build for your account's usage, using the API key you gave T3 Code.`; others `Reads its session history.`
- CandyWrapper: nothing handles it. Touch `Features/Usage/UsagePageView.swift`, `App/Sources/UsageController.swift`, `Features/Git/ThreadDetailsUsageView.swift`, `FS/ProvidersSettingsView.swift`, and the welcome page. Do not answer for the user.
- Test: fixture with `accessRequests`; after allow, the patch equals T3's; against a 6316 sandbox with a sandbox-only home so no real history is read.

### P2 (L): Workflows is one workspace

- #48616 (b338d3de25) plus about 28 follow-ups; port the end state of `components/workflows/WorkflowInbox.tsx` and `WorkflowsPage.tsx`. `WorkflowRunsView.tsx` and `WorkflowPane.tsx` are gone.
- Header toggle `Needs you` / `All runs` (`WorkflowsPage.tsx:318-335`). Left list: 42% width, 340 to 620 px, with a `Filter` field, workflow picker (`All workflows`), `Kind of question` (`All kinds`), `Order` (`Oldest first`, `Newest first`), rows with glyph, title (struck through once answered), run phase track, 112 px phase label, 64 px age. Right: the picked row's question, decided in place (reason field `Reason (r). Goes with whichever answer you pick.`), else its run feed; linked pull request or issue opens as a layer over it (`Open on its own page`, `Open on the web`).
- Counts line `{n} waiting on you`, `{n} answered`; `Show {n} skipped` / `Hide skipped`; empty `Queue clear.` / `Nothing here waits on you.` / `{n} answered in this session.`
- Keys (`WorkflowInbox.tsx:747-893`): `j`/`k` or arrows move, `1`-`9` arm a choice, `Enter` confirms it, `r` reason, `o` run, `l` linked item, `/` filter, `Esc` disarms, then closes the linked item, then the run. A `Keyboard shortcuts` legend lists them.
- On a narrow window list and detail take turns (`Back to the list`).
- CandyWrapper: `Features/Workflows/WorkflowsPageView.swift` is the 5258 two-column page; `WorkflowRunFeedView` and `WorkflowStepPanelView` can be reused. Also the right panel: runs open in the resizable right panel (#46644).
- Size L. Test: reducer tests from `workflowInbox.logic.ts` first, then a snapshot per state, then keys in a sandbox workflow with a question.

### P3 (M): select several right panel tabs

- #43946 (ddcc48f21e). Shift-click selects a range of tabs (`components/RightPanelTabs.tsx`); selected tabs drag as a block; context menu closes the selected ones and a shortcut path `close-selected` closes them. Shift-click on a lone device tab with rename keeps its old meaning.
- CandyWrapper: `App/Sources/FilesController.swift:262-300` and `Features/Thread/RightPanelView.swift` handle one tab at a time. Also in the same area: `mod+alt+e` maximizes even a closed panel (#33801; `App/Sources/ThreadSession.swift:1459-1462` must open first), the add button gets a tooltip with its shortcut (#53210), and `Cmd+Shift+C` copies the active surface (#52141, `apps/web` RightPanelTabs, desktop). The key defaults come from the server.

### P4 (M): Files panel: download, copy paths, quote lines, add to draft

- Download (#43833, #33827): `Download` in the file tree menu, the file preview header and chat file links; failure toast `Could not download file` / `Reconnect to the environment and try again.` / `The file could not be loaded. Try again.` It asks `assets.createUrl`. CandyWrapper has a save button and `saveHostFile` (`FilesController.swift:759`); add the menu entries.
- Copy path (#43360): `Copy path` next to copy mention in the tree menu, toast `Failed to copy path`. CandyWrapper has it on tabs only (`FilesController.swift:290`).
- Quote selected lines (#52099): selecting lines in a file shows a toolbar (`files/FileSelectionToolbar.tsx`) that adds them to the composer, and sent messages highlight them. Missing; pairs with the composer agent.
- Add previewed file to the draft (#47797): a button in the file and image preview. Missing.
- Markdown opened from the tree shows the rendered preview (#30027). Check `FilesLogic.swift`'s default mode.
- Single-folder chains open in one click (#43018). Check `FileTreeModel.swift`.

### P5 (M): find in the terminal

- #53160 (36697b5046). `Cmd+F` opens `Find in terminal` over the focused terminal (`components/ThreadTerminalDrawer.tsx`, `terminal/ghostty/surface.ts`); pressing it again refocuses the input (#56055). Missing in `Features/Terminal/TerminalSurfaceView.swift`. SwiftTerm has search calls; use them.

### P6 (M): terminal links

- About 50 fixes in one file, `apps/web/src/terminal-links.ts` (+465 lines): compiler and runtime error formats (Make, Perl, sed, awk, glibc and macOS asserts, Swift, pytest, mypy, Go, Lua, Ruby, CMake, javac, MSVC, Sass, Babel, Prettier, webpack, Rollup, dash, Gradle, Maven, dotnet, PHP, pdb), quoted paths with spaces, commas and `(1)` suffixes, `grep` and ripgrep output, emphasis marks, CJK punctuation and trailing colons.
- CandyWrapper: `Features/Terminal/TerminalLinks.swift` is the 4928 matcher (102 lines). Do not port commit by commit: port the 6316 file whole, together with `terminal-links.test.ts` as the Swift test table. Also check the column is used on open (`file:line:col`, and line numbers into read-only files, #43235).

### P7 (S to M): smaller features

| Id | Feature | T3 | CandyWrapper |
|---|---|---|---|
| P7a | Diff panel opens on the scope you picked last; a new thread's Changes opens the branch diff (#53158, #43920) | `useDiffPanelStore.setDefaultScope`, `selectDefaultScope` | no stored scope; `Features/Diff/DiffPanelView.swift:879`, `App/Sources/FilesController.swift` |
| P7b | Approve from the PR header in two clicks: `Approve` → `Confirm approve?` → `Approving...` (#53235) | `pullRequest/PullRequestDetailActions.tsx:440-465` | no header approve found; reuse `InlineActionConfirm.swift` |
| P7c | Pasting a PR URL into PR search opens it (#53159) | `PullRequestsPage.tsx` | `PullRequestListLogic.swift` |
| P7d | Sort a thread's linked PRs, `Sort pull requests`, includes `Number` (#56038) | `pullRequest/ThreadPullRequestsPanel.tsx` | `ThreadPullRequestsView.swift` |
| P7e | Device panel: `Stop {name}` per device and `Stop all devices` (#43191); stopping closes its tab (#56086); flat view by default (#43599); physical Android phones labelled `Physical` and listed without emulator tools (#43007, #43354) | `device/DevicePanel.tsx` | no stop control in `DevicePanelView.swift` |
| P7f | Attach saved browser captures to chat (#46418) | `preview/PreviewView.tsx`, `chat/ChatComposer.tsx` | missing |
| P7g | Password-protected file previews unlock (#44008); `.dmg` listing (#48518); EPUB captions and narration (#44015) | `components/files/` | T3 renders these in web code. CandyWrapper uses native previews (`NativeFilePreviewView.swift`); skip unless the user asks |
| P7h | Subagents panel and lineage routing in the side panel (#49751) | `components/` | thread agent owns it |

## Panel port list: bugs with the same cause here

Confirmed by reading the code:

- **B1 (S)**: a failed commit forgets which files you excluded. The exclusions live in the dialog (`Features/Git/GitDialogs.swift:162`), which `App/Sources/GitController.swift:986-995` rebuilds each time. T3 keeps them until a commit is created and clears them on branch change (#43425, b35358ee07, `components/GitActionsControl.tsx`). Test: fail a commit hook in a sandbox repo, reopen.
- **B2 (S)**: usage and peer links come up empty against 6316 (P1, S3).
- **B3 (S)**: terminal links lag T3 (P6).

Likely shared, not verified in Swift. Check each before porting:

| Id | What the user sees | Commits | Where to look |
|---|---|---|---|
| B4 | An unsent PR or issue comment, review reply or diff comment is lost when you leave | e5384f2bb1 5851765add (#49137), #49890, #50011 | `IssueDetailView.swift`, `PullRequestComposerView.swift`, `PullRequestsController.swift:560` keeps only per send |
| B5 | A PR checkout drops or sends the typed draft; a moved draft lands in the wrong place | 001fa3e1ba 236202ad5f da0c243658 c1cce2e8c6 35b6c5fd3c | `PullRequestHandoff.swift`, `ComposerController.swift` |
| B6 | Changes list stale after the Git menu commits, or after a branch checkout | 96d2a89d0a 2aebafc6d3 762f9972da | `FilesController.swift`, `GitController.swift` |
| B7 | Diff panel refresh folds or unfolds files, loses scroll, or opens the wrong header | 57b5c6d4db c1014376b1 51c35570b2 84ab3baef1 f3e735b5cf d0efc66a0e | `DiffListView.swift` |
| B8 | Branch names with Unicode spaces get trimmed; detached HEAD shows a branch | 71b92458bb 6b6846385a 44e0256703 | `BranchToolbarLogic.swift`, `BranchPickerView.swift` |
| B9 | Git failure toast shows the internal operation and folder instead of the reason | 60e1705ff3, issue errors #49151 | `GitActionsLogic.swift` |
| B10 | File editor: undo reverts the agent's edit on disk; mixed line endings rewritten; a renamed or deleted open file comes back; failed autosave is silent; no retry after reconnect | f4412ae485 cd001a3d1e ab590d076e ed60abf9a4 b361513bf7 f5ddf59a31 | `FilesController.swift:166` save path |
| B11 | Your own PR shows as someone else's when repository casing differs | bf6c5dfd55 | `PullRequestDetailLogic.swift` |
| B12 | A removed reaction returns after refresh; merge conflicts need a second refresh | 5c4a3d5ffe fa3285d2f2 | `PullRequestReactionBarView.swift`, `PullRequestsController.swift` |
| B13 | PR author and label search misses accented names | ff0318ba16 (#48613), #54265, #51927 | `PullRequestListLogic.swift`, `IssueListLogic.swift` |
| B14 | T3 Connect switch misses a tunnel started after launch; offline saved machine asks for a pairing code instead of Reconnect | 65bd4737cf af19583c25 | `T3ConnectController.swift`, `ServerController.swift` |
| B15 | The browser shortcut opens an agent's background tab; panel reopens on the wrong tab | d0ca53eec5 594284c9a6 | `BrowserController.swift` |
| B16 | Workflow run picks: first click does not reopen, answer loses the selection | 00eae4b899 dec756c460 a9278bdf0f ef9e09041b | covered by P2 |
| B17 | Settings search: misses rows by shown title (`Your dictionary`, ChatGPT account, project Pin, worktree cleanup, headings) | a86ac01b0a 2b23983cc3 e8fd54a4f6 18d0019964 e0b50e2775 | `SettingsSearch.swift`; the generator run in S2 covers most |

Not portable without a new feature: remote `localhost` links open through a port forward (af70189a8f, #44452). CandyWrapper has no port forwarding.

## Commits that need nothing

Grouped by reason. The groups list the clear cases; the rest of the list follows the same patterns.

| Reason | Hashes |
|---|---|
| T3 draws the file preview in web code (RTF, ODT, ODS, ODP, Word, Excel, PowerPoint, EPUB, notebook, ZIP, TAR, SQLite, PDF.js); CandyWrapper uses native previews | c4bc43ed36 13cda455bd d824084f76 a14a7cfb2b 4f20375098 27a558724b b651c65ab4 f6e19aed9b c453288890 7b8a63704f 1356a26eba 8c423656a7 d0717f7e20 3e9a0106ff 0acb0dfca5 8828a8c34b d54e1ebfdb 4ae8e8de74 8bc91366b4 |
| Translated strings, plurals, locale number and date formats (CandyWrapper is English only) | 62d1264113 79f1432a17 84bd99210f e56b8d9cfc ce2611312d f87ab0be1b b0e87e0f90 f4b252309f 484a0ee34d 9e38b0fe75 543956a149 b4b58d231c f2d53fd149 |
| Truncation that splits an emoji or leaves a space before an ellipsis, decomposed accents in JavaScript strings | 152342da7d 72559e12fa 7a8f65a5ff 9feac495f5 656a1ac2e5 058172e83e a067c0fd1c 314aa326d7 |
| Browser-only focus, hover, high contrast, React state, CSS layout | 6a13142fd7 cda0e151ae |
| Keyboard layout handling in the web recorder | a183b71cd7 4dac459d91 |
| Mobile only | bce7294f7b |
| Tests, chores, refactors | 6d49f5ec95 faceb33bb8 c4c0b716c2 |

## Not checked

- The panel fixes outside B1 to B17. The list has 1181 commits and most are `fix(web)`; I read every subject, but I opened Swift code only for the items above.
- B4 to B17 are from subjects and a code search, not from a reproduction.
- Keybindings page: new commands (`thread.recent.*`, `thread.toggleRead`, `composer.sendAndNextThread`, `chat.citeSelection`, effort keys, `usage.period.month/quarter`) belong to the composer or thread agent; I did not check `KeybindingsLogic.swift`'s command list against them.
- Source control, Integrations, Storage, Worktrees, Projects, Diagnostics, SnapShots, Secrets pages: the string diff showed only translation-format changes and the items above. Layout-only changes (#53139, #53140, #53142, #53219 centered headers and one-line pick rows) need a screen comparison with a 6316 reference capture, which I did not take. CandyWrapper has no Secrets page (a gap older than this range).
- Theme editor fixes and theme gallery.
- Pull request page rows (#53225, #53307 `what each one is waiting on`, #53567 preview before linking, #53572, #53573): visible in the default themes; spec them from `PullRequestListRow.tsx` and `ThreadPullRequestsPanel.tsx` before porting.
- Usage fixes: thinking tokens shown apart (#55115), ChatGPT connection limits text (#50456). Quota by account was added and reverted.
- Exact pixel values for new components. Capture references from 6316 first.
