#!/usr/bin/env bash
# test-ledger-lines.sh - the review steps answer the same from the picked CR ledger lines as from the whole record.
# Promise: no review step drops or adds a record line when it reads only its own branch's lines.
# Usage: bash scripts/cr/test-ledger-lines.sh [scratch-parent]
# shellcheck disable=SC2016  # the programs and child shells expand their own variables
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CR_LEDGER CR_TARGET_HEAD CR_TARGET_BRANCH KNOWN_FINDINGS_FILE NODE_OPTIONS
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 2
. "$HERE/../lib/prim.sh" || exit 2
W="$(TMPDIR="${1:-${TMPDIR:-}}" tmpdir)" || exit 2
trap 'chmod -R u+rw "$W" 2>/dev/null; rm -rf "$W"' EXIT
export HOME="$W/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_TMP_ROOT="$W"
mkdir -p "$HOME/.config/himmel" "$W/new" "$W/repo" || exit 2
printf '%064d\n' 7 > "$HOME/.config/himmel/go-hmac.key"
cp -R "$HERE" "$W/new/cr" && cp -R "$HERE/../lib" "$W/new/lib" || exit 2
mkdir "$W/new/handover" && cp "$HERE/../handover/known-findings.sh" "$HERE/../handover/known-findings.json" "$HERE/../handover/critic-pair.cjs" "$W/new/handover/" || exit 2
cp -R "$W/new" "$W/old" && rm -f "$W/old/cr/ledger-lines.js" || exit 2
git -C "$W/repo" init -q -b main || exit 2
for n in one two three; do
    git -C "$W/repo" -c user.email=t@example.invalid -c user.name=t commit -q --allow-empty -m "$n" || exit 2
done
H1="$(git -C "$W/repo" rev-parse HEAD~2)"; H2="$(git -C "$W/repo" rev-parse HEAD~1)"; H3="$(git -C "$W/repo" rev-parse HEAD)"
export H1 H2 H3 W
cd "$W/repo" || exit 2

pass=0 failed=0
ok() { pass=$((pass + 1)); echo "ok: $1"; }
no() { failed=$((failed + 1)); echo "FAIL: $1"; }
same() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1"; printf '  whole : %s\n  picked: %s\n' "$2" "$3"; fi; }

cat > "$W/make.js" <<'EOF'
const fs = require("fs"), e = process.env;
const auth = require(e.W + "/new/cr/ledger-amend-auth.js");
const out = [];
const put = (r) => out.push(JSON.stringify(Object.assign({ mark: "LLROW" }, r)));
const finding = (branch, head, id, extra) => put(Object.assign({ kind: "finding", branch, head, model: "codex", finding_id: id,
  severity: "imp", file: "a.sh", line: 1, verdict: "", artifact: "diff", perspective: "off" }, extra));
const amend = (branch, target_head, finding_id, set, signed = true) => {
  const rec = { kind: "amend", branch, target_head, finding_id, artifact: "diff", perspective: "off", set, station_id: "fixture" };
  if (!signed) delete rec.station_id;
  put(signed ? auth.sign(rec) : rec);
};
const avail = (branch, head, model, status) => put({ kind: "avail", branch, head, model, status, artifact: "diff", perspective: "off" });
amend("feat/x", e.H1, "early-1", { verdict: "fixed" }, false);
finding("feat/x", e.H1, "early-1");
amend("other/first", e.H1, "o-0", { verdict: "fixed" });
finding("feat/x", e.H3, "stamp-1", { severity: "crit", file: "stamp.sh" });
put(auth.sign({ kind: "amend", branch: "feat/x", target_head: e.H3, finding_id: "stamp-1", artifact: "diff", perspective: "off", set: { verdict: "disproved" } }));
for (let i = 0; i < 1500; i++) {
  const b = "other/n-" + (i % 90), h = (i % 2 ? "a" : "b").repeat(40);
  finding(b, h, "far-" + i, { text: "mentions feat/x in its text and \"feat/x\" quoted" });
  if (i % 10 === 0) amend(b, h, "far-" + i, { verdict: "agreed" });
  if (i % 7 === 0) avail(b, h, "glm", "ok");
}
for (const branch of ["feat/x-2", "a/feat/x", "feat/X"]) {
  avail(branch, e.H3, "codex", "ok");
  finding(branch, e.H3, "near-1", { severity: "crit", file: "near.sh" });
}
for (const head of [e.H1, e.H2, e.H3]) {
  avail("feat/x", head, "codex", "ok");
  finding("feat/x", head, "codex-1", { severity: "imp", file: "a.sh", class: "c" });
}
finding("feat/x", e.H3, "codex-2", { severity: "crit", file: "b.sh" });
amend("feat/x", e.H3, "codex-2", { verdict: "disproved" }, false);
amend("feat/x", e.H3, "codex-1", { verdict: "agreed" });
amend("", e.H2, "codex-1", { severity: "crit" });
finding("feat/x", e.H3, "sug-1", { severity: "sug", file: "c.sh" });
finding("feat/x", e.H3.slice(0, 10), "short-1", { severity: "imp", file: "s.sh" });
avail("feat/x", e.H3.slice(0, 10), "short", "ok");
put({ kind: "usage", branch: "feat/x", head: e.H3.slice(0, 10), model: "short", artifact: "diff", perspective: "off" });
finding("other/n-1", e.H3, "codex-9", { severity: "crit", file: "d.sh" });
put({ kind: "finding", head: e.H3, model: "codex", finding_id: "bare-1", severity: "crit", file: "e.sh", verdict: "agreed" });
out.push(JSON.stringify({ mark: "LLROW", kind: "finding", branch: "feat/x", head: e.H3, model: "codex", finding_id: "esc-1",
  severity: "imp", file: "esc.sh", verdict: "agreed" }).replace('"feat/x"', '"feat\\/x"'));
out.push('{ "mark": "LLROW", "kind": "finding", "branch": "feat/x", "head": "' + e.H3 + '", "model": "codex", "finding_id": "spaced-1", "severity": "imp", "file": "sp.sh", "verdict": "" }');
out.push('{"mark":"LLROW","kind":"finding","branch":"feat/x","head":"' + e.H3 + '",broken');
out.push('{"mark":"LLROW","kind":"finding","branch":"other/n-3",broken');
out.push("not json at all");
fs.writeFileSync(e.W + "/ledger.jsonl", out.join("\n") + "\n");
EOF
node "$W/make.js" || exit 2
TOTAL="$(wc -l < "$W/ledger.jsonl" | tr -d ' ')"

cat > "$W/count.js" <<'EOF'
const fs = require("fs"), real = JSON.parse;
let n = 0;
JSON.parse = function (text, reviver) { if (typeof text === "string" && text.includes("LLROW")) n++; return real.call(this, text, reviver); };
process.on("exit", () => { if (n) fs.appendFileSync(process.env.LL_COUNT, n + "\n"); });
EOF
counted() {
    : > "$W/n"
    LL_COUNT="$W/n" NODE_OPTIONS="--require $W/count.js" "$@" >/dev/null 2>&1
    awk '{ s += $1 } END { print s + 0 }' "$W/n"
}
bounded() {
    _n="$(counted "${@:2}")"
    if [ "$_n" -gt 0 ] && [ "$_n" -lt $((TOTAL / 10)) ]; then ok "$1 parses $_n of $TOTAL lines"; else no "$1 parses $_n of $TOTAL lines"; fi
}

fn() { awk -v head="$2() {" '$0 == head { on = 1 } on { print; if ($0 == "}" && prev == "\047") exit; prev = $0 }' "$W/$1/cr/review-round.sh"; }
export -f fn
step() {
    SIDE="$1" STEP="$2" MODE="$3" FROM="$4" BR="$5" GITDIR="${6:-$W/state}" ANY="${7:-}" bash -c '
        SCRIPT_DIR="$W/$SIDE/cr" git_dir="$GITDIR" ledger_file="$GITDIR/cr-critic-scores.jsonl" branch="$BR" pr="$ANY"
        eval "$(fn "$SIDE" "$STEP")"
        if [ "$STEP" = ledger_query ]; then ledger_query "$MODE" "$FROM"; else repeat_keys "$BR"; fi
        echo " rc=$?"' 2>&1
}
mkdir -p "$W/state" && cp "$W/ledger.jsonl" "$W/state/cr-critic-scores.jsonl" || exit 2
[ -n "$(fn new ledger_query)" ] && [ -n "$(fn new repeat_keys)" ] || { echo "FAIL: cannot extract the review-round functions"; exit 2; }
for branch in feat/x feat/x-2 other/n-3 none/such; do
    for mode in avail seen row open-blocking allfixed findfiles finding floorok; do
        for from in "$H1" "$H3"; do
            same "ledger_query $mode $branch ${from:0:7}" "$(step old ledger_query "$mode" "$from" "$branch")" \
                "$(step new ledger_query "$mode" "$from" "$branch")"
        done
    done
    same "repeat_keys $branch" "$(step old repeat_keys x x "$branch")" "$(step new repeat_keys x x "$branch")"
done
same "ledger_query with a PR reads every branch" "$(step old ledger_query findfiles "$H3" feat/x "" 1)" "$(step new ledger_query findfiles "$H3" feat/x "" 1)"
case "$(step new ledger_query findfiles "$H3" feat/x)" in
    *near.sh*|*d.sh*) no "a branch gets only its own lines" ;;
    *esc.sh*) ok "a branch gets only its own lines, an escaped spelling included" ;;
    *) no "an escaped branch spelling is found" ;;
esac
case "$(step new ledger_query row "$H3" feat/x)" in "row rc=0") ok "the extracted functions run" ;; *) no "the extracted functions run" ;; esac
files_of="$(step new ledger_query findfiles "$H3" feat/x)"
case "$files_of" in *b.sh*) ok "an unsigned amend stays ignored when the first signed one is another branch's" ;; *) no "an unsigned amend stays ignored when the first signed one is another branch's" ;; esac
case "$files_of" in *stamp.sh*) ok "an unstamped amend stays ignored after another branch's station row" ;; *) no "an unstamped amend stays ignored after another branch's station row" ;; esac
bounded "ledger_query" step new ledger_query finding "$H3" feat/x
bounded "repeat_keys" step new repeat_keys x x feat/x

for d in missing unreadable; do mkdir -p "$W/$d"; done
cp "$W/ledger.jsonl" "$W/unreadable/cr-critic-scores.jsonl" && chmod 000 "$W/unreadable/cr-critic-scores.jsonl"
for d in missing unreadable; do
    [ "$d" = unreadable ] && [ -r "$W/unreadable/cr-critic-scores.jsonl" ] && { echo "skip: this user reads a mode 000 file"; continue; }
    same "ledger_query on a $d record" "$(step old ledger_query finding "$H3" feat/x "$W/$d")" "$(step new ledger_query finding "$H3" feat/x "$W/$d")"
    same "repeat_keys on a $d record" "$(step old repeat_keys x x feat/x "$W/$d")" "$(step new repeat_keys x x feat/x "$W/$d")"
done

append() {
    side="$1"; shift
    cp "$W/ledger.jsonl" "$W/$side.jsonl"
    out="$(CR_LEDGER="$W/$side.jsonl" bash "$W/$side/cr/ledger-append.sh" "$@" 2>&1)"
    printf 'rc=%s\n%s\n' "$?" "$out"
    tail -n +"$((TOTAL + 1))" "$W/$side.jsonl" | sed -E 's/"ts":"[^"]*",?//; s/"amend_mac":"[0-9a-f]*",?//'
}
appends() { same "ledger-append $1" "$(append old "${@:2}")" "$(append new "${@:2}")"; }
finding_args() { printf '%s\n' finding --branch "$1" --head "$2" --model codex --id "$3" --severity "$4" --file "$5" --line 1; }
F=()
while IFS= read -r a; do F+=("$a"); done < <(finding_args feat/x "$H3" codex-9 crit d.sh)
appends "finding recorded on another branch at this head" "${F[@]}" --verdict agreed
appends "finding repeated with other content" finding --branch feat/x --head "$H3" --model codex --id codex-2 --severity sug --file zz.sh --line 9 --verdict ""
appends "finding against a legacy short head" finding --branch feat/x --head "$H3" --model codex --id short-1 --severity imp --file s.sh --line 1 --verdict agreed
appends "new finding" finding --branch feat/x --head "$H3" --model codex --id new-1 --severity imp --file n.sh --line 2 --verdict ""
appends "amend with no --branch" amend --head "$H3" --id codex-9 --set verdict=agreed --reason r
appends "amend of another branch's finding" amend --branch feat/x --head "$H3" --id codex-9 --set verdict=agreed --reason r
appends "amend of an unknown finding" amend --branch feat/x --head "$H3" --id nope-1 --set verdict=agreed --reason r
appends "suggestion-check of a lone suggestion" suggestion-check --branch feat/x --head "$H3" --id sug-1
appends "suggestion-check of an unknown finding" suggestion-check --branch feat/x --head "$H3" --id nope-1
appends "avail repeat" avail --branch feat/x --head "$H3" --model codex --status ok
appends "avail downgrade" avail --branch feat/x --head "$H3" --model codex --status unavailable --reason timeout
appends "avail new" avail --branch feat/x --head "$H3" --model kimi --status ok
appends "usage" usage --branch feat/x --head "$H3" --model codex --prompt-chars 10 --response-chars 10
appends "avail beside a short head" avail --branch feat/x --head "$H3" --model short --status unavailable --reason timeout
appends "usage beside a short head" usage --branch feat/x --head "$H3" --model short --prompt-chars 10 --response-chars 10
appends "attempt" attempt --branch feat/x --head "$H3" --model codex --status ok
printf '%s\n' \
    "{\"id\":\"codex-9\",\"head\":\"$H3\",\"branch\":\"feat/x\",\"model\":\"codex\",\"severity\":\"crit\",\"file\":\"d.sh\",\"line\":1,\"verdict\":\"\"}" \
    "{\"id\":\"new-2\",\"head\":\"$H3\",\"branch\":\"feat/x\",\"model\":\"codex\",\"severity\":\"imp\",\"file\":\"n.sh\",\"line\":1,\"verdict\":\"\"}" > "$W/batch.jsonl"
appends "finding batch" finding --batch-file "$W/batch.jsonl"
for kind in attempt avail suggestion-check; do
    args=(--branch feat/x --head "$H3" --model codex --status ok)
    [ "$kind" != suggestion-check ] || args=(--branch feat/x --head "$H3" --id sug-1)
    run() { cp "$W/ledger.jsonl" "$W/new.jsonl"; CR_LEDGER="$W/new.jsonl" bash "$W/new/cr/ledger-append.sh" "$kind" "${args[@]}"; }
    export -f run; export kind; args_line="${args[*]}"; export args_line
    bounded "ledger-append $kind" bash -c 'cp "$W/ledger.jsonl" "$W/new.jsonl"; CR_LEDGER="$W/new.jsonl" bash "$W/new/cr/ledger-append.sh" "$kind" $args_line'
done
unreadable_rc() {
    CR_LEDGER="$W/unreadable/cr-critic-scores.jsonl" bash "$W/$1/cr/ledger-append.sh" "${@:2}" >/dev/null 2>&1
    echo "$?"
}
if [ ! -r "$W/unreadable/cr-critic-scores.jsonl" ]; then
    same "ledger-append avail on an unreadable record" "$(unreadable_rc old avail --branch feat/x --head "$H3" --model codex --status ok)" \
        "$(unreadable_rc new avail --branch feat/x --head "$H3" --model codex --status ok)"
    same "ledger-append suggestion-check on an unreadable record" "$(unreadable_rc old suggestion-check --branch feat/x --head "$H3" --id sug-1)" \
        "$(unreadable_rc new suggestion-check --branch feat/x --head "$H3" --id sug-1)"
fi

prog() { awk -v from="$2" 'on { q = index($0, "\047 2>/dev/null"); if (q) { print substr($0, 1, q - 1); exit } print; next } index($0, from) { on = 1 }' "$W/$1/cr/critic-panel.sh"; }
printf '{"panel":[{"slug":"codex","model":"openai/gpt-5"},{"slug":"kimi","model":"moonshot/kimi-k2"}]}\n' > "$W/reg.json"
slot="$(printf 'codex\thard\nkimi\thard')"
cp "$W/ledger.jsonl" "$W/family.jsonl"
node -e '
const e = process.env, a = require(e.W + "/new/cr/ledger-amend-auth.js"), fs = require("fs");
const line = (branch) => JSON.stringify(a.signLineage({ kind: "lineage", branch, source: "s", model: "claude-x", family: "anthropic", actor: "a", kind_of: "model", station_id: "fixture" }));
const avail = JSON.stringify({ mark: "LLROW", kind: "avail", branch: "feat/x", head: e.H3, model: "kimi", status: "ok", responding_model: "moonshot/kimi-k2" });
fs.appendFileSync(e.W + "/family.jsonl", [line("feat/x"), line("feat/x-2"), avail].join("\n") + "\n");
' || exit 2
mode_of() {
    FM_LIB="$W/$1/lib/model-family.cjs" FM_KEY="2000-01-01." FM_DEFAULT=main FM_TIP="$H3" FM_BRANCH="$2" FM_LEDGER="$3" \
        FM_RECORD="$W/absent" LINES="$W/$1/cr/ledger-lines.js" node -e "$(prog "$1" 'FM_RECORD=')" 2>&1
}
slot_of() {
    FM_LIB="$W/$1/lib/model-family.cjs" FM_REG="$W/reg.json" FM_SLOT="$slot" FM_LEDGER="$2" FM_PAIR="$W/$1/handover/critic-pair.cjs" FM_ANCHOR="$HERE/../.." CRITICS_BASE_JSON="$W/reg.json" \
        FM_BRANCH=feat/x FM_FAMILIES=anthropic LINES="$W/$1/cr/ledger-lines.js" node -e "$(prog "$1" 'FM_PAIR="$_PAIR_PY" FM_ANCHOR=')" 2>&1
}
[ -n "$(prog new 'FM_RECORD=')" ] && [ -n "$(prog new 'FM_PAIR="$_PAIR_PY" FM_ANCHOR=')" ] || { echo "FAIL: cannot extract the critic-panel programs"; exit 2; }
for branch in feat/x feat/x-2 none/such; do
    same "critic-panel family mode $branch" "$(mode_of old "$branch" "$W/family.jsonl")" "$(mode_of new "$branch" "$W/family.jsonl")"
done
same "critic-panel sticky slot order" "$(slot_of old "$W/family.jsonl")" "$(slot_of new "$W/family.jsonl")"
case "$(slot_of new "$W/family.jsonl")" in kimi*) ok "the sticky reviewer comes first" ;; *) no "the sticky reviewer comes first" ;; esac
same "critic-panel family mode on a missing record" "$(mode_of old feat/x "$W/missing/x")" "$(mode_of new feat/x "$W/missing/x")"
if [ ! -r "$W/unreadable/cr-critic-scores.jsonl" ]; then
    same "critic-panel family mode on an unreadable record" "$(mode_of old feat/x "$W/unreadable/cr-critic-scores.jsonl")" \
        "$(mode_of new feat/x "$W/unreadable/cr-critic-scores.jsonl")"
fi
bounded "critic-panel family mode" mode_of new feat/x "$W/family.jsonl"
bounded "critic-panel slot order" slot_of new "$W/family.jsonl"

{
    for i in 1 2 3; do printf '{"mark":"LLROW","kind":"preflight","branch":"feat/x","head":"%s","hits":[{"class":"c%s","state":"fixed"}]}\n' "$H3" "$i"; done
    printf '{"mark":"LLROW","kind":"preflight","branch":"feat/x-2","head":"%s","hits":[]}\n' "$H3"
} > "$W/pre-tail"
cat "$W/ledger.jsonl" "$W/pre-tail" > "$W/pre.jsonl"
preflight() {
    CR_LEDGER="$2" bash "$W/$1/handover/known-findings.sh" --diff "$H2..$H3" --area --branch feat/x --head "$H3" 2>&1 | sed -E 's/\([0-9.]+s\)//'
}
same "known-findings preflight" "$(preflight old "$W/pre.jsonl")" "$(preflight new "$W/pre.jsonl")"
same "known-findings preflight on a missing record" "$(preflight old "$W/missing/x")" "$(preflight new "$W/missing/x")"
bounded "known-findings preflight" preflight new "$W/pre.jsonl"

repair() {
    : > "$W/repair-ledger"
    cp "$W/ledger.jsonl" "$W/repair-ledger"
    P="$(wc -c < "$W/repair-ledger" | tr -d ' ')"
    PFP="$(node -e 'process.stdout.write(require("crypto").createHash("sha256").update(require("fs").readFileSync(process.argv[1])).digest("hex"))' "$W/repair-ledger")"
    cat "$W/tail-rows" >> "$W/repair-ledger"
    names="round free scope head prev delta cired verdicts" files=""
    paths=()
    for n in $names; do files="$files$n=absent "; paths+=("$W/absent-$n"); done
    program="$(awk 'on { if ($0 ~ /^\047 "\$state"/) exit; print } /rp_view="\$\(LEDGER=/ { getline; on = 1 }' "$W/$1/cr/review-round.sh")"
    LEDGER="$W/repair-ledger" BRANCH=feat/x P="$P" PFP="$PFP" FILES="${files% }" H1="$H1" H2="$H2" H3="$H3" OUTAGE="$W/absent" SNAP="$W/absent" \
        node -e "$program" "${paths[@]}" 2>&1
}
{ for i in $(seq 1 400); do printf '{"mark":"LLROW","kind":"avail","branch":"other/n-%s"}\n' "$i"; done
  printf '{"mark":"LLROW","kind":"avail","branch":"feat/x-2"}\nbroken feat/x\n'; } > "$W/tail-rows"
same "repair-11815 with no newer row of the branch" "$(repair old)" "$(repair new)"
case "$(repair new)" in "state pre"*) ok "repair-11815 reads the whole file for its checksum" ;; *) no "repair-11815 reads the whole file for its checksum" ;; esac
n="$(counted repair new)"
if [ "$n" -lt 20 ]; then ok "repair-11815 parses $n newer lines of 402"; else no "repair-11815 parses $n newer lines of 402"; fi
printf '{"mark":"LLROW","kind":"avail","branch":"feat\\/x"}\n' >> "$W/tail-rows"
same "repair-11815 refuses a newer row of the branch" "$(repair old)" "$(repair new)"
case "$(repair new)" in "mismatch a newer"*) ok "the refusal names the newer row" ;; *) no "the refusal names the newer row" ;; esac

reader="$(sed -n "/^ledger_reader_js='\$/,/^'\$/p" "$W/new/cr/review-round.sh" | sed '1d;$d')"
printf '{"kind":"avail","branch":"feat/x"}\n{"branch":"other/n-3",broken\n' > "$W/broken.jsonl"
same "promote and defer still refuse a broken line of another branch" '{"malformed":1}' "$(LEDGER="$W/broken.jsonl" node -e "$reader")"

echo "test-ledger-lines: $pass passed, $failed failed"
[ "$failed" -eq 0 ]
