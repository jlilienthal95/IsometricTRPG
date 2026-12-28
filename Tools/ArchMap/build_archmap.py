#!/usr/bin/env python3
"""
ArchMap builder: indexes every GDScript in the project and writes a single
self-contained interactive explorer page (Docs/ArchMap/archmap.html).

    python3 Tools/ArchMap/build_archmap.py

Two layers feed the page:
  * GENERATED from code (always current): classes, signals, typed members,
    functions with their doc comments, control-flow structure, resolved
    calls/callers, and signal emit / connect / await sites.
  * CURATED in Tools/ArchMap/flows.txt (hand-written, see the header there):
    the high-level "how a battle works" diagrams that link down into the
    generated function views.

Run it again after changing code; the curated flows are validated against the
fresh index and any step pointing at a function that no longer exists is
reported (and flagged in the page).

Staleness: Tools/ArchMap/flows.lock.json remembers a fingerprint of every
function/class/signal each flow step points at, as of the last time that flow
was reviewed. When the code under a step changes, the step is flagged "stale"
(terminal + page) until the flow is reviewed again. Editing a flow's text
counts as reviewing it. To accept without editing:

    python3 Tools/ArchMap/build_archmap.py --accept            # everything
    python3 Tools/ArchMap/build_archmap.py --accept move ability   # some flows

The pre-push hook (archmap_sync.py) asks Claude to do the review for you.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
OUT_DIR = ROOT / "Docs" / "ArchMap"
SKIP_DIRS = {".godot", "addons", ".git", "Docs"}

# =============================================================================
# FILE DISCOVERY / AUTOLOADS
# =============================================================================

def find_scripts() -> list[Path]:
    out = []
    for dirpath, dirnames, filenames in os.walk(ROOT):
        dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]
        for f in filenames:
            if f.endswith(".gd"):
                out.append(Path(dirpath) / f)
    return sorted(out)

def rel(p: Path) -> str:
    return p.relative_to(ROOT).as_posix()

def load_uid_map(scripts: list[Path]) -> dict[str, str]:
    uids = {}
    for s in scripts:
        u = s.with_suffix(".gd.uid")
        if u.exists():
            uids[u.read_text().strip()] = rel(s)
    return uids

def load_autoloads(uid_map: dict[str, str]) -> dict[str, str]:
    """autoload name -> script rel path"""
    text = (ROOT / "project.godot").read_text()
    m = re.search(r"^\[autoload\]\s*$(.*?)(?=^\[|\Z)", text, re.M | re.S)
    out = {}
    if not m:
        return out
    for line in m.group(1).splitlines():
        lm = re.match(r'^(\w+)="\*?(.+)"$', line.strip())
        if not lm:
            continue
        name, target = lm.groups()
        if target.startswith("uid://"):
            path = uid_map.get(target)
        else:
            path = target.replace("res://", "")
        if path and path.endswith(".gd"):
            out[name] = path
    return out

# =============================================================================
# LEXICAL HELPERS
# =============================================================================

STRING_RE = re.compile(r'&?"(?:\\.|[^"\\])*"|&?\'(?:\\.|[^\'\\])*\'')

def strip_comment(line: str) -> str:
    """drop a trailing # comment that isn't inside a string"""
    out, quote, i = [], None, 0
    while i < len(line):
        c = line[i]
        if quote:
            out.append(c)
            if c == "\\" and i + 1 < len(line):
                out.append(line[i + 1]); i += 2; continue
            if c == quote:
                quote = None
        elif c in "\"'":
            quote = c; out.append(c)
        elif c == "#":
            break
        else:
            out.append(c)
        i += 1
    return "".join(out).rstrip()

def blank_strings(s: str) -> str:
    """replace string contents with spaces, keeping the text the same length so
    offsets found in the blanked text index the original text too"""
    def blank(m):
        t = m.group(0)
        head = 2 if t.startswith("&") else 1
        return t[:head] + " " * (len(t) - head - 1) + t[-1]
    return STRING_RE.sub(blank, s)

def paren_depth(s: str) -> int:
    s = blank_strings(s)
    return s.count("(") + s.count("[") + s.count("{") - s.count(")") - s.count("]") - s.count("}")

def indent_of(line: str) -> int:
    n, spaces = 0, 0
    for c in line:
        if c == "\t":
            n += 1
        elif c == " ":
            spaces += 1
            if spaces == 4:
                n += 1; spaces = 0
        else:
            break
    return n

# names that are GDScript keywords / global builtins / constructors: never project calls
NOT_CALLS = set("""
if elif else for while match return func not and or in is as await preload load assert print prints printt
push_error push_warning printerr print_rich str int float bool len range abs absi absf min max mini maxi minf maxf
clamp clampi clampf lerp lerpf sign signi signf floor floori floorf ceil ceili ceilf round roundi roundf
is_instance_valid typeof Vector2 Vector2i Vector3 Vector3i Vector4 Color Rect2 Rect2i Transform2D Array Dictionary
PackedByteArray PackedStringArray PackedVector2Array PackedInt32Array PackedFloat32Array Callable StringName NodePath
String randi randf randf_range randi_range randomize sqrt pow deg_to_rad rad_to_deg snapped snappedf wrapi wrapf
posmod fmod fposmod char super instance_from_id weakref is_equal_approx is_zero_approx ease smoothstep move_toward
inverse_lerp remap cos sin tan atan atan2 exp log var_to_str str_to_var hash Signal Basis Quaternion Plane AABB
""".split())

# =============================================================================
# PARSING
# =============================================================================

FUNC_RE = re.compile(r"^(?P<static>static\s+)?func\s+(?P<name>\w+)\s*\((?P<rest>.*)$")
CLASS_NAME_RE = re.compile(r"^class_name\s+(\w+)")
EXTENDS_RE = re.compile(r"^extends\s+([\w.\"/:]+)")
INNER_CLASS_RE = re.compile(r"^class\s+(\w+)(?:\s+extends\s+([\w.]+))?\s*:")
SIGNAL_RE = re.compile(r"^signal\s+(\w+)\s*(\((.*)\))?")
VAR_RE = re.compile(r"^(?P<ann>(?:@\w+(?:\([^)]*\))?\s+)*)(?P<static>static\s+)?var\s+(?P<name>\w+)\s*(?::\s*(?P<type>[\w\[\]., ]+?))?\s*(?::?=\s*(?P<val>.*))?$")
CONST_RE = re.compile(r"^const\s+(\w+)\s*(?::\s*[\w\[\]., ]+)?\s*:?=\s*(.*)$")
ENUM_RE = re.compile(r"^enum\s+(\w+)")


def parse_type(t: str | None) -> str | None:
    if not t:
        return None
    t = t.strip()
    m = re.match(r"^(\w+)", t)
    if not m:
        return None
    base = m.group(1)
    if base in ("Array", "Dictionary"):
        return None
    return base


def infer_type_from_value(val: str | None) -> str | None:
    if not val:
        return None
    v = val.strip()
    for pat in (r"^(\w+)\.new\(", r"\bas\s+(\w+)\s*$", r"^(\w+)\.(?:create|for_\w+|from_\w+)\("):
        m = re.search(pat, v)
        if m:
            return m.group(1)
    m = re.search(r"preload\(\"[^\"]+/(\w+)\.tscn\"\)\.instantiate\(\)", val)
    return None if not m else None


class ScriptInfo:
    def __init__(self, path: Path):
        self.path = path
        self.rel = rel(path)
        self.lines = path.read_text(encoding="utf-8").split("\n")
        self.class_name: str | None = None
        self.extends: str | None = None
        self.header_doc: list[str] = []
        self.classes: list[dict] = []   # [{id, name, extends, line, inner}]


def collect_doc_above(lines: list[str], idx: int, indent: int) -> str:
    """# comment lines directly above line idx (skipping annotations) at the same indent"""
    doc = []
    j = idx - 1
    while j >= 0:
        s = lines[j]
        st = s.strip()
        if st.startswith("@") and indent_of(s) == indent:
            j -= 1; continue
        if st.startswith("#") and indent_of(s) == indent:
            doc.append(st.lstrip("#").strip())
            j -= 1; continue
        break
    doc.reverse()
    # drop decorative separator lines
    doc = [d for d in doc if not re.fullmatch(r"[=\-~*#]{3,}", d)]
    return "\n".join(doc).strip()


def parse_header_doc(lines: list[str]) -> str:
    """the comment block(s) near the top of the file, before the first real declaration"""
    doc = []
    for line in lines[:80]:
        st = line.strip()
        if not st:
            if doc and doc[-1] != "":
                doc.append("")
            continue
        if st.startswith("#"):
            d = st.lstrip("#").strip()
            if re.fullmatch(r"[=\-~*#]{3,}", d) or d.startswith("TODO: replace"):
                continue
            doc.append(d)
            continue
        if re.match(r"^(@tool|class_name|extends|@icon)", st):
            continue
        break
    return "\n".join(doc).strip()


def build_statements(body_lines: list[tuple[int, str]], base_indent: int) -> list[dict]:
    """
    Turns a function body into a nested statement tree using indentation.
    Each node: {k: kind, t: code text, line, c: [children], n: [comment lines]}
    """
    # 1) assemble logical statements (join paren continuations), keep comments
    stmts = []
    pending_comments: list[str] = []
    i = 0
    while i < len(body_lines):
        lineno, raw = body_lines[i]
        st = raw.strip()
        if not st:
            i += 1; continue
        if st.startswith("#"):
            c = st.lstrip("#").strip()
            if c and not re.fullmatch(r"[=\-~*#]{3,}", c):
                pending_comments.append(c)
            i += 1; continue
        ind = indent_of(raw)
        text = strip_comment(raw).strip()
        depth = paren_depth(text)
        start = lineno
        while (depth > 0 or text.endswith("\\")) and i + 1 < len(body_lines):
            i += 1
            nxt = strip_comment(body_lines[i][1]).strip()
            if not nxt:
                continue
            text = text.rstrip("\\") + ("\n" if depth > 0 else " ") + nxt
            depth = paren_depth(text)
        stmts.append({"ind": ind, "t": text, "line": start, "n": pending_comments})
        pending_comments = []
        i += 1

    # 2) nest by indentation
    root: list[dict] = []
    stack: list[tuple[int, list]] = [(base_indent, root)]
    for s in stmts:
        while len(stack) > 1 and s["ind"] < stack[-1][0]:
            stack.pop()
        node = {"k": classify(s["t"]), "t": s["t"], "line": s["line"], "c": []}
        if s["n"]:
            node["n"] = s["n"]
        stack[-1][1].append(node)
        if opens_block(s["t"]):
            stack.append((s["ind"] + 1, node["c"]))
    return root


def opens_block(text: str) -> bool:
    last = text.split("\n")[-1].strip()
    if not last.endswith(":"):
        return False
    # a lambda opened inside parens and closed on the same logical line is not a block
    return paren_depth(text) == 0


def classify(text: str) -> str:
    t = text.strip()
    first = re.match(r"^(\w+)", t)
    w = first.group(1) if first else ""
    if w in ("if", "elif", "else", "for", "while", "match", "return", "break", "continue", "pass"):
        return w
    if w == "await" or re.search(r"\bawait\b", t):
        return "await"
    if re.search(r"\bfunc\s*\(", t) and t.endswith(":"):
        return "lambda"
    if t.endswith(":"):
        return "case"   # a match pattern
    return "stmt"


def parse_script(path: Path) -> dict:
    lines = path.read_text(encoding="utf-8").split("\n")
    info = {
        "path": rel(path), "class_name": None, "extends": None,
        "doc": parse_header_doc(lines), "inner": [],
        "signals": [], "vars": [], "consts": [], "enums": [], "funcs": [],
    }
    scope = info          # current class scope (file or inner class)
    scope_indent = 0      # member indent of current scope
    inner_start_indent = None
    i = 0
    n = len(lines)
    while i < n:
        raw = lines[i]
        st = raw.strip()
        ind = indent_of(raw)
        if not st or st.startswith("#"):
            i += 1; continue
        # leaving an inner class
        if scope is not info and ind <= inner_start_indent:
            scope, scope_indent = info, 0
        if ind != scope_indent:
            i += 1; continue
        code = strip_comment(st)

        if scope is info:
            m = CLASS_NAME_RE.match(code)
            if m:
                info["class_name"] = m.group(1); i += 1; continue
            m = EXTENDS_RE.match(code)
            if m:
                info["extends"] = m.group(1).strip('"'); i += 1; continue
        m = INNER_CLASS_RE.match(code)
        if m:
            inner = {"name": m.group(1), "extends": m.group(2), "line": i + 1,
                     "doc": collect_doc_above(lines, i, ind),
                     "signals": [], "vars": [], "consts": [], "enums": [], "funcs": []}
            info["inner"].append(inner)
            scope, scope_indent, inner_start_indent = inner, ind + 1, ind
            i += 1; continue
        m = SIGNAL_RE.match(code)
        if m:
            scope["signals"].append({"name": m.group(1), "params": (m.group(3) or "").strip(),
                                     "line": i + 1, "doc": collect_doc_above(lines, i, ind)})
            i += 1; continue
        m = ENUM_RE.match(code)
        if m:
            scope["enums"].append({"name": m.group(1), "line": i + 1})
            i += 1; continue
        m = CONST_RE.match(code)
        if m:
            scope["consts"].append({"name": m.group(1), "line": i + 1, "value": m.group(2)[:80],
                                    "doc": collect_doc_above(lines, i, ind)})
            i += 1; continue
        m = VAR_RE.match(code)
        if m and " func " not in code:
            vtype = parse_type(m.group("type")) or infer_type_from_value(m.group("val"))
            anns = m.group("ann") or ""
            scope["vars"].append({
                "name": m.group("name"), "type": vtype, "line": i + 1,
                "decl": code[:140],
                "onready": "@onready" in anns, "export": "@export" in anns,
                "doc": collect_doc_above(lines, i, ind),
            })
            # skip a multi-line initializer
            depth = paren_depth(code)
            while depth > 0 and i + 1 < n:
                i += 1; depth += paren_depth(strip_comment(lines[i]))
            i += 1; continue
        m = FUNC_RE.match(code)
        if m:
            header = code
            start = i
            while not re.search(r"\)\s*(->\s*[\w\[\]., ]+)?\s*:\s*$", strip_comment(header)) and i + 1 < n:
                i += 1; header += " " + strip_comment(lines[i]).strip()
            hm = re.match(r"^(?:static\s+)?func\s+(\w+)\s*\((.*)\)\s*(?:->\s*([\w\[\]., ]+?))?\s*:\s*(.*)$", header)
            params, ret, inline_body = (hm.group(2), hm.group(3), hm.group(4)) if hm else ("", None, "")
            body = []
            j = i + 1
            while j < n:
                s2 = lines[j]
                if s2.strip() and indent_of(s2) <= ind and not s2.strip().startswith("#"):
                    break
                if s2.strip().startswith("#") and indent_of(s2) <= ind:
                    # a comment at function level belongs to whatever comes next
                    k = j
                    while k < n and (not lines[k].strip() or lines[k].strip().startswith("#")):
                        k += 1
                    if k >= n or indent_of(lines[k]) <= ind:
                        break
                body.append((j + 1, s2))
                j += 1
            if inline_body:
                body.insert(0, (start + 1, "\t" * (ind + 1) + inline_body))
            # trim trailing blanks
            while body and not body[-1][1].strip():
                body.pop()
            scope["funcs"].append({
                "name": m.group("name"), "static": bool(m.group("static")),
                "params": re.sub(r"\s+", " ", params).strip(), "ret": (ret or "").strip() or None,
                "line": start + 1, "end": (body[-1][0] if body else start + 1),
                "doc": collect_doc_above(lines, start, ind),
                "body": build_statements(body, ind + 1),
                "_raw": [b[1] for b in body],
            })
            i = j; continue
        i += 1
    return info

# =============================================================================
# INDEX + RESOLUTION
# =============================================================================

class Index:
    def __init__(self, scripts: list[dict], autoloads: dict[str, str]):
        self.classes: dict[str, dict] = {}
        self.autoload_class: dict[str, str] = {}   # autoload name -> class id
        path_to_class = {}
        for s in scripts:
            cid = s["class_name"] or Path(s["path"]).stem
            if cid in self.classes:          # stem collision: qualify with folder
                cid = s["path"].replace("/", ".").removesuffix(".gd")
            kind = "class" if s["class_name"] else "script"
            self.classes[cid] = self._mk_class(cid, s, s, kind)
            path_to_class[s["path"]] = cid
            for inner in s["inner"]:
                iid = f"{cid}.{inner['name']}"
                self.classes[iid] = self._mk_class(iid, s, inner, "inner")
                self.classes[iid]["line"] = inner["line"]
                self.classes[iid]["outer"] = cid
        for name, path in autoloads.items():
            cid = path_to_class.get(path)
            if cid:
                self.autoload_class[name] = cid
                self.classes[cid]["autoload"] = name
        # resolve extends to project class ids
        by_name = {c["name"]: cid for cid, c in self.classes.items()}
        by_path = {c["path"]: cid for cid, c in self.classes.items() if c["kind"] != "inner"}
        for cid, c in self.classes.items():
            e = c["extends_raw"]
            if not e:
                continue
            if e.endswith(".gd"):
                c["extends"] = by_path.get(e.replace("res://", ""))
            elif e in by_name:
                c["extends"] = by_name[e]
            c["engine_base"] = None if c.get("extends") else e
        self.name_to_class = by_name
        # every func gets an id Class.name
        self.funcs: dict[str, dict] = {}
        self.methods_by_name: dict[str, list[str]] = {}
        for cid, c in self.classes.items():
            for f in c["_funcs"]:
                fid = f"{cid}.{f['name']}"
                f["id"] = fid; f["cls"] = cid
                self.funcs[fid] = f
                c["funcs"].append(fid)
                self.methods_by_name.setdefault(f["name"], []).append(fid)
        self.signals: dict[str, dict] = {}
        self.signals_by_name: dict[str, list[str]] = {}
        for cid, c in self.classes.items():
            for sg in c["_signals"]:
                sid = f"{cid}.{sg['name']}"
                self.signals[sid] = {**sg, "id": sid, "cls": cid, "emitters": [], "listeners": [], "awaiters": []}
                c["signals"].append(sid)
                self.signals_by_name.setdefault(sg["name"], []).append(sid)
        self.children: dict[str, list[str]] = {}
        for cid, c in self.classes.items():
            if c.get("extends"):
                self.children.setdefault(c["extends"], []).append(cid)

    @staticmethod
    def _mk_class(cid, script, src, kind):
        return {
            "id": cid, "name": cid.split(".")[-1], "path": script["path"], "kind": kind,
            "extends_raw": src.get("extends"), "extends": None, "doc": src.get("doc", ""),
            "line": 1, "vars": src["vars"], "consts": src["consts"], "enums": src["enums"],
            "_funcs": src["funcs"], "_signals": src["signals"], "funcs": [], "signals": [],
            "folder": str(Path(script["path"]).parent.as_posix()),
        }

    # -- type helpers --
    def ancestors(self, cid: str) -> list[str]:
        out, cur = [], cid
        while cur and cur not in out:
            out.append(cur)
            cur = self.classes.get(cur, {}).get("extends")
        return out

    def descendants(self, cid: str) -> list[str]:
        out, todo = [], [cid]
        while todo:
            c = todo.pop()
            for ch in self.children.get(c, []):
                if ch not in out:
                    out.append(ch); todo.append(ch)
        return out

    def member_type(self, cid: str, name: str) -> str | None:
        for a in self.ancestors(cid):
            for v in self.classes[a]["vars"]:
                if v["name"] == name and v["type"]:
                    return self.type_to_class(v["type"], a)
        return None

    def type_to_class(self, t: str | None, ctx_cls: str | None = None) -> str | None:
        if not t:
            return None
        if ctx_cls:
            inner = f"{ctx_cls}.{t}"
            if inner in self.classes:
                return inner
        if t in self.classes:
            return t
        return self.name_to_class.get(t)

    def find_method(self, cid: str, name: str) -> list[str]:
        for a in self.ancestors(cid):
            fid = f"{a}.{name}"
            if fid in self.funcs:
                # include overrides in subclasses so polymorphic calls show every target
                over = [f"{d}.{name}" for d in self.descendants(cid) if f"{d}.{name}" in self.funcs]
                return [fid] + over
        over = [f"{d}.{name}" for d in self.descendants(cid) if f"{d}.{name}" in self.funcs]
        return over

    def resolve_chain(self, chain: list[str], scope_types: dict[str, str], cid: str) -> str | None:
        """type (class id) of an identifier chain like ['_battle_grid'] or ['context','grid']"""
        if not chain:
            return cid
        head = chain[0]
        if head == "self":
            t = cid
        elif head in scope_types:
            t = scope_types[head]
        elif head in self.autoload_class:
            t = self.autoload_class[head]
        elif head in self.classes or head in self.name_to_class:
            t = self.type_to_class(head)
        else:
            t = self.member_type(cid, head)
        for part in chain[1:]:
            if not t:
                return None
            t = self.member_type(t, part)
        return t

COMMON_NAMES = set("""
setup get set has clear size append erase find play stop show hide start refresh update reset init
apply remove create build add emit connect disconnect run resolve tick process ready
""".split())

CALL_RE = re.compile(r"([A-Za-z_]\w*)\s*\(")


def analyze(index: Index) -> None:
    for fid, f in index.funcs.items():
        cid = f["cls"]
        scope_types: dict[str, str] = {}
        # typed params
        for p in split_params(f["params"]):
            pm = re.match(r"^(\w+)\s*:\s*([\w\[\]., ]+?)\s*(=.*)?$", p)
            if pm:
                t = index.type_to_class(parse_type(pm.group(2)), cid)
                if t:
                    scope_types[pm.group(1)] = t
        # typed locals anywhere in the body (cheap, flow-insensitive)
        for raw in f["_raw"]:
            code = strip_comment(raw).strip()
            lm = re.match(r"^var\s+(\w+)\s*(?::\s*([\w\[\]., ]+?))?\s*:?=\s*(.*)$", code)
            if lm:
                t = index.type_to_class(parse_type(lm.group(2)) or infer_type_from_value(lm.group(3)), cid)
                if not t:
                    # var x = some_typed_member  /  var x := obj.member
                    vm = re.match(r"^([\w.]+)\s*$", lm.group(3) or "")
                    if vm:
                        t = index.resolve_chain(vm.group(1).split("."), scope_types, cid)
                if t:
                    scope_types[lm.group(1)] = t
            fm = re.match(r"^for\s+(\w+)\s*:\s*(\w+)\s+in\b", code)
            if fm:
                t = index.type_to_class(fm.group(2), cid)
                if t:
                    scope_types[fm.group(1)] = t
        f["_scope"] = scope_types
        calls: list[dict] = []
        emits, awaits, connects = [], [], []

        def visit(nodes):
            for node in nodes:
                refs = analyze_text(index, node["t"], cid, scope_types, fid)
                if refs["calls"]:
                    node["r"] = refs["calls"]          # [{s, e, ids, probable}]
                for c in refs["calls"]:
                    for target in c["ids"]:
                        calls.append({"id": target, "probable": c.get("probable", False), "line": node["line"]})
                for e in refs["emits"]:
                    emits.append({"sig": e, "line": node["line"]})
                    node.setdefault("sg", []).append({"kind": "emit", "sig": e})
                for a in refs["awaits"]:
                    awaits.append({"sig": a, "line": node["line"]})
                    node.setdefault("sg", []).append({"kind": "await", "sig": a})
                for cn in refs["connects"]:
                    connects.append({**cn, "line": node["line"]})
                    node.setdefault("sg", []).append({"kind": "connect", "sig": cn["sig"], "handler": cn.get("handler")})
                visit(node["c"])
        visit(f["body"])
        seen = set()
        f["calls"] = []
        for c in calls:
            if c["id"] not in seen and c["id"] != fid:
                seen.add(c["id"]); f["calls"].append(c)
        f["emits"], f["awaits"], f["connects"] = emits, awaits, connects

    # reverse edges
    for fid, f in index.funcs.items():
        f["callers"] = []
    for fid, f in index.funcs.items():
        for c in f["calls"]:
            tgt = index.funcs.get(c["id"])
            if tgt is not None and fid not in [x["id"] for x in tgt["callers"]]:
                tgt["callers"].append({"id": fid, "probable": c["probable"], "line": c["line"]})
        for e in f["emits"]:
            sig = index.signals.get(e["sig"])
            if sig is not None and fid not in sig["emitters"]:
                sig["emitters"].append(fid)
        for a in f["awaits"]:
            sig = index.signals.get(a["sig"])
            if sig is not None and fid not in sig["awaiters"]:
                sig["awaiters"].append(fid)
        for cn in f["connects"]:
            sig = index.signals.get(cn["sig"])
            if sig is not None:
                sig["listeners"].append({"handler": cn.get("handler"), "site": fid, "lambda": cn.get("lambda", False)})


def split_params(params: str) -> list[str]:
    out, depth, cur = [], 0, ""
    for ch in params:
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        if ch == "," and depth == 0:
            out.append(cur.strip()); cur = ""
        else:
            cur += ch
    if cur.strip():
        out.append(cur.strip())
    return out


def receiver_chain(text: str, pos: int) -> tuple[list[str] | None, bool]:
    """
    Identifier chain immediately before position pos (which points at the
    method name). Returns (chain, had_dot). chain None = receiver is a complex
    expression (call result, index...) we can't type.
    """
    j = pos - 1
    while j >= 0 and text[j] == " ":
        j -= 1
    if j < 0 or text[j] != ".":
        return [], False
    j -= 1
    end = j + 1
    while j >= 0 and (text[j].isalnum() or text[j] in "_."):
        j -= 1
    expr = text[j + 1:end]
    if j >= 0 and text[j] in ")]":
        return None, True
    if not expr or expr.startswith(".") or expr.endswith("."):
        return None, True
    return expr.split("."), True


def analyze_text(index: Index, text: str, cid: str, scope_types: dict, fid: str) -> dict:
    calls, emits, awaits, connects = [], [], [], []
    clean = blank_strings(text)
    # emit_signal("name") needs the string, so read it from the raw text
    for m in re.finditer(r'emit_signal\(\s*&?"(\w+)"', text):
        sig = resolve_signal(index, [], m.group(1), scope_types, cid)
        if sig:
            emits.append(sig)
    for m in CALL_RE.finditer(clean):
        name = m.group(1)
        start = m.start(1)
        if name in NOT_CALLS:
            continue
        if start > 0 and clean[start - 1].isalnum():
            continue
        # declaration of a lambda: func(...)
        if name == "func":
            continue
        chain, had_dot = receiver_chain(clean, start)
        if name in ("emit", "connect", "disconnect", "is_connected") and chain:
            sig = resolve_signal(index, chain[:-1], chain[-1], scope_types, cid)
            if sig:
                if name == "emit":
                    emits.append(sig)
                elif name == "connect":
                    connects.append(parse_connect(index, clean, m.end(), sig, scope_types, cid, fid))
                continue
        ids, probable = [], False
        if chain is not None:
            if not had_dot:
                ids = index.find_method(cid, name)
                if not ids and name in index.name_to_class:
                    continue  # ClassName(...) — not a call we track
            elif chain == ["super"]:
                parent = index.classes[cid].get("extends")
                ids = index.find_method(parent, name)[:1] if parent else []
            else:
                t = index.resolve_chain(chain, scope_types, cid)
                if t:
                    ids = index.find_method(t, name)
        if not ids and had_dot and name not in COMMON_NAMES:
            cands = index.methods_by_name.get(name, [])
            # unique project-wide name, or one class + its overrides
            roots = [c for c in cands if not any(c.startswith(a + ".") for a in []) ]
            if len(cands) == 1:
                ids, probable = cands, True
            elif cands:
                owners = {index.funcs[c]["cls"] for c in cands}
                base = [o for o in owners if not (set(index.ancestors(o)[1:]) & owners)]
                if len(base) == 1:
                    ids, probable = sorted(cands, key=lambda c: c != f"{base[0]}.{name}"), True
        if ids:
            calls.append({"s": start, "e": start + len(name), "ids": ids, "probable": probable})
    # await <chain>.signal   (await on a signal, not a coroutine call)
    for m in re.finditer(r"\bawait\s+([\w.]+)(?!\s*[\w(])", clean):
        parts = m.group(1).split(".")
        sig = resolve_signal(index, parts[:-1], parts[-1], scope_types, cid)
        if sig:
            awaits.append(sig)
    return {"calls": calls, "emits": emits, "awaits": awaits, "connects": connects}


def resolve_signal(index: Index, chain: list[str], name: str, scope_types, cid) -> str | None:
    t = index.resolve_chain(chain, scope_types, cid) if chain else cid
    if t:
        for a in index.ancestors(t):
            sid = f"{a}.{name}"
            if sid in index.signals:
                return sid
    cands = index.signals_by_name.get(name, [])
    return cands[0] if len(cands) == 1 else None


def parse_connect(index, clean, after_paren, sig, scope_types, cid, fid) -> dict:
    arg = clean[after_paren:].lstrip()
    if arg.startswith("func"):
        return {"sig": sig, "handler": fid, "lambda": True}
    m = re.match(r"([\w.]+)", arg)
    if not m:
        return {"sig": sig, "handler": None}
    parts = m.group(1).split(".")
    if parts[-1] == "bind":
        parts = parts[:-1]
    if len(parts) == 1:
        ids = index.find_method(cid, parts[0])
    else:
        t = index.resolve_chain(parts[:-1], scope_types, cid)
        ids = index.find_method(t, parts[-1]) if t else []
    return {"sig": sig, "handler": ids[0] if ids else None}

# =============================================================================
# CURATED FLOWS (Tools/ArchMap/flows.txt)
# =============================================================================

def parse_flows(path: Path, index: Index) -> tuple[dict, list[str]]:
    """
    Format (indentation = 2 spaces per level):

        == flow_id | Title
        > description paragraph (any number of '>' lines)
        - Step label  @ref Class.func  #flow other_flow_id
          > step description
        loop Label
          - ...
        if Condition
          - ...
        else Label
          - ...
    """
    flows, problems = {}, []
    cur = None
    stack: list[tuple[int, list]] = []
    last_node = None
    for lineno, raw in enumerate(path.read_text(encoding="utf-8").split("\n"), 1):
        if cur is not None and not raw.startswith("=="):
            cur["_raw"].append(raw)
        if not raw.strip() or raw.lstrip().startswith("//"):
            continue
        if raw.startswith("=="):
            fid, _, title = raw[2:].partition("|")
            cur = {"id": fid.strip(), "title": title.strip(), "desc": "", "steps": [], "line": lineno, "_raw": [raw]}
            flows[cur["id"]] = cur
            stack = [(0, cur["steps"])]
            last_node = None
            continue
        if cur is None:
            continue
        ind = (len(raw) - len(raw.lstrip(" "))) // 2
        st = raw.strip()
        if st.startswith(">"):
            text = st[1:].strip()
            target = last_node if (last_node is not None and ind > 0) or (last_node is not None and ind == last_node["_ind"] + 1) else None
            if last_node is not None and ind == last_node["_ind"] + 1:
                last_node["desc"] = (last_node["desc"] + " " + text).strip()
            elif ind == 0 and not cur["steps"]:
                cur["desc"] = (cur["desc"] + " " + text).strip()
            elif last_node is not None:
                last_node["desc"] = (last_node["desc"] + " " + text).strip()
            else:
                cur["desc"] = (cur["desc"] + " " + text).strip()
            continue
        while len(stack) > 1 and ind < stack[-1][0]:
            stack.pop()
        m = re.match(r"^(-|loop|if|else|par)\s*(.*)$", st)
        if not m:
            problems.append(f"flows.txt:{lineno}: can't parse: {st}")
            continue
        kind, rest = m.groups()
        refs = re.findall(r"@ref\s+([\w.]+)", rest)
        sub = re.findall(r"#flow\s+([\w.]+)", rest)
        label = re.sub(r"\s*(@ref\s+[\w.]+|#flow\s+[\w.]+)", "", rest).strip()
        node = {"kind": {"-": "step"}.get(kind, kind), "label": label, "desc": "",
                "refs": refs, "flow": sub[0] if sub else None, "children": [], "_ind": ind, "line": lineno}
        stack[-1][1].append(node)
        last_node = node
        # every node can hold indented children: containers hold their branch,
        # a step holds sub-steps (rendered as an expandable detail list)
        stack.append((ind + 1, node["children"]))

    # validate refs
    def walk(nodes, fl):
        for n in nodes:
            n.pop("_ind", None)
            for r in n["refs"]:
                if r not in index.funcs and r not in index.classes and r not in index.signals:
                    problems.append(f"flows.txt:{n['line']}: [{fl}] unknown ref '{r}'")
                    n.setdefault("broken", []).append(r)
            if n["flow"] and n["flow"] not in flows:
                problems.append(f"flows.txt:{n['line']}: [{fl}] unknown flow '{n['flow']}'")
            walk(n["children"], fl)
    for fl in flows.values():
        walk(fl["steps"], fl["id"])
    return flows, problems

# =============================================================================
# STALENESS (flows.lock.json)
# =============================================================================

LOCK_PATH = HERE / "flows.lock.json"


def _h(obj) -> str:
    return hashlib.sha1(json.dumps(obj, sort_keys=True).encode()).hexdigest()[:12]


def _stmt_texts(nodes: list) -> list:
    # code only: comments ("n") and line numbers don't count as a change
    return [[n["t"], _stmt_texts(n["c"])] for n in nodes]


def ref_fingerprint(index: "Index", ref: str) -> str | None:
    if ref in index.funcs:
        f = index.funcs[ref]
        return _h([f["params"], f["ret"], f["static"], _stmt_texts(f["body"])])
    if ref in index.classes:
        c = index.classes[ref]
        return _h([c.get("extends_raw"), sorted(c["signals"]),
                   sorted(index.funcs[x]["name"] + "(" + index.funcs[x]["params"] + ")" for x in c["funcs"]),
                   sorted((v["name"], v["type"]) for v in c["vars"])])
    if ref in index.signals:
        return _h(index.signals[ref]["params"])
    return None


def flow_text_hash(fl: dict) -> str:
    lines = [l.rstrip() for l in fl["_raw"] if l.strip() and not l.lstrip().startswith("//")]
    return _h(lines)


def flow_refs_of(fl: dict) -> list[str]:
    out = []
    def walk(nodes):
        for n in nodes:
            out.extend(r for r in n["refs"] if r not in out)
            walk(n["children"])
    walk(fl["steps"])
    return out


def apply_staleness(index: "Index", flows: dict, accept: list[str] | None,
                    write_lock: bool = True) -> tuple[list[dict], list[str]]:
    """flags stale steps in place. Returns (stale entries, flows whose lock entry was (re)written).
    accept: None = accept nothing explicitly, [] = accept all, [ids] = accept those flows."""
    lock = {"version": 1, "flows": {}}
    if LOCK_PATH.exists():
        try:
            lock = json.loads(LOCK_PATH.read_text())
        except Exception:
            print("warning: flows.lock.json unreadable, starting fresh", file=sys.stderr)
    first_run = not lock["flows"]
    accepted = []
    for fid, fl in flows.items():
        text_h = flow_text_hash(fl)
        entry = lock["flows"].get(fid)
        explicit = accept is not None and (accept == [] or fid in accept)
        if first_run or entry is None or entry.get("text") != text_h or explicit:
            # new / hand-edited / explicitly accepted -> this flow is reviewed as of now
            lock["flows"][fid] = {"text": text_h, "refs": {r: ref_fingerprint(index, r) for r in flow_refs_of(fl)}}
            accepted.append(fid)
    for fid in list(lock["flows"]):
        if fid not in flows:
            del lock["flows"][fid]
            accepted.append(fid)
    if accepted and write_lock:
        LOCK_PATH.write_text(json.dumps(lock, indent=1, sort_keys=True) + "\n")

    stale = []
    def walk(nodes, fid, refs_lock):
        for n in nodes:
            changed = [r for r in n["refs"] if r in refs_lock and ref_fingerprint(index, r) != refs_lock[r]]
            if changed:
                n["stale"] = changed
                stale.append({"flow": fid, "label": n["label"], "line": n["line"], "refs": changed})
            walk(n["children"], fid, refs_lock)
    for fid, fl in flows.items():
        walk(fl["steps"], fid, lock["flows"][fid]["refs"])
    return stale, accepted

# =============================================================================
# OUTPUT
# =============================================================================

def export(index: Index, flows: dict, problems: list[str]) -> dict:
    classes = {}
    for cid, c in index.classes.items():
        classes[cid] = {
            "id": cid, "name": c["name"], "path": c["path"], "kind": c["kind"], "line": c["line"],
            "extends": c.get("extends"), "engine_base": c.get("engine_base") or (None if c.get("extends") else c["extends_raw"]),
            "autoload": c.get("autoload"), "doc": c["doc"], "folder": c["folder"],
            "vars": [{k: v[k] for k in ("name", "type", "line", "onready", "export", "doc", "decl")}
                     for v in c["vars"]],
            "consts": c["consts"], "enums": c["enums"],
            "funcs": c["funcs"], "signals": c["signals"],
            "children": index.children.get(cid, []), "outer": c.get("outer"),
        }
    # class-level dependency edges (from resolved calls + typed members)
    for cid, c in classes.items():
        uses = set()
        for v in index.classes[cid]["vars"]:
            t = index.type_to_class(v["type"], cid)
            if t and t != cid:
                uses.add(t)
        for fid in c["funcs"]:
            for call in index.funcs[fid]["calls"]:
                if not call["probable"]:
                    t = index.funcs[call["id"]]["cls"]
                    if t != cid:
                        uses.add(t)
        c["uses"] = sorted(uses)
    for cid, c in classes.items():
        c["used_by"] = sorted(o for o, oc in classes.items() if cid in oc["uses"])
    funcs = {}
    for fid, f in index.funcs.items():
        funcs[fid] = {k: f[k] for k in ("id", "cls", "name", "static", "params", "ret", "line", "end",
                                        "doc", "body", "calls", "callers", "emits", "awaits", "connects")}
    # which curated flow steps reference each func (so a function view can link "up")
    flow_refs: dict[str, list] = {}
    def walk(nodes, fl):
        for n in nodes:
            for r in n["refs"]:
                flow_refs.setdefault(r, []).append({"flow": fl, "label": n["label"]})
            walk(n["children"], fl)
    for fl in flows.values():
        walk(fl["steps"], fl["id"])
    flows_out = {fid: {k: v for k, v in fl.items() if k != "_raw"} for fid, fl in flows.items()}
    return {
        "project": ROOT.name, "root": str(ROOT), "generated": __import__("datetime").datetime.now().strftime("%Y-%m-%d %H:%M"),
        "classes": classes, "funcs": funcs, "signals": index.signals, "flows": flows_out,
        "flow_refs": flow_refs, "problems": problems,
        "autoloads": index.autoload_class,
    }


def main(argv: list[str] | None = None) -> int:
    import argparse
    ap = argparse.ArgumentParser(description="Build the ArchMap explorer (Docs/ArchMap/archmap.html).")
    ap.add_argument("--accept", nargs="*", metavar="FLOW",
                    help="mark flows as reviewed against the current code (no FLOW = all)")
    ap.add_argument("--stale-json", metavar="PATH",
                    help="write stale steps + their flow text and code to PATH (used by archmap_sync.py)")
    ap.add_argument("--quiet", action="store_true", help="only print problems and stale steps")
    ap.add_argument("--no-lock", action="store_true", help="don't update flows.lock.json (validation runs)")
    args = ap.parse_args(argv)

    scripts = find_scripts()
    uid_map = load_uid_map(scripts)
    autoloads = load_autoloads(uid_map)
    parsed = []
    for s in scripts:
        try:
            parsed.append(parse_script(s))
        except Exception as e:  # keep going: one odd file shouldn't sink the map
            print(f"warning: failed to parse {rel(s)}: {e}", file=sys.stderr)
    index = Index(parsed, autoloads)
    analyze(index)
    flows_path = HERE / "flows.txt"
    flows, problems = parse_flows(flows_path, index) if flows_path.exists() else ({}, ["flows.txt missing"])
    stale, accepted = apply_staleness(index, flows, args.accept, write_lock=not args.no_lock)
    if args.stale_json:
        write_stale_json(Path(args.stale_json), index, flows, stale)
    data = export(index, flows, problems)

    template = (HERE / "template.html").read_text(encoding="utf-8")
    payload = json.dumps(data, separators=(",", ":")).replace("</", "<\\/")
    html = template.replace("/*__ARCHMAP_DATA__*/null", payload)
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    (OUT_DIR / ".gdignore").write_text("")   # keep Godot from scanning the docs folder
    out = OUT_DIR / "archmap.html"
    out.write_text(html, encoding="utf-8")

    n_calls = sum(len(f["calls"]) for f in index.funcs.values())
    n_prob = sum(1 for f in index.funcs.values() for c in f["calls"] if c["probable"])
    if not args.quiet:
        print(f"ArchMap: {len(index.classes)} classes, {len(index.funcs)} functions, {len(index.signals)} signals, "
              f"{n_calls} call edges ({n_prob} inferred by name), {len(flows)} curated flows")
    if args.accept is not None:
        print(f"accepted: {', '.join(accepted) or '(nothing to accept)'}")
    for p in problems:
        print("  ! " + p)
    if stale:
        print(f"  {len(stale)} stale step(s): code changed since these were last reviewed:")
        for st in stale:
            print(f"    ~ flows.txt:{st['line']} [{st['flow']}] {st['label']}  <- {', '.join(st['refs'])}")
    if not args.quiet:
        print(f"wrote {rel(out)}")
    return 0


def write_stale_json(path: Path, index: "Index", flows: dict, stale: list[dict]) -> None:
    """everything the sync step needs to ask Claude about the stale flows, and nothing more"""
    src_cache: dict[str, list[str]] = {}
    def source(ref: str) -> str:
        if ref in index.funcs:
            f = index.funcs[ref]
            p = index.classes[f["cls"]]["path"]
            lines = src_cache.setdefault(p, (ROOT / p).read_text(encoding="utf-8").split("\n"))
            return f"# {p}:{f['line']}\n" + "\n".join(lines[f["line"] - 1:f["end"]])
        if ref in index.classes:
            c = index.classes[ref]
            return f"# class {ref} ({c['path']}) funcs: " + ", ".join(index.funcs[x]["name"] for x in c["funcs"])
        if ref in index.signals:
            return f"signal {ref}({index.signals[ref]['params']})"
        return f"# {ref}: no longer exists"
    out = {"flows": {}, "code": {}}
    for st in stale:
        fl = flows[st["flow"]]
        out["flows"].setdefault(st["flow"], {"text": "\n".join(fl["_raw"]).rstrip() + "\n", "stale": []})
        out["flows"][st["flow"]]["stale"].append({"label": st["label"], "refs": st["refs"]})
        for r in st["refs"]:
            out["code"].setdefault(r, source(r))
    path.write_text(json.dumps(out, indent=1))


if __name__ == "__main__":
    sys.exit(main())
