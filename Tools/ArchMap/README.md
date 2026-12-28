# ArchMap

An interactive map of how the game's code fits together.

**Open:** `Docs/ArchMap/archmap.html`. It's one self-contained file with no server, and it works offline.

**Rebuild:** `python3 Tools/ArchMap/build_archmap.py`. This takes under a second. The pre-push hook also rebuilds it on every push.

## Navigating

| Do | To |
|---|---|
| Click | Inspect something in the right-hand panel: callers, calls, signals, and the flows that use it. |
| Double-click | Go into it: a step opens its own diagram (purple edge) or its code, and a call inside code opens that function. |
| `/` or `⌘K` | Search across flows, steps, classes, functions and signals. |
| Breadcrumbs, `Alt+←`, `Backspace` | Go back up. `H` returns to the battle overview. |
| `S` / `I` | Toggle the sidebar or the inspector. |

In function views:

- **Solid** call links are resolved through types.
- **Dashed** call links are matched by name only.
- `+N` means the call also reaches N subclass overrides.
- Plain lines are folded into "··· n more lines".

## Two layers

- **Generated** from the `.gd` files, so it's always current: classes, functions, control flow, who-calls-what, and signal emit/connect/await sites.
- **Hand-written** in `flows.txt`: the top-down diagrams, starting at the *Battle lifecycle* flow. Each step links down into the code with `@ref Class.func`, or into another diagram with `#flow id`. The format is described at the top of that file.

## Keeping the hand-written flows current

`flows.lock.json` (commit it) records a fingerprint of the code under every step as of its last review. When that code changes, the step is flagged **stale**, both in the terminal and in the page. Editing a flow's text counts as reviewing it.

On `git push`, the hook rebuilds the page and, if any steps are stale, runs Claude Haiku in the background. Claude gets only the stale flow blocks and the changed functions' source. The revised wording lands in `flows.txt` as an uncommitted change. Any edit that breaks a reference is reverted. The push never waits for this and never fails because of it.

| Task | Command |
|---|---|
| Install the hook (once) | `sh Tools/ArchMap/install_hook.sh` (remove it with `--remove`) |
| Run the update now, in the foreground | `python3 Tools/ArchMap/archmap_sync.py --update` |
| Accept flows as still accurate | `python3 Tools/ArchMap/build_archmap.py --accept [flow ...]` |
| Turn off Claude updates | `git config archmap.claude false` |
| Use a different model | `git config archmap.model sonnet` |
| Use a CLI that isn't found automatically | `git config archmap.claudeBin /path/to/claude` |

The log is `.git/archmap-sync.log`. If Claude can't be reached (for example, the CLI isn't logged in), the exact prompt is saved to `.git/archmap-prompt.md`.
