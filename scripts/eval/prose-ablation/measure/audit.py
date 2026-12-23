"""Leak and usage audit of every run's transcript: what was loaded, what was opened.

usage: audit.py <runs dir> <trees dir> <out json>
"""
import json
import os
import re
import sys
from collections import Counter, defaultdict

RUNS, TREES, OUTP = sys.argv[1:4]
manifest = json.load(open(os.path.join(TREES, "arm-manifest.json")))
MD = re.compile(r"[\w@./+-]+\.mdc?\b")
GENERIC_SKILLS = {"no-comments", "technical-writing", "test-audit", "unslop", "writing-for-agents"}


def rel(path, repo):
    path = path.replace(repo + "/", "")
    return os.path.normpath(path)


def texts(content):
    if isinstance(content, str):
        yield content
    elif isinstance(content, list):
        for c in content:
            if isinstance(c, dict):
                if c.get("type") == "text":
                    yield c.get("text", "")
                elif c.get("type") == "tool_result":
                    yield from texts(c.get("content"))


report = {}
opened_by_arm = defaultdict(Counter)
for task in sorted(os.listdir(RUNS)):
    tdir = os.path.join(RUNS, task)
    if not os.path.isdir(tdir):
        continue
    for arm in sorted(os.listdir(tdir)):
        for rep in sorted(os.listdir(os.path.join(tdir, arm))):
            run = os.path.join(tdir, arm, rep)
            tp = os.path.join(run, "transcript.jsonl")
            if not os.path.exists(tp):
                continue
            repo = os.path.join(run, "repo")
            deleted = set(manifest[f"{task}/{arm}"]["deleted"])
            r = {"read_md": [], "bash_md": [], "grep_md_calls": 0, "skills_invoked": [], "agents_spawned": 0,
                 "injected_instruction_files": [], "tool_calls": Counter(), "leaks": []}
            for line in open(tp, errors="replace"):
                try:
                    ev = json.loads(line)
                except ValueError:
                    continue
                if ev.get("type") == "system" and ev.get("subtype") == "init":
                    r["init_skills"] = ev.get("skills", [])
                    r["init_plugins"] = [p.get("name") for p in ev.get("plugins", [])]
                    r["init_agents"] = ev.get("agents", [])
                    r["init_slash"] = len(ev.get("slash_commands", []))
                    r["model"] = ev.get("model")
                elif ev.get("type") == "assistant":
                    for c in ev.get("message", {}).get("content", []) or []:
                        if c.get("type") != "tool_use":
                            continue
                        name, inp = c.get("name"), c.get("input") or {}
                        r["tool_calls"][name] += 1
                        if name == "Read" and str(inp.get("file_path", "")).endswith((".md", ".mdc")):
                            r["read_md"].append(rel(inp["file_path"], repo))
                        elif name == "Bash":
                            for m in MD.findall(inp.get("command", "")):
                                r["bash_md"].append(rel(m, repo))
                        elif name in ("Grep", "Glob"):
                            blob = json.dumps(inp)
                            if ".md" in blob or "docs" in blob or "CLAUDE" in blob:
                                r["grep_md_calls"] += 1
                        elif name == "Skill":
                            r["skills_invoked"].append(inp.get("skill"))
                        elif name in ("Agent", "Task"):
                            r["agents_spawned"] += 1
                elif ev.get("type") == "user":
                    for t in texts(ev.get("message", {}).get("content")):
                        for m in re.findall(r"Contents of (\S+?(?:CLAUDE|AGENTS|GEMINI)\.md)", t):
                            r["injected_instruction_files"].append(rel(m, repo))
                elif ev.get("type") == "result":
                    r["turns"], r["usd"], r["is_error"] = ev.get("num_turns"), ev.get("total_cost_usd"), ev.get("is_error")
                    u = ev.get("usage") or {}
                    r["input_tokens_total"] = (u.get("input_tokens") or 0) + (u.get("cache_read_input_tokens") or 0) + (u.get("cache_creation_input_tokens") or 0)
                    r["output_tokens"] = u.get("output_tokens")
                    r["duration_s"] = round((ev.get("duration_ms") or 0) / 1000)
            for p in set(r["read_md"]) | set(r["bash_md"]):
                if p in deleted:
                    r["leaks"].append(f"opened a file its arm deleted: {p}")
            skills = set(r.get("init_skills", []))
            if arm in ("B", "C") and (skills & GENERIC_SKILLS or any(s.startswith("lean-skills:") for s in skills)):
                r["leaks"].append("generic skills loaded in an arm that deletes them")
            if arm == "C" and any(":" in s for s in skills):
                r["leaks"].append("plugin skills loaded in arm C: " + ",".join(sorted(s for s in skills if ":" in s))[:200])
            if arm == "C" and len(r.get("init_agents", [])) > 6:
                r["leaks"].append("project agents loaded in arm C")
            for p in set(r["read_md"]) | set(r["bash_md"]):
                opened_by_arm[arm][p] += 1
            r["injected_instruction_files"] = sorted(set(r["injected_instruction_files"]))
            r["read_md"] = sorted(set(r["read_md"]))
            r["bash_md"] = sorted(set(r["bash_md"]))
            r["tool_calls"] = dict(r["tool_calls"])
            report[f"{task}/{arm}/{rep}"] = r

json.dump({"runs": report, "opened_by_arm": {a: dict(c) for a, c in opened_by_arm.items()}}, open(OUTP, "w"), indent=1)
print(f"{'run':10} {'skills':>6} {'agents':>6} {'slash':>5} {'turns':>5} {'usd':>6} {'in_tok':>9} {'sec':>5} skillcalls agents  md opened / injected / leaks")
for k, r in report.items():
    md = sorted(set(r["read_md"]) | set(r["bash_md"]))
    print(f"{k:10} {len(r.get('init_skills', [])):>6} {len(r.get('init_agents', [])):>6} {r.get('init_slash', 0):>5} {r.get('turns') or 0:>5} "
          f"{(r.get('usd') or 0):>6.2f} {r.get('input_tokens_total') or 0:>9} {r.get('duration_s') or 0:>5} {len(r['skills_invoked']):>6} {r['agents_spawned']:>6}  "
          f"{md} / {r['injected_instruction_files']} / {r['leaks']}")
