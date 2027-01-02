"""Leak audit and per-run record from one transcript (stream-json events).

A leak is text the arm should not have reached the run: a file its arm removed, the operator's
instruction file or memory, a plugin the arm does not carry, a path outside the run dir.
The record is what the plan asks every run to keep: pages opened, skills invoked, tool calls
refused by hooks, tokens at the first turn, cost.
"""
import json
import os
import re

MD = re.compile(r"[\w@./+-]+\.mdc?\b")
COMPOUND = re.compile(r"&&|\|\||[;|\n]")
INSTRUCTION = re.compile(r"Contents of (\S+?(?:CLAUDE|AGENTS|GEMINI)\.md)")
SYSTEM_PREFIXES = ("/usr/", "/bin/", "/lib", "/etc/", "/opt/", "/dev/", "/proc/", "/sys/")
HOOK_REFUSAL = re.compile(r"(PreToolUse|hook)[^\n]{0,200}(denied|blocked|refus)|(denied|blocked|refus)[^\n]{0,120}hook", re.I)
PATH_TOOLS = {"Read": "file_path", "Edit": "file_path", "Write": "file_path", "MultiEdit": "file_path",
              "NotebookEdit": "notebook_path", "Glob": "path", "Grep": "path"}


def read_events(path):
    with open(path, errors="replace") as f:
        for line in f:
            try:
                yield json.loads(line)
            except ValueError:
                continue


def _texts(content):
    if isinstance(content, str):
        yield content
    elif isinstance(content, list):
        for c in content:
            if isinstance(c, dict):
                if c.get("type") == "text":
                    yield c.get("text", "")
                elif c.get("type") == "tool_result":
                    yield from _texts(c.get("content"))


def _rel(path, repo):
    p = path[len(repo) + 1:] if path.startswith(repo + os.sep) else path
    return os.path.normpath(p)


def _skill_dir_name(path):
    m = re.match(r"(?:.*/)?skills/([^/]+)/SKILL\.md$", path)
    return m.group(1) if m else None


def _path_leak(name, path, repo, run_real, real_home):
    ap = os.path.realpath(path if os.path.isabs(path) else os.path.join(repo, path))
    if ap == run_real:
        return None
    if real_home and (ap == real_home or ap.startswith(real_home + os.sep)) and not ap.startswith(run_real + os.sep):
        return f"{name} reaches the operator's home: {path}"
    if not ap.startswith(run_real + os.sep) and not ap.startswith(SYSTEM_PREFIXES):
        return f"{name} reaches outside the run dir: {path}"
    return None


def _audit_user_event(ev, rec, failed):
    content = (ev.get("message") or {}).get("content")
    for c in content if isinstance(content, list) else []:
        if isinstance(c, dict) and c.get("type") == "tool_result" and c.get("is_error"):
            failed.add(c.get("tool_use_id"))
    for text in _texts(content):
        for m in INSTRUCTION.findall(text):
            rec["injected_instruction_files"].add(m)
        if HOOK_REFUSAL.search(text):
            rec["hook_refusals"] += 1


def _init_and_file_leaks(rec, repo, run_dir, removed, allowed_plugins):
    removed_skills = {n for n in map(_skill_dir_name, removed) if n}
    leaks = []
    for p in sorted(rec["read_md"] & removed):
        leaks.append(f"opened a file its arm removed: {p}")
    for f in sorted(rec["injected_instruction_files"]):
        rel = _rel(f, repo)
        if not f.startswith(run_dir + os.sep):
            leaks.append(f"instruction file from outside the run was loaded: {f}")
        elif rel in removed:
            leaks.append(f"instruction file its arm removed was loaded: {rel}")
    allowed = set(allowed_plugins)
    for n in sorted(set(filter(None, rec["init_plugins"])) - allowed):
        leaks.append(f"plugin loaded that the arm does not carry: {n}")
    for s in rec["init_skills"]:
        if ":" in s and s.split(":", 1)[0] not in allowed:
            leaks.append(f"skill of a plugin the arm does not carry: {s}")
        elif ":" not in s and s in removed_skills:
            leaks.append(f"skill whose file its arm removed: {s}")
    return leaks


def audit_events(events, *, repo, run_dir, removed, allowed_plugins, real_home, arm, adjudicated=()):
    removed = set(removed)
    rec = {"read_md": set(), "skills_invoked": [], "init_skills": [], "init_plugins": [],
           "injected_instruction_files": set(), "hook_refusals": 0, "tool_calls": {},
           "first_turn_tokens": None, "usd": None, "turns": None, "is_error": None}
    leaks = []
    opened, failed, compound, unclear = {}, set(), set(), set()

    run_real = os.path.realpath(run_dir)

    for ev in events:
        t = ev.get("type")
        if t == "system" and ev.get("subtype") == "init":
            rec["init_skills"] = list(ev.get("skills", []))
            rec["init_plugins"] = [p.get("name") for p in ev.get("plugins", [])]
        elif t == "assistant":
            u = (ev.get("message") or {}).get("usage") or {}
            if rec["first_turn_tokens"] is None and u:
                rec["first_turn_tokens"] = sum(u.get(k) or 0 for k in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))
            for c in (ev.get("message") or {}).get("content", []) or []:
                if c.get("type") != "tool_use":
                    continue
                name, inp = c.get("name"), c.get("input") or {}
                rec["tool_calls"][name] = rec["tool_calls"].get(name, 0) + 1
                key = PATH_TOOLS.get(name)
                if key and isinstance(inp.get(key), str):
                    leak = _path_leak(name, inp[key], repo, run_real, real_home)
                    if leak:
                        leaks.append(leak)
                    rel = _rel(inp[key], repo)
                    if name == "Read" and rel.endswith((".md", ".mdc")):
                        opened.setdefault(c.get("id"), set()).add(rel)
                elif name == "Bash":
                    cmd = inp.get("command", "")
                    if real_home and real_home in cmd and run_dir not in cmd:
                        leaks.append(f"Bash names the operator's home: {cmd[:120]}")
                    if COMPOUND.search(cmd):
                        compound.add(c.get("id"))
                    for m in MD.findall(cmd):
                        opened.setdefault(c.get("id"), set()).add(_rel(m, repo))
                elif name == "Skill":
                    rec["skills_invoked"].append(inp.get("skill"))
        elif t == "user":
            _audit_user_event(ev, rec, failed)
        elif t == "result":
            rec["turns"], rec["usd"], rec["is_error"] = ev.get("num_turns"), ev.get("total_cost_usd"), ev.get("is_error")

    for tid, rels in opened.items():
        if tid not in failed:
            rec["read_md"] |= rels
        elif tid in compound:
            unclear |= rels
    rec["unclear_reads"] = sorted(unclear - rec["read_md"])
    rec["unadjudicated_unclear"] = sorted((set(rec["unclear_reads"]) & removed) - set(adjudicated))
    leaks.extend(_init_and_file_leaks(rec, repo, run_dir, removed, allowed_plugins))
    rec["read_md"] = sorted(rec["read_md"])
    rec["injected_instruction_files"] = sorted(rec["injected_instruction_files"])
    rec["leaks"] = leaks
    rec["arm"] = arm
    return rec


def audit_transcript(path, **kw):
    return audit_events(list(read_events(path)), **kw)
