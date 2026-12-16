# Nightly 5258 to 6316: the thread

## Summary

1. 991 thread commits in the list; this doc has 32 port items, a subagent note and unverified candidates.
2. Headlines: read aloud, one-card approvals, background work details, side chat from a selection, new thread details sections.
3. Folding changes a lot: real answers stay visible, stopped and failed turns fold, dividers become work rows.
4. Breaks: the new `handoff_request` item is invisible, so the agent's question goes unseen (P24).
5. Likely breaks: history paging times out at 6 s where T3 allows 60 s (P19).
6. Safety: approval text can hide characters that change what a command reads as (P27).
7. Value order 1 to 5: P27 approval characters, P10 answer stays visible, P1 approval card, P11 stopped turns fold, P24 handoff card.
8. Value order 6 to 10: P19 history, P4 background details, P2 waiting on you, P5 work row spacing, P6 dividers.
9. Subagent rows and panel belong to the orchestrator.
10. Nothing was built or run; see "Not checked".

Paths starting `apps/` or `packages/` are in the 6316 tree (`~/CandyWrapper-research/t3code-6316`). Swift paths are relative to `Packages/CandyKit/Sources` unless they start with `App/`. Sizes: S under an hour, M a half day, L a day or more. "Default" means the themes that must match T3. "Redesign" means Redesign (Experimental).

## Port list

The list is grouped. The ranking by value is in the summary at the top.

### P1 (M). A pending approval is one card (#53224, 0244187c6c; #56425, a8448eff49)

- Now: `Features/Composer/Panels/PendingApprovalInlineView.swift` draws a bare work row: tool icon, mono detail, then "Waiting for approval · Decline · Approve · More" as text links. `PendingApprovalRowView` (`Features/Thread/TimelineWorkRows.swift:1046`) shows it in the default themes.
- T3: `apps/web/src/components/chat/TimelinePendingApprovalRow.tsx:30-121`.
  - Card: margin 6 0, padding 12, gap 10, radius 12, 1px border `border` at 60%, fill `card`, text 12px.
  - Header: shield 16px `warning` (2px down), title 14 medium `foreground` (the approval kind: "Command approval", "File change approval", "File read approval", "App permission approval", "App access approval"; push hooks keeps `PUSH_HOOKS_APPROVAL_LABEL`), then the app name muted, truncated. The full access question link sits at the right edge.
  - Request box: gap 8, radius 8, 1px `border`, fill `background`, padding 8 10. Command: mono 12/20 `foreground`, max height 160, scrolls (`ApprovalText.tsx:100`). Every other kind: UI font, muted. Push hooks: question plus the rows.
  - Then the reason (muted 12), then buttons right aligned, gap 8, wrapping: real buttons, min height 28, horizontal padding 9. Decline is `outline`, Approve is `default` (filled primary). The rest sit behind an outline 28px icon button with an ellipsis, accessibility label "More approval options" (`ComposerPendingApprovalActions.tsx:49-180`). The "Waiting for approval" text and the tool icon are gone.
  - Provider gone: one `warningForeground` line "Provider process is gone. Interrupt or restart the run to respond." instead of the buttons.
  - Option order stays: Cancel, Decline, Always allow this session, Approve (only Decline and Approve are buttons). Option buttons with a `warning` keep the triangle icon and tooltip.
- New wire field: `ProviderApprovalOption.scope?: "project"` (`packages/contracts/src/providerPolicy.ts:72-77`). Such an option reads "Always allow in this project" and shows only with the settings-write grant. `T3Store/PendingRequests.swift:124` has no `scope`. Without it the row shows the server label to everyone.
- Default: replace the inline view's layout with the card. Also check `ChildApprovalsView.swift` and `ApprovalPanelView.swift` (classic) for the `scope` filter.
- Redesign: keep `ApprovalPanelView`, add only the `scope` filter and label.
- Test: fidelity capture of one command and one file change approval, light and dark; unit test that a `scope: project` option is hidden without the grant.

### P2 (M). Work waiting on you shows apart from background work (#55660, 344aed3f47)

- Now: every background task reads in one line. `T3Protocol/Domain/ThreadShell.swift:323` `PendingBackgroundTask` has no `needsUserAction`, so a sign-in the agent waits on hides among dev servers.
- T3: wire fields `needsUserAction?: true` and `needsUserActionAt?: IsoDateTime` on the pending background task (`packages/contracts/src/orchestrationV2.ts:1338-1340`). `apps/web/src/components/chat/ThreadActivityBanners.tsx:231-380`:
  - Tasks split into two timeline lines, the "for you" line first: title "Waiting on you", description the compact labels joined with ", ", icon `user-exclamation` in `infoForeground` (Tabler icon, `apps/web/src/components/UserExclamationIcon.tsx`). No activity text.
  - The background line stays as before. Only one Stop: the "for you" line shows it only when there are no other tasks.
  - Ids are `user-action:<thread>` and `background-work:<thread>`.
  - Sort in the Details list: `needsUserAction` first, then kind order (`packages/client-runtime/src/state/threadExecution.ts:894-950`).
  - The thread also reads "Input" (sidebar, notifications; `threadStatus.ts`, `backgroundWorkNeedsUserAction` in `packages/shared/src/orchestrationV2PendingBackgroundWork.ts`). The sidebar agent should own the row; flag it to them.
- CandyWrapper: `App/Sources/ComposerController.swift:6642-6720` (banner), `Features/Thread/ThreadRecoveryPresentation.swift:100-190` (`present`, `activity`), `Features/Thread/ThreadPanelView.swift:681-699` (`updateTimelineStatus`, add a second work line), `T3Store/SidebarModel.swift:144-280`.
- Default: two lines as above. Redesign: the waiting indicator under the composer (`DitherWaitingView`) should read "Waiting on you" in the info color when any task needs the user.
- Test: decode a task with `needsUserAction`, assert two lines and one Stop.

### P3 (S). Pull request watches group in the line and in Details (#49919 00299c1d6f, #55901 011fbd0a82)

- Now: several PR watches read "#12 watch, #13 watch" or "Waiting on 3 monitors".
- T3: `compactBackgroundWorkLabels` (`threadExecution.ts:842-872`): when two or more monitor tasks have ids starting `pull-request-watch:`, the description shows one label "Watching pull requests #12, #13 and #14" at the first one's place. The reference is the `#\d+` at the end of the task id; if numbers repeat, it uses the id text after the first colon.
- CandyWrapper: `ThreadRecoveryPresentation.swift:145` (`activity` joins labels). The line title ("Running 3 monitors") is unchanged.
- Both designs. Test: unit test on the compaction.

### P4 (L). Background work "Details" dialog (#49162 b335ab6692, #55901 011fbd0a82)

- Now: CandyWrapper has no Details dialog at all (a gap from before this range). The line only offers Stop and subagent links.
- T3 6316: `BackgroundWorkDetails.tsx:88-356` puts "Details" on the line. It opens a dialog "Background work" (max width 672) with a "Subagents" section (rows with "Open approval" / "Open question" in `infoForeground`, those first), a "Commands" or "Tasks" section (title, "Running" or "Waiting" plus elapsed time, `$ command` in a code block and the live output from `orchestration.subscribeCommandOutput`), and a "Watching N pull requests" section (`WatchedPullRequests.tsx:190-261`: preview limit, "Show N more" / "Show less", sorted by author priority). Since #49162 the link hides when the single task's dialog would only repeat the line (`addsToLine`, line 145-155).
- CandyWrapper already subscribes to command output (`App/Sources/ThreadSession.swift:133`).
- Recommendation: port it only if the user wants the gap closed. Default: the dialog. Redesign: same content in its sheet style.

### P5 (M). Work rows: indent, spacing and detail edges (#53250, #53251, #53252, #53137)

Hashes af0972a873, a63dc9ee90, 132ca30c45, 285ca4f7d7. All are default-look changes.

- Open group rows indent 16px under the summary (`WorkLog.tsx:42`, `ps-4`) and each row takes at least 28px instead of 24 (`TimelineWorkGroupRows.tsx:291`, `min-h-7`). Swift: `TimelineWorkRows.swift:612` (`rowPad` is 0 in a group body, set it to 2) and the line x at `:649` (2 becomes 18).
- Open details start 30px in, under the row's text (`ms-7.5`, `WorkLog.tsx` `WorkLogDetails` and `TimelineWorkEntryRow.tsx`). Text details were 28px (`TimelineWorkRows.swift:696` `inset`, `:750` `2 + 28` becomes `2 + 30`). Panel and media details move from 4px to 30px (`:668`, `:815`).
- The icon slot is now at least 24 wide (`min-w-6`) instead of fixed, so a wider icon cluster pushes the label.
- A wrapped label with no spaces breaks anywhere instead of clipping.
- An open edit row no longer repeats the file path inside its details (#53252, `V2ItemInspector.tsx`). Check `T3Store/TurnItemDetail.swift` and drop the path header for file-change details.
- The row chevron shows on hover, keyboard focus, touch and while open, hidden otherwise (#53137). Check the chevron in `TimelineWorkRows.swift` around line 230-300.
- Redesign: take the indent and the edit path fix; keep its own spacing.
- Test: recapture the work group fidelity references.

### P6 (L). Dividers become work rows (#53247, #55117, #55699)

Hashes 80eaf356b2, b862a41d6e, 2e1e30f692. The centered pill with a rule on each side is gone from the timeline.

- T3 `TimelineSystemDivider.tsx:6-88` is now: wrapper `py-1` (4px), then a work row (`px 2, py 2`, min height 24, 14px text, 22.75 line, icon box 24 wide with a 16px `iconMuted` glyph, gap 6). Label in `secondaryLabel`, detail after it at 70% opacity, wrapping. Danger tone colors label and icon `destructive`. With an action the whole row is a button, the label turns `foreground` on hover, and a tooltip names the action. The empty icon slot stays when there is no icon.
- Rows that use it: fork ("Forked from conversation" / "Conversation fork", `git-fork`), "New session" (`eraser`), "Context handoff" / "Context handoff pending" (`arrow-right-left`, models in the detail, centered vertically, danger when failed), parent link header of a subagent thread, "moved" rows (`V2LifecycleRow.tsx:139,793,836`).
- Compaction (`MessagesTimeline.tsx:2238-2344`): wrapper `py-1`, a work row with `minimize-2` (failed: `circle-alert`, all `destructive`), no rules. Text "Context compacted 120k → 30k tokens", or "<title> 120k → 30k tokens"; failure appends " · <reason>" at 80%. While active the row shimmers (the same overlay as the live work row).
- CandyWrapper: `Features/Thread/HandoffDividerView.swift`, `TimelineParentLinkView.swift`, `TimelineFoldRows.swift:185-262` (`CompactionRowView`) and `:265-380` (`EventRowView` `.divider` look, `leftRule`/`rightRule`, `pill`), heights in each.
- Default: replace them with one shared "system row". Redesign: keep its dividers unless they already share the default code.
- Test: recapture the divider, fork, handoff and compaction references.

### P7 (S). "Run interrupted" sits among the work rows (#53135 bdc769fa49, #53138 06b8d5a04f)

- Now: a centered pill "Run interrupted · reason" (`TimelineFoldRows.swift:329`), and the stopped reply's footer sits above it.
- T3: an ordinary work row, icon `circle-stop` 16 `iconMuted`, label "Run interrupted" plus the reason at 70%, trailing retry button when the workspace preparation can retry (`V2LifecycleRow.tsx`, `TimelineV2EventRow.tsx`). It is wrapped in a work log block and joins the preceding work rows (`MessagesTimeline.tsx` `isWorkLogEvent`). The reply's footer (time, copy, fork) moves below the line (`MessagesTimeline.logic.ts`, `assistantMetaBelow`), and the reply no longer shows its own "interrupted" note.
- CandyWrapper: `TimelineFoldRows.swift:329`, `T3Store/TimelineRows.swift` (where `.meta` rows get placed).
- Both designs for the order; default for the look. Test: reducer test that the meta row follows the interrupt row.

### P8 (S). A steered-over attempt is one plain row (#53248, 50f5f49385)

- Now: a bordered 34px box with chevron, label and "Cut off by a steer" (`TimelineFoldRows.swift:78-130`).
- T3 `MessagesTimeline.tsx:2400-2446`: no box. A bottom hairline `border` 60%, 4px below, 2px at the right. The button is 14px muted, padding 4, radius 8, hover `foreground`: label, then a 14px chevron after it (right or down), then "Cut off by a steer" at 12px muted, gap 10, wrapping.
- Default only.

### P9 (S). Model switches sit under the message that changed models (#53249, 0b1547017a)

- Now: a divider row above the user message (`TimelineMessageRows.swift:207,273-277,444,530`).
- T3 `TimelineUserMessageRow.tsx` and `V2LifecycleRow.tsx:799-821`: a 12px muted text "Old model high → New model max" right aligned on the footer line under the bubble, beside the hover actions (gap 8, wraps upward, 4px right padding). It is always visible; the actions still show on hover. For workflow openings and moved rows it sits under them with 4px above.
- Default and Redesign. Test: capture a switched message.

### P10 (M). A collapsed turn keeps the real answer visible (#47146 c89933c0f5, #53067 b11e8c475a, #48352 21920009e0)

- Now: a fold keeps the terminal reply, `final_answer` replies and complete superseded replies (`T3Store/TimelineRows.swift:498,575-700`). A long answer followed by a short "Done, I opened the PR." disappears behind "Worked for".
- T3: `packages/shared/src/turnFoldReplies.ts` (port it whole, it is under 240 lines), called from `MessagesTimeline.logic.ts:1285-1320`. Extra replies kept:
  - every reply with `delivery == "async"`; the terminal reply is the last one that is not async;
  - the reply just before an answered question (skipping async and ask-question tools), unless its phase is `commentary`;
  - the reply before a steer, when an interactive pause lay between or it has at least 120 characters and is not interim narration (never `commentary`);
  - when the terminal reply is thin (at most 260 characters, no heading, code fence or table row, fewer than 2 list items), the earlier reply without a phase that is at least 1.5 times longer and not interim narration. Walk back past reasoning, assistant replies under 180 characters, and at most 4 housekeeping tools (`watch_pull_request`, `unwatch_pull_request`, `link_pull_request(s)`, `link_issue`, `t3_background_wait`, `taskstop`, `manage_task`, `t3_preview_close`, `preview_close`, `device_close`, `t3_thread_organize`).
  - Interim narration: shorter than 320, no blank line, no rich structure, no list, and matches `INTERIM_NARRATION_START_RE` but not `ANSWER_OPENER_RE` (`packages/shared/src/orchestrationV2Timeline.ts:143-155`, copy both regexes). "Let me summarize" and "Let me know" are answers.
  - Interactive request types: `user_input_request`, `approval_request`, `secret_request`, `link_request`, `feedback_request`, `handoff_request`.
  - Cards and events that never fold still count as work between replies.
- Also new: a settled empty reply with no attachments is dropped when its run has a real one (`withoutSupersededBlankReplies`, `MessagesTimeline.logic.ts:1117-1145`, part of #45975 f58dcc2f9f).
- CandyWrapper: `TimelineRows.swift` `terminalAssistantMessageIds`, `completeSupersededReplyEntryIds`, `turnFolds`, `filteringToolCalls` (zen uses the same retained set).
- Both designs. Test: port cases from `turnFoldReplies.test.ts` into `TimelineRowsTests`.

### P11 (M). Stopped and failed turns fold like other turns (#46443 4244492908, #49837 3fd584fdcc)

- Now: any run with an interrupt item never folds (`TimelineRows.swift:645`), and failed runs never fold (`:813` passes `failed` into `unfoldedRunIds`). Old turns stay fully open forever.
- T3: a stopped run stays open only while it is the latest run. Once a newer run exists it folds with the label "You stopped after X" or "You stopped this response" (`MessagesTimeline.logic.ts:1470-1500`). A failed run folds like a completed one: only the active response runs stay unfolded (`:1962`); the failed `error` row itself is never hidden (`:1444`). Superseded attempt folds still exempt failed runs.
- With the fold, trailing work after the terminal reply that is running or failed stays as its own rows (`deriveStandaloneTrailingWorkEntryIds`, `:1320-1350`), not grouped.
- Check `itemizedFailedRunIds` (`TimelineRows.swift:457`): 6316 removed `itemizedFailedRunIds` and `usageLimitRunId` from the timeline input. Read `3fd584fdcc` for `TimelineWorkGroupRows` before you delete it.
- Both designs. Test: `TimelineRowsTests` for a stopped run followed by a new one, and a failed run.

### P12 (S). Finished subagent wakes fold under the turn that started them (#53157 fb6d888cd8)

- Now: each wake notification starts its own response, so one delegated task produces a second "Worked for" block.
- T3 `groupTimelineEntriesByTurn` (`MessagesTimeline.logic.ts:1189-1260`): a `notification` work entry whose run differs from the previous response, and whose source matches subagents that previous response launched (`createSubagentWakeMatcher`, `packages/client-runtime/src/state/subagentRuntime.ts:109-137`: `delegated_task` with every `taskIds` launched there, or `subagent` source by child thread; outcome not `updated` or `unknown`), does not start a new turn. Its run folds with the earlier one, including its steers. A completed `delegated_task` wake is also hidden. A latest run that has not completed stays separate (`:1355-1360`).
- CandyWrapper: `TimelineRows.swift:393-398` (`startsResponse`) and `turnFolds`.
- Both designs. Test: reducer case with a launch, a wake run, a reply.

### P13 (S). "Waiting on N subagents" counts delegated tasks (#52489 ce5875a64f)

- Now: `TimelineRows.swift:1155-1163` walks back over subagent events and stops at the `delegate_task` tool row, so it says "Thinking". The note at `:785` says `withoutSubagentDelegationRows` was skipped.
- T3 `MessagesTimeline.logic.ts:1653-1690`: drop `delegate_task` tool entries (running or completed, not failed) whose output `taskId` matches an `app_owned` subagent item of the same run, then count (`:1763-1783`). This also removes the duplicate "Delegated" work row next to the subagent card.
- The orchestrator owns the inline subagent rows (#54172); tell them this filter belongs with it.
- Both designs.

### P14 (S). A turn stopped mid-tool shows how long it ran (#52794 fb6bfb2bc0)

- Now: "You stopped after 2s" for a tool that ran for minutes, because a work entry ends at its `createdAt`.
- T3 `MessagesTimeline.logic.ts`: an entry whose item is `interrupted` or `cancelled` ends at `completedAt`; the fold also takes the newest `run_interrupt_result` time (the last steer segment too).
- CandyWrapper: `TimelineRows.swift` `turnFolds` (`lastEntryEnd`). Both designs. Test: fold duration case.

### P15 (S). An empty thread has an icon and a title (#53226 8a580490aa)

- Now: one muted line "Send a message to start the conversation." (`Features/Thread/TimelineView.swift:254`).
- T3 `MessagesTimeline.tsx:1855-1875` with `ui/empty.tsx` size `compact`: centered column, gap 16, min height 256, padding 24 (40 from 768px). Icon tile 36x36, radius 6, `card` fill, 1px border, small shadow, `message-square` 18px, with two copies behind it rotated -10 and +10 degrees at 0.84 scale and offset 2px. Title "No messages yet" 17/24 semibold. Description 13/18 muted.
- Default: port. Redesign: its own empty state (`StateSkeletonView` family), add the title only.

### P16 (M for system voices, L in full). Read aloud (#35910 66ff3db82e and follow-ups)

- Off by default (`readAloud.provider == "off"`), so nothing changes until the user turns it on. Settings live in Voice settings (the settings agent's area).
- Reply footer: a `volume-2` 12px button, size `xs`, `ghost-muted`, `ghost` while this reply is read. Tooltips "Read aloud", "Stop reading", "Resume reading", "Cancel speech generation" (`ReadAloudButton.tsx:21-64`, placed in `TimelineAssistantRows.tsx:302`).
- While reading, a banner above the composer (`ReadAloudBar.tsx:20-142`): play/pause (`icon-xs`, filled glyph), "Preparing to read" / "Paused" / "Reading aloud", a "Jump to current" info badge when the spoken block is off screen, a 48px waveform, a speed picker (0.75, 1, 1.25, 1.5, shown as "1×"), and stop.
- The spoken block gets an `info` 9% wash (dark 22%), the word 32% (dark 55%) (`apps/web/src/index.css:1303-1364,478-498`). A plain click on a word of the reply being read jumps there (`speech/readAloudHighlight.ts:407`).
- Client setting `readAloud` (`packages/contracts/src/readAloud.ts`): `{provider: off|system|local|xai|openrouter|elevenlabs, environmentId, model, voice, speed 0.7-1.5, language "auto", skipCodeBlocks true, backgroundPlayback true}`. Old values `openai`/`chatgpt` decode as `off`.
- Text to speak: `packages/shared/src/readAloud.ts` (825 lines, Markdown to speech text with offsets). Controller: `packages/client-runtime/src/readAloud.ts` (system voices split into short chunks and start at the word).
- Server providers use HTTP, not the socket: `POST /api/voice/synthesis/:provider/stream` returns `{token}`, audio from `/api/voice/synthesis/audio`, `POST /api/voice/synthesis/timings` `{token, after, levelsAfter?}`, `POST /api/voice/synthesis/math`, plus catalog and model download routes (`environmentHttp.ts:940-1010`).
- CandyWrapper: nothing exists. A first step is `system` only with `AVSpeechSynthesizer` (it reports word ranges), a footer button in `TimelineMessageRows.swift` next to copy and fork, and the banner in `ThreadPanelView`. It must cost nothing while idle.
- Ask the user before building it.

### P17 (M). The selection toolbar offers "Ask in side chat" (#50871 afc9ff500e, #50946 7d506d4d63, #44977 2f3b4e0d6b)

- Now: one glass "Cite" button (`Features/Markdown/AssistantSelectionToolbar.swift:8`, shown at `MarkdownView.swift:1273`).
- T3 `AssistantSelectionToolbar.tsx:236-320`: a toolbar card (radius 8, 1px `border`, `popover` fill, padding 4, gap 2, large shadow) with `ghost` `sm` buttons: "Cite" (`quote`), "Ask in side chat" (`messages-square`), and "Read from here" (`volume-2`, only with read aloud on). Its left edge aligns with the message's left edge, so it stays in one place for every selection in that message. Too long (over the citation limit) reads "Shorten selection" and disables both.
- "Ask in side chat" starts a side chat whose unsent draft holds the citation (`useSideChat.ts`). A second click keeps the selection while another side chat opens.
- Cite also works on proposed plan cards (`ProposedPlanCard.tsx`, `citationProcedure.ts`). Check `Features/Composer` plan follow-up card and the timeline `PlanRowView` for text selection.
- CandyWrapper side chats: `App/Sources/ComposerController.swift:1592` (`/side`, `/btw`) has the fork path to reuse.
- Both designs. Test: selection toolbar capture; a side chat opens with the citation chip in its draft.

### P18 (S). The citation comment editor gets Save and Send (#51933 b335e59b20, #51578 dc31290b8d)

- Now: "Cancel" (outline) and "Save"; Command+Enter already saves and sends (`Features/Thread/ThreadAssistantCitation.swift:106-190`). Escape drops a typed comment silently.
- T3 `AssistantCitationCommentEditor.tsx:195-310`: buttons right aligned, gap 6: "Cancel" `ghost-muted`, "Save" primary with a `↵` hint (hint only when Send is offered), "Send" `outline` with a muted `⌘↵`, all `xs`. Tooltips "Save to composer (↵)" and "Save and send (⌘↵)". Escape or an outside click with a changed comment shows "Discard your comment?" (muted 12, left) with "Discard" (destructive outline) and "Keep editing" (focused).
- Also: Alt+Enter and Cmd/Ctrl+Alt+Enter no longer submit (#50206). `handle(_:)` in the same file needs an `.option` guard.
- Both designs.

### P19 (S). Earlier history loads ahead and survives slow links (#49827 db11a56cfa, #56290 b689fa7a59)

- Bug here: `App/Sources/ThreadSession.swift:349` sets `http.timeout = 6`. T3 raised it to 60 s because a long page over Tailscale or a relay takes longer. Change it to 60.
- T3 prefetch (`packages/client-runtime/src/state/threadHistoryAutoLoad.ts:110-160`): the distance from the top that triggers a load is `max(1.25 * viewport, 700)` plus 0.6 s of scroll velocity, capped at `min(3 viewports, 2400)` and 65% of the scrollable height; at most 4 automatic loads in a row.
- CandyWrapper uses a fixed 600 (`Features/Thread/TimelineView.swift:38,969`). Raise it to `max(1.25 * viewport.height, 700)`. Skip the velocity part.
- Both designs. No idle cost: it runs only on scroll.

### P20 (M). File reads open in a code viewer (#49341 2228b5f7e7, #50424 41c41c5603, #45085 ac0ea0f7e1)

- Now: an open file read row shows the raw tool output as plain detail text (`T3Store/TurnItemDetail.swift:103`).
- T3 `FileReadResult.tsx` and `FileToolResult.tsx`: a box (radius 6, 1px `border` 70%, `muted` 45%), header row padding 6 10 with a bottom hairline: path on the left (folder muted 70%, name `foreground` 90%), "L10-20" or "L10" on the right, muted, tabular. Body max height 256, padding 6 10, two columns (right aligned line numbers muted 80%, then syntax colored code `foreground` 90%), gap 12, mono code size with relaxed leading. A footer note below a hairline for truncation. Missing files read as a sentence instead of raw output.
- The excerpt comes from `fileReadExcerpt` (`packages/client-runtime/src/work-log/itemDetail.ts:399-500`): completed `dynamic_tool` reads with one path; start line from `offset`, `startLine`, `start_line` or `line`; two output shapes, Claude `{type:"text", file:{filePath, content, ...}}` and Grok `{type:"ReadFile", FileContent:{absolute_path, raw_output, offset, total_lines}}`.
- A lone file read row shows the path relative to the workspace.
- Both designs (Redesign uses `RedesignTokens.Card`). Test: decode both shapes.

### P21 (S, M). Two more table copy formats (#44055 a91808a108, #43435 e18c8fc2e5)

- Now: the table copy menu has Markdown, CSV and HTML (`Features/Markdown/MarkdownView.swift:1053-1060`).
- T3 `MarkdownTable.tsx:97-115` adds "Copy for chat apps" (S) and "Copy as PNG" (M), in this order: Markdown, CSV, HTML, chat apps, PNG.
- Chat apps (`apps/web/src/markdown-clipboard.ts:828-862`): columns padded to monospace width (wide characters count 2), joined by two spaces, a dash line under the header, column alignment kept, trailing spaces trimmed. Plain text is wrapped in a code fence longer than any backtick run; HTML flavor is `<pre>` with the same text.
- PNG (`tablePng.ts`, 614 lines in T3): draw the table and put the image on the pasteboard. In AppKit this is a bitmap of the laid out table at 2x; no need to port the file.
- Both designs. Test: aligned text unit test with a wide character cell.
- Many table copy bug fixes in the range are about DOM selection; see "Not checked".

### P22 (M). Markdown code blocks in replies can render (#43101 7cce01a1ca)

- T3 `ChatMarkdown.tsx:2132-2225`: a ```` ```markdown ```` or ```` ```md ```` block in an agent reply (also in proposed plans, `TimelineAssistantRows.tsx:78,175`) has an `eye` 12px `ghost-muted` `icon-xs` button, tooltip "Show rendered markdown"; pressed it shows `code-2`, "Show markdown source", and renders the code as Markdown below a hairline with padding 12, on `background`, front matter masked. No button while streaming.
- CandyWrapper: code block header in `Features/Markdown/MarkdownView.swift`; no such toggle.
- Both designs.

### P23 (M). Thread details gets new items (#29705, #44714, #50033, #55118)

Hashes 95c949c963, 9f887c5a39, 9f9880954d, 6d3c53d6ad. Code: `Features/Git/ThreadDetailsItems.swift:16-27`, `ThreadDetailsCardView.swift:707`, `App/Sources/ComposerController.swift:1380`.

- New items in menu order (`apps/web/src/components/chat/threadDetailsItems.ts:7-39`): "Environment", "Local checkout or worktree" (split from environment; starts as environment was set), "Open in editor", "Project scripts", "Branch and pull request", "Git actions", "Repositories" (split from git actions; starts as it was), "Changes", "Servers", "Automations", "Lineage", "Side chats", "Agent tasks" (off), "Usage limits", "Context window", "Machine load" (off). Stored keys: `environment`, `workspace`, `repositories`, `tasks`, `machineLoad` in `threadDetailsItems`.
- Agent tasks (`ThreadDetailsTasks.tsx`): the latest plan's steps. Heading "Tasks" with "2/5" (11px medium, `successForeground` when all done) and a chevron; collapsed shows only the current step (running, else pending) or "All done"; expanded list max 192. Row padding 4 10, 12px; icons 14: `check` (`success`), `circle-dot` (`primary`), `circle` (muted 40%); text muted 60% done, `foreground` 90% running, muted pending; duration 10px muted 50% at the right. CandyWrapper has `ThreadTasksView` over the composer for the same data; reuse its model.
- Machine load (`ThreadDetailsMachineLoad.tsx`): CPU, Memory, Disk rows from `server.getHostResources` every 15 s with a 5 s timeout (`packages/client-runtime/src/state/server.ts:2205`), only while the card is on screen and the window visible; hidden while disconnected. Cost rule: no timer when the card is closed.
- Usage limits are collapsible per provider (`ThreadDetailsUsage.tsx:195-265`): header with provider icon, name, the weekly window label, percentages on the right, a chevron (-90 degrees closed); "N accounts" when open; collapsed state persists.
- Redesign: add the items to its menu where they have a place; `redesignInert` stays.

### P24 (M). New turn item: an agent asks to move the thread (#44774 3f63afc1f8, listed under wire)

- Now: `handoff_request` is unknown, so the user never sees the question.
- Wire (`packages/contracts/src/orchestrationV2.ts:2122-2152`): `type: "handoff_request"`, `environmentId?`, `label?`, `projectId?`, `continuationPrompt?`, `handoffStatus: pending|accepted|declined|cancelled`, `acceptedEnvironmentId?`, `acceptedLabel?`, `acceptedHandoffId?`, `failure?`.
- RPCs (`rpc.ts:658-661`): `threadHandoff.options {threadId}`, `threadHandoff.start {threadId, environmentId, turnItemId, projectId?}`, `threadHandoff.cancel {threadId, turnItemId}`.
- T3 `HandoffRequestCard.tsx`: pending and local: card radius 12, 1px `border` 60%, `card`, padding 4. Header min height 36 with `monitor-up` 16 `iconMuted` and "Move this thread to another machine?" (14 medium). Inner box radius 8, 1px `border`, `background`, padding 8 10 10, gap 10: "It moves with its conversation and its code, uncommitted changes included. This copy becomes read-only." (12 muted), a small picker ("Choose a machine", "Asking linked machines…", reason appended as "label: reason"), "(not linked yet)" rows with an access picker, project picker when required, error line, then "Move" (or "Link and move", "Add project and move") and "Not now" (`ghost-muted`), right aligned, gap 4. Without the scope: "Only someone who can run agents on this machine can move it or decline."
- Answered: a work row "Move this thread · Accepted for X" (`check`), "Declined" or "Closed" (`minus`); inherited pending: "Waiting in the original thread" (`lock`).
- CandyWrapper: add the type in `T3Protocol/Domain/TurnItem.swift` next to `linkRequest`, and a row like `LinkRequestRowView.swift`. The handoff itself belongs to whoever ports #44775; coordinate with the wire and sidebar agents.
- Both designs. Test: decode all four statuses.

### P25 (S). Home Screen widget notice (#56597 c03c95b240)

- A completed `dynamic_tool` item that made a phone widget renders as its own row instead of tool output (`session-logic.ts:775-800`, `homeWidgetIdFromToolItem`).
- T3 `TimelineAssistantRows.tsx:135-155`: card radius 12, 1px `border`, `card`, padding 10 12, 4px side margin; `layout-grid` 16 muted; "Home Screen widget" (14 medium) and "Home Screen widgets aren't supported on this platform. The next version of the T3 Code phone app can add this widget." (12 muted).
- CandyWrapper: `T3Store/TimelineEntries.swift` and a small row view. Both designs.

### P26 (M). The MCP sign-in notice is a card (#47948 be12c40832)

- Now: a system notice work row with a "Sign in" button (`Features/Thread/TimelineWorkRows.swift:142,520-535`).
- T3 `McpSignInCard.tsx:25-116`, used only when `item.type == "system_notice"`, `mcpSignIn.requested == true` and `providerThreadId != null` (`TimelineWorkEntryRow.tsx:477-494`): card radius 12, 1px `border` 60%, `card`, padding 16, gap 12: a 36px icon tile (radius 8, `background`, 20px server icon), "Sign in to <server>" (14 medium), the server summary (12 muted), a "Sign in" `xs` button; below "The agent needs this sign-in to use the server. You'll finish it in your browser." Signed in or without permission: a work row "Signed in to <server>" with a 14px `success` check, or "<server> needs a sign-in in T3 Code".
- Icon and summary come from the MCP gateway server list (`mcpGatewayServers` query). "Signed in" also when the gateway is enabled and lists the server as `signed-in`.
- Both designs. Ask the wire agent for the `requested` field and the gateway query.

### P27 (S). Approval text shows characters that draw nothing (#43049 d5d5c17ecb)

- Now: the approval card draws the raw text. A command with a carriage return, escape, bidi override or zero-width character can read differently from what runs. This is a safety fix.
- T3 `packages/client-runtime/src/state/threadRequests.ts:56-290`, `apps/web/src/components/chat/ApprovalText.tsx`.
- Characters: `[\0-\x08\x0B-\x1F\x7F-\x9F\p{Zl}\p{Zp}\p{Cf}\p{Default_Ignorable_Code_Point}]` (line feed and tab draw as usual). Names: `\r`, `\b`, `\e`, else `U+XXXX` in uppercase. Neighbours form one run, drawn as a chip in `warning-surface` with `warning-foreground` text and a small radius. ZWJ, FE0E and FE0F inside an emoji (and FE0F in a keycap) stay as they are.
- Limits: length 100000, 2000 named runs, tail 4000 characters and 200 named runs. A cut text shows the head, the warning "… N characters in the middle are not shown. The text ends with:", then the tail scrolled to the bottom. A clipped box says "Scroll to read all of it." ("Scroll each part to read all of it." when cut), 12px warning color. Code box: max height 160, mono 12/20.
- CandyWrapper: `Features/Thread/PendingApprovalInlineView.swift`, `ApprovalPanelView.swift`. `commandDisplayText` (`T3Store/WorkLogText.swift:274-295`) already pictures C0 controls only.
- Both designs. Test: a command with `\r`, ESC, U+202E and U+200B, one emoji with ZWJ, one over-long text.

### P28 (M). Better command labels and highlighting in work rows

- T3 end state: `packages/client-runtime/src/work-log/commandLabel.ts`.
- CandyWrapper: `T3Store/WorkLogText.swift:274` (`commandDisplayText`), `:298` on (`withoutShellWrapper`). Port the module's end state together with its test cases. I did not check case by case which ones CandyWrapper already handles.
- Labels: 8ada2c0f1c 1f63e7f385 c103563d84 f771ee89a4 1f509e5151 af17c90f40 2292cca56a 01b1f850d5 3993c6b0b5 c3772c3285 939b0f9e5e 8aa8d8cf14 68482bf805 29cc627c56 6a00740f73 f871132971 (UTF-8 byte escapes) 709781de6a (`\u` escapes) a71d7d77ad (Windows relative paths).
- Highlighting: 7ef2893c88 1f2df01d81 9bd6a89561 867da42053 58ea299281 a542d25f85 eca1fb5f07.

### P29 (S). Answered questions show the answers (#46704 57c1ddc8b2, #55209 2a81d47ea6)

- Now: the inspector lists the question texts only (`Features/Thread/TimelineWorkInspector.swift:278`), under "Answered questions" (`T3Store/WorkLog.swift:340-342`). This gap is older than the range.
- T3: shows each answer, using the picked option's label rather than its value (`getQuestionAnswerText(value, question)`, `userInputRequestQuestions(item)`, `getQuestionAnswerPreview`), and keeps empty answers visible.
- Both designs. Test: an option answer, a free-text answer and an empty one.

### P30 (S). File links in replies: the same bugs as T3 had

- `Features/Markdown/FileLinks.swift:390-395`. CandyWrapper's `relativeFilePath` and `relativeFileName` lack `& ' , ! # % ?` in names and have no route parameters, so `[id=integer]` paths (#56528 0025e0ff03) and `{-$lang}` paths (#56757 d935d28541) don't link. T3 values: `packages/shared/src/markdownLinks.ts:27-45,178`.
- A bare `` `~/` `` matches `relativePrefix`, so `looksLikeFilePath` (`:296`) accepts it. T3 rejects root-only paths with `^(?:~\/|\.{1,2}\/|\/|[A-Za-z]:[\\/]|\\\\)$` (#49778 5e27f62a6e). Check that `inlineCodeCandidate` (`:46`) does not already reject it.
- Related, not checked against Swift: links after `cd ~/folder` (#55954 4eb8da9655), chips in delegated child worktrees (c306ab6367 f15e4fb533).
- Both designs. Test: `FileLinks` unit tests copied from T3's cases.

### P31 (S). Open a chat file link in the thread diff (#53194 ca5eaf2f34)

- T3 adds an item to the file link's right-click menu that opens the diff pane at that file.
- CandyWrapper: the file link menu in `Features/Markdown` and the diff route in `App/Sources`. I did not check the menu's current items.

### P32 (S). Arrows and text on image annotations (#45251 cd9cda589b, 38e18bde99)

- Depends on draw-on-image (ee961f64c8), which the composer and sidebar area owns. CandyWrapper has no annotation drawing, so port it with that item.

## Subagents (the orchestrator owns these)

- #54172 (4d7841ae2e): subagents show inline in the thread. No port spec here.
- #49751 (db982ed7f4): `ThreadSubagentsPanel.tsx`. No port spec here. Related: ee99fee188 ba1c1de32f cdfc3a783e.

## Candidates not verified against Swift

Check each before porting. None has a port spec.

| Area | What | Hashes |
|---|---|---|
| Work rows | An approved step no longer reads "and used 1 tool" (`T3Store/WorkLog.swift`) | a2332bc105 |
| Work rows | A failed compaction row stays on one line | d210e9c3c4 |
| Work rows | Better tool call details and previews (not examined) | 66cc44d75b |
| Tool output | Key order, exact decimals, duplicate keys, -0, tiny numbers, NDJSON colors. `T3Protocol/JSONValue.swift:5-11` uses `Double` and dictionaries and `T3Store/TurnItemDetail.swift:154-160` sorts keys, so CandyWrapper likely differs in all but NDJSON (not checked) | 5ae083264d c0761f30d6 6baa47d7d4 752355a548 bb312b12b7 9644ac48a5 |
| Tool output | Empty `structuredContent`, ACP content entries, MCP output once, PR summary fields (`textFromBlocks`) | 479e358838 09fafd6214 71b2abecf1 00fa6cd60c |
| Notifications | None for remote delegated subagents; close when read elsewhere; one alert, not one per environment (`T3Store/ThreadNotifications.swift`) | 49c42d9467 e40539ce13 575f8ef55f |
| State | Store and reducer fixes; count background work outside loaded history | 76e38eea7c d4b5a16af3 853318d6ce e5c3c63a21 4f65e636e0 8766e9d843 5c9b36d97d |
| Performance | Write the offline cache at most every 2 minutes | 127a8af75e |
| Scrolling | Scroll position and follow fixes, not reproduced | 4686cc9ca9 a38e8c9583 8dede5448b aa15becbd5 224e44ec23 6026e70dbe ef49296026 |
| Find in thread | Fixes; CandyWrapper shows a fixed message for some cases | 1cf8a1356b eb5c42494f 572ecac841 ab05ce1846 c0aa10612f f5689ae8ee c9d2e740b7 |
| Search | Jump to old thread search matches (may belong to another area) | cd5733feec |
| Markdown | Math `$` in file links; CJK punctuation before closing `**`; upper-case extension colors; gitignore label; blank quoted titles; heading anchors; `</br>`; insight callouts | 1b6f3fbea4 5d65ec96ee d52358c64f 68bb7b7dcd 34e59d77a9 7bf5d11525 2042df604e e21a0b2d48 55c323d2a1 2929c2c2bc d0f148b2cb 93b0187137 cc7b91ea77 47e9e6bf71 |
| Composer | Escape stops a running turn from an empty composer (composer area) | 3d7bfc009a 9422b58c8e |
| Other areas | Quote file lines (settings and panels); snooze indefinitely (composer and sidebar); compaction on a fork | 50631219dd f875d2ab53 62de746ee0 |

## Checked commits that need nothing

I sorted these by their subject or scope, without reading each diff.

| Reason | Hashes |
|---|---|
| Mobile only | 6479386b6d 351c9d1ee3 3afe72c8b3 689a3c801a f31a0e4fb1 4ecbea7a92 5968811a2c d0991dfccf dd4fe805d8 f489b3d255 5f21365eea 00788552c8 97025410ee d51a0e8ac4 c4ee2abc32 9e1d5c222b 00c700e8b9 12de944f25 8076a0da1a b65b23e33d |
| Refactor of scripts | e057f7a770 |
| Right-to-left, translation and locale (CandyWrapper is English only) | 3f7acd7e8b 0f381168fe 10efbcbec1 1d2248cf01 f459c51d65 809d6dd137 ab9d039ae8 1194aa4d91 7e2b094714 128759b072 52b9df3730 420a68070b 3fec143d29 0cdeec96dd 2d4fe89052 3437fda0c3 63f94dfae4 e3798e71f5 a7ea286f74 761b15a3fc 5c98b4877c d5a08b2247 dca0a88f02 7f20d8ac4e 6d884423ee 1bf12166c3 6672ab9806 1020b3e05f 7f4700b224 d770e1844e 76e3011345 4d4d537ecd c388040174 62ee656310 bb758e0171 0e0418a3c7 8d9ce4e746 93dba8261b 7ab46c976b 6b8dd783f8 2b3f6696bc 0b8c248e0e 6683f5f5cf 2270dfa3fd d6f2effc27 013c6dd9ee 6cb4a1f533 7a64b648ce bde3b7372e 54d36703da 7a0e1878c8 e536901279 4028185ae2 aa6a3d91e2 de41c45bcb 3f72e615d9 a63d17a330 5b0a0a88c4 300d889711 3c670d8c5c 653bc1558a c89cf6ea57 |
| Hidden characters counted in the app language | #56281 |
| Minimap audio sync: needs screen audio capture and wakes the CPU. Recommend skipping | 2a9d653505 a45382b280 |

The translation row comes from a keyword search, so a commit there may also carry an English fix.

## Not checked

- I did not classify all 991 subjects into the tables above. Commits missing from both this list and the port items are unaccounted for, mostly web-engine, server and test-adjacent fixes.
- Most Markdown parser, table copy, selection and raw HTML fixes are unverified against CandyWrapper's parser.
- Read aloud internals beyond P16.
- `ThreadHandoffBanner`, `ThreadHandoffDialog`, `ThreadWorkspaceDialog` (cb1ea9a213, move threads between projects) and `UserMessageReviewCommentCard`.
- I found no `NativeChildWorkDialog` among the new files in 6316's `components/chat`. P4 covers the background work "Details" dialog. Confirm whether the name means something else.
- Nothing was built or run, and no bug was reproduced on screen.

