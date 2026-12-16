# Nightly 6316 diff: composer and sidebar

From v0.1.13-nightly.20261125.5258 to v0.1.17-nightly.20261216.6316. Area list: 634 commits. T3 paths are in `~/CandyWrapper-research/t3code-6316`. Swift paths are under `Packages/CandyKit/Sources` unless they start with `App/`. `web/` means `apps/web/src/`, `cr/` means `packages/client-runtime/src/`, `sh/` means `packages/shared/src/`.

## Summary

1. 634 commits. Ported list: 4 headline items (G), 10 features (S), 7 look changes (V), 8 confirmed bugs and 7 groups to check (B).
2. Headline: thread groups (G1), pop-out windows (G2), arrangeable sidebar card rows (G3), boring sidebar changes (G4).
3. Also big: trimmed thread menu (S1), Move to project (S2), status icons, blue Woke and "Needs you" (S4), queue reorder and new keys (S8, S9).
4. Much of the range does not apply: voice and Read Aloud, right-to-left, contrast themes, browser tab and DOM fixes.
5. No wire break found in this area. All new commands and fields are optional and gated (`threadGroups`, `threadWorkspaceMoves`, `hostPressure`).
6. Behaviour that changes under us: `promptSuggestionsEnabled` now defaults to true (S10g), and keybinding sync has a new overrides-only form the wire doc must check (S9).
7. Confirmed bugs: prices open the skill menu, full-width spaces block menus, `@file:12` blocks Enter, stash evicts old prompts (B1 to B5).
8. Order to build: G1, then G3 (grouped rows use the row layout), then S1 with G2 and S2 (menu entries), then G4.
9. Sizes: G1 L, G3 L, G2 M, G4 M.
10. Research only: nothing built, run or compared on screen.

## Ranked port list

### Headline features

## G1. Thread groups (L)

T3 #51000 `60e30d5237`, #51169 `076b92f616`, #51385 `8488e6f312`, #51376 `9449e1443b`, #51377 `54bf99c63c`, #55201 `dd972e6322`, #55414 `49e2d0f750`, #55809 `af46f77010`, #52187 `0684d4f470`, #51687 `8e85b3e2ad`, #56067 `71b792f1ae`, #51400 `e974ff50ba`, #56474 `78d4da89f1`, #51998 `95685cb268`, #52228 `2434b2bd39`, #57044 `3ede6ebf1e`.

CandyWrapper today: nothing. No `group` field, command, capability, menu or heading.

### Wire

- Capability `threadGroups: Bool` (optional, contracts/environment.ts:206-207). The server always sends `true` from this build (apps/server/src/environment/ServerEnvironment.ts:316).
- Server setting `threadGroupsEnabled`, Bool, default false, per machine (contracts/settings.ts:1608, patch 2339). Clients show group UI for a thread only when its environment has it on (`readEnvironmentThreadGroupsEnabled`, web/state/entities.ts). With it off the shell reader drops `group` from threads (cr/state/threadShell.ts:522).
- Type `ThreadGroup { id: String (1-64, ^[a-zA-Z0-9_-]+$), name: String (1-80, no control characters), icon?: ProjectIconOverride }` (contracts/orchestrationV2.ts:575-588). `ProjectIconOverride` is the same union as project icons: `{kind:"emoji",emoji}`, `{kind:"lucide",name,color}`, `{kind:"monogram",text,color}` (monogram at most 2 graphemes, checked by the server).
- Shell and thread field `group?: ThreadGroup | null` (orchestrationV2.ts:654, 2773).
- `thread.create` takes `group?` (orchestrationV2.ts:3539). The server ignores it while the setting is off. The thread launch path takes it too (ThreadLaunchService.ts:1685).
- Command `{type:"thread.group.set", commandId, threadId, group: ThreadGroup|null, expectedGroup?: ThreadGroup|null}` (orchestrationV2.ts:3662-3669). Server errors to show as toast text (Orchestrator.ts:5057-5086): "Thread groups is off on this machine. Turn it on in its Settings → Labs.", "The thread group changed. Review its membership and try again." (`expectedGroup` compares id and name only), "Group monograms must contain at most two characters."
- The shell update after a group change arrives as `thread.tags-updated`-style events with the whole thread payload (Orchestrator.ts:5815-5820, 7014-7021). Check that the Swift reducer applies `group` from whatever event carries the thread.
- Automatic joining is all server side: a fork (not a side chat) joins the source's group, or both get a new group named after the source title (Orchestrator.ts:6972-7021, orchestration-v2/threadGroups.ts). Agent-launched threads do the same (mcp/spawnGroup.ts). Subagents, delegated and workflow threads never join. The client does nothing for this.
- Server behaviour to expect: adding a thread to a group whose listed members are all snoozed snoozes it with them (Orchestrator.ts:5615-5660).

### Settings and keys

| Key | Where | Default | Notes |
|---|---|---|---|
| `threadGroupsEnabled` | server settings | false | Labs beta row "Thread groups". Description: "In the sidebar, choose Add to group… or Move to group… (under Organize if shown). Forks and agent-started threads join automatically. Subagents stay separate." (web/components/settings/LabsSettingsPanel.tsx:175-183) |
| `sidebarThreadGroupTint` | client settings | false | Labs row. "Tint a thread group and its threads with the group's icon color." (LabsSettingsPanel.tsx:197-204) |
| `t3code:sidebar:collapsed-groups` | local storage | [] | string array, capped at 200 newest (SidebarThreadGroup.tsx:142-176). Use a client default with the same shape. |

### Listing rules

Put these in `T3Store/SidebarModel.swift`, next to `buildShelves`. Source: cr/state/threadGroups.ts.

1. A group is every listed thread with the same `group.id`, across projects and machines. Name comes from the first member; icon from the first loaded member of any section that has one (SidebarThreadGroup.tsx:105-110).
2. Adjacency (`adjacentGroupMembers`, threadGroups.ts:30-47): in each shelf every group's members become one block at the position of its highest member. In Active (not in boring folders) all group blocks list first, in that order, then all ungrouped threads (`groupsFirst`, threadList layout cr/state/threadListLayout.ts:1280-1286).
3. Pinned (`placePinnedGroups`, threadGroups.ts:52-60): one pinned member moves every Active member of that group to Pinned, after the pinned ones. Those extra rows do not show the pin icon. Snoozed, Settled and Working members stay where they are.
4. A group can appear in several sections, each with its own heading.
5. Boring sidebar folders never show group headings (threadListLayout.ts:1312: `variant === "folder"` skips grouping). Pinned still groups.
6. Collapse: Pinned and Active start open and share the key `groupId`. Snoozed and Settled start closed, key `section:groupId`. A stored key means "toggled away from the default". So `collapsed = stored.contains(key) != (section is snoozed or settled)`.
7. A collapsed group still shows the open thread's row (#52187).
8. Keyboard order (jump keys, next and previous thread) skips rows hidden by a collapsed group, except the open one (SidebarThreadGroup.tsx:222-226).
9. In a closed shelf only the open thread shows, with no heading.

### The heading row

SidebarThreadGroup.tsx:266-571. Height 36 (4 top gap plus 32 row), radius 6, row hover fill.

- Left to right: chevron 12 (muted icon color, rotated -90 when collapsed), gap 8, group icon 16 when the group has one (same renderer as project icons), name in 14 medium, truncating, then the trailing items. Padding leading 6, trailing 10.
- Name color: foreground at 75%, full on hover or when the group holds the open thread.
- Tooltip with the full name only when it is cut off (#56474), start aligned.
- Snoozed with one shared wake time: clock 12 plus the wake label in 12, info color. The member rows then drop their own wake labels.
- Pull request count when above 0: PR glyph 12 plus count, 12, secondary label, tabular. Append "+" when the list shows only part of the group. Count unique pull request links over members; a fork counts once (`threadGroupPullRequestCount`, threadGroups.ts:123-135). Screen reader: "Pull requests: N".
- Far right: member count (`N`, or `N+` when partial). Collapsed only: instead of the count, the status icon of the most urgent member. Rank (lower wins): input 0, approval 1, request 2, limited 2, failed 3, preparing 4, working 4, waiting 5, unread done 6 (SidebarThreadGroup.tsx:64-100). Working and waiting stay blue (#55414). Offline and ready-read give no icon.
- On hover (or while its menu is open) the count hides and a "⋯" button takes its place (ghost, extra small, label "Group actions for NAME").
- Click toggles collapse. Right click opens the same menu at the pointer. Keyboard focus lands on the heading like a row, and `sidebar-parent` of a Snoozed or Settled heading is the shelf.

### Member rows

SidebarThreadRow.tsx:1845-2115 (variant `outline`). This is not the card or slim row.

- Indent 20 (`ps-5`), then the row surface with leading padding 12.
- Connector: an 8 wide column at x 12 from the row's left edge, drawn as one layer at foreground 20% (40% when the group holds the open thread). A 1pt vertical rail runs the row's full height plus the 1pt gap above; on the last member the rail stops at the branch. The branch is an L with a rounded bottom-left corner (about 6pt) from the top to y = 18+1, 8 wide, so it meets the middle of the title line. Draw both in one opacity group so the join is not brighter (#51157).
- Line 1, height 24, gap 10: project favicon (16, dimmed like other rows unless active), draft pen, title, then "differing" items (at most 40% of width), pin, host pressure icon, issue badge, then the trailing slot.
- Trailing slot: status icon only (no word) for a status, snooze wake time in Snoozed, otherwise nothing. No relative time. On hover the Settle/Snooze controls appear inline and take their own room instead of covering the text.
- Line 2 only when needed (row then 6 top and bottom padding, about 44 tall; one line rows about 32): the items from the user's row layout. A grouped row follows `sidebarRowLayout` (#51379): the title line's other items stay on line 1, every other line's items join line 2, projectIcon, projectName, title and time are dropped from the lines, and pull request and provider icon always end line 2. Line 2 is always kept (even empty) for grouped rows.
- Hover card, context menu, multi-select, drag and jump hints work as on other rows.
- Tint (when `sidebarThreadGroupTint` and the group icon is lucide or monogram, not emoji; web/projectIconColors.ts:156): fill the heading (from y 4 down) and every member row with the icon color's tint class, rounded 6 at the top of the heading and the bottom of the last row. A collapsed heading rounds both ends. A row being dragged alone drops its tint.

Note: T3 mobile and `threadListLayout` compute "differences" (environment, model, pull request, project) to decide what a member shows. The web sidebar does not use `GroupDifferences`; it uses the row layout as above. Port the web behaviour.

### Menus

Sidebar row menu (web/components/threadActionMenu.logic.ts:413-423): inside the Organize submenu (see S1), "Add to group…" or "Move to group…", plus "Remove from group" when grouped. These items appear only when the thread's machine has groups on. The row menu always opens the dialog.

Header menu and command palette (threadActionMenu.logic.ts:202-245, 597): a submenu "Add to group" or "Move to group" listing every joinable group by name, then "New group…" after a separator; with no groups a single "Add to group…" item. Then "Remove from group". Icons `list-tree` and `ungroup`.

Multi-select (Sidebar.tsx:2978-3095): same submenu form inside the organize block, between title regeneration and Delete; "Remove from group" shows when any selected thread is grouped. All selected threads must be on machines with groups on, else no group items. Running any group action clears the selection.

Joinable groups (`listedThreadGroups`, threadGroups.ts:175-185): one per id over unarchived visible threads, skipping groups whose members are all settled, sorted by name, minus groups that already hold every target.

Heading menu (SidebarThreadGroup.tsx:462-568), in order:
1. "New thread in group" (square-pen). One destination: direct item. Several: submenu of project names, with the machine name as detail when destinations span machines. Destinations are the distinct (environment, project) pairs of all unarchived members whose project exists, is not archived, is connected, has groups on and grants operate (web/components/Sidebar.logic.ts:1527-1551). Disabled with none.
2. separator
3. "Pin group" / "Unpin group" (Pinned and Active headings only). Pin pins members last to first so they land in order. Unpin covers every pinned member of the group anywhere, after one confirm: `Unpin group "NAME"?` / "This will move the group's threads out of your pinned section." (web/hooks/useThreadActions.ts:1054-1062).
4. "Settle group" (circle-check), or "Reopen group" (undo) in Settled.
5. "Snooze group" submenu with the normal presets plus "Custom…", disabled unless every member can snooze; "Wake group" in Snoozed.
6. separator
7. "Edit group" (pencil), "Ungroup threads" (ungroup). Both act on every unarchived member, not only the rows shown.

### Dialog

web/components/ThreadGroupDialog.tsx:117-283. A sheet with a list-tree icon and title.

- Add: title "Add to group", one field (placeholder "Group name", autofocus, max 80), below it the joinable groups filtered by the typed text (row: icon 16, name; click applies at once). Primary button "Create group", or "Add to group" when the typed name matches an offered group case-insensitively (then reuse that group, never make a twin). New id is a UUID. Disabled while empty.
- Rename: title "Edit group", text "Change the group's name, icon, and color.", width 544, name field plus the icon editor used for projects (ThreadGroupIconEditor.tsx, 86 lines), with a member count. Button "Save".
- Dissolve: title "Ungroup threads", text "Threads stay in their current lists.", button "Ungroup threads".
- Each change sends one `thread.group.set` per thread on its own environment, with `expectedGroup` = what the client read. One toast on failure: "Some threads could not be updated", description the server error or "Check the connection and try again."

### New thread in group

web/hooks/useHandleNewThread.ts:276-430, composerDraftStore.ts:1629-1880, lib/draftThreadGroup.ts. A project keeps one ordinary draft plus one draft per group (key `project\ngroup:<id>`). The draft stores the group. On first send pass `group` on `thread.create`, using the group's current copy from the shells (prefer one with an icon), and nothing when the target machine has groups off. The draft hero shows which group it joins (DraftHeroHeadline.tsx). Switching project or adding a project from a group draft keeps the group (#51338, #51457). Swift: `T3Store` drafts and `App/Sources/ComposerController.swift`.

### Drag and drop

web/components/Sidebar.drag.ts:240-460 and Sidebar.tsx:2406-2830.

- Dragging a heading moves the whole block, within Pinned or Active only, never into another group. It writes order keys for every placed member in one run (`planSidebarGroupMove`, Sidebar.logic.ts:562). In Pinned only pinned members get keys. No section drop labels show during a heading drag. Member rows move with the heading.
- Dropping a thread on a heading or between members joins the group (`thread.group.set` after the order write); dropping it elsewhere in Pinned or Active leaves the group. In Active a drop may not cross the line between the group blocks and ungrouped threads (a group member can only land among groups, a loose thread only among loose ones unless it is joining). Dropping on a collapsed heading joins regardless of which member is open (#51998).
- The dragged row indents when the drop would put it in a group.
- A thread coming from Snoozed or Settled keeps its group. A pin without an order key into a group is refused.
- The open menu must not start a drag (#52228).

### Default themes and Redesign

Default themes: build exactly as above. Redesign: groups are new, so give headings the project-section look already used by Redesign (`SidebarProjectHeaderModel`), member rows its one-line row, and drop the connector in favour of the section indent. Keep every rule and menu identical.

### CandyWrapper touch points

- `T3Protocol/Domain/ThreadShell.swift:45-118`: add `group`. `Settings.swift`: server `threadGroupsEnabled`, client `sidebarThreadGroupTint`.
- `T3Store/OrchestrationCommands.swift`: `thread.group.set`, `group` on create and launch.
- `T3Store/SidebarModel.swift`: adjacency, pinned placement, listed groups, PR count, heading status.
- `Features/Sidebar/SidebarListModel.swift:306` new `SidebarItem.groupHeader`; `threadItems` (line 733) builds headings; `SidebarListCache` keys on `group`.
- `Features/Sidebar/SidebarRowViews.swift` heading and outline row; `SidebarThreadDrag.swift`, `SidebarSortPlanner.swift` drag.
- `T3Store/ThreadActions.swift:640-760` menu items; `Features/CommandPalette/PaletteThreadActions.swift`.
- `Features/Settings/BetaSettingsView.swift` two rows.

### Tests

Unit tests in T3StoreTests mirroring `cr/state/threadList.test.ts` and `web/components/Sidebar.logic.test.ts` group cases, and `Sidebar.drag.test.ts`. On screen: sandbox server with `threadGroupsEnabled` on, fork a thread (auto group), collapse, drag in and out, both themes.

## G2. Thread pop-out windows (M natively)

T3 #49694 `194c0fba61`, #51939 `f301016c74`. Electron only; the web hides it. CandyWrapper today: none.

- Setting `threadPopoutWindowsEnabled` (client, Bool, default false; contracts/settings.ts:574). Labs row (LabsSettingsPanel.tsx:237-255); read its title and description there.
- Menu item, when the setting is on or the thread is already popped out: "Pop out into window" / "Return to main window" (threadActionMenu.logic.ts:486-496, 534-556). It sits in the third menu block of the sidebar row menu, before "Hand off". In the header menu "Return to main window" leads the menu. The palette finds it by "popout", "pop out", "detach", "window", "new window", "main window" (CommandPaletteThreadActions.tsx:69).
- Command `thread.popout`, no default key.
- One view per thread. While popped out, the main window's chat for that thread shows a placeholder with the way back (ThreadRouteView.tsx:100, `PoppedOutThreadState` in ThreadPopoutHost.tsx). Opening it again raises the window.
- The window shows the whole chat view (header, timeline, composer, terminal drawers, right panel for files, diffs and terminal). No sidebar. Title is the thread title. Same connections, drafts, uploads and thread state as the main window.
- Closing the window returns the thread. The window also closes when the thread is deleted, archived or hidden by the tag filter (ThreadPopoutHost.tsx, `gone`).
- App wide keys pressed in a pop-out (`commandPalette.toggle`, `filePicker.toggle`, `projectSearch.toggle`, `chat.new`, `chat.newLocal`, `chat.newWithoutProject`, `usage.open`) run in the main window and bring it forward (`MAIN_WINDOW_COMMANDS`). Thread keys (stop, model picker, terminal and so on) act on the pop-out's thread. Navigating to another place from a pop-out goes to that thread's own pop-out if it has one, else to the main window.
- Dialogs, toasts and confirmations show in the window the user last worked in. A dialog closes with its window.
- A notification for a popped-out thread raises that window; no notification while it has focus (ThreadNotificationCoordinator.tsx:214, 249).
- Zoom follows the main window. Quit shortcut confirmation applies in pop-outs too.
- Nothing is restored after a relaunch.

Native port: a second `NSWindow` that hosts a `ThreadSession` plus composer and panels for one thread. The side chat work already made a second `ComposerController` on shared drafts (PROGRESS.md, composer-4), so reuse that. Audit every `MainWindow` singleton the thread view reaches (PopupHost, toasts, shortcuts, open panels). Release the whole view tree on close so idle cost stays zero. Redesign: same window with Redesign tokens. Test: two windows on one sandbox thread, type in each, close, archive while popped out, `/tmp/cw-ui/shot` both.

## G3. Sidebar thread card layout from Appearance (L)

T3 #42576 `3952ee33ec`, #45791 `e98af32504`, #45609 `bede1303c5`, #44794 `df2cbe3961`. CandyWrapper today: the fixed card only.

### Model and storage

`sh/sidebarRowLayout.ts` and `cr/threadRowLayout.ts` (335 lines, port as is into T3Store with its tests).

- Lines `top`, `middle`, `bottom`, `hidden`. Items (stored ids, never rename): `title`, `projectIcon`, `projectName`, `environment`, `branch`, `terminals`, `pullRequest`, `issues`, `agents` (the provider icon), `subagents`, `time` (time and status), `spacer` (may repeat, at most 6).
- Forms `id:form`: `environment:wide|compact`, `branch:wide|compact`, `title:truncate|wrap`. First is the default.
- `keep: ["middle","bottom"]` means "Same height"; absent means "Fit each thread". One of the two alone is read as both.
- Default: top `projectIcon, projectName, spacer, time`; middle `title`; bottom `environment:wide, spacer, terminals, subagents, pullRequest, issues, agents`; hidden `branch:wide`. This is today's card plus running subagents.
- Resolve rules: stored empty means default; duplicates dropped; title cannot be hidden (goes to middle); items missing from a saved layout take their default line. Save `{}` when equal to the default.
- Line folding (`resolveSidebarRowLines`): middle or bottom fold away when they hold nothing with content besides provider and spacers and do not hold the title or a kept item; a folded line's provider icon moves to the title line.
- Client keys `sidebarRowLayout` (object of string arrays, default {}) and `sidebarRowLayoutSetAt` (string, ""). Server settings `defaultSidebarRowLayout` and `defaultSidebarRowLayoutSetAt`: an agent can set them; each client applies the newest one with `setAt` later than its own, once (`newestAgentSidebarRowLayout`). A local edit stamps `max(localSetAt, now)`.

### Rendering the card (SidebarThreadRow.tsx:1640-1840, 2140-2350)

- Height in px at the 16 base: 16 padding + 20 top line + 24 middle if shown + bottom if shown (22 when the title is on it, else 18) + 20 when a wrapped title reserves a second line. It scales with the interface font size (#45609).
- Inner padding 10 horizontal, 8 vertical. Line gap 6. Line 2 has 4 above, line 3 has 2 above.
- Top line clips; the trailing status slot never gets pushed out. A `time` item that ends the top line sits in that slot, where hover swaps it for Discard draft, Snooze and Settle. A hidden time still shows the status there. `time` elsewhere renders inline as status or relative time.
- The pin and host pressure icon sit after a leading project icon.
- A wrapping title takes 2 lines only when needed under Fit, and always reserves 2 under Same height or on the top line.
- `subagents`: a small badge with the running count and a tooltip (SidebarThreadRow.tsx:1590-1640); shown only while some run.
- `branch`: compact is the worktree or branch icon alone; wide adds the middle-truncated name.
- Slim (settled) rows ignore the layout. Boring folder rows and group rows use it as G1 and G4 say. Drafts follow the card height (SidebarDraftBlock.tsx, #46057).

### The editor

Settings > Appearance, row "sidebar-row-layout" with text "Choose what sidebar thread cards show, and where." and Customize, plus a reset arrow. A dialog "Sidebar thread rows" / "Choose what each thread row shows, and where.": live preview with a width control and a "One environment / Multiple environments" switch, drag items between lines and into a hidden tray ("Drop an item here to hide it."), add spacer, "Row height: Same height / Fit each thread", per item "Show NAME as: Icon and name / Icon only", keyboard moves with arrows, Reset and Done (web/components/settings/SidebarRowLayoutRow.tsx, 1005 lines; item labels in threadRowLayout.ts:27-50). The settings-panels doc may also list this; build it once.

CandyWrapper: `Features/Sidebar/SidebarRowViews.swift` (card view near line 640 is fixed layout), `SidebarListModel.rowModel`, `Features/Settings` Appearance page, `T3Protocol/Domain/Settings.swift`. Default themes: the default layout must render pixel identical to today, so run `SidebarFidelityTests` unchanged. Redesign: its one-line rows do not use card lines; hide the editor under Redesign or map only the trailing items (user decision, ask).

## G4. Boring sidebar changes (M)

CandyWrapper has the boring sidebar and two-line rows. Missing:

1. **Six threads per folder** (#43598 `270fb2a654`, threadListLayout.ts:500-590, Sidebar.tsx:598-640, 4145-4200). `PROJECT_FOLDER_PREVIEW_COUNT = 6`. Below six rows a "Show N more" row; after showing all, "Show less". The open thread stays listed when it is past six (and is not counted in N). Show-all state is per session, not stored, and a collapsed folder resets to the preview. `SidebarListModel.folderSections` (line 791) lists everything today. Jump keys cover only shown rows. Redesign's `projectSections` is its own list: keep it unless the user asks.
2. **Drop a thread on a folder to move it** (#53170 `945f7001ef`, Sidebar.tsx:2037-2135). While dragging one movable, idle thread, a folder header of another project on the same machine highlights (row hover fill plus 1pt inset ring, primary at 70%). Drop opens the Move dialog preselected (S2). Needs S2 first.
3. **Pin icon on pinned folders** (#55602 `4c9e373c08`): 12pt pin after the name, muted, label "Pinned" (SidebarProjectFolderHeader.tsx:165). Check `SidebarProjectHeaderModel`: folder headers set no `isPinned`.
4. **Manual project order** (#55365 `2ddbef8858`): folder headers drag to reorder in Manual sort again. Swift has `SidebarProjectOrder.swift`; check folder mode allows the drag.
5. **Palette toggle** (#55314 `6829b65dc2`): a command palette action turns the boring sidebar on or off without leaving the thread. Read its label in web/components/CommandPalette.tsx. None in `CommandPaletteModel.swift`.
6. Folder rows offer Snooze again and keep their height on hover (#46765, #46818). Check the Swift folder row's hover actions.
7. Project header new thread button is a plus, not square-pen (#44842 `bbde8dc3c2`). `SidebarRowViews.swift:1722` uses `.squarePen`. Default themes: change to `.plus` and recheck the fidelity capture.
8. Folders show a nested project's icon when the repo root has none (#44648). Check `memberIconFallbacks` use in the Swift folder header.

## S1. Thread menu trimmed from 17 to 11 (S)

#53110 `1af53402f4`, #53166 `048060a11a`, #54976 `fa870f6098`. threadActionMenu.logic.ts:360-524. Sidebar row menu, text only, blocks with separators:

1. Pin | Unpin; Snooze (submenu) | Wake; Settle | Un-settle; Mark unread (only after a completed run and while not running)
2. Rename…; Regenerate title (CandyWrapper: Rewrite title, keep the user's choice); Organize submenu: Add to group… / Move to group…, Remove from group, Move to project…, Turn into project. A submenu with one item shows the item itself (`submenuOrSingle`).
3. Pop out into window; Hand off submenu: Continue on another machine…, Share with guest… (single item shows alone); Copy link; Copy other submenu (the old Path, Branch, Thread ID copies, without icons)
4. Archive; Delete… (ellipsis when a confirm follows)

Gone from the row menu: New thread on branch, Filter by project, Auto-settle behavior, Project settings (they stay in the header menu and palette). Labels lost the word "thread". Menus for the open thread show each action's shortcut as detail (`THREAD_ACTION_SHORTCUTS`, line 247). CandyWrapper: `T3Store/ThreadActions.swift:640-720` builds the old list for every surface; split row and header menus. "Copy link" copies a `t3code://`/thread link; read `copy-thread` handling in hooks/useThreadActionMenu.ts before choosing the string. CandyWrapper's own bulk Archive and Unsettle stay (user decisions). Test `ThreadActions` unit tests, then on screen.

## S2. Move to project (M)

#47234 `cb1ea9a213`. Capability `threadWorkspaceMoves`. Command `thread.workspace.move {threadId, projectId, worktreePath: String|null, expectedProjectId, expectedWorktreePath}` (orchestrationV2.ts:4115-4123), plus `thread.project.adopt-folder` for "Turn into project" variants. Offered when `canMoveThreadWorkspace` (web/state/threadWorkspace.ts) and the runtime can archive; disabled while running. The dialog picks the destination project (modes "project" and "scratch"); read `openThreadWorkspaceDialog` and the palette intent `change-workspace-folder`. The same PR recovers missing workspace folders (error text "This thread's workspace folder no longer exists or is not a directory: PATH"), which the thread doc should own. Swift: none.

## S3. Continue on another machine (M)

#44775 `571203911c` with server `3f63afc1f8`, `36ca39c516`. Menu item in Hand off, palette action, dialog in web/state/threadWorkspace.ts neighbours and `cr/state/peerLinks.ts` (`threadCanStartHandoff`). Needs linked environments, which CandyWrapper has in Settings. Wire details belong to the wire doc. Swift menu: missing.

## S4. Status icons, Woke and "Needs you" (S)

#55647 `b4740588a9`, #55660 `344aed3f47`, #56991 `c0d7f9adb2`.

- Filled icons: help circle (input), user with alert (needs you, new), user (guest request), shield alert (approval), alert circle (failed, limited), check circle (done), alarm clock (woke). Working and waiting stay outlines. Paths: web/components/Icons.tsx:615-700. Add to `DesignSystem` icons.
- Woke is now info blue (was warning) (SidebarThreadRow.tsx:818-822). The Woke row's Snooze button turns into a blue filled alarm, tooltip "Woke from snooze", and its menu leads with "Dismiss Woke notification" then a separator.
- New status `action`: input with no question, when a pending background task has `needsUserAction == true` and there is no `user_input` request. Label "Needs you", same indigo as Input, icon user-with-alert (cr/state/threadStatus.ts, `waitsOnlyOnUserAction`). Check `PendingBackgroundTask` decodes `needsUserAction` (it does not appear in Swift today).
- All status icons are the same size on every row kind (#56991).
- CandyWrapper: `SidebarRowViews.swift:25-63`, `T3Store/SidebarModel.swift:88-230`. Default themes: change and recapture sidebar references. Redesign: take the new status and the blue Woke; keep its own icon set unless it already mirrors these.

## S5. Snooze indefinitely (S)

#39122 `f875d2ab53`. `INDEFINITE_SNOOZE_UNTIL = "9999-12-31T23:59:59.000Z"` (contracts/settings.ts:156). `resolveSnoozePresets` appends `{id:"indefinite", label:"Indefinitely", whenLabel:""}` after the timed ones (cr/state/threadSettled.ts:392-397). Wake label is "∞". No wake timer is scheduled for it (useThreadLifecycle.tsx). Swift: `SnoozePresets.resolve` (T3Store/ThreadActions.swift:405) has no such row; also check the sidebar wake timer and `TriageLogic`. Test: unit test preset list, then snooze and wake.

## S6. Ctrl+Tab recent threads (M)

#36480 `e16f45617e`. Commands `thread.recent.next` (ctrl+tab) and `thread.recent.previous` (ctrl+shift+tab). A tap flips to the previous thread; holding Ctrl past 200 ms shows a centred "Recent threads" list; Tab and Shift+Tab move; releasing Ctrl opens ("Release to open", "Cancel"). Rows: project icon 16, title 14 medium, time; second line project · machine · provider. Logic in web/components/recentThreads/recentThreadSwitcher.logic.ts and `recentThreadVisits.logic.ts` (visit order). Swift: none. The key monitor must be removed when the list closes.

## S7. Recent thread searches (S)

#45130 `2d5730fe15`. A history button (micro icon, label "Recent searches") in the sidebar search field when history exists; menu of up to 10 queries, separator, "Clear search history". A query is remembered on opening a result, clearing the search, or Return with no results. Trim, dedupe, newest first (`rememberSearchQuery`). Client key `t3code:thread-search-history:v1`. SidebarThreadHeader.tsx:88-113, Sidebar.tsx:1670-1695. Also sidebar search keeps results after opening a thread (#30278 `b89c25ffd9`): check `searchItems` state. Swift: none.

## S8. Queue: reorder, send keys, stop with Escape (M)

#50351 `1e53a999a1`, #49707 `1b9a7d73b9`, #45418 `352d7546f4`, #56736 `037e863e16`, #57268 `e882bc9978`, #49032 `874e0ee0c8`.

- Command `queued-run.reorder {threadId, runId, beforeRunId: String|null}` (orchestrationV2.ts:3953). Each queued row shows "Move up" and "Move down" icon buttons on hover when more than one is queued (QueuedRunsControl.tsx:362-400, cr/state/threadWorkflows.ts:247-261; `beforeRunId` of move down is the run two below, or null). Errors toast the server text. `QueuedRunsView.swift` has Send now, Edit, Remove only.
- New default keys (sh/keybindings.ts): `escape` → `thread.stop` when `!terminalFocus && !previewFocus && (!editableFocus || (composerFocus && composerEmpty))`; `ctrl+enter` → `thread.steerQueuedMessage`; `mod+enter` → `composer.sendAndNextThread` when `composerFocus && !draftThreadRoute && !turnRunning` (send, then go to the next thread). Send now shows its keycap inline.
- Escape must not fire when a menu, find bar or drawer would take it (#57030), and shows "Stopping" like the Stop button (#57268). `App/Sources/ComposerController.swift:1043` handles `thread.stop` already but has no default key. `composerEmpty` must exist in the Swift when-context.
- Steering from an empty composer sends the next queued message (#45418).
- Turn input and output token counts show in thread details (ThreadDetailsUsage.tsx:388-397): thread doc.

## S9. New and changed keybindings (S)

`Domain/Keybindings.swift:337-415`. Add: the three in S8; `mod+alt+e` `rightPanel.toggleMaximized`; `ctrl+shift+,` / `ctrl+shift+.` `composer.decreaseEffort` / `increaseEffort` when `!terminalFocus && !previewFocus && (!editableFocus || composerFocus)` (check, not found in Swift defaults); `ctrl+tab`, `ctrl+shift+tab` (S6); `mod+shift+d` `composer.dictation` (skip, no voice). Command ids without keys: `thread.toggleRead` (label "Thread: Toggle Read/Unread", #56430), `thread.popout`, `chat.citeSelection` (#52017, runs the selection's Cite action). Change: usage period month and quarter are `mod+alt+3` / `mod+alt+4` on macOS (#54942; Cmd+Shift+3/4 are screenshots, so Swift's `mod+shift+3/4` at line 408 never fire). `mod+enter` keybindings become `mod+shift+enter` when the send preference requires a modifier (`resolveShortcutForComposerModifier`). Key tokens with whitespace are invalid (#46103). The server can now send overrides only, gated by `KEYBINDINGS_DEFAULTS_DIGEST`: the wire doc must check how Swift negotiates this.

## S10. Composer features (M each unless noted)

a. **`:skill` expands into prompt text** (#45126 `75558eff28`). Trigger `^:(?=[\p{L}\p{N}_-]|$)(\S*)$` (sh/composerTrigger.ts). Picking a local skill reads its file and inserts `providerSkillInstructions` (cr/providerSkills.ts) into the prompt; send waits until it lands ("Still inserting skill instructions into this message." / "Send again once they appear in the draft."; failure "Couldn't insert skill instructions. Choose a complete, readable local skill file."). Code: ChatComposer.tsx:2500-2660.
b. **Reference other projects from @** (#44864 `d089b47919`, #49055). Up to 5 other projects on the same machine, not archived or scratch, matched on folded title or folder name (the #49055 fix: not the whole path), inserted as folder mentions of `workspaceRoot` (`matchComposerProjectItems`, cr/composerThreadItems.ts). None in `Features/Composer`.
c. **Attach a folder** (#33261 `a23b8bb92c`). For the local environment the attach button's label becomes "Attach files or a folder" and the panel may pick folders, inserted as folder mentions. `ComposerController.swift:3829` and `4863` set `canChooseDirectories = false`. (S)
d. **Over-limit file inserts its path** (#49745 `90306f3fa4`). Local environment and full access only (`canFallbackLocalFileToPath`, folderDrop.ts): instead of the size error, insert the local path into the prompt. (S)
e. **Draw on image attachments** (#44657 `ee961f64c8`). "Draw on image" on the image preview; tools "Draw freehand (D)" and "Erase a stroke (E)", stroke colors; saves back into the draft attachment (web/lib/annotationStroke.ts, ZoomableImage.tsx). None in Swift. (L)
f. **Add provider from the model picker** (#51065 `c91e94830d`). A button labelled "Add provider" in the picker's provider rail when the session has the providers-manage scope and policy allows a driver; opens the Settings add-provider wizard. Swift has the wizard (`ProviderAddWizardView.swift`) but no picker entry. (S)
g. **Suggest next prompt is on by default** (#53066 `6c60e210c3`). `promptSuggestionsEnabled` default is now true and lives in Settings > Threads. `Domain/Settings.swift:252` says false; change it, move the row (settings doc), and check the composer really shows ghost text (grep found only the settings row). Accept with Tab and Right arrow (#49818), not while a menu is open (#50192). Verify against PROGRESS before building.

## Visible changes to the default look

| Id | Size | Change | Where |
|---|---|---|---|
| V1 | S | Command palette opens lower: top = max(min(25% of height, 90% of height minus 420px), 10% of height, titlebar + 8) (#43493 `e5cce519a6`, ui/command.tsx). Swift uses `max(16, 10%)`. | `Features/CommandPalette/CommandPaletteController.swift:521` |
| V2 | S | The active palette row gets a 1pt inset focus-ring color border on top of its fill (#26423 `bc13618310`). Check `683b766a85` (#34655): keyboard highlighted sidebar search result shows a focus ring. | palette and `SidebarSearchRowViews.swift` |
| V3 | S | Palette polish: rows with a short description fit one line (#53133 `9dee6353d1`), shortcuts show one keycap per key (#53134 `12a68cfbfd`), row radius follows the dialog (#46318 `08ea385f08`), checkmark on the active thread action option (#52197 `039e02629a`), settings results name only their section (#53311 `7d2a45de74`). Compare on screen. | `CommandPaletteController.swift` |
| V4 | S | Sidebar: thread titles and rename fields use the full row width (#53388 `6dbfe45717`), the rename field keeps its left edge (#47379), sidebar cards can be pinned from the card (#40958 `9b0459269a`, read the diff), full project name tooltip when cut off (#57177 `18dd1807b2`), status icons one size (S4). | `SidebarRowViews.swift` |
| V5 | S | Working rows fade out and in (150 ms) instead of sliding across the list when a run starts or ends (#51706 `c752475dc7`, Sidebar.motion.ts). Check `SidebarListView` reorder animation for the Working shelf. | `SidebarListView.swift` |
| V6 | M | Sidebar footer shows low memory, disk and overload warnings, with a dismiss menu "Until it clears / For 1 hour / Until tomorrow" (#55047 `f492c28a59`, #45775 `531c977e54`, SidebarHostPressureWarning.tsx). Titles: "NAME is overloaded", "NAME is low on memory", "NAME is almost out of disk space", "N machines need attention". Rows of affected threads show an icon. Needs capability `hostPressure` and the `hostPressureUpdated` config event (wire doc). Swift has none. | sidebar footer |
| V7 | S | The empty sidebar footer drags the window (#54980 `1d0167c631`). Check `isMouseDownCanMoveWindow` on the footer. | sidebar footer |

## Bugs with the same cause here

Verified by reading the Swift code:

- **B1 (S) Prices open the skill menu.** `ComposerMenus.swift:85` `currencyAmount` misses `$40mn`, `£1.2bn`, `$5-10`, `$1,000+`, `$5+tax`, `$20/month`, `$3/1M`, `$8/user/month` and closing quotes or ellipsis. Port the 6316 pattern (sh/composerTrigger.ts:83-93): `^\.?AMOUNT(?:[-–]\p{Sc}?(?:AMOUNT)?)?(?:\+[A-Za-z]*|%)?(?:\/(?:[0-9]+(?:\.[0-9]+)?)?[A-Za-z]*)*[.,;:!?)*~"'«“‘‹’”»›…]*$` with `AMOUNT = [0-9][0-9,._]*(?:[kK]|[mMbBtT]n?|[eE][0-9]+)?`. #52703, #52854, #52891, #52968, #53036, #53325, #53344, #53378. Check the send-side skill chip and math parsing for the same text. Test: table of strings.
- **B2 (S) Menus do not open after full-width spaces, NBSP or full-width punctuation.** `ComposerMenus.swift:28` `isWhitespace` is space, newline, tab, CR only. #57b0227d39 (#43302), #52845, #53018, #53867, #52395, #53789. T3 treats Unicode spaces as boundaries and lets `$` follow CJK punctuation (`SCRIPT_PUNCTUATION` = punctuation or symbol in U+3000-303F, U+FF00-FFEF, `،؛؟۔`; sh/markdownLinks.ts:1285). Same for `#` after an opening bracket (sh/composerTrigger.ts, `detectComposerPullRequestTrigger`).
- **B3 (S) `@file.swift:12` opens an empty file search, so Enter does not send.** T3 returns no path trigger when the query matches `[^:]:\d+(?:-\d+)?[^\w/\\]*$` (#52564 `b561e3565f`, #52928 `ea1084d322`). No such check in `ComposerTriggers.detect`.
- **B4 (S) Unquoted `@file` and `$skill` keep trailing punctuation.** `ComposerMenus.swift:601` requires whitespace after a mention and takes `,.` into the path. T3 strips `.,!?;:…’”»›` and unmatched `)` (`stripTrailingMentionPunctuation`, sh/composerInlineTokens.ts:72 on), stops at CJK punctuation (#52283), accepts punctuation after `$skill` (#52166 `4c0196b895`, `SKILL_TRAILING_BOUNDARY` line 48-50) and around file links (`FILE_LINK_TRAILING_CHARS`: `*~)"'«“‘‹` plus the above; #50252a875, #50314, #50335, #50701, #51013, #51458, #52309, #52534, #52569, #52783, #52869, #52995). Port the shared tests as the spec.
- **B5 (S) The stash drops the oldest prompt when full.** `PromptStash.swift:87` max 20, line 143 evicts. T3: max 100 (promptStashStore.ts:21) and refuses with a warning toast "Stash is full" / "The stash holds 100 prompts. Restore or delete one to make room; the composer was left as-is." (useComposerStash.ts:747-756; #43183 `e75534b3e5`).
- **B6 (S) Mark unread on a stopped run.** `App/Sources/SidebarCommands.swift:925` uses `latestRunCompletedAt != nil`. T3 also excludes `interrupted` and `cancelled` runs (`canMarkLatestRunUnread`, threadActionMenu.logic.ts:186-190; #44026). Same for the toggle read command.
- **B7 (S) Opening a sidebar search result clears the search.** `SidebarView.swift:723` `selectSearchResult` calls `clearSearch()`. T3 keeps the results (#30278 `b89c25ffd9`).
- **B8 (S) Usage month and quarter keys never fire on macOS** (see S9).

Likely, check before fixing (not verified in Swift):

- **B9** `/reload-skills` refreshes the composer skill menu (#31309); hiding skills from `/` also hides Claude's skill commands (#49382); slash menu after a leading space offers `/side`, `/clear` and provider commands (#54329); Antigravity slash commands survive a same-named skill (#54145). `ComposerController.swift:4136`.
- **B10** Model picker: a catalog refresh or a hidden model must not change an existing thread's model (#43780 `99420d6f11`, #52773 `75a3c00484`); unavailable model names hide in the reasoning header (#57290); Codex "Persistent" stays an explicit effort choice and cycles (#54450, #55144); one provider counted once across machines (#53973).
- **B11** Sidebar keys wait while a confirmation dialog is open (#45886); clicking the open thread returns focus to the composer (#57066, #57074); settling an open delegated task opens the next thread (#46745); Settle skips a next thread deleted while saving (#48041); settling a group's oldest thread keeps Active order (#57044).
- **B12** Scroll position holds when rows reorder below (#45993); threads in a checkout without an icon show the project icon (#48931); rows name a subfolder project, not its repository group (#57112); project names survive for old thread records (#45651); rows show only the current provider after a handoff, earlier ones as an icon stack (#42014, #44794; Swift has `providerStack`); disconnecting a server does not pull you out of a chat on another (#48879); "Reconnecting" replaces a stale Working status (#25471); disconnected files drop on an unsent draft row attaches (#57175).
- **B13** Composer: removed images do not cancel a queued send (#44831); Mod+S on an edited queued message stashes it (#44881, #46499) and never while a dialog or menu is open or focus is outside the composer (#46623, #46955); holding the stash or delete shortcut acts once (#46493, #46506); Enter restores the highlighted stash (#45081, #46489); stash list updates when open (#45391); Enter does not save a queued edit left with only its reply (#46409); Enter on an empty composer while sending shows no toast (#56952); drafts keep the workspace when moved to another machine or auto balanced (#43205, #43401); "New worktree" send does not wait on a layout read (#43280); a plain folder thread runs in the folder (#44799); one Arrow Up loads at most one earlier history page (#48962) and recall works past the loaded page (#47465, `PromptHistory.swift`); recall keeps first-line indentation and file chips (#47757, #52566); sent messages keep first-line indentation (#49803, #50059); switching chats keeps undo history (#54197); undo after answering a question or a citation comment keeps the draft (#47277, #55797).
- **B14** Command palette: snooze from palette or title menu moves to the next thread (#52810); Shift+Home/End selects in the search box (#52786); project rows show a grouped project's nested icon (#49793); exact message phrases rank above partial matches and below nothing else (#50269 `17fc05cd9b`, #51406 `615d9608f2`: open thread and keybinding rows stay below exact message matches). Check `PaletteScoring.swift`.
- **B15** Composer list, code block and emphasis editing fixes (about 40 commits on numbered lists, indent, backticks, underscores, tildes). `ComposerEditorBlocks.swift` and `ComposerRichText.swift` have their own editor, so port only cases that reproduce. Suggested probes: typed `__init__` stays literal (#46863, #56036); 9 to 10 renumbering keeps children (#56054, #56057); numbered items under a text line send as a list (#56079); a fenced example keeps context links literal (#43638, #46723, #46706).

## Smaller items seen but not specified

- #51628 `f69601c98b` reconnecting with thousands of threads froze T3: the perf doc should check the Swift shell reducer.
- #44593 `241d46c562`, #48612 `8ae23c521d`, #47906 `7559944b6c`, #46705 `03e9365d37`: client-runtime fixes (reference completion, `t3code://new` links for other hosts, stale upload routes, `//` project paths). Check each against `T3Client` and the URL handler.
- #25060 `48d6296979`, #44143 `e6b74ecb80`, #43632 `28e9072095`: bulk menu counts and Cmd-click selection counting the open thread. Compare with `ThreadActions.bulkItems` and sidebar selection.
- #51172 `0351010386` thread notifications respect the project filter; #44541 `cf4a35f7a7` `/feedback` keeps a pending reply; #42626 `4f431b96d8` "Starting {provider}" only while starting (thread doc).

## Commits that need nothing (sorted by subject)

Sorted by subject line, not by reading each diff. See "Not checked".

| Reason | Commits |
|---|---|
| Mobile only | cd6d356e9e faa07394bd 6d7c23e409 |
| Right-to-left text (CandyWrapper uses AppKit text layout) | e0661db2c8 653b7aaf0e efe80bd05b 47127772e6 63be812bd6 7e21e54ba3 5c88445e86 1a4545a1b6 4787854d75 535974969d bf03d61ac9 ff273bb91d c7cf6ecf7c 3179fe2693 6e60067ac0 7002b81aa1 8562fa8df3 b15ca79628 2f40e7e384 4f13c47232 |
| Windows or Linux contrast themes, other platforms | 4fab242f6e cf87a9586c bba81027ff 62156b2648 dacfa5dd0e 902b771fa1 f6613f4f85 c3c0c17bf4 133707cec7 8af3f100b6 fa64024a12 4636f3e471 a1189116e6 41a7948b12 e0f5734121 ea9bf204f5 5f52c7b176 7a2f70e263 84305c916b fd536e1a99 cf7f61b7ec b01a2ad401 174a0188d7 4c2c6e9ed1 5586e14280 02860cd975 9188b0524e c22e61f7a7 aeb638c8cc 3cc5aa270d 934147c857 2e0447e88a d24468b44c 0d33aab4ed |
| Translations and other app languages | b888f3c3ba 04770fe6c1 8c359ea727 a42785f9a2 fefce0398d 72d473b6e1 ef18c80d5d f7f5468d31 06450276c3 ce9b29ddf8 4d50ab0779 |
| Speech, dictation and Read Aloud (no voice features in CandyWrapper) | 44a5333786 910c72ed99 32e684fb95 ec97f79c12 af4760cad1 bd08aef05f f83e156de3 d8116008b7 0e82795b8d d9c87368da 5c5a28e1f9 b8af1c4e0b ef51aa19a4 921c66c988 04746d9da2 edc1b8e482 f91f1dc379 5e416e7581 798a7ae38f 46244f6686 1636314d79 2e689f0604 81aa05401c 31680436a1 b3afee6948 bf594749b9 ac1e1d3d58 a0cca074c7 1cb14f6dc7 a568185547 e0f8becf5f 49a0894438 0810bb5270 7ac680d8f3 1bb435765e 4ba15e7477 |
| Browser only behaviour (tabs, storage, reload, routes, screen readers) | a9f5749484 efe2e14b83 a4ae535e8d aa75b46f10 59af88ffcb 22f4ae056a 7ead9e91cf fed291f528 bb3d32f7cd 7a9e8a290c cf112b9e9e 20c78f75a3 364e80e55f 2068b56330 ffa0098dcc 5150b8a07c e4782119bd ef11ba5684 e575d0165d 1969a32c21 e4fad91b98 5c06328b57 d1fdac1c23 21d3e60d46 |
| Web rendering and DOM behaviour (tooltips, popovers, focus, motion) | d846efc143 4c34f1c56f 336b8c70fc 5a563f8df4 d451c500f5 ceb3d4584c a6b3c2d683 91bbd5f99c fe03466f24 e65c4c3fc4 26ac30d466 fa02e0d781 a1ab5f44ca 69f053811e 522705e07c f072e60e3d 28f0c938cd b21923b3b8 3763606d20 ec8a72cf22 5aa4fb6183 8a165fa452 6b64b0cbde 891bf1afa3 a0fb9d12b1 2b7b085254 cf475c4ca1 23fad9519a 515b8c978f 06d024e5be f416d9e07b 71f2b6a06f 577a081a0c 91dc3c4e7c ab3ca68a09 433367ca2c fc20fd8a01 8c51815e0d 9e0de5137b 8ec6425010 623059d5e4 ae203ef62e e2f72ba19a 98fd43f78b faa1e25734 25808f0345 37ad1baa8c cb953d521f 0398b7119d 8182e5301c 0d03fc48fb fc49d97b2b 5456da890d e8d0842577 d7ee6db4c8 ffc2ce4aab 80b3674e0d aaca97824e 4e7ec549e4 55b977f806 7bee1f3d47 a3fa5cc9e2 105fd9ad42 080eef3a5f 5050fa229e 994feb8fb8 d5114aeb50 f3c09214a4 63de9aa5a4 |
| Grapheme cutting in shortened labels (AppKit truncation keeps clusters) | 33adeef65d d17a9c432a 89f2e87a82 61b410af08 e029334255 6d4a83b4fb 66526def86 14a20e39f3 db631860f6 83814886dc 7b14fcdbe9 6e864a17b2 c59f034df5 98deaf295c 3c192d8518 5b66e03a79 9468890d55 |
| Server or client-runtime internals with no new client work here | 1570be59ac 894696d0df ee2203a203 14369ab63b cad0096a90 a551d201be f1f0161e49 6f0bb52a57 |
| Web-only surfaces owned by another area (Settings, Issues, PR, files, wizards, question cards) | fc36e5d435 b37fa6870c 81f8990da6 48ee15ee34 96612aedd9 d1a1ede52b 4d01919e67 353e99f748 5dc6f2eafd b7d20ab548 d191449784 e703353f11 c4afcda4a5 313b7a55f1 9b8873a986 43061f46c6 d5ebed78e9 c4d445b8c2 7a32a31930 d5e6c77bdd ae6ebf3b3e 8246c8ffad e59f9db983 18be0923e2 065277a899 9a676f342a 679441f6b0 ccecc0ab89 32b4ca1e3f 37cdb43641 e84fee0825 2ff0f069b9 128f7ff596 8f704c6560 6c6ff76a67 e7a610766f b0bc7b53c0 80526ebf1c 1009c3294c 4fe74de445 16236561c9 a0ee0dd7e4 0aa73de7a8 f55f7541b2 378973a2e0 0b07a9f5db 746247a191 961e1a52ca 6d1ccfd173 a7e6e4cc77 ef6c597456 80a19fd04c 8dea4e43b5 3f8d8df3c0 6cffa10cdf ae93676e4b 9057fc3ae8 ee29b65fd1 9aeace2c75 562c3e8ce3 f85d80f8ae |
| Composer editor engine fixes (Lexical and Markdown source; see B15) | cd414b81c1 2b0f633db3 4b3c79f01b 1d98c97ca5 986826178c 3e54b0b7e0 c0eac79f85 5ee9eb99d0 a64ca4ba1f f28ced81b3 c2beadbcc0 56196d892f d9e28d4640 f08bafe07f 9f96e0d9cb 937ea8978f 9b53f9619c 99582d429f 2a2bbce139 b68de0fb09 2809e464e8 a212307c92 4fe5997e23 c8f8f8df8f 8bca5f825f da01975a03 163ac53ffd 9789e3a85f 628b4dc7b8 2e10e77779 c6577e02a6 bc7396c218 d57649b83f 179a2c6bcc a42d8487d0 a5031e5e6d 4e8bee3c50 ccda2f1651 1636cca4fb 0e90d9d93a 77d0753fd0 4374266d29 802a311074 efff167758 dd68947f62 4265fde181 80f0f8ade7 aa8c7c75af 3ea13b6118 c6f3ce5a45 a14352667e af3c88cc7a e903c8517a e7204fd4ce c557dab67b 89ed8440d4 bb77349e6d acb45eb218 c71ceb0b61 d1651a4543 0c46c51302 e846e1f127 2321fcf5f5 432d37453d 54e81819cb 5c142e5d33 29a137a4b9 3fac5b2ad2 649abd1852 e8821f84d9 dbc5fe7082 c5832caf03 e9e7599c55 b9815442ff 381e982f84 a4baf22669 1d9cc8d4cb ba7703727a b341950939 12220af989 91f5c52ede 0377811097 928b0f6ed2 8ca12d0813 150252a875 69cff07beb fb6836f7f3 0d9e165f74 429114b9e1 cf19d1b03a a8bcb12917 26b1b48a74 241f26d015 c0e5046f2c c607f03cb3 241d005b0c 0ee1426499 b58d5486ab 32638359e5 fd8f4dff2e fcdc1d5e3f ae184b7f27 64387ca669 9dc0e2c507 923d288cba f68849c4a4 24a5119033 96d43d3318 e806f9c5ba 0a766f6b32 1d7095f79a 405e43c9b0 6c62554d0f 9a9c41143f fd76428e00 e03dcba6b4 4480110b57 3fef0d0625 96c6ba2089 2ea79423b0 d18fcd3e25 44c659c654 6caf0e1865 b3ecdeb7f1 1a33460ae8 86774b4fa9 9cd77362a7 c88b175b7c fb4c23b6bd bac3a9d361 a3d964bcdc 8854a5ca28 9516158934 ab5e6c942e 318b6bcd52 3efc7fdc7d f61d819751 9627828513 |

## Not checked

- The groups in the table above come from a keyword sort of subject lines. A commit in the web rendering, other area or editor rows can hide a behaviour that AppKit shares. Spot check before closing the catch-up.
- B9 to B15 were not verified in Swift.
- Not read in T3: `Sidebar.drag.ts` in full, `ThreadGroupIconEditor.tsx`, `SidebarRowLayoutRow.tsx`, the Move to project and Continue on another machine dialogs, the draw on image editor, the Ctrl+Tab visit ordering, pop-out placeholder strings, the Labs pop-out row strings and the boring sidebar palette action label.
- No screen comparison, no tests, no builds.
- These 50 commits matched no group and were not examined:

  be5b14d842 109970551e 28e9072095 2858e6caff 59e80b72ca aed2db70ee 48d6296979 e6b74ecb80 b6cbe0fca8 cf4a35f7a7 dc82176c5e 241d46c562 4f431b96d8 5fc438883c 057a419ab4 12f36ffc30 7fe33cc483 c16ad0ce17 03e9365d37 20a0e5f388 cd8961e80d a106061785 a45309f77f 7559944b6c e9461c1012 399584f004 18be745024 02c42834ca d3a7dd772a 67c6b8a405 8ae23c521d 06dfdea052 bd0e8e09c5 ab70fea208 fa678e8788 08573b2f7b f69601c98b be3879c8fc 618d34ea59 4064057ba2 0351010386 190e501089 29abc8e4bd 5c322d7832 707d228c0f f1fd93f684 14130ae63d 2f12a360ce a036caa3ed ee5383639d
