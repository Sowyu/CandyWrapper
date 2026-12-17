"""Writes design/component-reference/threadview.json for scripts/component-reference: the thread details
card at its full, compact and essential densities (ThreadDetailsPanel.tsx:100-185, threadDetailsCardLayout.ts:7-14,
GitActionsControl.tsx:1824, OpenInPicker.tsx:388-460) and the context chips inside a sent user message
(MessagesTimeline.tsx:4243-4709, ThreadContextChip.tsx, chat/TerminalContextInlineChip.tsx, contextChipParts.tsx,
ContextChip.tsx): a thread, a terminal excerpt, a file attachment, an image attachment with the theme's blue accent, and a folder mention (MarkdownFileLink).

The card markup reuses gen-git-spec.py's helpers; the chip markup reuses gen-markdown-spec.py's chip and pierre
helpers and its icon tint hook. The image chip's picture is a solid 4x4 PNG, so `averageImageColor` gives its
color exactly; the native test loads the same pixels.
Usage: /usr/bin/python3 -I scripts/gen-threadview-spec.py
"""
import base64, html, json, os, struct, zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

def load(name, until):
    src = open(os.path.join(ROOT, "scripts", name)).read()
    return src[:src.index(until)]

g = {"__file__": os.path.join(ROOT, "scripts/gen-git-spec.py")}
exec(load("gen-git-spec.py", "def toolbar_trigger"), g)
m = {"__file__": os.path.join(ROOT, "scripts/gen-markdown-spec.py")}
exec(load("gen-markdown-spec.py", "main_chunk = "), m)
lucide, control, panel_label, middle, machine, S = g["lucide"], g["control"], g["panel_label"], g["middle"], g["machine"], g["S"]
ICON, CHEVRON_PANEL = g["ICON"], g["CHEVRON_PANEL"]

# ---------------------------------------------------------------------------------------------- Card

def card(density, open_in=True):
    # ThreadDetailsSection.tsx:28 (4928) hides a section whose content is empty (the essential Workspace).
    # The captured card.essential reference predates this class; regenerate it with this script.
    section = "px-2 pt-2 pb-2.5 has-[>div:last-child:empty]:hidden"
    workspace = ""
    if density == "full":
        run = control("select", '<span class="inline-flex shrink-0 items-center gap-0.5">'
                      f'<span class="inline-flex shrink-0">{machine("mac-mini", ICON)}</span>'
                      f'<span class="inline-flex shrink-0">{lucide("folder", ICON)}</span></span>{panel_label("This Mac")}')
        workspace += f'<div class="flex w-full flex-col">{run}</div>'
    if open_in and density != "essential":
        workspace += (f'<div role="group" aria-label="Open in editor" class="{S["THREAD_DETAILS_PANEL_SPLIT_GROUP_CLASS"]}">'
                      + control("primary", f'{lucide("square-arrow-out-up-right", ICON)}<span class="not-sr-only ml-0 min-w-0 truncate">Open in Finder</span>')
                      + f'<span aria-hidden="true" class="{S["THREAD_DETAILS_PANEL_SPLIT_SEPARATOR_CLASS"]}"></span>'
                      + control("secondary", lucide("chevron-down", CHEVRON_PANEL)) + '</div>')
    branch_btn = control("select", f'{lucide("git-branch", "shrink-0 opacity-70 size-4 text-muted-foreground")}{panel_label(middle("main"))}',
                         "min-w-0 max-w-full active:scale-100")
    split = ""
    if density == "full":
        split = (f'<div role="group" aria-label="Git actions" class="shrink-0 {S["THREAD_DETAILS_PANEL_SPLIT_GROUP_CLASS"]}">'
                 + control("primary", f'{lucide("git-commit-horizontal", ICON)}<span class="not-sr-only ml-0 truncate">Commit</span>')
                 + f'<span aria-hidden="true" class="{S["THREAD_DETAILS_PANEL_SPLIT_SEPARATOR_CLASS"]}"></span>'
                 + control("secondary", lucide("chevron-down", CHEVRON_PANEL)) + '</div>')
    # GitActionsControl.tsx:1620-1660 (4928): base label (Uncommitted for a working tree diff, :1143) and counts in one row.
    changes = control("row", f'{lucide("file-diff", ICON)}<span class="flex min-w-0 flex-1 items-baseline gap-1.5"><span class="shrink-0">Changes</span>'
                      '<span class="pointer-events-auto min-w-0 truncate font-normal text-muted-foreground">Uncommitted</span>'
                      '<span class="ml-auto flex shrink-0 items-baseline gap-2 ps-2 font-mono tabular-nums"><span class="text-diff-addition-foreground">+4</span>'
                      '<span class="text-muted-foreground">-0</span></span></span>')
    separated = " border-t border-border/65" if density == "full" else ""
    return ('<div class="dropdown-glass isolate contain-paint grid max-h-full grid-rows-[minmax(0,1fr)] overflow-hidden rounded-2xl" '
            f'style="width:264px" data-density="{density}"><div><div>'
            f'<section class="{section}"><div class="flex flex-col">{workspace}</div></section>'
            f'<section class="{section}{separated}"><div class="flex flex-col">'
            f'<div class="flex w-full flex-col"><div class="flex min-w-0 w-full flex-col items-stretch"><span class="flex min-w-0">{branch_btn}</span></div></div>'
            f'{split}{changes}</div></section></div></div></div>')

cases = [{"name": f"card.{d}", "html": card(d), "native": {"kind": "card", "density": d}} for d in ["full", "compact", "essential"]]

# ThreadDetailsPrRow.tsx:495-570 at 4928 (the title row is part `title`, ThreadDetailsControl.tsx) once the host answers: passing checks, watched, Merge offered.
META = S["THREAD_DETAILS_PANEL_META_ACTION_CLASS"]
ICON_PART = S["THREAD_DETAILS_PANEL_ICON_ACTION_CLASS"]
CTRL = g["CTRL"]
def meta(children, tone=""):
    base = f"{CTRL} {META}"
    if "bg-black/[0.035]" in tone:
        base = base.replace("bg-transparent", "").replace("h-6", "h-5")
    return f'<button type="button" class="{base} {tone}">{children}</button>'
# ThreadDetailsPrRow.tsx:552-620 at 6360 (#53571): a `heading` part with `#42` and the title on one line, the checks
# summary under it (`checks` part), the watch eye and the action beside them. tailwind-merge drops the classes the
# parts override, so they go here by hand.
HEADING = g["PARTS"]["row"].replace("h-8", "h-5") + " border-0 pe-1.5 h-5 focus-visible:ring-1 focus-visible:ring-offset-0"
CHECKS = META.replace("h-6", "h-5").replace("font-medium", "") + " ms-7 min-w-0 border-0 ps-2 font-normal focus-visible:ring-1 focus-visible:ring-offset-0"
pr_row = ('<div style="width:246px"><div class="flex min-h-9 min-w-0 flex-wrap items-center justify-end gap-x-2 pe-1">'
          '<div class="flex min-w-0 grow basis-36 flex-col">'
          f'<button type="button" class="{CTRL} {HEADING}">'
          f'{lucide("git-pull-request-arrow", "size-4 shrink-0 text-emerald-600 dark:text-emerald-300/90")}'
          '<span class="flex min-w-0 items-center gap-1"><span class="shrink-0 tabular-nums">#42</span>'
          '<span class="truncate">Add login redirect</span></span></button>'
          f'<button type="button" class="{CTRL} {CHECKS}">'
          f'{lucide("circle-check", "size-3.5 text-emerald-600 dark:text-emerald-300/90")}'
          '<span class="min-w-0 truncate tabular-nums">All checks passed</span></button></div>'
          + f'<button type="button" class="{CTRL} {ICON_PART} group/watch">{lucide("eye", "size-3.5 group-hover/watch:hidden")}</button>'
          # ThreadDetailsControl.tsx:62-71 (4928): the primary tone is a faint pill, no longer bg-primary.
          + meta("Merge", "bg-black/[0.035] text-foreground/80 hover:text-foreground hover:!bg-black/[0.06] data-pressed:!bg-black/[0.06] dark:bg-white/[0.08] dark:hover:!bg-white/[0.12] dark:data-pressed:!bg-white/[0.12] h-5 focus-visible:ring-1 focus-visible:ring-offset-0")
          + '</div></div>')
cases.append({"name": "pr.merge", "html": pr_row, "native": {"kind": "pr"}})

# PullRequestReviewOutcomeAvatarBadge, #25829. A solid sandbox avatar avoids network and font variation.
for outcome, glyph, fill, stale in [("approved", "circle-check", "fill-emerald-500 dark:fill-emerald-400", False),
                                    ("changes-requested", "circle-x", "fill-destructive", False),
                                    ("approved", "circle-check", "fill-emerald-500 dark:fill-emerald-400", True)]:
    name = "avatar." + outcome + (".stale" if stale else "")
    ring = "ring-2 ring-emerald-500 dark:ring-emerald-400" if outcome == "approved" else "ring-2 ring-destructive"
    if stale:
        ring = "ring-2 ring-[color-mix(in_srgb,var(--color-emerald-500)_35%,var(--background))] dark:ring-[color-mix(in_srgb,var(--color-emerald-400)_35%,var(--background))]"
    badge = lucide(glyph, "absolute -right-1 -bottom-1 size-3 text-background " + fill + (" opacity-50" if stale else "")).replace('stroke-width="2"', 'stroke-width="3"')
    cases.append({"name": name, "html": f'<div class="relative size-6 rounded-full {ring}" style="background:rgb(46 139 87)">{badge}</div>',
                  "native": {"kind": "avatar", "outcome": outcome, "stale": "true" if stale else "false"}})

# ---------------------------------------------------------------------------------------------- Chips

# ContextChip.tsx:8-50 (4928): the ink falls back from --context-chip-message-ink, the image kind lost its
# bubble, and every accent is a kind class over the --context-chip-* colors T3 computes at runtime
# (themePalette.ts:736), which the prepare gets by importing T3's main chunk.
BASE = ("inline-flex max-w-full items-center gap-[0.2em] font-medium leading-[normal] text-(--context-chip-ink) "
        "[--context-chip-ink:var(--context-chip-message-ink,var(--context-chip-accent))] [--document-icon-stroke:var(--context-chip-ink)] "
        "[&_svg]:block [&_svg]:size-[1em] [&_svg]:shrink-0 [&_svg]:self-center "
        "[button&,a&,[data-popup-open]&]:cursor-pointer focus-visible:outline-2 focus-visible:-outline-offset-2 "
        "focus-visible:outline-current rounded-sm disabled:cursor-default")
KINDS = {k: f"[--context-chip-accent:var(--context-chip-{k})]" for k in ["thread", "terminal", "file", "image"]}
LABEL = '<span class="block min-w-0 self-baseline overflow-x-clip text-ellipsis whitespace-nowrap underline decoration-transparent decoration-1 underline-offset-[0.2em]{extra}" data-slot="context-chip-label">{text}</span>'

def context_chip(tag, kind, inner, style=""):
    cls = f"{BASE} {KINDS[kind]}" + (" no-underline" if tag == "a" else "")
    attrs = ' href="#thread"' if tag == "a" else ' type="button"'
    st = f' style="{style}"' if style else ""
    return f'<{tag}{attrs} class="{cls}" data-slot="context-chip"{st}>{inner}</{tag}>'

def label(text, extra=""):
    return LABEL.format(text=html.escape(text), extra=extra)

SIZE = '<span class="shrink-0 text-3xs text-current">{}</span>'

def attachment_label(text, size):
    return ('<span class="block min-w-0 self-baseline overflow-x-clip text-ellipsis whitespace-nowrap underline decoration-transparent decoration-1 underline-offset-[0.2em] flex items-baseline gap-[0.33em]" data-slot="context-chip-label">'
            + '<span class="min-w-0 max-w-72 overflow-x-clip text-ellipsis whitespace-nowrap">' + html.escape(text) + '</span>' + SIZE.format(size) + '</span>')

def png(rgb, side=4):
    raw = b"".join(b"\x00" + bytes(rgb) * side for _ in range(side))
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)
    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", side, side, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
    return "data:image/png;base64," + base64.b64encode(data).decode()

IMAGE_RGB = (46, 139, 87)
CHIPS = {
    "thread": (context_chip("a", "thread", lucide("messages-square", "") + label("Fix login redirect")),
               "[Fix login redirect](t3-context://v1/thread/thread_demo)"),
    "terminal": (context_chip("button", "terminal", lucide("terminal", "") + label("Terminal 1 lines 4-9")),
                 "[Terminal 1 lines 4-9](t3-context://v1/terminal/terminal_demo)"),
    "file": (context_chip("button", "file", m["pierre"]("typescript") + attachment_label("report.ts", "12 KB")),
             "[report.ts](t3-context://v1/file/file_demo)"),
    "image": (context_chip("button", "image", f'<img alt="" class="size-[1em] shrink-0 rounded-sm object-cover" src="{png(IMAGE_RGB)}">'
                           + attachment_label("screenshot.png", "48 KB"),
                           style=""),
              "![screenshot.png](t3-context://v1/image/image_demo)"),
    "folder": (m["chip"]("/tmp/demo-repo", m["FOLDER"], "demo-repo"), "[demo-repo](/tmp/demo-repo)"),
}
# A user bubble's ChatMarkdown: `className="text-foreground"` replaces the 80% body color.
ROOT_CLASS = m["ROOT_CLASS"].replace("text-foreground/[calc(90%+var(--appearance-contrast-boost)/10)]", "text-foreground")
for kind, (chip, source) in CHIPS.items():
    body = f"<p>Look at {chip} please.</p>"
    cases.append({"name": f"chip.{kind}", "html": f'<div class="{ROOT_CLASS}">{body}</div>',
                  "wrapperStyle": "display:block;width:360px;--font-size-code:13px",
                  "native": {"kind": "chip", "chip": kind, "markdown": f"Look at {source} please.", "width": "360",
                             "rgb": ",".join(map(str, IMAGE_RGB))}})

import glob
MAIN_CHUNK = m["chunk_url"](m["asset"]("main-*.js"))
# Importing main writes T3's runtime root styles, the context chip colors among them; the stored
# appearance mode keeps the dark page dark (useTheme.ts:162-172).
PREPARE = ("(document.querySelectorAll('svg[data-light]').forEach(s => s.style.color = document.documentElement.classList.contains('dark') "
           "? s.dataset.dark : s.dataset.light), localStorage.setItem('t3code:theme-appearance-mode', document.documentElement.classList.contains('dark') ? 'dark' : 'light'), "
           f"import('{MAIN_CHUNK}').then(() => new Promise(r => setTimeout(r, 300))).then(() => 'tinted'))")
spec = {"component": "threadview", "source": "apps/web/src/components/chat/ThreadDetailsPanel.tsx; chat/MessagesTimeline.tsx; ContextChip.tsx",
        "states": ["rest"], "themes": ["light", "dark"], "prepare": PREPARE, "cases": cases}
with open(os.path.join(ROOT, "design/component-reference/threadview.json"), "w") as fh:
    json.dump(spec, fh, indent=1, ensure_ascii=False)
print(f"wrote {len(cases)} cases")
