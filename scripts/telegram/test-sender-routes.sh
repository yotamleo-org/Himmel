#!/usr/bin/env bash
# selector: tree-scan
# test-sender-routes.sh — no sender names a chat or cuts message text: every line goes through chief-route.ts reply --kind <k>, which picks the chat and splits long lines.
# shellcheck disable=SC2016  # the fixtures are literal single-quoted shell lines
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/sender-routes.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAILN=0
pass() { PASS=$((PASS + 1)); echo "ok - $1"; }
fail() { FAILN=$((FAILN + 1)); echo "not ok - $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/    /'; return 0; }

cat > "$T/lint.py" <<'PY'
import os, re, subprocess, sys

repo, overlay, only = sys.argv[1], (sys.argv[2] if len(sys.argv) > 2 and sys.argv[2] else None), (sys.argv[3] if len(sys.argv) > 3 else "")
CHAT_READERS = {
    "scripts/himmelctl/lib/config-keys.json",
    "scripts/himmelctl/lib/secrets-manifest.json",
    "scripts/lib/load-dotenv.sh",
    "scripts/himmel-doctor.sh",
    "scripts/hooks/telegram-notification.sh",
    "scripts/hooks/telegram-session-end.sh",
    "scripts/telegram/session-status.ts",
    "scripts/observability/provisioning/alerting/contact-points.yaml",
}
CHAT_READER_DIRS = ("scripts/setup/",)
DECLARED = {"scripts/lib/config-audit.sh": re.compile(r'(?<![A-Za-z0-9_])RETIRED = "TELEGRAM_GROUP_CHAT_ID"')}
CHAT = re.compile(r"(?<![A-Za-z0-9_])TELEGRAM_(?:GROUP_)?CHAT_ID(?![A-Za-z0-9_])")
SEND = re.compile(r"""chief-route\.ts["']?\s+(?:reply|receipt)\b|(?<![A-Za-z0-9_])_mba_send\s|(?<![A-Za-z0-9_])critic_loud_alert\s|session-status\.ts""")
MSG = r"_?(?:[A-Za-z0-9]+_)*(?:msg|message|text|notify|body|summary|title)"
CUTS = [
    re.compile(r"\$\{(" + MSG + r"):0:[^}]+\}"),
    re.compile(r"(?<![A-Za-z0-9_])(" + MSG + r")=.*(?:\bcut\s+-c|\bhead\s+-c)"),
    re.compile(r"\$\{?(" + MSG + r")\}?\"?\s*\|.*(?:\bcut\s+-c|\bhead\s+-c)"),
    re.compile(r"(?<![A-Za-z0-9_])(" + MSG + r")\+?=.*…"),
]

files = subprocess.run(["git", "-C", repo, "ls-files", "scripts"], capture_output=True, text=True)
if files.returncode != 0 or not files.stdout.strip():
    print("LINT: git ls-files listed no file")
    sys.exit(1)
rels = set(files.stdout.split())
if overlay:
    for top, _, names in os.walk(overlay):
        rels.update(os.path.relpath(os.path.join(top, n), overlay) for n in names)

def find(rel):
    for base in (overlay, repo):
        if base and os.path.isfile(os.path.join(base, rel)):
            return os.path.join(base, rel)
    return None

errs = []
for rel in sorted(rels):
    base = os.path.basename(rel)
    if base.startswith(("test-", "testlib")) or ".test." in base or "/tests/" in "/" + rel or "/fixtures/" in "/" + rel or "/testdata/" in "/" + rel:
        continue
    if rel.endswith((".md", ".html", ".txt", ".jsonl")):
        continue
    p = find(rel)
    if p is None:
        continue
    try:
        text = open(p, encoding="utf-8").read()
    except (UnicodeDecodeError, OSError):
        continue
    code = [(i + 1, l) for i, l in enumerate(text.replace("\\\n", " ").split("\n")) if not l.lstrip().startswith(("#", "//"))]
    if only in ("", "chat-ids") and rel not in CHAT_READERS and not rel.startswith(CHAT_READER_DIRS):
        for n, l in code:
            if CHAT.search(DECLARED[rel].sub("", l) if rel in DECLARED else l):
                errs.append("LINT chat-ids: %s:%d reads a chat id to send: %s" % (rel, n, l.strip()[:120]))
    shell = rel.endswith((".sh", ".bash")) or ("." not in base and text.startswith("#!") and "sh" in text.split("\n", 1)[0])
    if only in ("", "cutters") and shell and any(SEND.search(l) for _, l in code):
        for n, l in code:
            for rx in CUTS:
                if rx.search(l):
                    errs.append("LINT cutters: %s:%d cuts message text: %s" % (rel, n, l.strip()[:120]))
                    break
print("\n".join(errs))
sys.exit(1 if errs else 0)
PY

clean() { local out; if out="$(python3 -I "$T/lint.py" "$REPO" "${2:-}" "${3:-}" 2>&1)"; then pass "$1"; else fail "$1" "$out"; fi; }
dirty() {
    local name="$1" want="$2" out
    if out="$(python3 -I "$T/lint.py" "$REPO" "$3" "${4:-}" 2>&1)"; then fail "$name (the lint passed)"
    elif [[ "$out" == *"$want"* ]]; then pass "$name"
    else fail "$name (wrong reason)" "$out"; fi
}
overlay() { rm -rf "$T/ov"; mkdir -p "$T/ov/$(dirname "$1")"; printf '%s\n' "$2" > "$T/ov/$1"; }

clean "no sender under scripts/ reads TELEGRAM_GROUP_CHAT_ID or TELEGRAM_CHAT_ID" "" chat-ids
clean "no shell sender cuts its message text" "" cutters

overlay scripts/x/sender.sh '#!/usr/bin/env bash
curl --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" https://api.telegram.org/x'
dirty "a sender that curls TELEGRAM_CHAT_ID fails the lint" "LINT chat-ids: scripts/x/sender.sh:2" "$T/ov" chat-ids
overlay scripts/x/sender.ts 'const chat = process.env.TELEGRAM_GROUP_CHAT_ID;'
dirty "a TypeScript sender that reads TELEGRAM_GROUP_CHAT_ID fails the lint" "LINT chat-ids: scripts/x/sender.ts:1" "$T/ov" chat-ids
overlay scripts/x/sender.sh "$(printf '%s\n%s\n%s' '#!/usr/bin/env bash' '# TELEGRAM_CHAT_ID is only named in a comment' 'echo "${GRAFANA_TELEGRAM_CHAT_ID:-}"')"
clean "a comment and a longer key name that ends the same way pass" "$T/ov" chat-ids
overlay scripts/lib/load-dotenv.sh '#!/usr/bin/env bash
case "$k" in TELEGRAM_CHAT_ID) return 0 ;; esac'
clean "an allow-listed config reader passes" "$T/ov" chat-ids
overlay scripts/x/sender.test.ts 'const chat = process.env.TELEGRAM_CHAT_ID;'
clean "a test file is not a sender" "$T/ov" chat-ids
overlay scripts/lib/config-audit.sh 'const RETIRED = "TELEGRAM_GROUP_CHAT_ID";'
clean "the watcher may declare the retired key name" "$T/ov" chat-ids
for line in 'chat="${TELEGRAM_CHAT_ID}"' 'const c = E.TELEGRAM_GROUP_CHAT_ID;' 'const RETIRED = "TELEGRAM_GROUP_CHAT_ID", c = E.TELEGRAM_GROUP_CHAT_ID;' 'const RETIRED = "TELEGRAM_GROUP_CHAT_ID"; chat="$TELEGRAM_CHAT_ID"' 'const NOT_RETIRED = "TELEGRAM_GROUP_CHAT_ID";'; do
    overlay scripts/lib/config-audit.sh "$line"
    dirty "the watcher with: $line fails the lint" "LINT chat-ids: scripts/lib/config-audit.sh:1" "$T/ov" chat-ids
done
overlay scripts/x/sender.ts 'const RETIRED = "TELEGRAM_GROUP_CHAT_ID";'
dirty "the same declaration in another file fails the lint" "LINT chat-ids: scripts/x/sender.ts:1" "$T/ov" chat-ids

for line in 'msg="${msg:0:400}"' 'text="$(printf %s "$raw" | cut -c1-200)"' 'printf %s "$msg" | head -c 300' '_fca_msg="${_fca_msg:0:$max}"' 'msg+="…"'; do
    overlay scripts/x/sender.sh "#!/usr/bin/env bash
$line
_mba_send \"\$chat\" \"\$msg\" merge-blocked"
    dirty "a shell sender with: $line fails the lint" "LINT cutters: scripts/x/sender.sh:2" "$T/ov" cutters
done
overlay scripts/x/sender.sh '#!/usr/bin/env bash
short="${head:0:12}"
key="$(printf %s "$id" | sha256sum | cut -c1-16)"
_mba_send "$chat" "MERGE-BLOCKED @$short" merge-blocked'
clean "a cut head sha or hash in a sender is not message text" "$T/ov" cutters
overlay scripts/x/other.sh '#!/usr/bin/env bash
msg="${msg:0:400}"
echo "$msg"'
clean "a script that sends nothing may cut what it prints" "$T/ov" cutters
overlay scripts/x/sender.sh '#!/usr/bin/env bash
msg="${msg:0:400}"
bun "$d/chief-route.ts" reply --kind merge-blocked "$chat" "$msg"'
dirty "a direct chief-route.ts reply sender that cuts fails the lint" "LINT cutters: scripts/x/sender.sh:2" "$T/ov" cutters

mkdir -p "$T/not-a-repo"
if out="$(python3 -I "$T/lint.py" "$T/not-a-repo" "" "" 2>&1)"; then fail "a file listing git cannot give fails the scan (the lint passed)"
elif [[ "$out" == *"git ls-files listed no file"* ]]; then pass "a file listing git cannot give fails the scan"
else fail "a file listing git cannot give fails the scan (wrong reason)" "$out"; fi

echo "1..$((PASS + FAILN)) pass=$PASS fail=$FAILN"
[ "$FAILN" -eq 0 ]
