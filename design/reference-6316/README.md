# T3 Code reference screenshots, Nightly 6316

Source: the official T3 Code web client **0.1.17-nightly.20261216.6316**, served by its own runtime. I captured it on 2026-12-17 with the default theme, at 1100x780 CSS px and 2x, like `../reference-4928/`. Only the approval card, the palette, the file picker and the settings screens whose 6316 route panel differs from the 4928 capture are here. `FeaturesTests/SettingsScreensFidelityTests` and `PanelScreensFidelityTests` use a file here when it exists and fall back to `../reference-4928/`.

| File | What 6316 changed |
|---|---|
| 05-approval-request | A new card: the title with a shield, the command in its own box, then the buttons below it |
| 07-palette-default | The palette opens a quarter of the way down, the active row has a ring, shortcuts are one keycap per key and short descriptions sit beside the title |
| 45-go-to-file | The same rows, with each file's path beside its name |
| 16a, 16b, 16c settings-general | A new "Navigation entries" row moves the rows below it |
| 49-settings-modal-general | The same row, in the settings dialog |
| 17-settings-appearance | 0.1% of the panel differs |
| 19-settings-keybindings | 0.4% of the panel differs |
| 36-settings-scheduled-tasks | A new empty state with task templates |
| 40-settings-integrations | 1.5% of the panel differs |

## How they were taken

The sandbox server ran on port 47392 from `~/CandyWrapper-research/sandbox-6316`. The browser was the pinned chrome-headless-shell with its own profile folder in /tmp, which does not keep the session. Each run therefore pairs over HTTP first: POST `/api/auth/pairing-token` with the bearer token from `session.token`, then pass the credential to `plans/run.sh`, which opens `/pair#token=<credential>`.

```sh
python3 design/reference-6316/plans/mkplan.py /tmp/plan.json "$(scutil --get LocalHostName)" "$(id -un)" 16a 16b 16c 17 19 36 40 49
design/reference-6316/plans/run.sh <capture-binary> /tmp/plan.json /tmp/out <credential>
```

`mkplan.py` copies the 4928 settings states and ends each one by replacing the host name and the account name in the page text with "Sandbox Mac" and "user". The server takes its environment label from the host name at start, and it could not be restarted with `T3CODE_ENVIRONMENT_LABEL`. The scrub changed one or two text nodes per state.

07 and 45 need an empty thread in a project named `demo-repo` that holds `hello.py`, `notes.md` and `README.md`. Their plan comes from `mkpalette.py <plan.json> <environment-id> <thread-id> <host-name>`, and `run.sh` takes it the same way.

## Not retaken

These screens differ from 4928 because of sandbox data or the host name, so they need a seeded sandbox before a new capture means anything:

- 18 providers, which shows the installed provider versions
- 32 source control and 33 projects, which list the sandbox's projects
- 34 connections, which shows this Mac's own connection details
- 35 archived, which needs archived threads
- 39 diagnostics, which shows live process numbers

37 and 38 match 4928 exactly.
