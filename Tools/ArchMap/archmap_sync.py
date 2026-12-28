#!/usr/bin/env python3
"""
ArchMap sync: keeps the hand-written flows (Tools/ArchMap/flows.txt) in step
with the code. Run by the git pre-push hook (install with install_hook.sh).

    python3 Tools/ArchMap/archmap_sync.py --hook     # what the hook runs
    python3 Tools/ArchMap/archmap_sync.py --update   # do the Claude update now, in the foreground

--hook   rebuilds the explorer (well under a second), prints any stale steps,
         and if there are some, starts --update in the background. The push
         never waits on Claude and never fails because of this script.
--update sends Claude ONLY the stale flow blocks plus the current source of the
         functions that changed under them, using a small fast model; then it
         writes the revised blocks back into flows.txt, rebuilds, and marks
         those flows reviewed. Nothing is committed: the edits show up as
         normal working-tree changes for your next commit.

Settings (environment variable, or `git config archmap.<name> <value>`):
    ARCHMAP_CLAUDE=0      / archmap.claude false   never call Claude (just flag stale steps)
    ARCHMAP_MODEL=sonnet  / archmap.model sonnet   model alias (default: haiku)
    ARCHMAP_CLAUDE_BIN=…  / archmap.claudeBin …    path to the claude CLI if it isn't found

Log: .git/archmap-sync.log. If Claude can't be reached, the exact prompt is
saved to .git/archmap-prompt.md so you can paste it into any Claude chat.
"""
from __future__ import annotations

import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
BUILD = HERE / "build_archmap.py"
FLOWS = HERE / "flows.txt"


def git_dir() -> Path:
    try:
        out = subprocess.run(["git", "rev-parse", "--git-dir"], cwd=ROOT, capture_output=True, text=True, check=True).stdout.strip()
        return (ROOT / out).resolve()
    except Exception:
        return ROOT


GIT_DIR = git_dir()
LOG = GIT_DIR / "archmap-sync.log"
PID = GIT_DIR / "archmap-sync.pid"
PROMPT_OUT = GIT_DIR / "archmap-prompt.md"
STALE_JSON = GIT_DIR / "archmap-stale.json"


def setting(env: str, key: str, default: str | None = None) -> str | None:
    if os.environ.get(env):
        return os.environ[env]
    try:
        v = subprocess.run(["git", "config", "--get", f"archmap.{key}"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
        if v:
            return v
    except Exception:
        pass
    return default


def log(msg: str) -> None:
    with LOG.open("a", encoding="utf-8") as f:
        f.write(time.strftime("%Y-%m-%d %H:%M:%S ") + msg + "\n")


def notify(msg: str) -> None:
    if sys.platform == "darwin":
        subprocess.run(["osascript", "-e", f'display notification {json.dumps(msg)} with title "ArchMap"'],
                       capture_output=True)


def build(*args: str) -> subprocess.CompletedProcess:
    return subprocess.run([sys.executable, str(BUILD), "--quiet", *args], cwd=ROOT, capture_output=True, text=True)


def count_problems(output: str) -> int:
    return sum(1 for l in output.splitlines() if l.startswith("  ! "))


def find_claude() -> str | None:
    explicit = setting("ARCHMAP_CLAUDE_BIN", "claudeBin")
    if explicit:
        return explicit if os.path.exists(explicit) else None
    for c in [shutil.which("claude"), os.path.expanduser("~/.claude/local/claude"),
              os.path.expanduser("~/.local/bin/claude"), "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]:
        if c and os.path.exists(c):
            return c
    # the copy bundled with the Claude desktop app (newest version)
    bundled = glob.glob(os.path.expanduser(
        "~/Library/Application Support/Claude/claude-code/*/*/claude.app/Contents/MacOS/claude"))
    def ver(p):
        v = p.split("/claude-code/")[1].split("/")[0]
        return [int(x) if x.isdigit() else 0 for x in v.split(".")]
    return sorted(bundled, key=ver)[-1] if bundled else None


# =============================================================================
# --hook: fast foreground part
# =============================================================================

def hook() -> int:
    r = build("--stale-json", str(STALE_JSON))
    out = (r.stdout + r.stderr).rstrip()
    if r.returncode != 0:
        print("ArchMap: build failed (push continues). See: python3 Tools/ArchMap/build_archmap.py")
        return 0
    data = json.loads(STALE_JSON.read_text()) if STALE_JSON.exists() else {"flows": {}}
    n = sum(len(f["stale"]) for f in data["flows"].values())
    if out:
        print(out)
    if not n:
        return 0
    if setting("ARCHMAP_CLAUDE", "claude", "1").lower() in ("0", "false", "no", "off"):
        print("ArchMap: Claude updates are off. Review the steps above, then: python3 Tools/ArchMap/build_archmap.py --accept")
        return 0
    if PID.exists():
        try:
            os.kill(int(PID.read_text()), 0)
            print("ArchMap: an update is already running in the background.")
            return 0
        except Exception:
            PID.unlink(missing_ok=True)
    with LOG.open("a") as lf:
        p = subprocess.Popen([sys.executable, str(Path(__file__).resolve()), "--update", "--from-hook"],
                             cwd=ROOT, stdin=subprocess.DEVNULL, stdout=lf, stderr=lf, start_new_session=True)
    PID.write_text(str(p.pid))
    print(f"ArchMap: asking Claude to update {n} stale step(s) in the background "
          f"(log: {os.path.relpath(LOG, ROOT)}). Changes will appear in Tools/ArchMap/flows.txt.")
    return 0


# =============================================================================
# --update: the Claude round-trip
# =============================================================================

PROMPT = """You maintain hand-written architecture flow diagrams for a Godot 4 (GDScript) game.
The code under some steps changed since the diagrams were written. Update the flows so they
describe the CURRENT code accurately.

Diagram format (2 spaces per indent level):
  == flow_id | Title            header: keep it exactly as is
  > text                        description of the flow, or of the step just above
  - Step label  @ref Class.func  #flow other_id
                                step; @ref links code, #flow links another diagram
  loop / if / else / par Label  containers; their children are indented

Rules:
- Return every flow block given below, complete, starting at its "==" header line.
- Change only what the code change made inaccurate (mainly the stale steps' labels, "> " descriptions,
  or @ref targets). Keep all other lines exactly as they are, comments included.
- Only use @ref targets that appear in the code below or already appear in the block.
- Plain-language steps; descriptions are one or two short sentences.
- If a block is still accurate, return it unchanged.
- Output ONLY the flow blocks: no preamble, no explanation, no code fences.

STALE STEPS
{stale}

FLOWS TO RETURN
{flows}

CURRENT CODE OF WHAT CHANGED
{code}
"""


def make_prompt(data: dict) -> str:
    stale = "\n".join(f"- [{fid}] \"{s['label']}\" <- {', '.join(s['refs'])}"
                      for fid, f in data["flows"].items() for s in f["stale"])
    flows = "\n".join(f["text"] for f in data["flows"].values())
    code = "\n\n".join(src for src in data["code"].values())
    return PROMPT.format(stale=stale, flows=flows, code=code)


def flow_spans(text: str) -> dict[str, tuple[int, int]]:
    """flow id -> (start line, end line exclusive) in flows.txt"""
    lines = text.split("\n")
    heads = [(i, re.match(r"==\s*([\w.]+)\s*\|", l).group(1)) for i, l in enumerate(lines) if re.match(r"==\s*([\w.]+)\s*\|", l)]
    spans = {}
    for k, (i, fid) in enumerate(heads):
        spans[fid] = (i, heads[k + 1][0] if k + 1 < len(heads) else len(lines))
    return spans


def parse_reply(reply: str) -> dict[str, str]:
    reply = re.sub(r"^```\w*\s*$", "", reply, flags=re.M)
    blocks, cur, buf = {}, None, []
    for line in reply.split("\n"):
        m = re.match(r"==\s*([\w.]+)\s*\|", line)
        if m:
            if cur:
                blocks[cur] = "\n".join(buf).rstrip() + "\n"
            cur, buf = m.group(1), [line]
        elif cur:
            buf.append(line)
    if cur:
        blocks[cur] = "\n".join(buf).rstrip() + "\n"
    return blocks


def update(from_hook: bool) -> int:
    try:
        return _update(from_hook)
    finally:
        if from_hook:
            PID.unlink(missing_ok=True)


def _update(from_hook: bool) -> int:
    say = log if from_hook else print
    r = build("--stale-json", str(STALE_JSON))
    data = json.loads(STALE_JSON.read_text())
    if not data["flows"]:
        say("nothing stale")
        return 0
    problems_before = count_problems(r.stdout)
    prompt = make_prompt(data)
    flows_before = FLOWS.read_text(encoding="utf-8")

    claude = find_claude()
    if not claude:
        PROMPT_OUT.write_text(prompt)
        say(f"claude CLI not found. Prompt saved to {PROMPT_OUT}")
        notify("Stale flow steps found, but the claude CLI wasn't found. See .git/archmap-sync.log")
        return 1
    model = setting("ARCHMAP_MODEL", "model", "haiku")
    say(f"asking {model} about {sum(len(f['stale']) for f in data['flows'].values())} stale step(s) "
        f"in {', '.join(data['flows'])} ({len(prompt)} chars)")
    try:
        # run outside the repo so no project context gets loaded: the prompt is all it needs
        with tempfile.TemporaryDirectory() as tmp:
            res = subprocess.run([claude, "-p", "--model", model, "--output-format", "text"],
                                 input=prompt, cwd=tmp, capture_output=True, text=True, timeout=240)
    except subprocess.TimeoutExpired:
        say("claude timed out; stale steps left flagged")
        return 1
    blocks = parse_reply(res.stdout)
    wanted = set(data["flows"])
    if res.returncode != 0 or not blocks:
        PROMPT_OUT.write_text(prompt)
        first = (res.stdout or res.stderr).strip().split("\n")[0][:200]
        say(f"claude didn't return flow blocks ({first}). Prompt saved to {PROMPT_OUT}")
        notify("Couldn't reach Claude to update flows: " + first[:80])
        return 1

    # someone edited flows.txt while we waited: don't clobber their work
    if FLOWS.read_text(encoding="utf-8") != flows_before:
        say("flows.txt changed while Claude was working; discarding its reply (run --update again)")
        return 1

    text = flows_before
    changed = []
    for fid in wanted & set(blocks):
        spans = flow_spans(text)
        if fid not in spans:
            continue
        a, b = spans[fid]
        lines = text.split("\n")
        old_block = "\n".join(lines[a:b]).rstrip() + "\n"
        if old_block.strip() == blocks[fid].strip():
            continue
        # keep the blank line(s) that separated this block from the next
        trailing = len(lines[a:b]) - len("\n".join(lines[a:b]).rstrip().split("\n"))
        new_lines = blocks[fid].rstrip().split("\n") + [""] * max(trailing, 1 if b < len(lines) else 0)
        text = "\n".join(lines[:a] + new_lines + lines[b:])
        changed.append(fid)
    ignored = set(blocks) - wanted
    if ignored:
        say(f"ignored blocks Claude wasn't asked to change: {', '.join(sorted(ignored))}")

    if changed:
        FLOWS.write_text(text, encoding="utf-8")
        check = build("--no-lock")   # validate only: an edit must not count as reviewed yet
        if count_problems(check.stdout) > problems_before:
            FLOWS.write_text(flows_before, encoding="utf-8")
            build("--no-lock")
            PROMPT_OUT.write_text(prompt)
            say("Claude's edit introduced broken references; reverted. Prompt saved to " + str(PROMPT_OUT))
            say(check.stdout)
            notify("Claude's flow update had broken references and was reverted.")
            return 1
    # blocks Claude reviewed and kept as-is are reviewed too
    reviewed = sorted(wanted & set(blocks))
    build("--accept", *reviewed)
    msg = (f"updated {', '.join(changed)}" if changed else "no wording changes needed") + \
          (f"; reviewed {', '.join(reviewed)}" if reviewed else "")
    missing = wanted - set(blocks)
    if missing:
        msg += f"; still stale (Claude skipped): {', '.join(sorted(missing))}"
    say("done: " + msg)
    if from_hook:
        notify(("Updated flows: " + ", ".join(changed)) if changed else "Flows reviewed, no changes needed")
    return 0


def main() -> int:
    args = sys.argv[1:]
    if "--hook" in args:
        try:
            return hook()
        except Exception as e:  # never break a push
            print(f"ArchMap: skipped ({e})")
            return 0
    if "--update" in args:
        return update("--from-hook" in args)
    print(__doc__)
    return 0


if __name__ == "__main__":
    sys.exit(main())
