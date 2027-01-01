#!/usr/bin/env bash
# Suite for the designed guide pages under docs/guide/.
# Platform guard (posix-bash): POSIX bash 3.2+ plus grep/sed/jq/python3.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
REGISTRY="$ROOT/scripts/himmelctl/lib/cadence-registry.json"

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

command -v jq >/dev/null 2>&1 || { echo "FAIL: jq required" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 required" >&2; exit 1; }

strip_comments() {
  python3 -I -c 'import re,sys; sys.stdout.write(re.sub(r"<!--.*?-->", "", open(sys.argv[1], encoding="utf-8").read(), flags=re.S))' "$1"
}

check_parse() {
  python3 -I - "$1" <<'PY'
import sys
from html.parser import HTMLParser
VOID = {"area","base","br","col","embed","hr","img","input","link","meta","source","track","wbr"}
class P(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.stack, self.err = [], None
    def handle_starttag(self, tag, attrs):
        if tag not in VOID:
            self.stack.append((tag, self.getpos()[0]))
    def handle_startendtag(self, tag, attrs):
        pass
    def handle_endtag(self, tag):
        if tag in VOID or self.err:
            return
        if not self.stack or self.stack[-1][0] != tag:
            want = self.stack[-1] if self.stack else ("nothing", 0)
            self.err = "line %d: </%s> closes <%s> from line %d" % (self.getpos()[0], tag, want[0], want[1])
            return
        self.stack.pop()
p = P()
p.feed(open(sys.argv[1], encoding="utf-8").read())
p.close()
if p.err:
    print(p.err); sys.exit(1)
if p.stack:
    print("unclosed <%s> from line %d" % p.stack[-1]); sys.exit(1)
PY
}

key_known() {
  local key="$1" f
  for f in "$ROOT/docs/internals/config-layers.md" "$ROOT/docs/configuration.md" "$ROOT/.env.example"; do
    [ -f "$f" ] && grep -q -w -F -- "$key" "$f" && return 0
  done
  grep -r -q -w -F --exclude=test-site-guides.sh -- "$key" "$ROOT/scripts" 2>/dev/null
}

page_keys() {
  local text
  text="$(strip_comments "$1")"
  {
    printf '%s\n' "$text" | grep -o -E '\b[A-Z][A-Z0-9]*(_[A-Z0-9]+)+\b'
    printf '%s\n' "$text" | grep -o -E 'data-key="[^"]+"' | sed -E 's/^data-key="//; s/"$//'
  } | sort -u
}

unknown_keys() {
  local k out=""
  while IFS= read -r k; do
    [ -n "$k" ] || continue
    key_known "$k" || out="$out $k"
  done < <(page_keys "$1")
  printf '%s' "$out"
}

link_ok() {
  local ref="${2%%#*}" file
  case "$ref" in
    *.md) return 1 ;;
    */)
      file="$1/${ref%/}.md"
      [ -f "$file" ] || file="$1/${ref}README.md"
      [ -f "$file" ] || return 1
      file="$(cd "$(dirname "$file")" && pwd)/${file##*/}"
      grep -qxF -- "${file#"$ROOT/docs/"}" "$ROOT/site/allowlist.txt" ;;
    *) [ -e "$1/$ref" ] ;;
  esac
}

BIN="$ROOT/scripts/himmelctl/bin.js"
TRAIL="$ROOT/docs/adoption-trail.html"
TRAIL_DATA="$ROOT/site/src/trail/levels.json"
KEYS_JOURNEY='short|intro'
KEYS_LOOPS='tab|title|blurb|l|t|d'
TRAIL_STALE='\.ps1([^[:alnum:]_]|$)|(^|[^[:alnum:]_])(WSL|Git Bash|Windows|GLM|superpowers|the eight)([^[:alnum:]_]|$)'

guide_steps() {
  python3 -I -c 'import re,sys; t=open(sys.argv[1],encoding="utf-8").read(); print(" ".join(m.group(1) for m in re.finditer(r"\{ id: \x27([a-z]+)\x27[^\n]*?kind: \x27ask\x27", t)))' "$1"
}

wizard_steps() {
  python3 -I - "${1:-$BIN}" <<'PY'
import re, sys
t = open(sys.argv[1], encoding="utf-8").read()
a = t.index("async function askQuestions(")
body = t[a:t.index("\n}\n", a)]
steps = [
    (r"Protected Health|askPhiVault|personal/medical|\.salus marker", "privacy"),
    (r"telegram bridge|bridge \.env|whisper|bridge persistence", "bridge"),
    (r"walk through secrets", "secrets"),
    (r"askCadences|disarm any existing cadence", "cadences"),
    (r"'profile'", "profile"),
    (r"'scope'", "scope"),
    (r"'vault'|\? vault path", "vault"),
    (r"handover", "handover"),
    (r"askLanes", "lanes"),
    (r"always-on", "always"),
    (r"askVm", "vm"),
    (r"askCommitRules", "commit"),
    (r"himmel-guard", "guard"),
]
ids = []
for line in body.split("\n"):
    if re.search(r"\bawait ask(?:[A-Z]\w*)?\s*\(", line):
        i = next((n for r, n in steps if re.search(r, line)), "?")
        if not ids or ids[-1] != i:
            ids.append(i)
print(" ".join(ids))
PY
}

trail_stale() {
  strip_comments "$1" | grep -o -E -- "$TRAIL_STALE" | sed -E 's/^[^[:alnum:].]+//; s/[^[:alnum:]]+$//'
}

guide_step_texts() {
  python3 -I -c '
import re, sys
t = open(sys.argv[1], encoding="utf-8").read()
for m in re.finditer(r"\b(?:" + sys.argv[2] + r"): (\x27(?:[^\x27\\\n]|\\.)*\x27|\"(?:[^\"\\\n]|\\.)*\")", t):
    print(re.sub(r"\\(.)", r"\1", m.group(1)[1:-1]))
' "$1" "$2"
}

nojs_text() {
  python3 -I -c '
import html, re, sys
t = open(sys.argv[1], encoding="utf-8").read()
t = re.sub(r"<!--.*?-->|<script\b.*?</script>|<style\b.*?</style>", "", t, flags=re.S)
t = html.unescape(re.sub(r"<[^>]+>", " ", t))
print(re.sub(r"\s+", " ", t))
' "$1"
}

nojs_missing() {
  local text line out=""
  text="$(nojs_text "$1")"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    case "$text" in *"$line"*) ;; *) out="$out$line"$'\n' ;; esac
  done < <(guide_step_texts "$1" "$2")
  printf '%s' "$out"
}

sstep_regions_missing() {
  python3 -I -c '
import re, sys
t = open(sys.argv[1], encoding="utf-8").read()
steps = re.findall(r"<details class=\"sstep\"[^>]*>(.*?)</details>", t, flags=re.S)
if not steps:
    print("no static installer steps")
for i, s in enumerate(steps, 1):
    if not re.search(r"<div class=\"term\"><pre[^>]*>\s*\S", s):
        print("step %d: no terminal region" % i)
    if not re.search(r"<div class=\"means\">.*?<li>\s*\S", s, flags=re.S):
        print("step %d: no explanation region" % i)
' "$1"
}

check_page() {
  local page="$1" keys rel err text unknown dead ref ids id hit want got
  rel="${page#"$ROOT"/}"
  [ -f "$page" ] || { bad "$rel exists"; return; }

  if err="$(check_parse "$page")"; then ok "$rel parses: every tag closes in order"; else bad "$rel does not parse" "$err"; fi

  unknown="$(unknown_keys "$page")"
  if [ -z "$unknown" ]; then ok "$rel names only real setting keys ($(page_keys "$page" | grep -c .) checked)"; else bad "$rel names keys the spec and code do not have" "$unknown"; fi

  ids=""
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    jq -e --arg id "$id" '.cadences | map(.id) | index($id)' "$REGISTRY" >/dev/null || ids="$ids $id"
  done < <(grep -o -E "data-cadence=\"[^\"]+\"|[{,] c: '[^']+'" "$page" | sed -E "s/^data-cadence=\"//; s/\"\$//; s/^[{,] c: '//; s/'\$//" | sort -u)
  if [ -z "$ids" ]; then ok "$rel cadence ids are registry rows"; else bad "$rel cadence ids missing from the registry" "$ids"; fi

  text="$(strip_comments "$page")"
  hit="$(printf '%s\n' "$text" | grep -i -E '<(script|link|img|iframe)[^>]+(src|href)="(https?:)?//|@import|url\((["'\'']?)(https?:)?//')"
  if [ -n "$hit" ]; then
    bad "$rel loads something from the network"
  else
    ok "$rel is self-contained"
  fi

  dead=""
  while IFS= read -r ref; do
    case "$ref" in http://*|https://*|'#'*|mailto:*|data:*) continue ;; esac
    link_ok "$(dirname "$page")" "$ref" || dead="$dead $ref"
  done < <(printf '%s\n' "$text" | grep -o -E 'href="[^"]+"' | sed -E 's/^href="//; s/"$//' | sort -u)
  if [ -z "$dead" ]; then ok "$rel relative links lead to a page of the website"; else bad "$rel links that lead to no page of the website" "$dead"; fi

  hit="$(printf '%s\n' "$text" | grep -o -E '\b(HIMMEL|LUNA|SALUS)-[0-9]+\b' | sort -u | tr '\n' ' ')"
  if [ -n "$hit" ]; then
    bad "$rel shows a ticket ID" "$hit"
  else
    ok "$rel shows no ticket ID"
  fi

  case "${page##*/}" in
    installer-journey.html) keys="$KEYS_JOURNEY" ;;
    loops-and-graphs.html) keys="$KEYS_LOOPS" ;;
    *) keys="" ;;
  esac
  if [ -n "$keys" ]; then
    if [ -z "$(guide_step_texts "$page" "$keys")" ]; then
      bad "$rel has script texts to check"
    elif [ -z "$(nojs_missing "$page" "$keys")" ]; then
      ok "$rel carries every step, label and setting text with scripts removed"
    else
      bad "$rel content exists only in script" "$(nojs_missing "$page" "$keys" | cut -c1-60 | head -3 | tr '\n' '|')"
    fi
  fi

  if [ "${page##*/}" = installer-journey.html ]; then
    got="$(sstep_regions_missing "$page")"
    if [ -z "$got" ]; then ok "$rel shows every installer step's terminal and explanation with scripts removed"; else bad "$rel installer steps lack a static region" "$(printf '%s' "$got" | head -3 | tr '\n' '|')"; fi
  fi

  if [ "${page##*/}" = installer-journey.html ]; then
    want="$(wizard_steps)"
    got="$(guide_steps "$page")"
    if [ -n "$want" ] && [ "$want" = "$got" ]; then ok "$rel question steps match the wizard order ($want)"; else bad "$rel question steps differ from bin.js askQuestions()" "wizard: $want / guide: $got"; fi
  fi
}

tmp="$(mktemp -d "${TMPDIR:-/tmp}/site-guides.XXXXXX")" || { echo "FAIL: mktemp" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
printf '<!doctype html>\n<html><body><p>Set <code data-key="HIMMEL_GUIDE_INVENTED_KNOB">HIMMEL_GUIDE_INVENTED_KNOB</code>.</p></body></html>\n' > "$tmp/fixture.html"
if [ -n "$(unknown_keys "$tmp/fixture.html")" ]; then
  ok "control: a made-up key is reported unknown"
else
  bad "control: the key check accepted a made-up key"
fi

if [ -f "$ROOT/docs/guide/installer-journey.html" ]; then
  sed "s/{ id: 'bridge'/{ id: 'dropped'/" "$ROOT/docs/guide/installer-journey.html" > "$tmp/installer-journey.html"
  if [ -n "$(wizard_steps)" ] && [ -n "$(guide_steps "$tmp/installer-journey.html")" ] && [ "$(wizard_steps)" != "$(guide_steps "$tmp/installer-journey.html")" ]; then
    ok "control: a guide with a renamed step differs from the wizard"
  else
    bad "control: the STEPS check accepted a guide with a renamed step"
  fi
fi

if [ -f "$ROOT/docs/guide/installer-journey.html" ]; then
  for want in "enum" "direct" "spaced"; do
    rm -f "$tmp/bin.js"
    python3 -I -c 'import re,sys; t=open(sys.argv[1],encoding="utf-8").read(); q="  await ask(\x27? one more question\x27);" if sys.argv[2] == "direct" else "  await askPath (ask, \x27? one more question\x27, \x27x\x27);" if sys.argv[2] == "spaced" else "  await askEnum(ask, \x27? one more question [yes|no]\x27, [\x27yes\x27, \x27no\x27], \x27no\x27);" ; print(re.sub(r"(\n  const scope = [^;]*;\n)", lambda m: m.group(1) + q + "\n", t, count=1), end="")' "$BIN" "$want" > "$tmp/bin.js"
    steps=$(wizard_steps "$tmp/bin.js" 2>/dev/null)
    if [ -z "$steps" ]; then
      bad "control: no wizard steps came out of the fixture ($want); the control proved nothing"
    elif [ "$steps" != "$(guide_steps "$ROOT/docs/guide/installer-journey.html")" ]; then
      ok "control: a wizard with one more question ($want) differs from the guide"
    else
      bad "control: the STEPS check accepted a wizard with one more question ($want)"
    fi
  done
fi

for want in installer-journey:sstep loops-and-graphs:sloop; do
  page="$ROOT/docs/guide/${want%%:*}.html"
  [ -f "$page" ] || continue
  python3 -I -c 'import re,sys; t=open(sys.argv[1],encoding="utf-8").read(); print(re.sub(r"<details class=\"" + sys.argv[2] + r"\".*?</details>", "", t, count=1, flags=re.S), end="")' "$page" "${want##*:}" > "$tmp/nojs.html"
  case "$want" in installer-journey:*) keys="$KEYS_JOURNEY" ;; *) keys="$KEYS_LOOPS" ;; esac
  if [ -n "$(nojs_missing "$tmp/nojs.html" "$keys")" ]; then
    ok "control: ${want%%:*} without its first static block is reported"
  else
    bad "control: the NOJS check accepted ${want%%:*} without its first static block"
  fi
done

if [ -f "$ROOT/docs/guide/installer-journey.html" ]; then
  for want in term means; do
    python3 -I -c 'import re,sys; t=open(sys.argv[1],encoding="utf-8").read(); print(re.sub(r"<div class=\"" + sys.argv[2] + r"\">.*?</div>\n", "", t, count=1, flags=re.S), end="")' "$ROOT/docs/guide/installer-journey.html" "$want" > "$tmp/regions.html"
    if cmp -s "$tmp/regions.html" "$ROOT/docs/guide/installer-journey.html"; then
      bad "control: the $want region was not found to remove; the control proved nothing"
    elif [ -n "$(sstep_regions_missing "$tmp/regions.html")" ]; then
      ok "control: an installer step without its $want region is reported"
    else
      bad "control: the NOJS check accepted an installer step without its $want region"
    fi
  done
fi

printf '<p>Run <span class="mono">adopt.ps1</span> in Git Bash.</p>\n' > "$tmp/trail.html"
if [ -n "$(trail_stale "$tmp/trail.html")" ]; then
  ok "control: a stale claim is reported in a trail fixture"
else
  bad "control: the trail check accepted a stale claim"
fi
printf '<p>WSLg, Windowsill, GLMs and superpowersuit are other words; the eighth too.</p>\n' > "$tmp/trail.html"
if [ -z "$(trail_stale "$tmp/trail.html")" ]; then
  ok "control: a longer word that merely contains a stale term is not reported"
else
  bad "control: the trail check reported a longer word as a stale claim" "$(trail_stale "$tmp/trail.html" | tr '\n' ' ')"
fi
for f in "$TRAIL" "$TRAIL_DATA"; do
  rel="${f#"$ROOT"/}"
  if [ ! -f "$f" ]; then
    bad "$rel exists"
  elif [ -z "$(trail_stale "$f")" ]; then
    ok "$rel carries no dropped-platform or dropped-plugin claim"
  else
    bad "$rel carries stale claims" "$(trail_stale "$f" | sort -u | tr '\n' ' ')"
  fi
done

first_h2() {
  awk '/^(```|~~~)/ { f = !f; next } !f && /^## / { sub(/^## +/, ""); print; exit }' "$1"
}
printf '# AFK\n\n~~~text\n## not a heading\n~~~\n\n## The 11 phases (+ step 0: queue lock)\n' > "$tmp/entry.md"
if [ -f "$tmp/entry.md" ] && [ "$(first_h2 "$tmp/entry.md")" = "The 11 phases (+ step 0: queue lock)" ]; then
  ok "control: a page opening on the phase list reads as the phase list, fenced H2 skipped"
else
  bad "control: first_h2 misread the phase-list fixture" "want: The 11 phases (+ step 0: queue lock) / got: $(first_h2 "$tmp/entry.md" 2>/dev/null)"
fi
if link_ok "$ROOT/docs/guide" '../setup/install/#undo' && link_ok "$ROOT/docs/guide" '../' \
    && ! link_ok "$ROOT/docs/guide" '../setup/install.md' && ! link_ok "$ROOT/docs/guide" '../setup/no-such-page/' \
    && ! link_ok "$ROOT/docs/guide" '../setup/vm-mode/'; then
  ok "control: a link to a raw file, a missing page or a page the website leaves out is refused"
else
  bad "control: a link to a raw file, a missing page or a page the website leaves out is refused"
fi
for want in "docs/handover/afk-mode.md|What an AFK shift does" \
            "docs/handover/running-a-chief.md|What the chief does" \
            "docs/token-economy.md|The 5-hour and weekly gauges"; do
  rel="${want%%|*}"
  got="$(first_h2 "$ROOT/$rel" 2>/dev/null)"
  if [ "$got" = "${want#*|}" ]; then
    ok "$rel opens on a user task ($got)"
  else
    bad "$rel does not open on a user task" "want: ${want#*|} / got: ${got:-no H2}"
  fi
done

if [ "$#" -gt 0 ]; then
  pages=("$@")
else
  pages=()
  for p in "$ROOT"/docs/guide/*.html; do [ -f "$p" ] && pages+=("$p"); done
  [ "${#pages[@]}" -gt 0 ] || bad "docs/guide/ has at least one page"
  for want in loops-and-graphs.html installer-journey.html; do
    [ -f "$ROOT/docs/guide/$want" ] || bad "docs/guide/$want exists"
  done
fi
for p in ${pages[@]+"${pages[@]}"}; do
  case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
  check_page "$p"
done

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
