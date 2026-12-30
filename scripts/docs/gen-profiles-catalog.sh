#!/usr/bin/env bash
# selector: tree-scan
# Platform guard (posix-bash): POSIX bash 3.2+, python3, node.
# gen-profiles-catalog.sh [--check] [--root <dir>] [--entries-json] — rebuild docs/profiles-catalog.md from the five profile sources.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
mode='write'
while [ $# -gt 0 ]; do
    case "$1" in
        --check) mode=check; shift ;;
        --entries-json) mode=entries; shift ;;
        --root) [ $# -ge 2 ] || { echo "gen-profiles-catalog: --root needs a directory" >&2; exit 2; }; root="$2"; shift 2 ;;
        *) echo "gen-profiles-catalog: unknown argument '$1'" >&2; exit 2 ;;
    esac
done
[ -d "$root" ] || { echo "gen-profiles-catalog: no such directory: $root" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "gen-profiles-catalog: python3 required" >&2; exit 2; }
command -v node >/dev/null 2>&1 || { echo "gen-profiles-catalog: node required" >&2; exit 2; }

python3 -I - "$root" "$mode" <<'PY'
import glob, json, os, re, subprocess, sys

root, mode = os.path.abspath(sys.argv[1]), sys.argv[2]
PAGE = "docs/profiles-catalog.md"
INSTALL_GLOB = "docs/setup/profiles/*.install-profile.json"
LAUNCH = "scripts/lanes/plugin-profiles.json"
RESOLVER = "scripts/lanes/plugin-profiles.mjs"
ROUTES = "scripts/lanes/routing-table.json"
AGY = "scripts/t3/antigravity-profiles.json"
CODEX = "scripts/codex/codex-profiles.json"
KINDS = ["install", "launch", "agent", "route", "antigravity"]
CLI = "claude"
MARKER = ("<maintainer grant: no direct launch line; operator uses profile-settings.sh {n} "
          "--allow-maintainer outside Claude or provider-instances.sh --maintainer-hooks>")

problems = []

def load(path):
    try:
        with open(os.path.join(root, path), encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError) as e:
        problems.append(f"unreadable source {path}: {e}")
        return None

def join(items):
    items = [str(i) for i in items if str(i)]
    return ", ".join(items) if items else "-"

GRANT_JS = (
    "import { pathToFileURL } from 'node:url';"
    "const names = JSON.parse(process.argv[2]);"
    "const m = await import(pathToFileURL(process.argv[1] + '/" + RESOLVER + "').href);"
    "const out = {};"
    "for (const n of names) { const s = m.resolveProfileByName(n, {}, process.argv[1] + '/" + LAUNCH + "'); out[n] = s == null ? 'none' : Object.hasOwn(s, 'env') ? 'grant' : 'ok'; }"
    "process.stdout.write(JSON.stringify(out));"
)

def maintainer_grants(names):
    if not os.path.isfile(os.path.join(root, RESOLVER)):
        problems.append(f"missing {RESOLVER}")
        return {}
    try:
        out = subprocess.run(["node", "--input-type=module", "-e", GRANT_JS, root, json.dumps(names)],
                             cwd=root, capture_output=True, text=True, timeout=120)
        if out.returncode != 0:
            raise ValueError(out.stderr.strip() or f"rc {out.returncode}")
        return json.loads(out.stdout)
    except (OSError, ValueError, subprocess.SubprocessError) as e:
        problems.append(f"profiles did not resolve through {RESOLVER}: {e}")
        return {}

def entry(name, kind, model="-", effort="-", tools="-", mcp="-", perm="-", launch="-", source=""):
    return {"name": name, "kind": kind, "model": model, "effort": effort, "tools": tools,
            "mcp": mcp, "permission_mode": perm, "launch_line": launch, "source": source}

entries = []

for path in sorted(glob.glob(os.path.join(root, INSTALL_GLOB))):
    rel = os.path.relpath(path, root)
    d = load(rel) or {}
    name = os.path.basename(path)[: -len(".install-profile.json")]
    tools = f"pluginSet: {d.get('pluginSet', '-')}; lanes: {join(d.get('lanes', []))}"
    entries.append(entry(name, "install", tools=tools, source=rel,
                         launch=f"himmelctl install --from-profile docs/setup/profiles/{name}.install-profile.json"))

launch = load(LAUNCH) or {}
grants = maintainer_grants(list((launch.get("profiles") or {}).keys()))
for name, p in (launch.get("profiles") or {}).items():
    p = p or {}
    deny = list(p.get("disallowedTools", [])) + list(p.get("denyTools", []))
    tools = f"enable: {join(p.get('enable', []))}; deny: {join(deny)}"
    if name == "graphify":
        tools = "PreToolUse permits only mcp__t3-code__t3_submit_output"
    mcp = p.get("mcpServers") or []
    declares_mcp = p.get("mcpServers") is not None
    perm = "gate-allow" if p.get("gateAllow") else "default"
    if grants.get(name) == "grant":
        line = MARKER.format(n=name)
        perm = "maintainer grant"
    elif grants.get(name) == "none":
        line = "<no settings overlay: profile-settings.sh writes no file for it; start claude without --settings>"
    elif declares_mcp:
        line = (f'{CLI} --settings "$(bash scripts/lanes/profile-settings.sh {name})" '
                f'--mcp-config "$(bash scripts/lanes/profile-settings.sh {name} --mcp-config)" --strict-mcp-config')
    else:
        line = f'{CLI} --settings "$(bash scripts/lanes/profile-settings.sh {name})"'
    entries.append(entry(name, "launch", tools=tools, mcp=join(mcp), perm=perm, launch=line, source=LAUNCH))

def frontmatter(text):
    m = re.match(r"---\n(.*?)\n---\n", text, re.S)
    out = {}
    if m:
        for ln in m.group(1).split("\n"):
            k, sep, v = ln.partition(":")
            if sep and not k.startswith(" "):
                out[k.strip()] = v.strip()
    return out

agent_files = sorted(glob.glob(os.path.join(root, ".claude/agents/*.md")))
agent_files += sorted(glob.glob(os.path.join(root, "marketplace/plugins/*/agents/*.md")))
agent_tools = {}
for path in agent_files:
    rel = os.path.relpath(path, root).replace(os.sep, "/")
    with open(path, encoding="utf-8") as fh:
        fm = frontmatter(fh.read())
    name = fm.get("name") or os.path.basename(path)[:-3]
    parts = rel.split("/")
    ref = f"{parts[2]}:{name}" if parts[0] == "marketplace" else name
    tl = [t.strip() for t in fm.get("tools", "").split(",") if t.strip()]
    agent_tools[name] = set(tl)
    servers = sorted({re.sub(r"^mcp__(.+?)__[^_].*$", r"\1", t) for t in tl if t.startswith("mcp__")})
    tools = join(tl)
    if fm.get("disallowedTools"):
        tools += f"; deny: {fm['disallowedTools']}"
    entries.append(entry(name, "agent", model=fm.get("model", "-") or "-", effort=fm.get("effort", "-") or "-",
                         tools=tools, mcp=join(servers), perm=fm.get("permissionMode", "default"),
                         launch=f"claude --agent {ref}", source=rel))

rt = load(ROUTES) or {}
by_kind = {}
for row in rt.get("rows", []):
    for k in row.get("kinds", []):
        by_kind.setdefault(k, []).append(row)
for kind in sorted(by_kind):
    rows = by_kind[kind]
    def field(r, key):
        src = r.get("today", {}) if (r.get("pending") or {}).get(key) else r.get("proposed", {})
        return src.get(key)
    def uniq(key):
        seen = []
        for r in rows:
            v = field(r, key)
            if v is not None and str(v) not in seen:
                seen.append(str(v))
        return seen
    entries.append(entry(kind, "route", model=join(uniq("class")), effort=join(uniq("effort")),
                         tools=join(uniq("agent_type")), launch=f"node scripts/lanes/route.mjs ask --kind {kind}",
                         source=ROUTES))

agy = load(AGY) or {}
for name, p in (agy.get("profiles") or {}).items():
    p = p or {}
    mcp = list((p.get("mcpServers") or {}).keys()) + list(p.get("optionalMcpServers") or [])
    tools = f"fromProfiles: {join(p.get('fromProfiles', []))}"
    entries.append(entry(name, "antigravity", tools=tools, mcp=join(mcp),
                         launch=f"bash scripts/t3/antigravity-profiles.sh --apply --profile {name}", source=AGY))

entries.sort(key=lambda e: (KINDS.index(e["kind"]), e["name"]))
codex = load(CODEX) or {}

if problems:
    for p in problems:
        print(f"gen-profiles-catalog: {p}", file=sys.stderr)
    sys.exit(2)

if mode == "entries":
    print(json.dumps(entries, indent=1))
    sys.exit(0)

def cell(s):
    return str(s).replace("|", "\\|").replace("\n", " ")

def by(kind, name):
    return next((e for e in entries if e["kind"] == kind and e["name"] == name), None)

lines = [
    "# Profiles catalog", "",
    "Generated by `scripts/docs/gen-profiles-catalog.sh`; do not edit by hand. `--check` fails when this page is stale.",
    "Browse it with `bash scripts/lanes/profiles.sh list` and `bash scripts/lanes/profiles.sh show <name>`.", "",
    "Five sources, one row each:", "",
    "| kind | source |", "|---|---|",
    f"| install | `{INSTALL_GLOB}` |",
    f"| launch | `{LAUNCH}` |",
    "| agent | `.claude/agents/*.md`, `marketplace/plugins/*/agents/*.md` |",
    f"| route | `{ROUTES}` |",
    f"| antigravity | `{AGY}` |", "",
    "Harness matrix (which profile runs on Claude, Antigravity and Codex, and why): [profiles-matrix.md](profiles-matrix.md).", "",
    "A route's model column is its resolved class (leaf, standard, deep, top); several rows for one kind are listed in table order.", "",
    "| name | kind | model | effort | tools | MCP | permission mode | launch line |",
    "|---|---|---|---|---|---|---|---|",
]
for e in entries:
    lines.append("| " + " | ".join([cell(e["name"]), e["kind"], cell(e["model"]), cell(e["effort"]), cell(e["tools"]),
                                    cell(e["mcp"]), cell(e["permission_mode"]), "`" + cell(e["launch_line"]) + "`"]) + " |")

lines += ["", "## Near-duplicates (no pruning)", "",
          "Overlaps found in the sources above. Nothing is pruned or changed here; a later decision owns that.", ""]
workers = [e["name"] for e in entries if e["kind"] == "launch" and e["name"].startswith("worker-")]
wp = (launch.get("profiles") or {})
deny_sets = [set((wp.get(n) or {}).get("denyTools", [])) for n in workers]
shared = sorted(set.intersection(*deny_sets)) if deny_sets else []
lines.append(f"- `worker-*` launch profiles ({join(workers)}) share one deny list in `{LAUNCH}`: {join(shared)}.")
j, jr = agent_tools.get("judge"), agent_tools.get("judge-ro")
if j is not None and jr is not None:
    only_ro, only_j = sorted(jr - j), sorted(j - jr)
    pair = "- `judge` and `judge-ro` agents (`.claude/agents/judge.md`, `.claude/agents/judge-ro.md`)"
    if only_ro or only_j:
        lines.append(f"{pair} differ in tools only by: "
                     f"judge-ro adds {join(only_ro)}" + (f"; judge adds {join(only_j)}." if only_j else "."))
    else:
        lines.append(f"{pair} have the same tools.")
both = [n for n in ("design", "creative", "chief") if by("launch", n) and by("antigravity", n)]
lines.append(f"- {join('`' + n + '`' for n in both)} appear in both `{LAUNCH}` and `{AGY}`.")
agy_only = sorted(e["name"] for e in entries if e["kind"] == "antigravity" and not by("launch", e["name"]))
lines.append(f"- Antigravity-only (not in `{LAUNCH}`): {join('`' + n + '`' for n in agy_only)}.")
lines += ["", "## T3 provider instances and profile purposes", "",
          f"Built-in rows are literals in the generator; the rest read `purpose` and `uiProfile` from `{LAUNCH}`, `{AGY}` and `{CODEX}`.",
          "UI-only instances are for UI/UX and visual or creative work, not for Minerva specs, plans, critics or judges.", "",
          "| T3 instance | harness | profile | UI-only | purpose |", "|---|---|---|---|---|"]
t3_rows = [("claudeAgent", "Claude", "-", False, "Built-in Claude default (Artifact denied; prefer role-specific claudeAgent_<profile>)"),
           ("codex", "Codex", "-", False, "Built-in plain Codex default (code builds, Minerva specs/plans, critics & research)"),
           ("antigravity", "Antigravity", "-", False, "Built-in bare Antigravity login seed (use antigravity_worker for builds/Minerva/critics)")]
no_entry = []
for prefix, harness, registry in (("claudeAgent_", "Claude", launch), ("antigravity_", "Antigravity", agy), ("codex_", "Codex", codex)):
    for name, p in sorted((registry.get("profiles") or {}).items()):
        if p is None or p.get("t3Entry") is False:
            use = (p or {}).get("replacedBy")
            no_entry.append(f"`{prefix}{name}`" + (f" (use `{prefix}{use}`)" if use else ""))
            continue
        t3_rows.append((prefix + name, harness, name, p.get("uiProfile") is True, p.get("purpose") or "-"))
for ident, harness, name, ui, purpose in t3_rows:
    lines.append(f"| `{ident}` | {harness} | {cell(name)} | {'yes' if ui else 'no'} | {cell(purpose)} |")
if no_entry:
    lines += ["", f"Profiles with no T3 entry of their own: {', '.join(no_entry)}."]
text = "\n".join(lines) + "\n"

target = os.path.join(root, PAGE)
if mode == "check":
    try:
        with open(target, encoding="utf-8") as fh:
            cur = fh.read()
    except OSError:
        print(f"gen-profiles-catalog: {PAGE} is missing; run scripts/docs/gen-profiles-catalog.sh", file=sys.stderr)
        sys.exit(1)
    if cur != text:
        print(f"gen-profiles-catalog: {PAGE} is stale; run scripts/docs/gen-profiles-catalog.sh", file=sys.stderr)
        sys.exit(1)
    print(f"gen-profiles-catalog: {PAGE} is current")
    sys.exit(0)

os.makedirs(os.path.dirname(target), exist_ok=True)
with open(target, "w", encoding="utf-8") as fh:
    fh.write(text)
print(f"gen-profiles-catalog: wrote {PAGE} ({len(entries)} entries)")
PY
