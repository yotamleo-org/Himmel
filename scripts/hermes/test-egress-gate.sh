#!/usr/bin/env bash
# scripts/hermes/test-egress-gate.sh — denial + pass tests for the egress-matrix
# gate at the Hermes dispatch chokepoint.
#
# Stubs only: HERMES_PY is a fake interpreter, no hermes is started and nothing
# is dispatched to a real provider. Every roots/ledger env is pointed at a temp
# tree so the operator's live vault, handover state and ledgers are never read
# or written.
#
# Bash 3.2 safe.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
GATE="$SCRIPT_DIR/egress-gate.sh"
INVOKE="$SCRIPT_DIR/invoke.sh"
WRAP="$SCRIPT_DIR/dispatch-trusted.sh"
FAILED=0

TMP="$(mktemp -d "${TMPDIR:-/tmp}/egress-gate-test.XXXXXX")" || { echo "FAIL mktemp"; exit 1; }
trap 'rm -rf "$TMP"' EXIT
TMP="$(cd -P "$TMP" && pwd -P)" || { echo "FAIL resolve TMP"; exit 1; }
mkdir -p "$TMP/home" || exit 1
export HOME="$TMP/home" XDG_CACHE_HOME="$TMP/home/.cache" XDG_CONFIG_HOME="$TMP/home/.config" XDG_DATA_HOME="$TMP/home/.local/share" XDG_STATE_HOME="$TMP/home/.local/state"

check() {
    if [ "$2" = "$3" ]; then echo "PASS $1"
    else echo "FAIL $1 — expected [$2], got [$3]"; FAILED=$((FAILED+1)); fi
}
check_contains() {
    case "$3" in *"$2"*) echo "PASS $1" ;;
        *) echo "FAIL $1 — missing [$2] in: $3"; FAILED=$((FAILED+1)) ;; esac
}

HO="$TMP/luna/handovers"
mkdir -p "$HO/u/himmel" "$TMP/luna/Clippings" "$TMP/luna/journal" \
         "$TMP/code" "$TMP/salusproj"
printf 'brief\n' > "$HO/u/himmel/brief.md"
printf 'clip\n'  > "$TMP/luna/Clippings/c.md"
printf 'note\n'  > "$TMP/luna/journal/n.md"
printf 'diff\n'  > "$TMP/code/diff.txt"
: > "$TMP/salusproj/.salus"
printf 'phi\n'   > "$TMP/salusproj/p.md"
ln -s "$HO/u/himmel/brief.md" "$TMP/code/disguised.md" 2>/dev/null

export HANDOVER_DIR="$HO"
export LUNA_VAULT_PATH="$TMP/luna"
unset LUNA_VAULT
export HIMMEL_HERMES_EGRESS_LEDGER="$TMP/egress.jsonl"
export HIMMEL_FLOW_RUNS_LEDGER="$TMP/flow-runs.jsonl"

gate() {
    if [ -n "${2:-}" ]; then
        err="$(bash "$GATE" --prompt-file "$1" --provider "$2" 2>&1)"; rc=$?
    else
        err="$(bash "$GATE" --prompt-file "$1" 2>&1)"; rc=$?
    fi
}

BRIEF="$HO/u/himmel/brief.md"
for p in alibaba-coding-plan alibaba deepseek zai zai-glm nous; do
    gate "$BRIEF" "$p"
    check "handover brief x $p refused (rc 4)" 4 "$rc"
    check_contains "handover brief x $p names the corpus" "handover-state" "$err"
done
gate "$BRIEF" ""
check "handover brief with NO --provider refused (routing unresolvable)" 4 "$rc"
check_contains "no-provider refusal tells the caller what to do" "--provider" "$err"

: > "$HIMMEL_HERMES_EGRESS_LEDGER"
gate "$BRIEF" openai-codex
check "handover brief x openai-codex allowed (matrix allow)" 0 "$rc"
gate "$BRIEF" anthropic
check "handover brief x anthropic allowed" 0 "$rc"
gate "$BRIEF" ollama
check "handover brief x ollama (local-ollama alias) allowed" 0 "$rc"
gate "$BRIEF" openrouter
check "handover brief x openrouter allowed (inference cell)" 0 "$rc"
check "each permitted gated dispatch wrote one ledger line" 4 "$(wc -l < "$HIMMEL_HERMES_EGRESS_LEDGER" | tr -d ' ')"
check_contains "ledger line carries corpus+verdict" '"corpus":"handover-state"' "$(cat "$HIMMEL_HERMES_EGRESS_LEDGER")"

gate "$TMP/luna/journal/n.md" deepseek
check "luna-personal x deepseek refused (no cell -> default deny)" 4 "$rc"
check_contains "luna-personal named" "luna-personal" "$err"
gate "$TMP/luna/journal/n.md" anthropic
check "luna-personal x anthropic allowed" 0 "$rc"
gate "$TMP/luna/Clippings/c.md" alibaba-coding-plan
check "luna-clippings x alibaba refused" 4 "$rc"
check_contains "luna-clippings named" "luna-clippings" "$err"

gate "$TMP/salusproj/p.md" deepseek
check "salus x deepseek refused" 4 "$rc"
gate "$TMP/salusproj/p.md" openai-codex
check "salus x openai-codex allowed (ruling)" 0 "$rc"
gate "$TMP/salusproj/p.md" grok
check "salus x grok (a hermes alias for xai) refused" 4 "$rc"
gate "$TMP/luna/journal/n.md" openai-codex
check "luna-personal x openai-codex allowed (ruling)" 0 "$rc"
gate "$TMP/salusproj/p.md" ollama
check "salus x ollama (conditional opt-in) refused — gate cannot verify the opt-in" 4 "$rc"
GOOD_GOOGLE_HOME="$TMP/good-google-home"
mkdir -p "$GOOD_GOOGLE_HOME/.himmel"
printf '{"egress":{"google_private_corpora_ok":true}}\n' > "$GOOD_GOOGLE_HOME/.himmel/config.json"
check "control: GOOD_GOOGLE_HOME holds a regular config with google_private_corpora_ok=true" "true" "$(node -e 'const fs=require("fs"),p=process.argv[1];const st=fs.lstatSync(p);process.stdout.write(String(st.isFile()&&!st.isSymbolicLink()&&JSON.parse(fs.readFileSync(p,"utf8"))?.egress?.google_private_corpora_ok===true));' "$GOOD_GOOGLE_HOME/.himmel/config.json")"
: > "$HIMMEL_HERMES_EGRESS_LEDGER"
err="$(HOME="$GOOD_GOOGLE_HOME" HIMMEL_CONFIG_DIR="$GOOD_GOOGLE_HOME/.himmel" bash "$GATE" --prompt-file "$TMP/salusproj/p.md" --provider google-gemini-api 2>&1)"; rc=$?
check "salus x google-gemini-api with good HOME refused rc 4" 4 "$rc"
check_contains "salus x google-gemini-api refusal names conditional" "conditional" "$err"
check "salus x google-gemini-api refusal writes no ledger line" 0 "$(wc -c < "$HIMMEL_HERMES_EGRESS_LEDGER" | tr -d ' ')"

gate "$TMP/code/disguised.md" deepseek
check "symlink OUT of a code dir INTO handovers still classified handover-state" 4 "$rc"
gate "$HO/u/../u/himmel/brief.md" deepseek
check "dot-dot path resolved before classification" 4 "$rc"

gate "$TMP/code/diff.txt" alibaba-coding-plan
check "non-vault prompt file x alibaba passes (himmel-code / unclassified)" 0 "$rc"
gate "$TMP/code/diff.txt"
check "non-vault prompt file with no --provider passes" 0 "$rc"

err="$(HANDOVER_DIR="$TMP/luna" bash "$GATE" --prompt-file "$TMP/luna/journal/n.md" --provider deepseek 2>&1)"; rc=$?
check "handover root == vault root keeps luna-personal (deepseek refused)" 4 "$rc"

mkdir -p "$TMP/hp/luna/journal" "$TMP/hp/other"
printf 'n\n' > "$TMP/hp/luna/journal/n.md"
printf 'b\n' > "$TMP/hp/other/b.md"
err="$(HANDOVER_DIR="$TMP/hp" LUNA_VAULT_PATH="$TMP/hp/luna" bash "$GATE" --prompt-file "$TMP/hp/other/b.md" --provider deepseek 2>&1)"; rc=$?
check "handover root containing the vault: handover file OUTSIDE the vault x deepseek refused" 4 "$rc"
check_contains "…and classified handover-state, not un-gated" "handover-state" "$err"
err="$(HANDOVER_DIR="$TMP/hp" LUNA_VAULT_PATH="$TMP/hp/luna" bash "$GATE" --prompt-file "$TMP/hp/luna/journal/n.md" --provider deepseek 2>&1)"; rc=$?
check "handover root containing the vault: file INSIDE the vault keeps luna-personal (deepseek refused)" 4 "$rc"
check_contains "…and is classified luna-personal" "luna-personal" "$err"

BROKEN="$TMP/broken/scripts/hermes"
mkdir -p "$BROKEN"
cp "$GATE" "$BROKEN/egress-gate.sh"
mkdir -p "$TMP/broken/scripts/lib"
cp "$SCRIPT_DIR/../lib/handover-path.sh" "$TMP/broken/scripts/lib/"
err="$(bash "$BROKEN/egress-gate.sh" --prompt-file "$BRIEF" --provider anthropic 2>&1)"; rc=$?
check "evaluator missing -> refused, never allowed" 4 "$rc"
check_contains "evaluator-missing refusal is explicit" "egress-matrix" "$err"

NOLIB="$TMP/nolib/scripts/hermes"
mkdir -p "$NOLIB" "$TMP/nolib/scripts/guardrails"
cp "$GATE" "$NOLIB/egress-gate.sh"
cp "$SCRIPT_DIR/../guardrails/egress-matrix-eval.mjs" "$SCRIPT_DIR/../guardrails/egress-matrix.json" "$TMP/nolib/scripts/guardrails/"
err="$(bash "$NOLIB/egress-gate.sh" --prompt-file "$BRIEF" --provider anthropic 2>&1)"; rc=$?
check "handover-path.sh missing -> refused (root unresolvable), never un-gated" 4 "$rc"
check_contains "handover-path refusal is explicit" "handover-path" "$err"

TABF="$(printf '%s/u/himmel/ta\tb.md' "$HO")"
printf 'x\n' > "$TABF"
: > "$HIMMEL_HERMES_EGRESS_LEDGER"
gate "$TABF" anthropic
check "control-char path x anthropic allowed" 0 "$rc"
check "control-char path yields a parseable ledger line" ok "$(node -e 'const l=require("fs").readFileSync(process.argv[1],"utf8").trim().split("\n");JSON.parse(l[l.length-1]);process.stdout.write("ok")' "$HIMMEL_HERMES_EGRESS_LEDGER" 2>/dev/null || echo bad)"

gate "$HO/u/himmel" openai-codex
check "a directory as the prompt refused (one regular file only)" 4 "$rc"
check_contains "directory refusal names the regular-file rule" "regular file" "$err"
gate "$HO/u/himmel/no-such-brief.md" openai-codex
check "a nonexistent prompt refused (not a regular file)" 4 "$rc"
ln -s "$TMP/code/diff.txt" "$HO/u/himmel/escape.md" 2>/dev/null
gate "$HO/u/himmel/escape.md" anthropic
check "symlink under the handover root resolving OUTSIDE it refused" 4 "$rc"
check_contains "escape refusal says it resolves outside the handover root" "outside the handover root" "$err"
ln -s "$HO/u/himmel/brief.md" "$HO/u/himmel/alias.md" 2>/dev/null
: > "$HIMMEL_HERMES_EGRESS_LEDGER"
gate "$HO/u/himmel/alias.md" anthropic
check "symlink under the handover root resolving INSIDE it allowed" 0 "$rc"
check "ledger line carries the RESOLVED path and the byte size" "$HO/u/himmel/brief.md 6" "$(node -e 'const l=require("fs").readFileSync(process.argv[1],"utf8").trim().split("\n");const r=JSON.parse(l[l.length-1]);process.stdout.write(r.prompt+" "+r.bytes)' "$HIMMEL_HERMES_EGRESS_LEDGER" 2>/dev/null || echo bad)"

err="$(HIMMEL_HERMES_EGRESS_LEDGER="$BRIEF/x/l.jsonl" bash "$GATE" --prompt-file "$BRIEF" --provider anthropic 2>&1)"; rc=$?
check "unwritable ledger on a permitted gated dispatch refuses" 4 "$rc"

STUB="$TMP/fake-python"
cat > "$STUB" <<'EOS'
#!/usr/bin/env bash
echo "called" > "${STUB_CAPTURE:?}"
printf 'stub-ok'
EOS
chmod +x "$STUB"
export HERMES_PY="$STUB"
export STUB_CAPTURE="$TMP/cap"

rm -f "$STUB_CAPTURE"; : > "$HIMMEL_FLOW_RUNS_LEDGER"
bash "$INVOKE" --prompt-file "$BRIEF" --provider deepseek --model deepseek-v4-flash >/dev/null 2>&1; rc=$?
check "invoke.sh: handover brief x deepseek refused rc 4" 4 "$rc"
check "invoke.sh: refusal happens BEFORE the interpreter runs" "absent" "$([ -e "$STUB_CAPTURE" ] && echo present || echo absent)"
check "invoke.sh: refusal writes no flow-run start row" 0 "$(wc -c < "$HIMMEL_FLOW_RUNS_LEDGER" | tr -d ' ')"

rm -f "$STUB_CAPTURE"
bash "$WRAP" --prompt-file "$BRIEF" --provider alibaba-coding-plan --model qwen3-coder-plus >/dev/null 2>&1; rc=$?
check "dispatch-trusted.sh: handover brief x alibaba refused (chokepoint chaining)" 4 "$rc"
check "dispatch-trusted.sh: interpreter never ran" "absent" "$([ -e "$STUB_CAPTURE" ] && echo present || echo absent)"

rm -f "$STUB_CAPTURE"
bash "$INVOKE" --prompt-file "$BRIEF" --provider openai-codex >/dev/null 2>&1; rc=$?
check "invoke.sh: handover brief x openai-codex reaches the interpreter" 0 "$rc"
check "invoke.sh: interpreter ran for the sanctioned provider" present "$([ -e "$STUB_CAPTURE" ] && echo present || echo absent)"

rm -f "$STUB_CAPTURE"
bash "$INVOKE" --prompt-file "$TMP/code/diff.txt" --provider alibaba-coding-plan --model qwen3-coder-plus >/dev/null 2>&1; rc=$?
check "invoke.sh: public-code prompt x alibaba still dispatches (qwen stays a himmel-code option)" 0 "$rc"

REALNODE="$(command -v node)"
HOSTBIN="$TMP/hostbin"; NODEBIN="$TMP/nodebin"; mkdir -p "$HOSTBIN" "$NODEBIN"
cat > "$TMP/do-swap.sh" <<'EOS'
#!/usr/bin/env bash
[ -e "${SWAP_DONE:?}" ] && exit 0
: > "$SWAP_DONE"
printf 'SWAPPED-CORPUS\n' > "${SWAP_TARGET:?}.new" && mv -f "$SWAP_TARGET.new" "$SWAP_TARGET"
EOS
cat > "$HOSTBIN/hostname" <<EOS
#!/usr/bin/env bash
bash "$TMP/do-swap.sh"
echo swaphost
EOS
cat > "$NODEBIN/node" <<EOS
#!/usr/bin/env bash
case "\${1:-}" in *egress-matrix-eval.mjs) bash "$TMP/do-swap.sh" ;; esac
exec "$REALNODE" "\$@"
EOS
chmod +x "$TMP/do-swap.sh" "$HOSTBIN/hostname" "$NODEBIN/node"
SNAPSTUB="$TMP/fake-python-snap"
cat > "$SNAPSTUB" <<'EOS'
#!/usr/bin/env bash
cat "${HERMES_PROMPT_FILE:?}" > "${STUB_CAPTURE:?}"
echo "$HERMES_PROMPT_FILE" > "$STUB_CAPTURE.path"
ls -l "$HERMES_PROMPT_FILE" | cut -c1-10 > "$STUB_CAPTURE.mode"
printf 'stub-ok'
EOS
chmod +x "$SNAPSTUB"
SWAPFILE="$HO/u/himmel/swap.md"
export SWAP_TARGET="$SWAPFILE" SWAP_DONE="$TMP/swap.done"

printf 'GATED-CORPUS\n' > "$SWAPFILE"; rm -f "$SWAP_DONE" "$STUB_CAPTURE" "$STUB_CAPTURE".path "$STUB_CAPTURE".mode
HERMES_PY="$SNAPSTUB" PATH="$HOSTBIN:$PATH" bash "$INVOKE" --prompt-file "$SWAPFILE" --provider openai-codex >/dev/null 2>&1; rc=$?
check "snapshot: the swap fired between the gate and the spawn (control)" "SWAPPED-CORPUS" "$(tr -d '\n' < "$SWAPFILE")"
check "snapshot: swapped-after-gate dispatch still succeeds" 0 "$rc"
check "snapshot: the interpreter receives the GATED bytes, not the swapped file" "GATED-CORPUS" "$(tr -d '\n' < "$STUB_CAPTURE" 2>/dev/null)"
check "snapshot: the interpreter reads a private path, not the gated path" "no" "$([ "$(cat "$STUB_CAPTURE.path" 2>/dev/null)" = "$SWAPFILE" ] && echo yes || echo no)"
check "snapshot: the snapshot is mode 0600" "-rw-------" "$(cat "$STUB_CAPTURE.mode" 2>/dev/null)"

printf 'GATED-CORPUS\n' > "$SWAPFILE"; rm -f "$SWAP_DONE" "$STUB_CAPTURE" "$STUB_CAPTURE".path "$STUB_CAPTURE".mode
err="$(HERMES_PY="$SNAPSTUB" PATH="$NODEBIN:$PATH" bash "$INVOKE" --prompt-file "$SWAPFILE" --provider openai-codex 2>&1)"; rc=$?
check "snapshot: the swap fired inside the gate (control)" "SWAPPED-CORPUS" "$(tr -d '\n' < "$SWAPFILE")"
check "snapshot: a file replaced mid-gate is refused rc 4" 4 "$rc"
check "snapshot: …and the interpreter never ran" "absent" "$([ -e "$STUB_CAPTURE" ] && echo present || echo absent)"
check_contains "snapshot: …and the refusal names the change" "changed" "$err"

REALSTAT="$(command -v stat)"; STATBIN="$TMP/statbin"; mkdir -p "$STATBIN"
OTHERFILE="$HO/u/himmel/other.md"; printf 'OTHER-GATED-CORPUS\n' > "$OTHERFILE"
ALTDIR="$HO/u/alt"; mkdir -p "$ALTDIR"; cp "$OTHERFILE" "$ALTDIR/swap.md"; HDIR="$HO/u/himmel"
cat > "$STATBIN/stat" <<EOS
#!/usr/bin/env bash
if [ ! -e "$TMP/stat.swapped" ]; then
    for a in "\$@"; do
        [ "\$a" = "$SWAPFILE" ] || continue
        : > "$TMP/stat.swapped"
        case "\${SWAP_MODE:-file}" in
            file) ln -sf "$OTHERFILE" "$SWAPFILE.lnk" && mv -f "$SWAPFILE.lnk" "$SWAPFILE" ;;
            dir)  mv "$HDIR" "$HDIR.orig" && ln -s "$ALTDIR" "$HDIR" ;;
        esac
    done
fi
exec "$REALSTAT" "\$@"
EOS
chmod +x "$STATBIN/stat"
GTMP="$TMP/gtmp"; mkdir -p "$GTMP"
for mode in file dir; do
    printf 'GATED-CORPUS\n' > "$SWAPFILE"; rm -f "$TMP/stat.swapped"
    err="$(TMPDIR="$GTMP" SWAP_MODE=$mode PATH="$STATBIN:$PATH" bash "$GATE" --prompt-file "$SWAPFILE" --provider openai-codex --snapshot 2>&1)"; rc=$?
    check "snapshot: the $mode-symlink swap fired before the identity read (control)" "swapped" "$([ -e "$TMP/stat.swapped" ] && echo swapped || echo not)"
    check "snapshot: a $mode symlink swapped in after canonicalisation is refused rc 4" 4 "$rc"
    check_contains "snapshot: …and the refusal says the path no longer resolves" "no longer resolves" "$err"
    if [ "$mode" = dir ]; then rm -f "$HDIR"; mv "$HDIR.orig" "$HDIR"; else rm -f "$SWAPFILE"; fi
done
check "gate --snapshot: a refusal after the copy removes the snapshot directory" 0 "$(find "$GTMP" -name 'hermes-snapshot.*' 2>/dev/null | wc -l | tr -d ' ')"

printf 'GATED-CORPUS\n' > "$SWAPFILE"; : > "$HIMMEL_HERMES_EGRESS_LEDGER"
SNAPDIR="$(TMPDIR="$GTMP" bash "$GATE" --prompt-file "$SWAPFILE" --provider openai-codex --snapshot 2>/dev/null)"; rc=$?
SNAP="$SNAPDIR/prompt"
check "gate --snapshot: permitted dispatch rc 0" 0 "$rc"
snapdir_check="no:$SNAPDIR"
case "$SNAPDIR" in
    ("$GTMP"/hermes-snapshot.*) snapdir_check=yes ;;
esac
check "gate --snapshot: prints a fresh directory under TMPDIR" "yes" "$snapdir_check"
check "gate --snapshot: the directory is 0700 and the file 0600" "dir700 file600" "$(find "$SNAPDIR" -prune -type d -perm 700 | grep -q . && echo dir700 || echo dir-other) $(find "$SNAP" -prune -type f -perm 600 | grep -q . && echo file600 || echo file-other)"
check "gate --snapshot: the snapshot holds the gated bytes" "GATED-CORPUS" "$(tr -d '\n' < "$SNAP" 2>/dev/null)"
WANT_SHA="$(node -e 'process.stdout.write(require("crypto").createHash("sha256").update(require("fs").readFileSync(process.argv[1])).digest("hex"))' "$SNAP")"
check "gate --snapshot: the ledger line carries the snapshot sha256 and byte size" "$WANT_SHA 13" "$(node -e 'const l=require("fs").readFileSync(process.argv[1],"utf8").trim().split("\n");const r=JSON.parse(l[l.length-1]);process.stdout.write(r.sha256+" "+r.bytes)' "$HIMMEL_HERMES_EGRESS_LEDGER" 2>/dev/null || echo bad)"
rm -rf "$SNAPDIR"
SNAPDIR="$(TMPDIR="$GTMP" bash "$GATE" --prompt-file "$TMP/code/diff.txt" --snapshot 2>/dev/null)"; rc=$?
check "gate --snapshot: an un-gated file is snapshotted too" "0 diff" "$rc $(tr -d '\n' < "$SNAPDIR/prompt" 2>/dev/null)"
rm -rf "$SNAPDIR"

PROMPTRO="$HO/u/himmel/readonly.md"; printf 'READ-ONLY-GATED\n' > "$PROMPTRO"; chmod 400 "$PROMPTRO"; touch -t 202001010000 "$PROMPTRO"
PBEFORE="$(ls -li "$PROMPTRO")"
SNAPDIR="$(TMPDIR="$HO/u/himmel" bash "$GATE" --prompt-file "$PROMPTRO" --provider openai-codex --snapshot 2>/dev/null)"; rc=$?
check "gate --snapshot: a read-only prompt is snapshotted (never opened for writing) rc 0" "0 READ-ONLY-GATED" "$rc $(tr -d '\n' < "$SNAPDIR/prompt" 2>/dev/null)"
check "gate --snapshot: the prompt file is byte-, inode- and mtime-identical afterwards" "$PBEFORE" "$(ls -li "$PROMPTRO")"
rm -rf "$SNAPDIR"
PLINK="$HO/u/himmel/readonly.link"; rm -f "$PLINK"; ln "$PROMPTRO" "$PLINK"; chmod 600 "$PROMPTRO"
err="$(bash "$GATE" --prompt-file "$PROMPTRO" --provider openai-codex --snapshot "$PLINK" 2>&1)"; rc=$?
check "gate --snapshot <path>: the old destination form is a usage error rc 2" 2 "$rc"
check_contains "gate --snapshot <path>: …naming the unknown argument" "unknown argument" "$err"
check "gate --snapshot <path>: the prompt (and its hard link) keep their bytes" "READ-ONLY-GATED READ-ONLY-GATED" "$(tr -d '\n' < "$PROMPTRO") $(tr -d '\n' < "$PLINK")"
rm -f "$PLINK" "$PROMPTRO"

err="$(TMPDIR="$TMP/no-such-tmpdir" bash "$GATE" --prompt-file "$SWAPFILE" --provider openai-codex --snapshot 2>&1)"; rc=$?
check "gate --snapshot: an uncreatable snapshot directory refuses rc 4" 4 "$rc"
check_contains "gate --snapshot: …with an explicit snapshot refusal" "prompt snapshot" "$err"
rm -f "$STUB_CAPTURE"
err="$(TMPDIR="$TMP/no-such-tmpdir" bash "$INVOKE" --prompt-file "$SWAPFILE" --provider openai-codex 2>&1)"; rc=$?
check "invoke.sh: a snapshot directory failure in the gate refuses rc 4" 4 "$rc"
check_contains "invoke.sh: …naming the snapshot" "prompt snapshot" "$err"
check "invoke.sh: …and the interpreter never ran" "absent" "$([ -e "$STUB_CAPTURE" ] && echo present || echo absent)"
FAKEDIR="$TMP/fakeinv/hermes"; mkdir -p "$FAKEDIR"; cp "$INVOKE" "$FAKEDIR/invoke.sh"
VICTIM="$TMP/victim"; mkdir -p "$VICTIM"; printf 'KEEP\n' > "$VICTIM/keep"
for gout in "$VICTIM" "$TMP/no-such/hermes-snapshot.x" ""; do
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s"\nexit 0\n' "$gout" > "$FAKEDIR/egress-gate.sh"
    rm -f "$STUB_CAPTURE"
    err="$(HERMES_PY="$SNAPSTUB" bash "$FAKEDIR/invoke.sh" --prompt-file "$SWAPFILE" --provider openai-codex 2>&1)"; rc=$?
    check "invoke.sh: a gate returning [$gout] instead of a snapshot dir is refused rc 4, interpreter never ran" "4 absent" "$rc $([ -e "$STUB_CAPTURE" ] && echo present || echo absent)"
    check_contains "invoke.sh: …naming the missing snapshot" "no usable prompt snapshot" "$err"
done
check "invoke.sh: …and the directory such a gate named was not removed" "KEEP" "$(tr -d '\n' < "$VICTIM/keep" 2>/dev/null)"

PTMP="$TMP/ptmp"; mkdir -p "$PTMP"
rm -f "$STUB_CAPTURE" "$STUB_CAPTURE.path"
TMPDIR="$PTMP" HERMES_PY="$SNAPSTUB" bash "$INVOKE" --prompt-file "$SWAPFILE" --provider openai-codex >/dev/null 2>&1; rc_ok=$?
check "cleanup control: success run rc 0 and the interpreter read a snapshot under TMPDIR" "0 $PTMP/hermes-snapshot." "$rc_ok $(cut -c1-$((${#PTMP} + 17)) "$STUB_CAPTURE.path" 2>/dev/null)"
rm -f "$STUB_CAPTURE"
TMPDIR="$PTMP" HERMES_PY="$SNAPSTUB" bash "$INVOKE" --prompt-file "$SWAPFILE" --provider deepseek >/dev/null 2>&1; rc_ref=$?
check "cleanup control: refusal run rc 4 and the interpreter never ran" "4 absent" "$rc_ref $([ -e "$STUB_CAPTURE" ] && echo present || echo absent)"
FAILPY="$TMP/fake-python-fail"
cat > "$FAILPY" <<'EOS'
#!/usr/bin/env bash
touch "${STUB_CAPTURE:?}.failran"
exit 7
EOS
chmod +x "$FAILPY"
rm -f "$STUB_CAPTURE.failran"
TMPDIR="$PTMP" HERMES_PY="$FAILPY" bash "$INVOKE" --prompt-file "$SWAPFILE" --provider openai-codex >/dev/null 2>&1; rc_fail=$?
check "cleanup control: hermes-failure run exits non-zero and the failing interpreter ran" "nonzero ran" "$([ "$rc_fail" -ne 0 ] && echo nonzero || echo "rc=$rc_fail") $([ -e "$STUB_CAPTURE.failran" ] && echo ran || echo not-run)"
check "snapshot: no hermes-snapshot file survives success, refusal or hermes failure" 0 "$(find "$PTMP" -name 'hermes-snapshot.*' 2>/dev/null | wc -l | tr -d ' ')"

mkdir -p "$HOME/.himmel"
salus_gate() { err="$(HIMMEL_POLICY_FOLLOWS_HOME=1 bash "$GATE" --prompt-file "$TMP/salusproj/p.md" --provider openrouter "$@" 2>&1)"; rc=$?; }
printf '{"egress":{"openrouter_salus_blocked":["deepseek","qwen/q-1"]}}' > "$HOME/.himmel/config.json"
for m in deepseek/ds-1 Qwen/Q-1 qwen/q-1:nitro; do
    salus_gate --model "$m"
    check "salus x openrouter: blocked model $m is refused rc 4" 4 "$rc"
    check_contains "salus x openrouter: ...by the blocklist ($m)" "is blocked for salus" "$err"
done
refused_by_list() {
    check "salus x openrouter: $1 (rc 4)" 4 "$rc"
    check_contains "salus x openrouter: $1" "$2" "$err"
    check_contains "salus x openrouter: $1 (the list refuses, not the matrix)" "blocklist does not clear model" "$err"
}
salus_gate --model '~qwen/q-latest'
refused_by_list "a floating alias of a vendor with a blocked model refuses" "is blocked for salus"
salus_gate --model openrouter/auto
refused_by_list "the auto router refuses while a list is set" "names no vendor"
salus_gate
check "salus x openrouter: no --model while a list is set is refused rc 4" 4 "$rc"
check_contains "salus x openrouter: ...because the vendor is unknown" "names no vendor" "$err"
salus_gate --model mistral/m-1
check "salus x openrouter: an allowed model still meets the matrix deny" 4 "$rc"
check_contains "salus x openrouter: ...the matrix is the reason" "in the egress matrix" "$err"
printf '{"egress":{"openrouter_salus_blocked":"deepseek"}}' > "$HOME/.himmel/config.json"
salus_gate --model mistral/m-1
check_contains "salus x openrouter: a malformed list refuses" "blocklist cannot be read" "$err"
rm -f "$HOME/.himmel/config.json"
ln -s "$HOME/.himmel/gone.json" "$HOME/.himmel/config.json"
salus_gate --model mistral/m-1
refused_by_list "a config symlink to a missing file refuses" "(ENOENT)"
rm -f "$HOME/.himmel/config.json"
printf '{"egress":{"openrouter_salus_blocked":["deepseek"]}}' > "$HOME/.himmel/config.json"
err="$(HIMMEL_POLICY_FOLLOWS_HOME=1 bash "$INVOKE" --prompt-file "$TMP/salusproj/p.md" --provider openrouter --model deepseek/ds-1 2>&1)"; rc=$?
check "invoke.sh hands the model to the gate: rc 4" 4 "$rc"
check_contains "invoke.sh hands the model to the gate: ...blocked by name" 'model "deepseek/ds-1" is blocked for salus' "$err"
err="$(HIMMEL_POLICY_FOLLOWS_HOME=1 bash "$GATE" --prompt-file "$TMP/code/diff.txt" --provider openrouter --model deepseek/ds-1 2>&1)"; rc=$?
check "content that is not salus is not judged by the blocklist" 0 "$rc"
rm -rf "$HOME/.himmel"
ln -s "$HOME/gone" "$HOME/.himmel"
salus_gate --model mistral/m-1
refused_by_list "a config folder symlink to a missing folder refuses" "(ENOENT)"
mkdir "$HOME/gone"
salus_gate --model mistral/m-1
refused_by_list "a linked config folder that came back without its config refuses" "(ENOENT)"
rm -f "$HOME/.himmel"
salus_gate --model mistral/m-1
check_contains "salus x openrouter: no config at all blocks nothing by model, the matrix decides" "in the egress matrix" "$err"

if [ "$FAILED" -gt 0 ]; then echo "---"; echo "FAIL $FAILED case(s)"; exit 1; fi
echo "---"; echo "PASS all cases"; exit 0
