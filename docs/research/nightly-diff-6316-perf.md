# Nightly 6316 perf catch-up

The perf commits between 5258 and 6316, checked against CandyWrapper's Swift code. Commit list: `~/CandyWrapper-research/sandbox/catchup-6316/commits-perf.txt`. T3 paths are in the 6316 tree (`~/CandyWrapper-research/t3code-6316`) unless marked 5258.

## Summary

- 386 commits read by subject: 176 are `perf(server)`, `perf(desktop)`, `perf(windows)` or `perf(cli)`, 9 are mobile or voice, about 150 are `perf(web)` React re-render or web-library fixes, and about 50 touch `client-runtime`, `shared` or the wire.
- The wire is where the gain is. T3 added 9 client opt-ins in this range, all marked `[NBR]` (no breaking release: old servers ignore them). CandyWrapper sends none of them, and also skips 2 thread opt-ins and 3 config opt-ins that 5258 already had.
- The likeliest cause of the user's 11% CPU at rest (docs/perf/2026-11-27-cpu-1.20.0.md) is not a T3 commit. T3's server bumps `thread.updatedAt` on every event, so every batch a working thread or subagent streams is a real shell change, and CandyWrapper runs about 20 whole-snapshot passes on the main thread for each one (item P1). T3 shipped about 40 web commits titled "no longer re-renders on streaming shell ticks" for the same cause.
- The likeliest cause of the spike on switching into a long thread with subagents, in Redesign: `readSubagentCosts` downloads and decodes every changed subagent child's full projection when a parent opens (item P2). 6316 serves the four slices the cost needs without transcripts.
- Headline ports: shell-tick filtering (P1), slice reads for subagent cost (P2), visit throttle 10 s to 60 s (P3), `acceptDedupedBodies` and `acceptCompactIds` on the socket (P4), streamed text deltas (P5), compact shell wire with `thread.patched` deltas (P6), provider status deltas (P7).
- Breaks: none. Every opt-in is additive and ignored by 5258 servers. Two traps: text-delta `offset` counts UTF-16 code units, not Swift `Character`s (P5), and `keybindingsOverridesOnly` and `sparseSettings` need a digest of T3's own defaults, which CandyWrapper can't reproduce safely, so they are left out (P7).
- Nothing here was measured. Each item names the benchmark or test that proves it.

## Ranked port list

Ranks weigh what the user feels: CPU at rest with agents working, thread switching, streaming CPU, memory with long threads, then bytes and launch.

### P1. Shell ticks run every main-thread consumer (M, no T3 commit, likely cause of the 11%)

What happens now. Every shell change reaches the main thread through `ShellSession.pull` (App/Sources/ShellSession.swift:496-517), which calls `onSnapshot` and `onDisplaySnapshot` with the whole snapshot. The `ShellChangeSet` that says which threads changed is dropped there. `Environments.shellChanged` (App/Sources/Environments.swift:689-695) then runs `triage.apply`, `optimistic.apply` and `MergedShell.set` over the whole snapshot, and `merge()` (Environments.swift:867-872) copies every environment into one snapshot, runs `markDelegatedUnderParent`, calls `sidebar.setSnapshot`, `onShell` and six observers: `SettingsController.shellChanged`, `RunningThreadKeepAlive.update`, `WindowTitleController.update`, `SidebarCommands.deleteLeftoverHelpers`, `OrchestratorCleanupRunner.shellChanged`, `UpdateEverything.holdMayHaveChanged`. `onShell` lands in `ThreadSession.shellChanged` (App/Sources/ThreadSession.swift:2244-2255), which runs `updateNoProjectsHero`, `dropMissingThread`, `composer.projectsChanged`, `git.refresh` (GitController.swift:155-177, ends in `render()`), `files.shellChanged`, `scripts.refresh`, `pullRequests.sync`, `lineage.sync`, `sideChats.sync`, `issueStates.sync` and `syncVisit`, which scans `sidebar.snapshot.threads` for the open thread (ThreadSession.swift:1852).

Why it fires constantly. T3's `applyToProjection` sets `thread.updatedAt = event.occurredAt` for every non-cleanup event (apps/server/src/orchestration-v2/ProjectionStore.ts:1347-1361), and the shell row carries it (ProjectionStore.ts:2693). The shell stream coalesces per log batch only (ShellStream.ts:650-669). So a streaming subagent changes its shell row on every batch, and `ShellReduction.applyShellStreamEvent` (Packages/CandyKit/Sources/T3Store/ShellReducer.swift:107-115) can't drop it as unchanged. With three subagents working, the chain above runs up to once a frame while the user does nothing. The user's sample showed `ComposerRefreshCoordinator.refresh` and `ThreadLineageController.sync` on shell events, which fits.

What T3 does at 6316. Each consumer reads a narrowed selector, so a row's `updatedAt` moving re-renders only what shows that row. The commits: c3bb57696a #56123, ccf6d99fde #55462, 0a4ca6240f #56003, 06dc45464f #56002, c7accae9b2 #56069, 57891c20e0 #56068, f0fbf25a16 #56228, 966119c58f #56252, c731ea3235 #56276, dc52a4e5f5 #56348, 99972464ec #56379, c635788f87 #56386, 7d3d0e979b #56415, c306bc1a07 #56722, 73accd3c59 #56869, e783df705d #57064, 47bf4984d8 #57098, 3b689a02f9 #57122, 2120ce3344 #57149, 6782b7d5a6 #57185, 88cc565aed #57218, 13373bc8b6 #57233, 199e6c6a6e #57243, 1c4b7588e8 #57261, cf9548a53d #57269, 8075880ac8 #57242, 014ece3066 #57250, 4f41819e85 #55778, 6094bcd2b5 #55805, ab411e5afe #55818, ef54fc1eb7 #55410, d6f205312c #55087, 74a760e0f1 #54962, 7cfca0252c #43117.

The fix.
1. Keep the change set. `ShellUpdate.changes` already lists inserted, updated and removed thread and project ids. Pass it from `ShellSession.pull` to `onDisplaySnapshot`, and from `Environments.shellChanged` to `merge()`, scoped with `EnvironmentScope.key`. `MergedShell.lastChangedThreadIds` already holds the scoped ids that changed.
2. Add a pure classifier in T3Store, `ShellTick.classify(before: ThreadShell, after: ThreadShell) -> ShellTick.Kind`, that returns `.activity` when the two rows differ only in `updatedAt`, `latestVisibleMessage`, `itemCount`, `visibleItemCount`, `activityRunStartedAt` or `latestRunQuiet`, and `.structural` otherwise. Compare with the fields cleared, as `ThreadReduction.growsStreamingText` does for turn items (ThreadReducer.swift:476-495).
3. In `merge()` and `ThreadSession.shellChanged`, when no project changed and every changed thread is `.activity` and none is the open thread or in its lineage family (`ThreadLineageController` already knows the family): call `sidebar.setSnapshot` with the changed ids (the sidebar's `SidebarListCache` already rebuilds only those rows) and skip the rest. When the open thread is among them, run only `syncVisit` and `lineage.sync`. Each observer that reads only structure (`deleteLeftoverHelpers`, `OrchestratorCleanupRunner`, `UpdateEverything`, `SettingsController`) gets the same guard. `RunningThreadKeepAlive` and `WindowTitleController` need status and title, which `.activity` excludes, so they can skip too.
4. `syncVisit` looks the open thread up by scanning `sidebar.snapshot.threads`. Keep an id index in `Environments` next to the merged snapshot, or pass the open thread's row in.

How to prove it.
- `ShellTickTests` in `Packages/CandyKit/Tests/T3StoreTests`: rows that differ only in the activity fields classify `.activity`; a status, title, branch, `pendingRuntimeRequest` or `archivedAt` change classifies `.structural`.
- `PerfBenchmarks`: `shell_tick_500` applies 50 `thread.updated` items that bump `updatedAt` and `latestVisibleMessage` on one of 500 threads to a `ShellStore`, then times `takeUpdate()` plus `MergedShell.set` and `merged(order:)`. That measures the T3Store half.
- In the app: add `--measure-shell-ticks` that logs the main-thread time of each `Environments.shellChanged` call to stderr, run three sandbox threads with `claude-haiku-5-5` writing a long answer, and compare app CPU over 30 s before and after. A `sample` during that run should show `ThreadSession.shellChanged` gone from the main thread. This needs the screen lock only if the window has to be key.

Default themes and Redesign: no visible change.

### P2. Subagent cost reads download full child projections (S, 63e3dfc951 #48483, likely cause of the switch spike)

What happens now. In Redesign, `setCost` (ThreadSession.swift:1686-1696) calls `readSubagentCosts` (ThreadSession.swift:1730-1764) when a thread opens, and again on every non-streaming projection push while the gallery is open. It walks every subagent under the thread and, for each child whose `updatedAt` moved, calls `orchestration.getThreadProjection` with only `threadId`, decodes a full `ThreadProjection`, and runs `ThreadCostEstimate.own` and `ThreadImageGallery.collect` on it, two children at a time. The comment there notes about 80 MB at peak for a 20 MB child. Working subagents move their `updatedAt` on every event, so with the gallery open each parent push reads them again. The user runs Redesign with several subagents, which matches the 26% and 113 MB on switching.

What T3 does at 6316. `getThreadProjection` takes `fields`, `subagentId` and `omitCheckpointFiles` (packages/contracts/src/orchestrationV2.ts:4547-4556). With `fields` set and neither `turnItems` nor `messages` in it, the server reads only those record slices with `getThreadRecords` and skips transcripts (apps/server/src/ws.ts:2999-3093). Without `fields`, 6316 answers a bounded window (`THREAD_HISTORY_SNAPSHOT_ROW_LIMIT`), so CandyWrapper's cost for a long child is already computed from a partial projection today.

The fix.
- Cost: send `{"threadId": id, "fields": ["runs", "attempts", "nodes", "providerTurns"], "omitCheckpointFiles": true}`. `ThreadCostEstimate.own` reads only `thread`, `runs`, `attempts`, `nodes` and `providerTurns` (Packages/CandyKit/Sources/Features/Thread/ThreadCostEstimate.swift). The answer has empty arrays for the rest and `visibleTurnItems: []`.
- Images: `ThreadImageGallery.collect` needs `visibleTurnItems`, which a slice read leaves empty. Read images only while the gallery is open, with the plain bounded read, and not as part of the cost read on open.
- Old servers: Effect's `Schema.Struct` ignores unknown keys, so a 5258 server answers the full projection, as today. Check that once against the 5258 sandbox before shipping.

How to prove it. A `ThreadCostEstimateTests` case that a slice-shaped projection (empty messages, turn items and visible items) gives the same `own` cost as the full one. A `PerfBenchmarks` case `subagent_cost_decode` that decodes the huge-thread fixture in full and as a slice (the same JSON with the transcript arrays emptied). In the app, read `footprint` before and after switching into a sandbox parent with three children that each ran a few tool calls.

Default themes: cost reads run only in Redesign today. Redesign: no visible change; the figure arrives sooner.

### P3. Visits while watching a streaming thread (S, 63e3dfc951 #48483)

What happens now. `ThreadVisits.decide` (Packages/CandyKit/Sources/T3Store/ThreadVisits.swift:9, 39-43) sends `thread.visit` at most every 10 s while the user watches a streaming thread. Each visit is a command, which writes an event, which bumps the thread's shell row for every connected client, which feeds P1.

What T3 does at 6316. `VISIT_DISPATCH_THROTTLE_MS = 60_000` and a new `VISIT_RETRY_THROTTLE_MS = 10_000` for a pending retry (packages/client-runtime/src/state/threadVisits.ts). An unseen completion or an unseen wake still sends at once. The wake test: `wokeAt` is newer than the latest of `lastVisitedAt`, the last accepted `updatedAt` and the last dispatched `updatedAt` (the "hasUnseenWake" block in the 63e3dfc951 diff of threadVisits.ts).

The fix. `throttleMs` to 60,000; a retry after a failed dispatch waits 10,000; add the unseen-wake bypass next to `unseenCompletion` at ThreadVisits.swift:39-43.

How to prove it. `ThreadVisitsTests`: a streaming thread watched for 59 s sends one visit, not six; a completion sends at once; a wake newer than the last dispatch sends at once.

### P4. The socket doesn't ask for deduped bodies or compact ids (S, already in 5258)

What happens now. `ThreadReducer.subscribeInput` (Packages/CandyKit/Sources/T3Store/ThreadReducer.swift:625-633) sends `acceptBoundedSnapshot`, `acceptCompactTurnItems` and `acceptDeferredWork`, but not `acceptDedupedBodies` or `acceptCompactIds`. The HTTP snapshot asks for both (Packages/CandyKit/Sources/T3Protocol/Domain/ThreadStream.swift:169-173), and `ThreadWireRestorer` already restores them on the socket path (ThreadPayloadRestoration.swift:186-218, used by ThreadStore.swift:25). Without dedupe, every streamed token of an assistant reply sends the whole text twice: once in `message.updated` and again in the mirrored `turn-item.updated`.

What T3 does. `acceptDedupedBodies: true` always and `acceptCompactIds: true` with bounded snapshots (packages/client-runtime/src/state/threads.ts:1665-1683).

The fix. Add both to `subscribeInput`. `ThreadPayloadRestoration.snapshot` already expands the `ids` table of a socket `snapshot` item (ThreadPayloadRestoration.swift:51-52).

How to prove it. A transcript test in `T3ProtocolTests`: a recorded stream with `textOmitted` turn items restores to the same projection as the full stream. Count bytes of a streamed reply with `CANDY_RPC_TRACE` before and after; expect close to half.

### P5. Streamed text deltas (M, d7cdf038b0 #48441)

What happens now. Each token arrives as a full `message.updated` or `turn-item.updated` carrying the whole text so far, so a reply of n characters moves and decodes O(n squared) bytes. `ThreadReduction.apply` then copies the arrays and `growsStreamingText` compares the whole raw item.

What T3 does at 6316. With `acceptTextDeltas: true` on `subscribeThread`, the server sends a new stream item kind (orchestrationV2.ts:4840-4877):

```
{"kind":"text-delta","sequence":N,"target":"message","id":MessageId,"mirrorItemId"?:TurnItemId,"offset":Int,"chunk":String,"occurredAt":ISO,"updatedAt"?:ISO,"mirrorUpdatedAt"?:ISO,"done"?:true}
{"kind":"text-delta","sequence":N,"target":"turn-item","id":TurnItemId,"offset":Int,"chunk":String,"occurredAt":ISO,"updatedAt"?:ISO,"done"?:true}
{"kind":"text-delta","sequence":N,"target":"plan","id":PlanId,"mirrorItemId"?:TurnItemId,"offset":Int,"chunk":String,"occurredAt":ISO,"mirrorUpdatedAt"?:ISO}
```

Apply (packages/client-runtime/src/state/orchestrationV2Projection.ts:533-720): find the record by id from the end. A message must be `streaming` and its text length must equal `offset`; a turn item must be `assistant_message`, `reasoning` or `proposed_plan`, `streaming`, `status == "running"`, and for a mirror its `messageId` or `planId` must match; a plan must be `kind == "proposed_plan"` with status `draft` or `active`. Append `chunk`, set `updatedAt` (`updatedAt ?? occurredAt` for messages and turn items, `mirrorUpdatedAt ?? ...` for the mirror), set the projection's `updatedAt` to `occurredAt`. `done: true` sets `streaming = false`, and on a turn item also `status = "completed"` and `completedAt = updatedAt`. Then update the mirror item the same way and upsert or remove its visible row as for `turn-item.updated`.

Mismatch: any failed check returns null. The client keeps the sequence before the delta, marks the thread synchronizing and resubscribes for a snapshot. After `MAX_TEXT_DELTA_RESYNCS = 2` mismatches it stops sending `acceptTextDeltas` for that thread (threadStream.ts:34, threads.ts:853-875, 1662).

Trap: `offset` and the length check use JavaScript string length, so UTF-16 code units. Compare with `text.utf16.count`, never `text.count`.

CandyWrapper changes.
- `ThreadStreamItem` (ThreadStream.swift:282-350): add `case textDelta(TextDelta)` with the three targets; it carries `sequence`. Today an unknown kind decodes to `.unknown(kind:sequence:)`, which only moves the cursor, so this must land together with the opt-in.
- `ThreadReducer.apply` (ThreadReducer.swift:400-422): advance the sequence, apply, set `changes.onlyStreamingText = true` unless `done`. A mismatch returns a flag that makes `ThreadStore` call `resetForResynchronization` and resubscribe, and counts toward the limit of 2.
- `ThreadWireRestorer.restore`: a delta must also update its remembered message body (`sources.remember`), or a later deduped turn item restores stale text.
- `SubscribeThreadInput`: add `acceptTextDeltas`.

How to prove it. `ThreadReducerTests`: a stream of deltas gives the same projection as the equivalent full events, including an emoji and a CJK chunk; a wrong offset asks for a resync; after two the input drops the flag. `PerfBenchmarks`: `huge_reduce_stream_delta` against `huge_reduce_stream` (2.38 ms per word at 4928).

Peer links do the same since dd264fcbeb #56325 (`acceptTextDeltas` and `acceptCompactItemBodies` on the peer-link subscription, packages/contracts/src/peerLink.ts:131-137). Port that after this one if peer links show streaming replies.

### P6. Compact shell wire and shell patches (L, 005e265698 #48467, 161b1546cd #56499)

What happens now. Every shell `thread.updated` carries the full row, about 60 fields, and the snapshot carries every default.

What T3 does at 6316.
- Ask: `compactShell: true`, `compactIds: true`, `acceptShellDeltas: true` on `subscribeShell` (orchestrationV2.ts:4584-4589; client shell.ts:1177-1179). `compactShell=1&compactIds=1` on `GET /api/orchestration/shell` (environmentHttp.ts:775-785). `compactShell` and `compactIds` on `getThreadFamily`, `getOlderSettledThreads` and `getArchivedShellSnapshot`.
- Expand, in this order (packages/contracts/src/orchestrationV2ShellWire.ts:581-620). If the body has an `ids` array, delete it and replace each integer in these places with `ids[n]` when it is a valid index of a string: project `id`, `workspaceRoot`, `defaultModelSelection.instanceId` and `.model`; thread `id`, `projectId`, `providerInstanceId`, `branch`, `worktreePath`, `activeProviderThreadId`, `latestRunId`, `activeRunId`, `modelSelection.instanceId` and `.model`, `lineage.parentThreadId`, `lineage.rootThreadId`, each of `providerInstanceHistory`; `projectId` in `olderSettled.counts` and `counts` (lines 509-571). Then, if `compactShell: true`, delete it and fill defaults: missing snapshot arrays (`projects`, `threads`, `archivedThreads`, or `threads` and `counts` on an older-settled page) become `[]`; on each thread, the "null" keys of `THREAD_SHELL_WIRE_POLICY` become null, the default keys get their value (`createdBy` "user", `creationSource` "web", `runtimeMode` "full-access", `interactionMode` "default", `status` "idle", `itemCount` 0, `pendingGuestMessageCount` 0, and false for `latestRunStopRequested`, `latestRunBackgroundWake`, `latestRunQuiet`, `blockedOnThreadWait`, `hasActionableProposedPlan`), `pendingBackgroundTasks` and `providerInstanceHistory` become `[]`; `providerInstanceId` comes from `modelSelection.instanceId`, `visibleItemCount` from `itemCount`, `updatedAt` from `settledAt` else `createdAt`, and `lineage` defaults to `{parentThreadId: null, relationshipToParent: null, rootThreadId: id}` with the same per-key fill when present (lines 54-128, 203-287). Projects: `defaultModelSelection` null, `scripts` `[]`, `updatedAt` from `createdAt` (lines 130-147, 303-308).
- New stream items: `{"kind":"cursor","sequence":N}` moves the cursor only; `{"kind":"thread.patched","sequence":N,"location":"active"|"archive","threadId":...,"patch":{...}}` (orchestrationV2.ts:2791-2870, 2999-3041). Apply (packages/client-runtime/src/state/shellReducer.ts:125-139, 192-215): an `archive` patch removes the thread from both lists; an `active` patch of an unknown thread only moves the cursor; otherwise each key present in `patch` replaces that field, `null` included, and the row leaves `archivedThreads`.

CandyWrapper changes. `ThreadShell` is a typed struct (Packages/CandyKit/Sources/T3Protocol/Domain/ThreadShell.swift), so expand at the `JSONValue` level before decoding, in one `ShellWireExpansion` function used by `ShellStreamItem`, `ShellSnapshot`, `OlderSettledPage` and the family read. `thread.patched` needs a JSON merge: keep the last raw row per thread in `ShellReducer`, or encode the row back to `JSONValue`, merge, decode. The patch's keys also feed P1's classifier for free.

How to prove it. `ShellWireTests` with a recorded compact snapshot and patch stream (`scripts/record-transcript.swift` against the 6316 sandbox on 47392) that expand to the same rows as the full stream. `PerfBenchmarks`: `shell_snapshot_decode_500` full against compact.

Ported 2026-12-17 (shellwire-6316). Two corrections to the notes above: a patch for a thread the client doesn't hold leaves the cursor where it was (shellReducer.ts:204-205), and the server sends archive moves as `thread.removed`, so an archive patch is only handled, not recorded. `ShellWire` (T3Protocol) expands compact bodies before the typed decode, and only when `ids` or `compactShell` is there. `ThreadShell.patched` decodes just the patched fields. The reducer passes the threads that only activity patches moved to `MergedShell.set`, which skips its row comparison for them. Release, 500 threads, `CW_BENCH=1`: `shell_snapshot_decode_500` 6.76 ms for 843,546 bytes against 6.55 ms for 271,016 compact; 50 items decoded on the main thread, 0.39 ms as full rows against 0.046 ms as patches; decoded and reduced, 18.1 ms against 17.9 ms. Expanding every null key, as T3 does, made the compact decode 2% slower than the full one, so expansion fills only the four keys `ThreadShell` reads as `Tristate`.

### P7. Server config opt-ins (M, 4fcbd5596a #48446, 31b54575f6 #48486, 1c05ccbc42 #46798)

What happens now. `ServerConfigFeed.start` (Packages/CandyKit/Sources/T3Client/ServerConfigFeed.swift:55-65) sends `environmentThemes`, `usageLimitSources`, `usageLimitsCommand` and, when advertised, `workspaceSnapshotsOnDemand`. Every provider health poll that changes only `checkedAt` sends the whole `providers` array, which `ServerConfigEvent.providerStatuses` decodes (Packages/CandyKit/Sources/T3Protocol/Domain/ServerProviders.swift:576-578) and `ComposerController` applies (App/Sources/ComposerController.swift:665, 688). That wakes the idle app on every poll.

What T3 does at 6316 (packages/contracts/src/rpc.ts:2527-2567, apps/server/src/ws.ts:700-770).
- `providerStatusDeltas: true` (in 5258 already): provider changes arrive as `{"type":"providerStatusDeltas","payload":{"providers":[...]}}`, where an entry for a known `instanceId` leaves out `models`, `slashCommands` and `skills` when unchanged; rebuild with `applyServerProviderDeltas` (packages/contracts/src/server.ts:383-414): take the held lists, and drop a provider whose lists you never held. A poll that changes only `checkedAt` sends nothing at all when `checkStampDeltas` is off.
- `checkStampDeltas: true`: those polls send `{"type":"checkStampsUpdated","payload":{"providers"?:[{instanceId, checkedAt, ...}],"usageLimitSources"?:[...]}}`. Take it only if something shows `checkedAt`; else leave it off and get silence.
- `modelCapabilityProfiles: true`: the snapshot arrives as `type: "compactSnapshot"` with `modelCapabilityProfiles` and models pointing at them by `optionProfileId`; expand with `expandProviderModelCapabilities` (server.ts:426 and below).
- `discoveryDeltas: true`: late open targets and endpoints arrive as `discoveryUpdated`.
- `providerCatalogsOnDemand` and `providerCatalogDigests` (5258): leave machine slash commands and skills out of the config, loaded per cwd. CandyWrapper already loads per-cwd snapshots (ProviderWorkspaceSnapshots.swift), so this is a smaller follow-up.
- Leave out `keybindingsOverridesOnly` and `sparseSettings`: both need a digest of T3's compiled defaults. A wrong digest only falls back to full, but a matching one strips fields CandyWrapper then lacks.

How to prove it. `ServerConfigFeedTests`: a `providerStatusDeltas` event without `models` keeps the held models; one for a provider never held drops it; a `compactSnapshot` expands to the same providers as the full snapshot. An idle run of 10 minutes against the sandbox with `CANDY_RPC_TRACE` should show no config frames.

### P8. Deferred folded turns (M, dd0f472a53 #48522)

T3 says -72.5% gzip on a cold open. With `deferTurns=1` (only together with `deferWork=1`) on the bounded snapshot and plain history pages, and `acceptDeferredTurns: true` on the subscription, a folded completed turn's replies, older settled subagent items and checkpoints also hide behind the Worked-for anchor (environmentHttp.ts:787-820, orchestrationV2.ts:4713-4716). The anchor's `deferredWork` gets `deferredTurn: true` when the range leaves out messages or subagents. A `view=work` page that honored it carries `deferredTurn: true` and `messages: [...]`, the records of its message items.

CandyWrapper changes: add the flags next to `deferWork` (ThreadStream.swift:153-173, ThreadReducer.swift:625-633). `applyDeferredWorkPage` (ThreadReducer.swift:575) merges `page.messages` into `projection.messages`. Fallback as T3 (threads.ts:543-544, 1196-1220): if a work page for an anchor marked `deferredTurn` comes back without `deferredTurn: true`, stop sending `deferTurns` for this thread and reload the snapshot without it.

How to prove it. Extend `DeferredWorkTests.anOpenedGroupMatchesTheFullThread` with a folded turn that has a reply and a subagent. Bytes of the huge fixture snapshot with and without.

### P9. Pruned off-window messages (S to M, 282678e9c4 #48472)

`pruneOffWindowMessages=1` on the bounded snapshot and `acceptPrunedOffWindowMessages: true` on the subscription and on `getThreadProjection` drop completed assistant message records outside the window from running turns. The client rebuilds them from paged turn items: `messageFromHistoryTurnItem` and `mergeRestoredHistoryMessagesIntoProjection` (packages/client-runtime/src/state/threadHistoryMerge.ts:315-400), called after each history page (threads.ts:1344) and in `threadStream.ts:119`. Port them into `ThreadReduction.mergeOlderHistory`. Test: a page whose items have no message records restores them; held records stay.

### P10. Preview-compact item bodies (M, f2da69d4fd #48506)

`compactItemBodies=1` on the snapshot and history pages, `acceptCompactItemBodies: true` on the subscription. Settled reasoning longer than 240 characters arrives as a 200-character preview with `textOmitted: true`; settled subagent items and records send prompt and result previews of 280 and 320 characters with `promptOmitted` and `resultOmitted`; checkpoints send `filesOmitted` with `filesTotal` (apps/server/src/orchestration-v2/WireProjection.ts:36-40, 189-215). The client fetches the full item with `orchestration.getTurnItem` when the user expands it.

CandyWrapper today throws on these markers when no source holds the body (`rejectOmittedBodies`, ThreadPayloadRestoration.swift:78-80, ThreadStream.swift:126). The port: keep the preview and the marker on the item instead of throwing, and fetch with `orchestration.getTurnItem` (already used by ThreadImageGallery.swift:335) when a reasoning row, subagent card or checkpoint card opens. This changes row behavior, so the thread area owns the views; this doc owns only the wire part.

### P11. Ack window (S, f1f5c2b4ee #48440)

Add `ackWindow=4` to the socket URL (EnvironmentHTTP.swift:274-282 and T3ConnectAuthorizer.swift:367-375). When the server descriptor or the first config snapshot advertises `environment.capabilities.wsAckWindow` = n, send one `Ack` per n chunks of a stream instead of one per chunk (RPCConnection.swift:328), except for `terminal.attach` and `terminal.observe`, which stay one for one (packages/shared/src/socketFrameParts.ts, `SOCKET_BYTE_WINDOWED_STREAMS`; client packages/client-runtime/src/rpc/session.ts:405-430, 511-531). The server's own heartbeat now fires only after 20 s without a write (apps/server/src/socketHeartbeat.ts), which keeps the watchdog's two-Pong round in RPCConnection.swift:83-88 valid. Test in `RPCConnectionTests`: with a window of 4, eight chunks send two Acks; a terminal stream sends eight.

### P12. Smaller VCS payloads (S, a439804003 #48480)

`subscribeVcsStatus` takes `omitWorkingTreeFiles: true` (packages/contracts/src/git.ts:123-129): counts and `filesDigest` stay, `workingTree.files` goes. `SidebarCheckoutStatus` (App/Sources/SidebarCheckoutStatus.swift:7) needs only counts, so it can ask for it; `GitController` shows files (GitController.swift:989) and must not. `vcs.refreshStatus` takes `omitResult: true` when a subscription already delivers the status (rpc.ts:2066-2074); SidebarCommands.swift:1119 discards the result and can send it. Test: the payload builders include the flags.

### P13. Subagent list on switch (S to M, 41a9da3cef #54260, 81e840114f #56985, 063c2cb62c #56986)

T3 builds the subagent overview as primary rows (active subtrees and the latest turn's settled ones) plus an exact count of earlier ones, and materializes earlier rows only when asked (packages/client-runtime/src/state/threadSubagents.ts, `includeEarlier`, `focusedSettledLimit`, `earlierLimit`). It is client-side only, no wire. CandyWrapper's `subagentShellsByParent()` runs on every `setCost` (ThreadSession.swift:1699) and in `readSubagentCosts`, and scans every shell row. Memoize it per merged-shell revision; check `SubagentStrip.swift` for the same full materialization before porting the paging.

## Already in CandyWrapper or equivalent

| Commit | What T3 fixed | CandyWrapper |
|---|---|---|
| 4683bcdf1f #55188, 739a47619e #56151, f4947e0561 #55291, f65f5ae260 #55170, d9feff2b48 #55163 | Streaming replies rescanned the thread or rebuilt checkpoint and Stop state per delta | `onlyStreamingText` skips the row pass, composer, lineage and cost (ThreadSession.swift:1570-1574); reducer one-item lookup (4928 sweep) |
| 57761ea1b2 #54970, 0aadebfd3a #56135, f16f82a2cf #55082, e3fa84f516 #54311 | Replay and reopen rebuilt rows | Entries memoized per row; retained stores for 5 minutes |
| 6d4264cdb8 #54961, 1d667c9095 #55625, 895cf9dbf2 #55431, 99657b216e #55558 | Streamed Markdown and code blocks re-parsed | Incremental streaming parse and layout reuse |
| 5074e01102 #49808, 3e50482962 #49737, 223dd1694c #46799 | Reconnect snapshots rebuilt unchanged rows | `MergedShell.rescope` reuses equal rows; `SidebarListCache` |
| 02f7515905 #55075, fc42d986a7 #55104, 608bee29b9 #56218, 0491050317 #46827 | Sidebar keys and sort keys rebuilt per update | `SidebarListCache.noteChanges` rebuilds only changed rows |
| abc0c4ae55 #42988, 4e01183095 #55465, e03f074674 #55440, 1713345605 #55522 | Lists re-rendered every row on a key | AppKit rows redraw only what changed |
| ea3328c50c #42671 | One shared tooltip | One tooltip window per app |
| 150a3c9699 #43137, c16ce2cd14 #54322, 889e11f5f0 #49874 | Thread switch layout and first paint | Bounded HTTP snapshot behind the socket, retained stores, one layout per switch |
| e7db193822 #55998 | Window focus probed the relay | No probe on focus; liveness only while traffic is owed (RPCConnection.swift:66-75) |
| 316095659c #41726, fcad47a7ae #49160 | Usage refresh ran full health checks | Usage tab reads `usage.*`; not re-checked in detail |

## Checked, needs nothing

| Reason | Commits |
|---|---|
| Server, desktop shell, Windows or CLI only, no client effect | 3ed650f999 6c1e423d0e 3d45d1d1ea aee6cf558d de4328bfb5 d99c3c2048 531af2d027 2042b29c2e ff28b19dee f891a3cb8c 369c0a6e74 aaad3eb474 452355aa87 8f3d067d13 181bd02092 e4b3586f72 02fe7262e0 ab091dfedd 5440750743 7d4b3c502b 496df4028a dc11614464 59d84c03d6 e1b810e48f 88df74df7a 3c7d7f8e61 f3e5eaed8c b77fb7ebac 266e191b8b d43a072f1b 8941adb5b3 b46456401b a36b40bdb0 03c994eeb4 c344f335ab 7dc50dc099 a0f03a6ed6 7133374305 73223b1c29 be34aa792e 4d0cab8041 dc133d53a7 9865bccaa4 4dc45618b0 3001ddd865 b0fadf8597 c4a4c56af5 d51ca8a193 2558a5ae35 1526a5e829 f121120812 3a227f1ec9 0546d8a700 9667be28d7 0cdf20ea40 5917e3426e 9f9024f152 81400d8b18 f9d13c1887 d7cb06ecba 5009efa3d7 b5e4247f4b 1cb262300a e14f1c2dbd 8f5d6d6873 f1adf6a210 ddba40bc44 780715e38c 08440a3209 125fda8be4 5f424b5de5 aef695befd 522e9aa9ce ea553a33d0 3b2dd81590 4e3c367a66 14ecb95065 a99e9f5ea6 9ba88d552f 3c0fd36f4c c5043609b3 0293139ef5 34738df6ff c665700549 4819838c06 cf3804b242 cdbe14b522 92bb752412 820ac892a5 da95c8bb2e b0884d0ced a4abc054a5 938877db15 81734545b2 5c4f10b6c1 301fdf76d5 c4833bced5 c7f502c1d8 d72ee55dc0 1f6627cd20 0b0a8dec7c f5d0ef156d 38c45a64aa 8d445f5420 61078d8080 7fd87d931e e3b850ca5b 741524d960 a8c3b7088c b8ab29a01b ad13de4252 df03d0a45b 13ae4da0cb f899b4e929 ad21b76b17 6912dff4ba 86597a9170 5ca2a2d4dd 013fecb269 4160e2f381 dc229fab2d 66da5e192a 67a08ed5d8 4e318bdb83 3e5e2f72f8 c3835ce9ba d199c14627 33cd163de0 1b75051079 bc9b51d0e1 b9c7ec2907 5d913a568d ab5da6d6e1 2b543a5ca4 ed917ee4b8 dde99e501d 0c6f2c2f98 8ce5e09a4e e25f19ece7 649aa655b0 0e01c635d4 2ae14db25c b1b101fc60 d6934c2db4 8e17edfbc9 50492df0bf 95eb69cd04 ec85ed4938 247c16c08a 0749cc5e88 7c9ca2dee8 4013896636 237fc1f7ad 2a1b5e565f b9289ff0af d5bda09f5f 846aa0ad4a b66f706e6e 493708a5f3 a0597f621f 6b64497aef e4b22efdca c3bc2f3f62 eec74f6354 d823d327ae 2d321e985d 8096a09b2b 12e588736a e8980ca5c1 d5a1b0c0b1 3e93f059a7 93d45d5337 81ccf951bb d0ef07d09e 8087f0b731 |
| Server-side gains every client gets without asking | 1668edd358 (pages from either end), 6be57a8730 (HTTP zstd and ETag: URLSession sends gzip and br, which the server still answers; zstd not checked), f512f35ddf (wire benchmarks) |
| Mobile, voice or mobile resume | 75fff25369 50a1a6366b d0f29f9f6e de88e313c2 a3bd62a786 aae9c53856 082ecd49f7 eb03853006 45108ffa52 dfa94efccf 91b7eff524 |
| React re-render fixes with no AppKit counterpart beyond P1 | 7cfca0252c 6c5e9e3ee6 93f85f48fb 17a92a4adf 8855df77a6 d10afc58de d6f205312c 74a760e0f1 79c08ee5b0 8b56fc1097 f0dd194443 ffc7dcabec 30519f1ecd 19b1183dcd 6805981a7b bd85f9db29 a4eb11a6a2 a492ac959f 750f5c3dac 063c2cb62c 035c796c62, and the shell-tick commits listed under P1 |
| Web bundle, lazy loading or DOM work | a76ce545ba 17cc072f3f 6278017475 5226f5ba64 915c74bbb2 ca3911d095 3a9e9d0d64 d7bd0f3d04 713298c942 9766bd3962 af3aa4fb8a 02373d6957 55737b63fa c67f103eae bc3d093280 a9fb0506a0 fda1c3015d 4ec6dbaef1 247dbcafd1 |
| Web-library or JS-specific parsing (pdf.js, notebooks, EPUB, DMG, ZIP, CSV, base64, URL parse, Lexical) | 05a6de799b 9077b8374b e99f8bd530 939a15fda5 37847ff7c0 9ed1e8abe2 05d7839f66 49e47b2195 740d3f84fc 775c6d0792 851fd5c092 e683277d6f acadded90e 378fa75d64 bd0d576d91 ff03ae0bbe 4d12415794 d3589e5bec e58e7cbfbc d92852d9e0 739a3680d0 f69fbf0982 4cd9e4ca30 7999a5f15d 203ae39eed b6f4e8d5c1 25fa26fa16 699315f5b9 8d07ae70e3 |

## Not checked

- Shared text fast paths that may have a Swift twin worth a micro-benchmark, not opened: 8e055e0507 (image scan), 9689dc60b0 and 9e6570e3cd (plain command output), f0180fb59b and d1b8acdbb9 (ASCII folding), 7d5bfcf0b3, 299bc577f8, e0ac5b27ba, 65aea8f263, bd65b699cb, 0127abf642, 658610d428, f5985417e2, 6018ab00d9, 4fdc358db6, b9b858be02, 571245bf65, 226bcfcacc, 41144cb8fa, c6ee9f783c, 161b1546cd's markdown part. The 4928 sweep found these costs already small in CandyWrapper's parser; check only if a profile names them.
- Diff and review: 857d8de688, 688d971d06, ede60c8ad0, e233cbec04, 68e71cd458, c334674bf9, 7b41f7c345, b5b53b97d9, 50d2dd9e3f, 238227010f, 0450e177ef, and the review opt-ins `completionDelta` and `includeFileFingerprints` (packages/contracts/src/review.ts:25-34) from a439804003.
- Terminal: 0c22301e27 adds `afterSequence`, `sessionGeneration` and `incremental` to terminal attach. Not compared with CandyWrapper's terminal attach.
- Pull requests and issues: eb1265b8e5 (scoped PR refreshes with `scope`, `reason`, `sinceTimestamp`, `incremental`), 9d204ba501, 2e20f3d9dc, 4434c87feb, fc9af1f948's PR, issue and VCS stream sharing. Another area may own these.
- e0864cf1d1 (shell sync pipelined with the session open) and fc9af1f948's server-config and status dedupe: compared only by subject with CandyWrapper's early shell load.
- Search and pickers: 6d320717c8, 9d204ba501, ca4e320a3a, fe6520a805, 08b3766eb3, 5524979833, 59557c9706, 6c5d94519e, 030ccc6962, f044320ed9 (history gap seams; the history-gap feature itself, cbbafdc59c, belongs to the thread area).
- Whether CandyWrapper's subagent strip materializes every settled subagent (P13).
- How often a 6316 server sends a shell row per streaming batch in practice (P1). The reasoning rests on `applyToProjection` bumping `updatedAt` per event; a `CANDY_RPC_TRACE` of a streaming sandbox subagent would confirm the rate.
