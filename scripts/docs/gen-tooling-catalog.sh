#!/usr/bin/env bash
# selector: tree-scan
# Platform guard (posix-bash): POSIX bash 3.2+, python3.
#
# gen-tooling-catalog.sh [--check] [--root <dir>] — rebuild the generated blocks
# of docs/tooling-catalog.md from the files that define each tool. Everything
# outside a block is hand-written and is never touched. The generator only
# reads: manifests, the plugin registry, SKILL.md and command frontmatter,
# hooks.json, .claude/settings.json and script header comments. It runs no
# script and edits no source.
#
#   (default)  rewrite each generated block in <root>/docs/tooling-catalog.md
#   --check    write nothing; exit 1 when a block differs from what the sources
#              say, or a block marker is missing
#   --root     the tree to read and write (default: this checkout)
#
# A block sits between `<!-- BEGIN GENERATED <id> -->` and
# `<!-- END GENERATED <id> -->`; the first line inside it is a visible line
# naming the block's sources.
#
# Exit: 0 written or up to date; 1 stale block, missing marker, missing source
# or a source the generator cannot describe; 2 usage.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
mode='write'
while [ $# -gt 0 ]; do
    case "$1" in
        --check) mode=check; shift ;;
        --root) [ $# -ge 2 ] || { echo "gen-tooling-catalog: --root needs a directory" >&2; exit 2; }; root="$2"; shift 2 ;;
        *) echo "gen-tooling-catalog: unknown argument '$1'" >&2; exit 2 ;;
    esac
done
[ -d "$root" ] || { echo "gen-tooling-catalog: no such directory: $root" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "gen-tooling-catalog: python3 required" >&2; exit 2; }

python3 -I - "$root" "$mode" <<'PY'
import glob, json, os, re, sys, tempfile

root, mode = sys.argv[1], sys.argv[2]
DROPPED_RE = "scripts/handover/chief-kit/platform-dropped.re"
PAGE = "docs/tooling-catalog.md"
MARKETPLACE = "marketplace/.claude-plugin/marketplace.json"
PROFILES = "scripts/lanes/plugin-profiles.json"
UPSTREAMS = "scripts/plugin-upstreams.json"
SETTINGS = ".claude/settings.json"
GEN = "scripts/docs/gen-tooling-catalog.sh"
KIT_PROFILES = ["code", "code-ui"]

# Scripts whose header comment opens with a one-line purpose. A script whose
# header does not parse stays out of this list and is described by hand.
SCRIPTS = [
    "scripts/check-plugin-drift.sh",
    "scripts/gen-changelog.sh",
    "scripts/himmel-doctor.sh",
    "scripts/insights/session-analyzer.sh",
    "scripts/luna-upgrade-all.sh",
    "scripts/luna/qmd-reindex.sh",
    "scripts/telegram/dispatch-lane.sh",
    "scripts/upstreams/apply-drift-bump.sh",
    "scripts/ci/run-shell-tests.sh",
    "scripts/ci/tmp-sweep.sh",
    "scripts/ci/orphan-census.sh",
    "scripts/claude-codex",
    "scripts/codex/dispatch-codex-exec.sh",
    "scripts/handover/librarian-cadence.sh",
    "scripts/handover/librarian.sh",
    "scripts/luna/luna-index-hygiene.sh",
    "scripts/machine-setup/install-code-kit-clis.sh",
    "scripts/memory/audit-memory-capture.sh",
    "scripts/memory/memory-snapshot.sh",
    "scripts/upstreams/apply-tool-upgrade.sh",
    "scripts/upstreams/resync-fork.sh",
]

problems = []

def read_text(path):
    try:
        with open(os.path.join(root, path), encoding="utf-8") as fh:
            return fh.read()
    except OSError:
        problems.append(f"missing source {path}")
        return None

def load(path):
    text = read_text(path)
    if text is None:
        return None
    try:
        return json.loads(text)
    except ValueError as e:
        problems.append(f"unreadable source {path}: {e}")
        return None

def load_optional(path):
    try:
        with open(os.path.join(root, path), encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return None

def dropped_pattern():
    text = read_text(DROPPED_RE)
    lines = [l.strip() for l in (text or "").split("\n") if l.strip() and not l.startswith("#")]
    if text is not None and not lines:
        problems.append(f"{DROPPED_RE} holds no pattern")
    try:
        return re.compile(lines[0] if lines else "(?!)", re.I)
    except re.error as e:
        problems.append(f"unreadable source {DROPPED_RE}: {e}")
        return re.compile("(?!)")

DROPPED = dropped_pattern()

def cell(text):
    return " ".join(str(text).split()).replace("|", "\\|")

def code(text):
    return f"`{text}`"

def first_sentence(text):
    text = " ".join(str(text).split())
    m = re.search(r"(?<=[.!?])\s+(?=[A-Z/`\[(])", text)
    return text[:m.start()] if m else text

def src_line(sources):
    names = ", ".join(f"`{s}`" for s in sources)
    return f"_Generated from {names} by `{GEN}`. Edit those files, not this table._"

def table(header, rows):
    return [
        "| " + " | ".join(header) + " |",
        "|" + "|".join("-" * (len(h) + 2) for h in header) + "|",
    ] + rows

def frontmatter(text):
    m = re.match(r"---\n(.*?)\n---\n", text, re.S)
    fm = {}
    if not m:
        return fm
    last = None
    for line in m.group(1).split("\n"):
        if line[:1] in (" ", "\t") and last in ("name", "description", "argument-hint"):
            problems.append(f"frontmatter {last}: continues on a following line, which the generator does not read; write it on one line")
            continue
        k, sep, v = line.partition(":")
        if sep and re.match(r"^[A-Za-z_-]+$", k):
            last = k
            v = v.strip()
            if k in ("name", "description", "argument-hint") and v in ("", ">", "|", ">-", "|-", ">+", "|+"):
                problems.append(f"frontmatter {k}: is a multi-line value, which the generator does not read; write it on one line")
            elif len(v) >= 2 and v[0] == v[-1] == "'":
                v = v[1:-1].replace("''", "'")
            elif len(v) >= 2 and v[0] == v[-1] == '"':
                v = v[1:-1]
            fm[k] = v
    return fm

# ---- plugins -----------------------------------------------------------

def source_cell(entry):
    src = entry["source"]
    if isinstance(src, str):
        rel = os.path.normpath(os.path.join("marketplace", src))
        pj = load_optional(os.path.join(rel, ".claude-plugin", "plugin.json"))
        ver = pj.get("version") if pj else None
        return f"in this repo: {code(rel + '/')}" + (f", version {code(ver)}" if ver else "")
    if not src.get("url"):
        problems.append(f"marketplace entry {entry['name']} has no url source; the generator reads only url and git-subdir sources")
    repo = re.sub(r"^https://github\.com/|\.git$", "", src.get("url", ""))
    if src.get("sha"):
        pin = f"sha {code(src['sha'][:10])}"
    elif src.get("ref"):
        pin = f"tag {code(src['ref'])}"
    else:
        problems.append(f"marketplace entry {entry['name']} has no sha or ref pin")
        pin = "?"
    out = f"{code(repo)} {pin}"
    if src.get("path"):
        out += f", path {code(src['path'])}"
    return out

def block_plugins_himmel():
    mk = load(MARKETPLACE)
    reg = load(PROFILES)
    if mk is None or reg is None:
        return None
    catalog = reg.get("catalog", [])
    floor, base = set(reg.get("floor", [])), set(reg.get("base", []))
    profiles = reg.get("profiles", {})
    by_name = {}
    for cid in catalog:
        by_name.setdefault(cid.split("@")[0], []).append(cid)
    rows = []
    for entry in sorted(mk.get("plugins", []), key=lambda p: p["name"]):
        name = entry["name"]
        if not entry.get("description"):
            problems.append(f"marketplace entry {name} has no description")
            continue
        ids = [c for c in by_name.get(name, []) if c.endswith("@himmel")]
        if not ids:
            problems.append(f"marketplace entry {name} has no {name}@himmel id in the {PROFILES} catalog")
            continue
        cid = ids[0]
        if cid in floor:
            tier, prof = "ALWAYS (floor)", "all"
        elif cid in base:
            dropped = sorted(n for n, s in profiles.items() if s and cid in (s.get("drop") or []) + (s.get("nativeDrop") or []))
            tier = "ALWAYS (base)" + (f", dropped in {', '.join(code(d) for d in dropped)}" if dropped else "")
            prof = "all"
        else:
            tier = "ON-DEMAND"
            enabled = sorted(n for n, s in profiles.items() if s and cid in (s.get("enable") or []))
            prof = ", ".join(code(p) for p in enabled) if enabled else "none"
        desc = re.sub(r"^\[[^\]]*\]\s*", "", entry["description"]) or entry["description"]
        rows.append(f"| {code(name)} | {cell(first_sentence(desc))} | {cell(source_cell(entry))} | {cell(tier)} | {prof} |")
    return [src_line([MARKETPLACE, PROFILES]) + " The description is the manifest's first sentence; the full text is in the manifest.", ""] + table(
        ["Plugin", "What it does", "Source and pin", "Tier", "Enabled in profile"], rows)

def block_plugins_dormant():
    up = load(UPSTREAMS)
    if up is None:
        return None
    rows = []
    for name in sorted(k for k, v in up.items() if isinstance(v, dict) and v.get("standalone")):
        v = up[name]
        for key in ("upstream_repo", "track", "ref"):
            if not v.get(key):
                problems.append(f"{UPSTREAMS} entry {name} has no {key}")
        track = f"release {code(v.get('synced_base', '?'))}" if v.get("track") == "release" else "HEAD"
        rows.append(f"| {code(name)} | {code(v.get('upstream_repo', '?'))} | {track} | {code(str(v.get('ref', '?'))[:10])} |")
    return [src_line([UPSTREAMS]), ""] + table(["Plugin", "Upstream", "Tracks", "Refreshed target pin"], rows)

# ---- permissions -------------------------------------------------------

def block_permissions():
    s = load(SETTINGS)
    if s is None:
        return None
    perms = s.get("permissions", {})
    allow = perms.get("allow", [])
    deny = [e for e in perms.get("deny", []) if not DROPPED.search(e)]
    if not deny:
        problems.append(f"{SETTINGS} has no permissions.deny")
        return None
    return [
        src_line([SETTINGS]),
        "",
        f"`permissions.deny` ({len(deny)} entries, always blocked; entries for platforms himmel no longer supports are left out):",
        "",
        "```text",
    ] + list(deny) + [
        "```",
        "",
        f"`permissions.allow` has {len(allow)} entries; read them in `{SETTINGS}`.",
    ]

# ---- plugin skills, commands, hooks ------------------------------------

def plugin_files(plugin, pattern):
    return sorted(glob.glob(os.path.join(root, "marketplace/plugins", plugin, pattern)))

def block_skills(plugin):
    rows = []
    for path in plugin_files(plugin, "skills/*/SKILL.md"):
        rel = os.path.relpath(path, root)
        fm = frontmatter(open(path, encoding="utf-8").read())
        desc = fm.get("description")
        if not desc:
            problems.append(f"no frontmatter description: in {rel}")
            continue
        name = fm.get("name") or os.path.basename(os.path.dirname(path))
        rows.append(f"| {code(plugin + ':' + name)} | {cell(desc)} |")
    if not rows:
        problems.append(f"no skills found for plugin {plugin}")
        return None
    return [src_line([f"marketplace/plugins/{plugin}/skills/*/SKILL.md"]), ""] + table(["Skill", "What it does"], rows)

def block_commands(plugin):
    rows = []
    for path in plugin_files(plugin, "commands/*.md"):
        rel = os.path.relpath(path, root)
        fm = frontmatter(open(path, encoding="utf-8").read())
        desc = fm.get("description")
        if not desc:
            problems.append(f"no frontmatter description: in {rel}")
            continue
        name = os.path.basename(path)[:-3]
        hint = fm.get("argument-hint", "")
        rows.append(f"| {code('/' + name)} | {cell(code(hint.replace(chr(96), chr(39)))) if hint else ''} | {cell(desc)} |")
    if not rows:
        problems.append(f"no commands found for plugin {plugin}")
        return None
    return [src_line([f"marketplace/plugins/{plugin}/commands/*.md"]), ""] + table(["Command", "Arguments", "What it does"], rows)

def block_hooks(plugin):
    path = f"marketplace/plugins/{plugin}/hooks/hooks.json"
    data = load(path)
    if data is None:
        return None
    rows = []
    for event, groups in data.get("hooks", {}).items():
        for group in groups:
            matcher = "|".join(a for a in group.get("matcher", "(all)").split("|") if not DROPPED.search(a))
            for h in group.get("hooks", []):
                cmd = h.get("command", "")
                found = [(base, p) for base, p in re.findall(r"(\$CLAUDE_PROJECT_DIR|\$\{CLAUDE_PLUGIN_ROOT\})/([\w./-]+\.(?:sh|js))", cmd)
                         if os.path.basename(p) not in ("run-node.sh", "run-hook-with-bash.js")]
                if not found:
                    problems.append(f"{path}: no hook script in command for {event} {matcher}")
                    continue
                cond = []
                m = re.search(r'--fail-closed-when\s+"([^"]+)"', cmd)
                if m:
                    cond.append(f"fail-closed when {code(m.group(1))}")
                if "--optional" in cmd:
                    cond.append("optional")
                for base, p in found:
                    where = f"marketplace/plugins/{plugin}/{p}" if "PLUGIN_ROOT" in base else p
                    rows.append(f"| {event} | {cell(code(matcher))} | {code(where)} | {cell(', '.join(cond))} |")
    if not rows:
        problems.append(f"{path} lists no hooks")
        return None
    return [src_line([path]), ""] + table(["Event", "Matcher", "Script", "Mode"], rows)

# ---- kit profiles ------------------------------------------------------

def block_kits():
    reg = load(PROFILES)
    if reg is None:
        return None
    rows = []
    for name in KIT_PROFILES:
        spec = reg.get("profiles", {}).get(name)
        if not spec or not spec.get("enable"):
            problems.append(f"{PROFILES} has no profile {name} with members")
            continue
        members = ", ".join(code(m) for m in spec["enable"])
        rows.append(f"| {code(name)} | {members} | {cell(spec.get('_comment', ''))} |")
    return [src_line([PROFILES]), ""] + table(["Profile", "Members", "Notes (the registry's own comment)"], rows)

# ---- script headers ----------------------------------------------------

def header(path):
    text = read_text(path)
    if text is None:
        return None
    lines = text.split("\n")
    i = 1 if lines and lines[0].startswith("#!") else 0
    hdr = []
    while i < len(lines) and lines[i].startswith("#"):
        hdr.append(re.sub(r"^#\s?", "", lines[i]).rstrip())
        i += 1
    hdr = [h for h in hdr if not re.match(r"(selector:|Platform guard|shellcheck |billed-exempt:)", h)]
    paras, cur = [], []
    for h in hdr:
        if h.strip():
            cur.append(h.strip())
        elif cur:
            paras.append(" ".join(cur))
            cur = []
    if cur:
        paras.append(" ".join(cur))
    if not paras:
        problems.append(f"no header comment in {path}")
        return None
    purpose = first_sentence(re.sub(r"^[\w./-]+\s+[—-]+\s+", "", paras[0]))
    return purpose[:1].upper() + purpose[1:]

def block_scripts():
    rows = []
    for path in SCRIPTS:
        purpose = header(path)
        if purpose is None:
            continue
        rows.append(f"| {code(path)} | {cell(purpose)} |")
    return [f"_Generated from the header comment of each script named in the table by `{GEN}`. Edit those scripts, not this table; run a script with `--help` for its flags._", ""] + table(
        ["Script", "What it does (first sentence of its header)"], rows)

BLOCKS = [
    ("plugins-himmel", block_plugins_himmel),
    ("plugins-dormant", block_plugins_dormant),
    ("permissions", block_permissions),
    ("skills-obsidian-triage", lambda: block_skills("obsidian-triage")),
    ("skills-himmel-ops", lambda: block_skills("himmel-ops")),
    ("commands-himmel-ops", lambda: block_commands("himmel-ops")),
    ("hooks-himmel-ops", lambda: block_hooks("himmel-ops")),
    ("kit-profiles", block_kits),
    ("script-headers", block_scripts),
]

target = os.path.join(root, PAGE)
try:
    with open(target, encoding="utf-8") as fh:
        page = fh.read()
except OSError:
    print(f"gen-tooling-catalog: missing {PAGE}", file=sys.stderr)
    sys.exit(1)

for bid, build in BLOCKS:
    begin, end = f"<!-- BEGIN GENERATED {bid} -->", f"<!-- END GENERATED {bid} -->"
    if page.count(begin) != 1 or page.count(end) != 1 or page.index(begin) > page.index(end):
        problems.append(f"{PAGE} needs exactly one '{begin}' followed by '{end}'")
        continue
    inner = page[page.index(begin) + len(begin):page.index(end)]
    if "<!-- BEGIN GENERATED" in inner or "<!-- END GENERATED" in inner:
        problems.append(f"{PAGE}: another generated block is nested inside '{begin}'")
        continue
    body = build()
    if body is None:
        continue
    head, rest = page.split(begin, 1)
    _, tail = rest.split(end, 1)
    page = head + begin + "\n" + "\n".join(body) + "\n" + end + tail

if not problems:
    named = set()
    for m in re.finditer(r"(?:(?<![\w./}$-])|(?<=\.\./))((?:\./)?scripts/[\w./-]+)([*?{<\[$]?)", page):
        if not m.group(2):
            named.add(m.group(1).rstrip(".,"))
    for path in sorted(named):
        if not os.path.exists(os.path.join(root, path)):
            problems.append(f"{PAGE} names {path}, which does not exist")

if problems:
    for p in problems:
        print(f"gen-tooling-catalog: {p}", file=sys.stderr)
    sys.exit(1)

if mode == "check":
    with open(target, encoding="utf-8") as fh:
        committed = fh.read()
    if committed != page:
        print(f"gen-tooling-catalog: {PAGE} is stale; run bash scripts/docs/gen-tooling-catalog.sh", file=sys.stderr)
        sys.exit(1)
    sys.exit(0)
if os.path.islink(target):
    print(f"gen-tooling-catalog: {PAGE} is a symlink; refusing to write through it", file=sys.stderr)
    sys.exit(1)
fd, tmp = tempfile.mkstemp(prefix=".tooling-catalog.", dir=os.path.dirname(target))
try:
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write(page)
    os.chmod(tmp, os.stat(target).st_mode & 0o7777)
    os.replace(tmp, target)
except BaseException:
    if os.path.exists(tmp):
        os.unlink(tmp)
    raise
print(f"gen-tooling-catalog: wrote {PAGE}")
PY
