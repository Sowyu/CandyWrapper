# Nightly 6316 wire audit

Task catchup-6316 research, area `wire`, 2026-12-16. I compared `v0.1.13-nightly.20261125.5258` with `v0.1.17-nightly.20261216.6316`. Scope: `packages/contracts/src` (10,821 diff lines without tests, read file by file), the parts of `packages/client-runtime` and `packages/shared` that decide how a client talks to the server, and server code where it decides what a client receives. The 822 subjects in `commits-wire.txt` were all read; the 1,334 subjects in `commits-1-server-desktop-only.txt` were scanned for anything a client sees.

Citations `file:line` point into the 6316 tree (`~/CandyWrapper-research/t3code-6316`) unless they say 5258. CandyWrapper paths are relative to `Packages/CandyKit/Sources` unless they start with `App/`.

## Summary

- `ORCHESTRATION_PROTOCOL_VERSION` stays 2 (`packages/contracts/src/environment.ts:15`). The `clientCapabilities` list is unchanged (`environment.ts:21-25`). No RPC method, command, event or turn item type was removed or renamed. `WS_METHODS` grows from 237 to 256 names (19 new, section 3).
- Every new compact wire form is opt-in, and the server checks the flag before it changes a byte. `orchestrationV2ShellWire.ts` (668 lines) is opt-in only (`orchestrationV2ShellWire.ts:10-13`, `apps/server/src/orchestration-v2/ShellStream.ts:950-954`). Preview-compact turn item bodies (f2da69d4fd, #48506) need `acceptCompactItemBodies` (`apps/server/src/ws.ts:1520`). Sparse settings, keybinding overrides, model profiles, host pressure, provider deltas and scoped PR refreshes are all gated (`ws.ts:2595-2605`, `:2704-2733`, `:4453-4456`). CandyWrapper sends none of the new flags, so every shape it decodes today keeps coming.
- `clientRpcPermissions.ts` is client-side guard data ("the server still authorizes every request", `clientRpcPermissions.ts:20`). It only adds scopes for new methods.
- Breaks against a 6316 server: 2 real (B1 linked environments vanish, B2 a moved thread's leftover copy still takes messages and shows twice), 5 wrong-data cases (B3 to B7).
- Features with new wire: moving a thread to a linked machine (handoff, with an agent's `handoff_request` card), thread groups (Labs), per-thread MCP servers and skills, moving a thread's workspace, Settings → Tools with agent MCP import, the MCP gateway (Labs), machine load warnings, read aloud, `alwaysOn` machines, environment names, Auto limits.
- Optional bandwidth work (section 4) can adopt the opt-ins one by one; each is self-describing on the wire and harmless to send to a 5258 server.

## 1. Breaks

### B1. Linked environments disappear on a 6316 server (S)

- Now: `PeerLinks.offered` (`T3Protocol/Domain/PeerLink.swift:76-78`) needs `capabilities.contains("peerLinks") && settings["linkedEnvironmentsEnabled"] == .bool(true)`. 6316 removed the setting: linked environments are always on (7eb91c3ad8, #52140). The key is gone from `ServerSettings` (`settings.ts`, diff removes it near `:1600`) and from the patch (`:2339`), so the server never sends it and CandyWrapper hides every linked-environment surface, link cards included.
- T3 at 6316: `offersLinkedEnvironments` (`packages/client-runtime/src/linkRequest.ts:28-32`) is `config.environment.capabilities.peerLinks === true && config.managedPolicy?.limits?.linkedEnvironments !== false`.
- Fix: `offered(capabilities:settings:managedPolicy:)` returns true when `peerLinks` is advertised and `managedPolicy.limits.linkedEnvironments != false`, and, only when the settings object still carries a `linkedEnvironmentsEnabled` key (a 5258 server), also requires it true. Hide the "Linked environments" switch in `Features/Settings/BetaSettingsView.swift:80-86` when the key is absent, and drop `"linkedEnvironmentsEnabled"` from the spec defaults in `T3Protocol/Domain/Settings.swift:239` (or keep it only as 5258 metadata).
- 5258 compatibility: the presence of the settings key tells the two apart. Both versions advertise `peerLinks`.
- Redesign: same logic, no visual change.
- Test: a `PeerLinkTests` case for each of the three inputs (6316 shape without the key, 5258 with true, 5258 with false), plus a managed policy that turns links off.

### B2. A thread moved to another machine stays writable here and is listed twice (M, part of A1)

- Now: CandyWrapper does not decode `handoff` on threads (`T3Protocol/Domain/ThreadShell.swift` has no field). When someone moves a thread from another client, the copy left behind keeps a live composer. Sending into it fails on the server, and the sidebar lists both the copy and the thread it continues as on the other machine.
- T3 at 6316: `handoff` on `OrchestrationV2AppThread` and `OrchestrationV2ThreadShell` (`orchestrationV2.ts:195-231`, union on `state`: `pending`, `departing`, `departed`, `failed`). `threadHandoffClosesComposer` (`packages/client-runtime/src/state/peerLinks.ts:272-274`) closes the composer for `departing` and `departed`. `movedThreadCopyKeys` (`state/threadShell.ts:93-119`) hides a `departed` copy when the client also lists the thread it continues as (`handoff.environmentId` + `handoff.threadId`). Search drops departed copies (`state/threadSearch.ts:113`) and so does the composer's thread picker (`composerThreadItems.ts:95`).
- Commits: 3f63afc1f8 (#44774), 571203911c (#44775), 36ca39c516 (#44773).
- Fix, minimum: decode `handoff` as an open struct on `ThreadShell` and `AppThread` (keep unknown `state` values as "unknown", which closes nothing). Close the composer for `departing`/`departed`, hide departed copies whose continuation is listed, and drop them from search. The full feature is A1.
- 5258 compatibility: 5258 never sends `handoff`, so the code paths stay dormant.
- Test: decoding fixtures for all four states; a `SidebarModel` test with a departed copy and its continuation in a second environment.

### B3. Settings defaults and Labs placement are stale (S)

- `promptSuggestionsEnabled` now defaults to true and left Labs (`settings.ts:1616`). A full settings object from a 6316 server always carries the key, so `App/Sources/ComposerController.swift:3118-3120` reads the right value. Two things are wrong: `T3Protocol/Domain/Settings.swift:252` declares the default false, which the settings UI uses for "reset" and "modified" marks, and `BetaSettingsView.swift:90-95` still shows the switch in Beta. Keep `false` as the default only for a settings object that lacks the key (`ServerSettingsFullWire`, `settings.ts:1775-1778`: a missing key means an old server without the RPC).
- `linkedEnvironmentsEnabled`: see B1.
- Labs at 6316 (`apps/web/src/components/settings/LabsSettingsPanel.tsx`): `workflowsEnabled`, `threadGroupsEnabled`, `sidebarThreadGroupTint`, `backgroundCompactionEnabled`, `mcpGatewayEnabled`, `threadPopoutWindowsEnabled`. Section 2 lists each field.
- Labs now asks once before first use (985671cf74, #54902): client setting `labsWarningAccepted`, default false (`settings.ts:542`). That belongs to the settings-panels area.

### B4. Scheduled checks that say nothing still notify and mark Done (S)

- Now: a scheduled task run that ends with no reply raises a completion notification and an unread Done mark.
- T3 at 6316: `latestRunQuiet: Bool?` on the thread shell (`orchestrationV2.ts:2726`, 013b4b8d2f, #53006). `hasUnseenCompletion` returns false when it is true (`packages/client-runtime/src/state/threadStatus.ts:46-47`), and the notification coordinator and the background announcement treat it like a stopped run.
- CandyWrapper: `T3Store/ThreadNotifications.swift:228-230` computes `quiet` from `latestRunStopRequested` and `latestRunSilent`. `latestRunSilent` (`ThreadShell.swift:32-33`) is a field T3 removed before 5258 (it never appears in the 5258 contracts), so it is dead. Replace it with `latestRunQuiet` in both places and in the unread Done logic in `T3Store/SidebarModel.swift`.
- 5258: absent key reads as false, the old behavior.

### B5. Background waits that need the user show Working, not Input (S)

- T3 at 6316: a pending background task can carry `needsUserAction: true` and `needsUserActionAt` (ISO) (`orchestrationV2.ts:1333-1340`, 29426f3f6a, #51045). The thread then counts as asking for input: `resolveThreadRequest` returns `"action"` when the only reason is such a wait (`state/threadStatus.ts:58-82`), the newest `needsUserActionAt` dates the request for snooze wakes (`state/models.ts:356-368`), and the execution panel sorts those tasks first (`state/threadExecution.ts:919-980`).
- CandyWrapper: `PendingBackgroundTask` (`T3Protocol/Domain/ThreadShell.swift:321-323`) ignores both keys, and `SidebarModel.swift:78-80` derives input only from `pendingRuntimeRequest`. Add the keys, then treat `needsUserAction` like input in the sidebar status and thread header. The status label work belongs to the composer-sidebar area; the decode belongs here.
- 5258: never sent.

### B6. Secret cards with optional fields cannot be sent with them empty (S)

- T3 at 6316: a field may be `optional: true`; the answer then omits it (`orchestrationV2.ts:2060-2071`, 272152df31, #55648).
- CandyWrapper: `T3Store/SecretRequests.swift:132-137` refuses to answer unless every field is filled. Read `optional` into `TurnItem.SecretRequestField` (`T3Protocol/Domain/TurnItem.swift:201-206`), and leave empty optional fields out of `values`.
- 5258 never sends `optional`.

### B7. Multi-select questions can be answered with too few choices (S)

- T3 at 6316: `minSelections` on a user input question (`orchestrationV2.ts:1759-1760`, 3c7d5356aa, #48334). ACP agents reject an answer below it. CandyWrapper decodes questions without it; disable the submit until the count is met and say how many are needed. 5258 never sends it.

### Checked and not breaks

- Turn items: the union was rebuilt as `turnItemSchema(timestamp)` (`orchestrationV2.ts:2168-2421`) but each member keeps its 5258 fields. New: `handoff_request` (A1), `reasoning.textOmitted` and `subagent`/`checkpoint` preview omission (only with `acceptCompactItemBodies`), `detailTruncated` on the base, `mediaSizes` on user messages. `file_change.fileName` loosened to `NonEmptyString`. CandyWrapper drops unknown item types (`TurnItem.swift:57-63`).
- Shell items: `cursor` and `thread.patched` appear only with `acceptShellDeltas`; `compactShell`/`idTable` markers only with the flags.
- Thread stream: `text-delta` items only with `acceptTextDeltas` (`orchestrationV2.ts:4840-4877`, `:4719-4721`). `snapshotHash` only for linked views that opt in.
- New domain event `thread.tool-overrides-updated` (`orchestrationV2.ts:2494`) decodes as unknown in CandyWrapper and is dropped; the shell carries the result (`toolOverrides`).
- `server.updateSettings` now answers `ServerSettingsUpdateResult` (`settings.ts:1997-2007`), which is the full settings object unless the client sends `sparseResult` with a matching digest.
- `pullRequests.subscribeRefreshes` still streams bare integers unless the client sends `scoped: true` (`ws.ts:4453-4456`).
- `vcs.refreshStatus` returns the full body unless `omitResult: true`.
- `issues.detail` and `issues.candidates` inputs only gained optional keys (`refresh`, `query`).
- `ServerConfig.featureFlags.tanstackSource` was removed (292901010e, #55968). CandyWrapper never read it.
- Path literal fixes (28 `fix(contracts)` commits) only loosen input checks: edge whitespace, deep paths up to 4,096 characters, literal backslashes. CandyWrapper sends the same strings; nothing it sends is now refused.
- `worktreePath` became `NonBlankString` (`orchestrationV2.ts:606`, `:2704`): more values accepted, none refused.
- `EnvironmentAuthInvalidError` gains `credentialFailureReason` (`session_expired`, `session_revoked`, `environmentHttp.ts:157-161`). CandyWrapper can show it; nothing breaks.
- Pairing codes bound to a session key (`bindToSessionKey`, `auth.ts`) and the `session_key_required` refusal (`apps/server/src/auth/http.ts:530-534`) apply only to a client that asks for binding.
- The 20-second `Pong` heartbeat from 5258 (B4 of the 5258 audit) is unchanged.

## 2. Ranked port list

Sizes: S under a day, M one to three days, L more. Every item is dormant against a 5258 server unless it says how to test.

### A1. Continue a thread on another machine (L)

- User sees now: nothing; a move started from T3 web or mobile leaves a writable copy (B2). An agent's request to move (`handoff_request` card) is dropped.
- T3 at 6316: thread menu "Continue on another machine" (571203911c, #44775) and a banner on the thread (`apps/web/src/components/chat/ThreadHandoffBanner.tsx`).
- Wire:
  - `threadHandoff.options {threadId}` → `{options: [{environmentId, label, projectId|null, reason|null, projectSelectionRequired?, projectChoices?: [{id, title, workspaceRoot}]}]}` (`rpc.ts:1049-1070`). `reason` null means movable.
  - `threadHandoff.start {threadId, environmentId, projectId?, turnItemId?}` → `OrchestrationV2ThreadHandoff` (`rpc.ts:1072-1082`). `turnItemId` accepts an agent's request.
  - `threadHandoff.cancel {threadId, turnItemId?, handoffId?}` → `{}`: with `turnItemId` it declines that request; without, it cancels a pending move or clears a failed one (`rpc.ts:1084-1097`).
  - `threadHandoff.adopt {threadId}` → `{}` makes a moved-in thread an ordinary local thread (`rpc.ts:1100-1104`). T3 calls it on the destination right after a `departed` result (`state/peerLinks.ts:208-218`).
  - Errors: `ThreadHandoffError {reason: not_found | refused | failed | project_required, message}` (`peerLink.ts:311-321`).
  - Scopes: all four need `orchestration:operate` (`clientRpcPermissions.ts`).
  - Thread `handoff` states (`orchestrationV2.ts:195-231`): `pending {handoffId, environmentId, label, projectId?, continuationPrompt?, acceptedAt?}`, `departing {… confirmingImport?, sentBundle?}`, `departed {handoffId, environmentId, label, threadId}`, `failed {… lastError}`.
  - Turn item `handoff_request` (`orchestrationV2.ts:2121-2150`): `environmentId?`, `label?`, `projectId?`, `continuationPrompt?`, `handoffStatus: pending | accepted | declined | cancelled`, `acceptedEnvironmentId?`, `acceptedLabel?`, `acceptedHandoffId?`, `failure?` (a failed accepted move keeps `accepted` and sets `failure`).
  - Moved-in threads have ids starting `thread:import:` (`isMovedThreadId`, `orchestrationV2.ts:146`) and a `linkOrigin.adopted?: true` (`:131-143`). `threadAwaitsAdoption` (`state/peerLinks.ts:259-265`) offers adoption when the origin is fenced.
  - `threadCanStartHandoff`: no handoff, or `failed` (`state/peerLinks.ts:267-268`). `defaultHandoffTarget` (`:276-293`).
- CandyWrapper touch points: `ThreadShell.swift` (decode), `TurnItem.swift:20-63` (add `handoff_request` to `known`), a new card row beside `Features/Thread/SecretRequestRowView.swift`, the thread menu in `T3Store/ThreadActions.swift`.
- 5258 compatibility: offer the menu only when the server advertises `threadImport` on the destination and `peerLinks` here (`environment.ts` capabilities). `threadHandoff.*` methods do not exist on 5258.
- Default themes: copy T3's banner and card. Redesign: same states in CandyWrapper's own card style.
- Test: decode fixtures for each state and the request card; a recorded transcript of a move between two sandbox servers (section 5).

### A2. Per-thread MCP servers and skills (M)

- T3 at 6316: thread menu and composer show which MCP servers and skills a thread gets, and switch them per thread (5f6bbfe579, #45175).
- Wire:
  - `tools.list {threadId?, projectId?}` → `AgentToolsList` with `AgentToolsMcpServer {name, summary, definedBy: settings | project, settingsEnabled, enabled}` and skills (`agentTools.ts:186-230`, `rpc.ts:1017-1021`).
  - Command `thread.tool-overrides.set {commandId, threadId, toolOverrides: {mcpServers?: {name: Bool}, skills?: {name: Bool}}}` (`orchestrationV2.ts:3670-3676`, `agentTools.ts:153-156`). The next turn starts a session with them.
  - `thread.create` and `thread.launch` take `toolOverrides?` (`orchestrationV2.ts:3537`).
  - Shell and thread carry `toolOverrides?`; event `thread.tool-overrides-updated`.
- 5258: `tools.list` is absent; gate on the method answering, or on `agentMcpServerUpdates` (`environment.ts`, capability list).
- CandyWrapper: new picker in `Features/Composer`; dispatch through the existing command path.

### A3. Move a thread to another project or folder, and recover a missing workspace (M)

- T3 at 6316: cb1ea9a213 (#47234), 1b9758917a, af4208eb0a, fa816b363b.
- Wire: `threads.moveWorkspace {threadId, target}` with `target` one of `{type: project, projectId}`, `{type: scratch}`, `{type: directory, path}`, `{type: project-directory, path}` → `{projectId, cwd}` (`rpc.ts:1858-1873`; destination union at `:1858-1863`, method at `:1866`). Scope `orchestration:operate`. Capability `threadWorkspaceMoves`.
- Missing workspace: errors carry code `t3_workspace_missing` and the message prefix "This thread's workspace folder no longer exists or is not a directory: " followed by the path (`orchestrationV2.ts:559-574`, `missingWorkspacePath`). T3 offers Restore or Move from that error.
- CandyWrapper: `lastErrorCode` already decodes (`ThreadShell.swift:47`). Add the move sheet and the error action.

### A4. Thread groups, Labs (L)

- T3 at 6316: 60e30d5237 (#51000), 8488e6f312 (#51385), 106a59ce7d. Behind `threadGroupsEnabled` (server, default false, `settings.ts:1608`) and capability `threadGroups`.
- Wire: `ThreadGroup {id: [A-Za-z0-9_-]{1,64}, name: 1-80 chars without control characters, icon?: ProjectIconOverride}` (`orchestrationV2.ts:577-581`). Groups join across environments by `id`. `sameThreadGroup` compares id, name and icon key (`:590-594`). Command `thread.group.set {commandId, threadId, group: ThreadGroup|null, expectedGroup?}` (`:3662-3668`), rejected when the thread is not in `expectedGroup`. `thread.create`/`launch` take `group?`. Shell and thread carry `group?: ThreadGroup|null`.
- Client setting `sidebarThreadGroupTint` (default false, Labs, `settings.ts:607`).
- Sidebar layout belongs to the composer-sidebar area. The wire belongs here.

### A5. Settings → Tools: T3's MCP servers, import from agents, startup failures (L)

- T3 at 6316: be12c40832 (#47948), f19f5594bb (#52997), 50fa02dd91 (#54291), 55a61b78bd (#53674).
- Wire:
  - Server settings `mcpServers: {name: McpServerConfig}` (default `{}`, `settings.ts:1760`), patch `mcpServers: {name: config|null}` (merge, null removes, `:2434`). Project overrides `projectSettingsOverrides[…].mcpServers` and `disabledSkills` (`:1332-1333`), patch `removeProjectMcpServer {projectId, name}` (`:2436`).
  - `disabledAgentMcpServers: [String]` (`:1628`) and patch `setAgentMcpServerOff {name, off}` (`:2347-2349`).
  - `dismissedMcpSignIns: [String]` (`:1624`).
  - `disabledSkills: [String]` (`:1765`).
  - `codexMcpToolApprovals: [{projectId, instanceId, server: t3-code | t3-code-direct, tool}]` (`:1761`), patches `rememberCodexMcpToolApproval`, `revokeCodexMcpToolApprovals` (`:2218-2219`).
  - `tools.agentMcpServers {}` → `{servers: [AgentMcpServer]}` (`rpc.ts:1024-1028`).
  - `ServerProvider.mcpStartupFailures?: [{name, canDisable, definedBy: agent | settings | project, projectId|null, signIn?: {threadId, providerThreadId}}]` (`server.ts:272-285`). MCP startup warnings moved from chat into Settings (50fa02dd91).
  - `system_notice.mcpSignIn.requested?: true` (`orchestrationV2.ts:1988-1992`): an agent just added the server at the user's request.
- Saving `mcpServers` needs the scopes in `requiredScopesForServerSettingsPatch` (`settings.ts:2467`).
- 5258: keys absent; show the section only when `mcpServers` is present in settings or `agentMcpServerUpdates` is advertised.
- Belongs mostly to settings-panels; this item lists the wire.

### A6. Machine load warnings (M)

- T3 at 6316: 70709c4d4d (#44713), 0319f32a2c (#45273), 8cb9a58986 (#55323).
- Wire: subscribe to `subscribeServerConfig` with `hostPressure: true` (`rpc.ts:2541`) only when the server advertises capability `hostPressure`; older clients reject the event (`ws.ts:2704`). Events `hostPressureUpdated` with `HostPressure {memory, cpu, io, disk: none | elevated | severe, diskFreeBytes|null, heaviestAgents: [{threadId|null, agent, memoryBytes, cpuCores|null}], macOSMemory?: {since, agentBytes|null}|null, severeSince?: {memory?, disk?, cpu?, io?}}` (`resourceTelemetry.ts:15-70`). `severeSince` resets a "hide until it clears" choice.
- CandyWrapper: `T3Client/ServerConfigFeed.swift:55-65` builds the subscribe payload; add the flag behind the capability, and a quiet banner. Idle cost: events arrive only on changes.

### A7. Read aloud (L)

- T3 at 6316: 66ff3db82e (#35910) and 17 follow-up fixes (section 6).
- Wire: HTTP, not the socket: `GET /api/voice/synthesis/:provider/models`, `POST /api/voice/synthesis/:provider/stream`, `POST /api/voice/synthesis/timings`, `POST /api/voice/synthesis/math`, local model prepare, download and cancel (`environmentHttp.ts:944-1003`), audio at `SPEECH_SYNTHESIS_AUDIO_PATH = /api/voice/synthesis/audio` (`readAloud.ts:69`). Client setting `readAloud {provider: off | system | local | xai | openrouter | elevenlabs, environmentId|null, model, voice, speed 0.7-1.5, language, skipCodeBlocks, backgroundPlayback}`, default provider `off` (`readAloud.ts:24-62`). Server secret `cloudSpeechCredentials.elevenlabs` (`settings.ts:1462`, `:1518`).
- CandyWrapper can use `AVSpeechSynthesizer` for `system`. Port after the core items.

### A8. Small shell fields that change what rows say (S each)

- `runningSubagentCount?` on the shell (`orchestrationV2.ts:2749-2750`): the running subagents badge while Working (cdfc3a783e, #48852). Absent means 0.
- Subagent `parked?: true` (`orchestrationV2.ts:1189-1194`): show an `idle` parked child as `waiting` (`orchestrationV2SubagentDisplayStatus`, `:1200-1205`, e3c46dd671).
- Workflow agent `stopped?: Bool` with `failed` means the run's Stop ended it, not a failure; `cached?: Bool` means a resumed run reused its answer (`orchestrationV2.ts:1082-1086`, b1601126ca). CandyWrapper's workflow views (`T3Store/SubagentWorkflow.swift`) show these as Failed today.
- `opens.scoredAt?` (`orchestrationV2.ts:539`): score decays from `scoredAt ?? openedAt` (8c1f751027). Fix wherever CandyWrapper ranks recent threads.
- `activeOrderAt?` on shell and thread: the time the Active order key was set (40a363ad7c).
- Conversation message `mediaSizes?: {destination: {width, height}}` (`orchestrationV2.ts:1690-1723`): size image placeholders before assets resolve (b5d79cfb35).
- Plan artifact `reportedByRunId?`, checkpoint `conversationOnly?: true`, notification `sourceRunId?`: decode only.
- Run `explicitQueue?: true` and the queue command's `explicitQueue` (`orchestrationV2.ts:951`, `:3866`): a separate turn the sender asked for, not a barrier for a later auto send (5fda4f7bff).
- `RUN_STOPPED_BY_USER_REASON = "Stopped by user"` and `"Stopped by the provider"` (`orchestrationV2.ts:733-734`): clients translate these two defaults (cb2e4f4ad7). CandyWrapper shows English only, so nothing to do.

### A9. Environment name, always-on machines, Auto limits, provider updates (S each)

- `environmentName` server setting, empty means the machine name (`settings.ts:1672`), capability `environmentName`; the descriptor's label follows it live (8623a6c9c6, #49799). Add a field in Settings → Environment.
- Capability `alwaysOn: Bool?` (`environment.ts`): false marks a machine that is often offline, so clients stop waiting on it and do not call it failing (56ac8dcc4a, #49772). Use it in the connection status text.
- `server.getProviderRuntimeModeLimits {instanceId, cwd}` → `{limits: [{mode, reason: managed-settings | user-settings | project-settings | settings}]}` (`server.ts:182-207`): show Auto as unavailable where Claude's settings turn it off (8468c7af68, #43162).
- `autoUpdateProviders` (default false, `settings.ts:1502`): per-environment automatic CLI updates (994926253a).
- `ServerProvider.investigatesCheckout?`, `modelsIncomplete?`, `ServerProviderModel.supportsAudioInput?`: decode only.

### A10. Settings patch shapes that avoid lost edits (S)

- Text generators: a patch entry may be `{update: TextGeneratorConfig}`, which replaces a generator only while it still exists (`settings.ts:1057`, `:2411-2416`, 0357238b18). Send it from `Features/Settings/TextGeneratorsSettings.swift:75-80` when editing an existing entry and the server advertises `textGeneratorUpdates`; keep the plain object for 5258.
- Thread search: `searchThreads` takes `projectIds?` (older servers ignore it) and `titlesOnly?`; `searchThread` find takes `near?: {before, after}` up to 256 characters each, so a hit opens at the snippet the result showed (`orchestrationV2.ts:5167-5184`, cd5733feec, 6750f93a65, 56d7f8df87).

### A11. Connection fixes in client-runtime with a CandyWrapper twin (S to M)

- 0c8e46b0bf (#44784) and 6337416e54: a request the socket leaves unanswered now triggers the same probe as foregrounding (`packages/client-runtime/src/rpc/session.ts` `awaitingReply`, `connection/supervisor.ts` near `:1229`). CandyWrapper's `T3Client/ConnectionSupervisor.swift:762` probes only on its own triggers. Port the "probe after an unanswered request" rule; run the timer only while a request is outstanding, so idle cost stays zero.
- 2682179a40 (#55415): on desktop system wake, a slow probe now races a replacement socket, as on mobile resume. CandyWrapper already observes `NSWorkspace.didWakeNotification` (`T3Client/PlatformSignals.swift:48`); check it races rather than waits.
- 42b24acdbd (#54180): a hung first HTTP request after wake no longer stalls connecting (`client-runtime/src/rpc/http.ts`). Check `T3Transport/EnvironmentHTTP.swift` has a timeout on the descriptor and auth reads.
- 87e2c1b38b, 28b572c589, b9afe8b6fa, 9c21fba6c5, 15a75a3aab, 44fd41b474, 83d45092ed: route racing and T3 Connect host fixes in `connection/`; compare with `T3Client/RouteCheck.swift` and `T3Client/Connect/` when porting.

### A12. T3 Connect host requests (M)

- 370da66dec (#49448): a headless host asks to join an account and a signed-in device approves it. Relay endpoints `GET /v1/client/host-requests`, `POST /v1/client/host-requests/:requestId/approve`, `POST …/reject` (`relay.ts:1196-1215`), `RelayHostRequest {requestId: hr_…, status: pending | approved | linked | rejected | cancelled | expired, environmentId, environmentPublicKey, hostKeyThumbprint, managedTunnelsEnabled, reported {hostName, platform, arch, version}, observed {country, city, asOrganization}|null, createdAt, lastSeenAt, expiresAt, decidedAt|null}` (`relayHostRequests.ts`).
- 3520bf5c44 (#51174): pairing directly over T3 Connect. Not read in detail (see "Not checked").

## 3. New RPC methods

| Method | Item | Gate on 5258 |
|---|---|---|
| `threadHandoff.options`, `.start`, `.cancel`, `.adopt` | A1 | `threadImport` on the destination |
| `threads.moveWorkspace` | A3 | `threadWorkspaceMoves` |
| `tools.list`, `tools.agentMcpServers` | A2, A5 | `agentMcpServerUpdates` |
| `mcpGateway.servers`, `.serverIcons`, `.signIn.start`, `.signIn.complete`, `.signOut` | Labs MCP gateway (`mcpGatewayEnabled`, 8532924644) | setting present |
| `server.getProviderRuntimeModeLimits` | A9 | method error |
| `issues.summaries` | GitLab linked issue summaries | `gitLabIssueSummaries` |
| `sourceControl.publishHost` | publish to a chosen host (863b413d83) | method error |
| `subscribeHtmlPreviewTheme {threadId, theme}` | HTML preview follows the theme | `htmlPreviewTheme` |
| `homeWidgets.subscribe`, `.delete`, `.applyEdits` | phone widgets only | skip |

New capabilities in `ExecutionEnvironmentCapabilities` (`environment.ts`): `sessionKeyPairing`, `worktreeLaunchWithoutBaseRef`, `textGeneratorUpdates`, `agentMcpServerUpdates`, `hostPressure`, `threadWorkspaceMoves`, `windowsDrivePaths`, `environmentName`, `threadGroups`, `runScopedThreadWait`, `threadImport`, `scheduledTaskSendMode`, `scheduledTaskGateScripts`, `voicePcm16`, `htmlPreviewTheme`, `gitLabIssueSummaries`, `wsAckWindow` (Int), `alwaysOn`. Connection info gains `tailscalePeer?: true`.

## 4. Optional bandwidth opt-ins

All are off unless the client asks, all mark their output, and a 5258 server ignores the unknown key. Port only with a recorded transcript per flag (section 5).

| Flag | Where | What changes | Marker |
|---|---|---|---|
| `compactShell` | `subscribeShell`, `getArchivedShellSnapshot`, `getThreadFamily`, `getOlderSettledThreads`, HTTP `compactShell=1` | shell rows drop default and derived fields per `THREAD_SHELL_WIRE_POLICY` (`orchestrationV2ShellWire.ts:55-128`) | `compactShell: true` on the item |
| `compactIds` | same | repeated ids, paths and models interned | `idTable: true` |
| `acceptShellDeltas` | `subscribeShell` | `cursor {sequence}` heartbeats and `thread.patched {sequence, location, threadId, patch}` | item kind |
| `acceptTextDeltas` | `subscribeThread` | `text-delta` items for message, turn item and plan text (`orchestrationV2.ts:4840-4877`) | item kind |
| `acceptCompactItemBodies` | `subscribeThread`, history HTTP `compactItemBodies=1` | settled reasoning, subagent and checkpoint bodies arrive as previews; fetch full bodies with `getTurnItem` | `textOmitted`, `promptOmitted`/`resultOmitted`, `filesOmitted` |
| `acceptPrunedOffWindowMessages`, `acceptHistoryGap`, `acceptDeferredTurns` | `subscribeThread` | smaller bounded snapshots | `historyGapCursor`, `deferredTurn` |
| `sparseSettings` + `settingsDefaultsDigest` | `subscribeServerConfig` | settings sent without defaults; later `settingsPatched {set, reset?}` | `compactSnapshot` event |
| `keybindingsOverridesOnly` + digest, `modelCapabilityProfiles`, `providerStatusDeltas`, `checkStampDeltas`, `discoveryDeltas` | `subscribeServerConfig` | smaller config events | event type |

The digest flags need T3's compiled defaults digest (`canonicalDigest.ts`), which ties CandyWrapper to one T3 version; skip those two. The text-delta and shell-delta opt-ins give the largest saving for an active turn (d7cdf038b0 reports over 80% of active-turn bytes).

## 5. Transcripts worth recording

Record with `scripts/record-transcript.swift` against the 6316 sandbox server, scrubbed, into `fixtures/transcripts/`:

1. `shell-6316-default`: `subscribeShell` with CandyWrapper's current payload, to prove the default shape still decodes (a regression guard for every item above).
2. `config-6316-default`: `subscribeServerConfig` with today's payload, showing settings without `linkedEnvironmentsEnabled` and with `promptSuggestionsEnabled: true` (B1, B3).
3. `thread-handoff-departed`: a thread moved between two sandbox servers, both sides' shells and the `handoff_request` card (A1, B2). Needs two linked sandbox servers.
4. `thread-tool-overrides`: `tools.list` and a `thread.tool-overrides.set` round trip (A2).
5. `thread-group-set`: Labs on, one `thread.group.set` (A4).
6. `shell-compact-deltas`: `compactShell`, `compactIds`, `acceptShellDeltas` together (section 4).
7. `thread-text-deltas` and `thread-compact-item-bodies`: one short `claude-haiku-5-5` turn each with the flag on (section 4).
8. `background-needs-user-action`: a task with `needsUserAction` (B5); needs an MCP sign-in wait, so record only if it can be triggered in the sandbox.

## 6. Checked commits that need nothing here

| Reason | Hashes |
|---|---|
| Mobile and React Native only | 65585f336a a8bbc2b241 8592f1b1b7 315de2f89e 2c9b6062ec 8d8409ed5e 0a5e0e3660 6a4651b206 1b82c023ff b02fad286e 4d7a7c2ad6 08adf303c1 44576f6fff e941ec9f41 734197d057 06ae492725 7f32f38ca2 39666ad48b 4d4d012f6e 92a3de5ac9 4e413bb483 7b435401ee 05abe46250 03ae445bfc 6209a302bb f74c481588 6db795afd7 85f40bb649 |
| Release, lint and refactor | 2e830d7733 8e229d05a1 d6af543d8f 3350c92fba d33531669d d06407a42c 67f96926f1 97e2fa51f3 adb10ec32b 5fd5923c17 |
| Contract input checks loosened (paths, whitespace, lengths); CandyWrapper sends nothing now refused | 063c422ee1 1afab281c8 de42051a87 fa44980f60 df49b4e9d6 f44640c005 65dc8c26aa 4861433a57 81ddaaa0e9 58787ed50b c5651d74d6 f6fe575b1b 8c259c2ac9 b94204ddb3 c9e231cdf3 fb85642e74 ac52b02cc9 7f08ea65b3 983d830407 7cd10cb55b 35e77aa5af 5fefe64ccb 6e926a7db7 e85c435113 77c017e93c 6b11bc9a54 a3efe4f640 c1bb10873c |
| Server-side behavior a client receives through existing fields (about 211 `fix(server)` and tool-scoped commits in `commits-wire.txt`, plus the scan of `commits-1-server-desktop-only.txt`) | by subject only; none adds a field beyond those in sections 1 to 3 |
| Attachment and file preview type detection (files area, not wire) | 3e0a40ff24 87132a26e8 799952446f b2d6cf46f5 c37f5a0cff 79eae1a751 18757dfdb2 a1181e85c7 99d0fc3c4a f38caf14bc 0df5a4422d 42da3af8a8 596f4999d3 dd76ed4f66 eee0bb25aa a716b513a4 20a23fa00a 6fbb5829a2 512f458beb 1d9b67f30f 70a0e60552 db45ccfc86 d395837a10 8099508415 7fb43516ad 7289d32435 7da7ba4342 437602077e 2e81399f16 58b59cda72 3d8b10a604 7fe1398614 47a165ab6e 9d4780d551 e82e651101 423f093084 c47666bc76 e4a8e5a4e0 d80877f41b f66f15bc09 93cf57479e 7125f83582 824b5c004b f7a0313a17 5e84c54fe7 f2cb0959d8 05d2bfd73c 1781df15ca de6a73ad43 e79ff1d7d2 5799114a4f 54595428c8 a3c54203db c03c926523 69321a9b84 b0300e44e9 0d1192c443 9e5c3877e1 ed1442d739 3910d5a8e6 b6d8a942b9 d0f809d4fd 2d4ac16cf8 93809d26c2 |
| Project monograms, text direction and grapheme splitting | 002ad240ca 901a17c1a8 504d1240e8 d17aa43c82 c63dd2fc73 c0b79173ab 196468bc26 333aa7b9dd 182822130e fc6ba3dab8 2c29830e37 a52a0f7b38 87b1c014b6 e82da03f76 0becaf00e8 8bb108ae52 7644606415 68331846c0 4770e609d9 ad292400a2 671cf9b7cf 06a4ce71e9 09f80c858b fde543c058 c51557c993 5099905753 752a21fd04 e93ea8fe31 7f68481dc8 |
| Read aloud follow-ups (A7 ports them together) | a368e4d82b cf7ede64a5 6f893b22fc def874ed0c 6ef825de92 bb18f08ce5 d96c89a827 e36c930a58 56df309ba1 f407009db6 9c6d6f124d 3be79cbadd 31bb356553 167a917b29 a902a2e3c9 10f8963c67 f2a767efb4 |

## 7. Shared text helpers that CandyWrapper ports (hand to the thread and files areas)

These `fix(shared)` and `fix(client-runtime)` commits change text logic, not the wire. CandyWrapper ports some of these helpers (`commandLabel.ts` has 10 citations in the Swift code, `toolOutput.ts` 13, `paletteSearch.ts` 12, `threadLinks.ts` 8), so a parity sweep with each helper's test vectors is worth one task per group. I did not check each against Swift.

- Command labels and embedded script highlighting (`commandLabel.ts`, 64 commits): bcf2efdf0a 567aa0b141 e63b9ada75 2d959c7e88 6ea7f15422 c30c775536 1775c0093f 38aaacd480 c5c6e5a739 182361580f 76acabd0a3 31b782758b 0ccda30f2d e8fccd331c 9677111b74 dfaeb82a29 13c770aa96 0ece062844 8e8519385d 42f4bcf63f 4f3c1a30ac 6db544bf21 768e755253 2c8b5d1b83 882392ab7a cbcdaed008 3ad8847ad8 754d558b18 ef8a3830b0 8ccce44431 530f0ed423 4e34478b78 29840822c2 cc6e771595 763e1b6b9a 3cbde02047 8ba60a41bb f8ffcf6181 4cf5a21959 69037c64f7 84e358789f 67aa03c29e d6b0620d0f e875148eba 2f087fd804 a1e2203b96 400365efc6 c2da1308b9 7c58956c39 5c8f0a03ca 14d2d36394 0e3f6e7af1 b24897467e 34f2cfa9b3 370bbc56d6 d65a9e33d5 4608c9be73 6df378082e 556789f1ad 45099f95e1 39d0e0f6f9 7341c1a516 e3cd83a299 f6d974920b 3168356a62.
- Command output and terminal escape handling (`terminalOutput.ts`): 25525f9483 6ea8886e8f 6a297f5dc9 898b83410d 38f3bdb7f9 f0a2574793 83bb098614 264bb3b55a c9771b7717 34524fa647 2547fb284f aaa69f0bad be0f379441 f0d930845d c91360fc96 db6d4d7224 ad17ea38b9 115af84fd9 6d1fd87bd7 ec888b26ee 0725763bd2 0237b4b901 5bd924c8f0 6b51262207 a981d8f97f 01cb3020b5 53e2d9f168.
- File links, chips and Codex citations (`fileLinks.ts`, `markdownLinks.ts`, `codexFileCitations.ts`): 4c8a324e8f 4f5d613a3d 0c4e7d8a4c a7ead0ea7f 8ac2613d78 52a4afe2fb d78106d5cc 82149221e7 5bd72c5997 6252f1f203 a4ab2c51e3 b9c1337a84 061a3bb3df 728f9072da bf3dec9b5b eb023250fd 49f8de130a 39bc9cf775 3249d18d54 2650c4ac43 2d8b4ca8de 445255964a ffa7fb97a9 b992c196d4 7fa12e1109 81feb25cbe 03f1f7a45c 6c0626ae60 686b7a3b7d fbafa84905 b3cd1f6939 00b469ab58 be8b9d800d 9979fb07f9 d0bac93c86 d02ab95544 45ece4f324 8321c63f53 f37452af9b fadb0da036 4c97f4ed4e d09f113f26 02b7a756a3 7df90826bf 47471613f3 40b855b184 60fbbc7c8e 37d3d199e8 b23b6ff6fc 7fc9303169 aa04196e0c.
- Markdown, footnotes and proposed plan titles: a03617a312 c1b3254791 8bbdd33667 e0370221a4 7848ed0bf9 afc71642c9 dcee01cbfd b79a254620 a853a4aafe fc7cfe96f1 b1b92ca6fa 533019332e 1a7fe44843 46f30f3b3f 7bd15af508 71eadb564f caefe8aeae dce890554f 58be4edcad 81067ae2c3 a80df809d5 90f7537107 c11390fa83 51a2cae15e 00807f2ddd 3044b8ba5b d93ad2704d 2c5bbcd1ac 211e93f91d 6e398d622a f39cce1a0e e003d938f9 116ca367d2 ea37398753 48a7249eb2 06a4ce71e9 0c79c8413f 8d704755b9.
- Git remotes and repository keys: c6df984916 c203d93314 0f181324a5 28972b0dbc 0f78747290 9a5c9ddc7d 420314ce41 b391d7f861 579b5f4ae9 812fecef53 51a7e38023 17ce84432d bb6bb516b6 5faf5976d1 94e4f67a9b f6cba0d1d6 91e00d967d 218db096c6.
- Palette and thread search: 28d875d089 e1fe44d211 1390cf9d37 7dda56fd5f 191c2a342e 0b309b121e bffe728df3 8961b8b654 625ace6b01 94b6e46a93 0919b795f5 298fdda00e fc0553ac85 8020fad417 891b0192b5 a503aee062 4486ca2462 de3cb7a90a.
- Pull request search, labels and media (`pullRequestQuery.ts`, `pullRequestMarkdown.ts`): 8124f2e973 e67034a885 0f1ad2f97f d588352064 1c2770d735 abbca876d4 8844a69bc8 a9b301f927 790011923a c15bce5193 889bbe0ffe 462227c2da aea941a36e a32c694d81 0077a0db1e 4a26c79d81 bc6fdf64d5 f3de72d8ff 343c22e041 327605b580 bebd041103 439e1bf987 0dbad6b5fd ec69cacfea 8553ca9006 c657e0d494 dcc42cce7a 7704d2534a c094e3bff9.
- Grep and ripgrep result grouping: a6e147bbec cbcc74737d 209dfb170a ef0c28e2b9 fe6344830b 71f0ab2aa2 81fe483072 6a1b5f00d5 4634157f89 e6d44cecc2 a71d749335.

## Not checked

- `packages/client-runtime` state files were read only where they define a wire rule: `threadStatus.ts`, parts of `threadShell.ts`, `peerLinks.ts`, `models.ts`, `linkRequest.ts`. I did not read `threadFeed.ts` (3,519 new lines), `threadListLayout.ts`, `threadSubagents.ts`, `steadyShells.ts`, `threadHistoryMerge.ts` or `threadHistoryAutoLoad.ts`. Their sidebar and timeline effects belong to the composer-sidebar and thread areas.
- `0f624e48ad` (load 2x more earlier turns, reach the last user message): the history page gains `hasEarlierUserMessage`, `detached` and `deferredTurn`, all optional. I did not check CandyWrapper's page size or whether it should request the larger page.
- `1afc29bef5` (an idle parent shows Input while a child's question waits): a change to `pendingSubagentRequest` derivation in `state/threadShell.ts`. Not compared with `T3Store/SidebarModel.swift:208`.
- `83bdae15dc`: `isOlderSettledThread` now also needs `delegatedFrom == null` (`orchestrationV2.ts:2914`). CandyWrapper's `ShellReducer.swift:324-326` uses `lineage.isListed`; I did not confirm whether a task delegated from a linked environment can reach that path.
- T3 Connect direct pairing (3520bf5c44) and the full `relay.ts` host enrollment flow: only the contract was read.
- The MCP gateway (A-table row) and `issues.summaries` payloads: names and gates only.
- Pull request merge queue status (b8d02186f1) and the 64-line `pullRequest.ts` diff beyond `subscribeRefreshes`: left to the PR area.
- `server.ts` provider check stamps and discovery deltas: confirmed gated, shapes not copied here.
- The scan of `commits-1-server-desktop-only.txt` was by subject keyword (client, shows, status, queue, settled and similar), not line by line.
