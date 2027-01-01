#!/usr/bin/env bash
# Drift guard for docs/guide/how-a-change-ships.html (the Workflow page) against the ship-loop code it describes.
# selector: names _new-worktree.sh check-commit-msg.sh check-worktree-isolation.sh wire-pretooluse-hooks.sh
# selector: names review-merge-gate.sh AGENTS.md pr-check.md check-ci.sh chief.sh check-no-force-push.sh SKILL.md
# selector: names next-dispatchable.sh block-unresolved-cr-merge.sh
# Platform guard (posix-bash): POSIX bash 3.2+, python3, git.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "${1:-$HERE/../..}" && pwd)"
DATA_REL="docs/guide/how-a-change-ships/graph.json"
PAGE_REL="docs/guide/how-a-change-ships.html"

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       /'; }

command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 required" >&2; exit 1; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/workflow-page-drift.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT

check() {
  python3 -I - "$1" "$2" "$DATA_REL" "${3:-$2/$PAGE_REL}" "$ROOT" <<'PY' || echo "checker crashed"
import html, json, os, re, subprocess, sys

case, root, data_rel, page_path, real_root = sys.argv[1:6]
out = []

def read(rel):
    p = os.path.join(root, rel)
    return open(p, encoding="utf-8", errors="replace").read() if os.path.isfile(p) else None

raw = open(page_path, encoding="utf-8").read()
main = raw[raw.find("<main"):raw.find("</main>")]
INLINE = r"</?(?:a|abbr|b|code|em|i|kbd|small|strong|sub|sup)\b[^>]*>"
text = re.sub(INLINE, "", main)
text = re.sub(r"<[^>]+>", " ", text)
text = re.sub(r"\s+", " ", html.unescape(text)).strip()
codes = [re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", "", c))).strip()
         for c in re.findall(r"<code>(.*?)</code>", main, flags=re.S)]

if case == "names":
    tree = set()
    for top in ("scripts", ".claude", "marketplace"):
        for d, _, files in os.walk(os.path.join(root, top)):
            tree.update(files)
    for c in sorted(set(codes)):
        if re.fullmatch(r"[\w.-]+\.(sh|js|mjs|ts|py)", c) and c not in tree:
            out.append("page names script %s, which is not in the tree" % c)
        m = re.fullmatch(r"/([a-z][\w-]*)", c)
        if m:
            n = m.group(1)
            plugins = os.path.join(root, "marketplace/plugins")
            homes = [".claude"] + ["marketplace/plugins/" + p for p in (os.listdir(plugins) if os.path.isdir(plugins) else [])]
            if not any(os.path.isfile(os.path.join(root, h, "commands", n + ".md"))
                       or os.path.isfile(os.path.join(root, h, "skills", n, "SKILL.md")) for h in homes):
                out.append("page names command /%s, which no command or skill file defines" % n)

if case == "flags":
    def in_code(token):
        r = subprocess.run(["git", "-C", real_root, "grep", "-qF", "-e", token, "--",
                            "scripts", "marketplace", ".claude",
                            ":(exclude,glob)**/test-*", ":(exclude,glob)**/tests/**"],
                           capture_output=True)
        return r.returncode == 0
    for c in sorted(set(codes)):
        m = re.fullmatch(r"([A-Z][A-Z0-9]*_[A-Z0-9_]+)(=\S*)?", c) or \
            re.fullmatch(r"([A-Z][A-Z0-9]*_[A-Z0-9_]+)=\S+ claude", c)
        if m and not in_code(m.group(1)):
            out.append("page names switch %s, which no script reads" % m.group(1))
    ci = read("scripts/check-ci.sh") or ""
    documented = set(re.findall(r"^#\s+(\d+) — ", ci, flags=re.M))
    for grp in re.findall(r"\(exit ([\d or,]+)\)", text):
        for n in re.findall(r"\d+", grp):
            if n not in documented:
                out.append("page names check-ci exit %s, which check-ci.sh does not document" % n)

if case == "order":
    data = json.loads(read(data_rel))
    # (node, chain title): the chains the page shows as a sequence.
    ORDERED = {("build", "Starting the worktree"), ("build", "Committing"), ("plan", "Starting a worker")}
    for n in data["nodes"]:
        for c in n["chains"]:
            if (n["id"], c["title"]) not in ORDERED:
                continue
            seen = {}
            for r in c["rows"]:
                s = r.get("source")
                if not s:
                    continue
                body = read(s["file"]) or ""
                lines = [i for i, l in enumerate(body.split("\n"), 1) if s["text"] in l]
                if not lines:
                    out.append("node %s row %s: cited string gone from %s" % (n["id"], r["k"], s["file"]))
                    continue
                prev = seen.get(s["file"])
                if prev and lines[0] < prev[1]:
                    out.append("node %s chain '%s': row %s comes after row %s on the page, but %s checks it first (line %d before %d)"
                               % (n["id"], c["title"], r["k"], prev[0], s["file"], lines[0], prev[1]))
                seen[s["file"]] = (r["k"], lines[0])

# Each fact: the code lines that make it true, what the page must say, and the
# wording it must not use. A missing code line means the code moved on: re-check
# the page row and update the fact with it.
FACTS = [
    ("hooks run side by side in an install", "scripts/lib/wire-pretooluse-hooks.sh",
     ["each as its own matcher stanza", "stanza: { matcher: $e.matcher"],
     ["Each hook that matches the tool sees the call; any one that says no stops it"],
     ["run in order", "the first one that says no", "Every hook sees the call", "Every hook checks the call"]),
    ("worktree: ceiling, then merged PR", "scripts/_new-worktree.sh",
     ["(feat|fix|chore|docs|refactor|test)/", 'worktree-ceiling.sh" check',
      "uniqueness-vs-merged-PR check skipped (forge unreachable)",
      'BASE_REF="origin/$DEFAULT_BRANCH"'],
     ["(feat, fix, chore, docs, refactor, test)", "Skipped with a warning when the forge cannot be reached",
      "from origin/<default branch>, or your local default branch when there is no remote"],
     []),
    ("an unreadable reviewer holds only in an armed clone", "scripts/lib/review-merge-gate.sh",
     ["- failing open\" >&2; }", "this clone is armed, so a reviewer that cannot be read holds"],
     ["Only a recorded review or a list of reviewers it cannot read lets the merge through with a warning, and in a clone armed with the CodeRabbit app that holds the merge as well, unless the reviewer is optional"],
     ["but a required reviewer it cannot read holds the merge", "does a required reviewer it cannot read hold the merge"]),
    ("a failed read of the pull request, CI or threads refuses", "scripts/hooks/block-unresolved-cr-merge.sh",
     ["a failed read must not read as an allow", "checkless PR|critics config unreadable|a reviewer read failed"],
     ["When it cannot read the pull request, CI or CodeRabbit's threads, it refuses too"],
     ["a failed read lets the merge through"]),
    ("Himmel's own changes: reader and judge side by side, then the pull request", "AGENTS.md",
     ["Start two sub-agents of your own, side by side", "Push, open the pull request"],
     ["both start side by side, before the pull request opens", "then the pull request opens, and GitHub runs the required checks and merges"],
     []),
    ("reader and judge answer on the same commit", ".claude/commands/pr-check.md",
     ["Continue until both answer `none` on the same HEAD."],
     ["Both reviewers report no findings on the same commit?", "nothing refuses a pull request that had none"],
     ["Three full rounds", "review-owed"]),
    ("one chief per page", "scripts/handover/chief/chief.sh",
     ["refusing second chief on"],
     ["Is another chief already running on that page?"],
     ["turn or cache budget"]),
    ("GitHub merges Himmel's own changes", "AGENTS.md",
     ["gh pr merge --squash --auto"],
     ["GitHub merges once its required checks are green"],
     ["needs a signed approval", "the GO", "ready-check"]),
    ("a change to the guards does not merge from a session", "scripts/hooks/block-unresolved-cr-merge.sh",
     ["4. CI trust-path gate: for EVERY session"],
     ["Does the change touch a file that guards your project"],
     []),
    ("force push: refused to main, warned elsewhere", "scripts/hooks/check-no-force-push.sh",
     ["Force-push to 'main' is not allowed.", "proceeding with force-push warnings"],
     ["To another branch it goes through with a warning"],
     []),
]

if case == "facts":
    for name, rel, code_has, page_has, page_not in FACTS:
        body = read(rel)
        if body is None:
            out.append("%s: %s is gone" % (name, rel))
            continue
        for s in code_has:
            if s not in body:
                out.append("%s: %s no longer says: %s" % (name, rel, s))
        for s in page_has:
            if s not in text:
                out.append("%s: the page does not say: %s" % (name, s))
        for s in page_not:
            if s in text:
                out.append("%s: the page still says: %s" % (name, s))

for line in out:
    print(line)
PY
}

run_case() {
  local name=$1 r
  r=$(check "$2" "$ROOT")
  if [ -z "$r" ]; then ok "$name"; else bad "$name" "$r"; fi
}

run_case "1. NAMES: every script and command the page names exists" names
run_case "2. FLAGS: every switch and exit code the page names is in the code" flags
run_case "3. ORDER: chains the page shows in order follow the code's order" order
run_case "4. FACTS: every stated behaviour matches the code" facts

C="$TMP/copy"
copy_ok=1
for f in $DATA_REL $PAGE_REL scripts/_new-worktree.sh scripts/handover/chief/chief.sh \
    scripts/hooks/check-commit-msg.sh scripts/hooks/check-worktree-isolation.sh \
    scripts/handover/chief-kit/next-dispatchable.sh; do
  mkdir -p "$C/$(dirname "$f")" && cp "$ROOT/$f" "$C/$f" 2>/dev/null || copy_ok=0
done
mut() { python3 -I -c 'import sys; p,a,b=sys.argv[1:4]; s=open(p,encoding="utf-8").read(); open(p,"w",encoding="utf-8").write(s.replace(a,b,1))' "$@"; }
if [ "$copy_ok" -ne 1 ]; then
  bad "5. CONTROL: temp copy" "could not copy the page, data file or cited files into $C"
else
  cp "$C/$PAGE_REL" "$TMP/page.html"
  mut "$TMP/page.html" "<code>feat/login</code>" "<code>new-worktree-gate.sh</code>"
  r=$(check names "$ROOT" "$TMP/page.html")
  if grep -qF "page names script new-worktree-gate.sh" <<< "$r"; then ok "5a. CONTROL: a script the tree lacks fails case 1"; else bad "5a. CONTROL: a script the tree lacks fails case 1" "got: ${r:-nothing}"; fi

  base=$(check order "$C")
  if [ -n "$base" ]; then
    bad "5b. CONTROL: the unchanged copy passes case 3" "$base"
  else
    python3 -I -c 'import sys
p=sys.argv[1]; s=open(p,encoding="utf-8").read().split("\n")
i=next(i for i,l in enumerate(s) if "then wt_ceiling_check; fi" in l)
moved=s.pop(i); s.append(moved); open(p,"w",encoding="utf-8").write("\n".join(s))' "$C/scripts/_new-worktree.sh"
    r=$(check order "$C")
    if grep -qF "row merged comes after row ceiling" <<< "$r"; then ok "5b. CONTROL: the ceiling check moved after the merged-PR check fails case 3"; else bad "5b. CONTROL: the ceiling check moved after the merged-PR check fails case 3" "got: ${r:-nothing}"; fi
  fi

  mut "$C/scripts/handover/chief/chief.sh" 'refusing second chief on' 'starting a second chief on'
  r=$(check facts "$C")
  if grep -qF "one chief per page: scripts/handover/chief/chief.sh no longer says" <<< "$r"; then ok "5c. CONTROL: a chief start that takes a second chief fails case 4"; else bad "5c. CONTROL: a chief start that takes a second chief fails case 4" "got: ${r:-nothing}"; fi
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
