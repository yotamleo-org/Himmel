#!/usr/bin/env bash
# Platform guard: POSIX bash 3.2+ suite.
# test-vm-guest-excludes.sh — hermetic coverage for scripts/lib/vm-guest-excludes.sh
#: the host->guest copy must never carry the gitignored-but-present
# secret set (.env, .env.*, *.local.json incl. .claude/settings.local.json), and
# the guest must be ASSERTED clean. No VM, no network, no live .env: every case
# runs on a throwaway fixture tree holding STUB secrets, with ssh/rsync stubbed
# on PATH where a caller script is exercised.
#
# T1 is the RED control: it copies the fixture through the PRE-FIX path (an
# exclude-free tar) and proves the scanner sees the leak — a control that cannot
# fail is not evidence.
#
# Platform: linux/macOS bash (tar, find, rsync optional). Usage:
#   bash scripts/lib/test-vm-guest-excludes.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LIB="$REPO_ROOT/scripts/lib/vm-guest-excludes.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/test-vm-guest-excludes.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT

FAILED=0
pass() { echo "PASS $1"; }
fail_case() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

if [ ! -f "$LIB" ]; then
  fail_case "T0 $LIB missing (RED: helper not implemented)"
  echo "RESULT: $FAILED failure(s)"; exit 1
fi
# shellcheck source=scripts/lib/vm-guest-excludes.sh
. "$LIB"
# shellcheck source=scripts/lib/timeout-bin.sh
. "$REPO_ROOT/scripts/lib/timeout-bin.sh"

FIX="$WORK/host"
mkdir -p "$FIX/.claude" "$FIX/sub/deep" "$FIX/.git/hooks" "$FIX/scripts"
for f in .env .env.local sub/.env sub/deep/.env.production .claude/settings.local.json \
         sub/thing.local.json; do
  echo "SECRET=STUB" > "$FIX/$f"
done
echo "KEY=placeholder" > "$FIX/.env.example"
echo keep > "$FIX/keep.txt"
echo keep > "$FIX/scripts/run.sh"

PRE="$WORK/guest-prefix"; mkdir -p "$PRE"
tar -C "$FIX" -cf - . | tar -C "$PRE" -xf -
out=$(vm_guest_scan "$PRE" full 2>&1); rc=$?
if [ "$rc" -ne 0 ] && grep -q '/\.env$' <<< "$out" && grep -q 'settings\.local\.json' <<< "$out"; then
  pass "T1 RED control: exclude-free copy leaks .env + settings.local.json and the scan flags it"
else
  fail_case "T1 control could not fail (rc=$rc): $out"
fi

TARX=(); while IFS= read -r _x; do TARX+=("$_x"); done < <(vm_guest_tar_excludes)
GT="$WORK/guest-tar"; mkdir -p "$GT"
tar -C "$FIX" "${TARX[@]}" -cf - . | tar -C "$GT" -xf -
if vm_guest_scan "$GT" full >/dev/null 2>&1 && [ -f "$GT/keep.txt" ] && [ -f "$GT/scripts/run.sh" ]; then
  pass "T2 tar + shared excludes: full-profile scan clean, non-secret files kept"
else
  fail_case "T2 tar+excludes left a secret or dropped a file: $(vm_guest_scan "$GT" full 2>&1)"
fi
for f in .env .env.local sub/.env sub/deep/.env.production .claude/settings.local.json sub/thing.local.json; do
  [ -e "$GT/$f" ] && fail_case "T2 $f crossed the boundary via tar"
done

( set -f; vm_guest_tar_excludes >/dev/null; case $- in *f*) exit 0 ;; *) exit 1 ;; esac )
r_on=$?
( set +f; vm_guest_tar_excludes >/dev/null; case $- in *f*) exit 1 ;; *) exit 0 ;; esac )
r_off=$?
if [ "$r_on" -eq 0 ] && [ "$r_off" -eq 0 ]; then
  pass "T2b tar-excludes emitter preserves the caller's noglob setting"
else fail_case "T2b emitter clobbered noglob (kept-on rc=$r_on, kept-off rc=$r_off)"; fi

if command -v rsync >/dev/null 2>&1; then
  RSX=(); while IFS= read -r _x; do RSX+=("$_x"); done < <(vm_guest_rsync_excludes)
  GR="$WORK/guest-rsync"; mkdir -p "$GR"
  rsync -a "${RSX[@]}" "$FIX/" "$GR/"
  if vm_guest_scan "$GR" full >/dev/null 2>&1 && [ -f "$GR/keep.txt" ] && [ -f "$GR/.env.example" ]; then
    pass "T3 rsync + shared excludes: full-profile scan clean, public .env.example kept"
  else
    fail_case "T3 rsync+excludes left a secret: $(vm_guest_scan "$GR" full 2>&1)"
  fi
  GR2="$WORK/guest-rsync2"; mkdir -p "$GR2"
  rsync -a "${RSX[@]}" "$FIX/.env" "$FIX/keep.txt" "$GR2/"
  if [ ! -e "$GR2/.env" ] && [ -f "$GR2/keep.txt" ]; then
    pass "T3b rsync excludes also filter a named top-level file source"
  else
    fail_case "T3b named .env source crossed via rsync"
  fi
else
  echo "SKIP T3 rsync absent"
fi

ONLY="$WORK/only-local"; mkdir -p "$ONLY/.claude"
echo x > "$ONLY/.claude/settings.local.json"; echo x > "$ONLY/.env.example"
if vm_guest_scan "$ONLY" env >/dev/null 2>&1 && ! vm_guest_scan "$ONLY" full >/dev/null 2>&1; then
  pass "T4 env profile passes a guest-created *.local.json; full flags it; .env.example exempt"
else
  fail_case "T4 profile split wrong"
fi
ENVD="$WORK/env-dirty"; mkdir -p "$ENVD/home"; echo x > "$ENVD/home/.env"
if ! vm_guest_scan "$ENVD" env >/dev/null 2>&1; then
  pass "T4b env profile flags a nested .env"
else
  fail_case "T4b env profile missed a nested .env"
fi

LNK_TGT="$WORK/link-target"; mkdir -p "$LNK_TGT/sub"; echo x > "$LNK_TGT/sub/.env"
ln -s "$LNK_TGT" "$WORK/link-root"
if ! vm_guest_scan "$WORK/link-root" env >/dev/null 2>&1; then
  pass "T4c a symlinked scan root is followed and its .env is flagged"
else
  fail_case "T4c a symlinked scan root passed as clean (secret hidden behind the link)"
fi

STUB_PROFILE='{"lanes": [], "profileAllowlist": [], "profileAllowlistScope": ["codex-exec","hermes-oneshot"]}'
lane_fixture() {
  local d="$WORK/lanes-$1"; mkdir -p "$d/scripts/lanes"
  printf '%s\n' "$2" > "$d/scripts/lanes/lanes.local.json"
  printf '%s' "$d"
}
D=$(lane_fixture stub "$STUB_PROFILE")
if [ -n "$(find "$D" -name '*.local.json' ! -type d -print)" ]; then
  pass "TL0 control: the 117-byte inert profile is flagged by the NAME-only scan (the pre-fix behaviour)"
else fail_case "TL0 fixture is not a *.local.json"; fi
if vm_guest_scan "$D" full >/dev/null 2>&1; then
  pass "TL1 GREEN: the inert lanes profile himmelctl writes no longer trips the full scan"
else fail_case "TL1 the inert lanes profile still trips the full scan: $(vm_guest_scan "$D" full 2>&1)"; fi

if command -v node >/dev/null 2>&1; then
  PD="$WORK/lanes-producer"; mkdir -p "$PD/scripts/lanes"
  ( cd "$REPO_ROOT" && node --input-type=module -e '
      const w = await import("./scripts/lanes/set-lane-override.mjs");
      const f = process.argv[1];
      w.writeProfileAllowlist(f, ["codex-exec"], ["codex-exec", "hermes-oneshot"]);
      ' "$PD/scripts/lanes/lanes.local.json" ) >/dev/null 2>&1
  if [ -s "$PD/scripts/lanes/lanes.local.json" ] && vm_guest_scan "$PD" full >/dev/null 2>&1; then
    pass "TL2 the wizard's own writer output ($(wc -c < "$PD/scripts/lanes/lanes.local.json") bytes) passes the full scan"
  else fail_case "TL2 writer output missing or flagged: $(cat "$PD/scripts/lanes/lanes.local.json" 2>&1)"; fi
  want=$(cd "$REPO_ROOT" && node -e 'console.log(require("./scripts/himmelctl/lib/adopter-profile.js").V1_LANES.map((l)=>l.registryId).sort().join(" "))' 2>&1)
  have=$(_vm_guest_inert_lanes_test | grep -o '(codex-exec|[a-z|-]*)' | head -1 | tr -d '()' | tr '|' '\n' | sort | tr '\n' ' ')
  if [ "$want " = "$have" ]; then pass "TL3 scan vocabulary == PROFILE_LANE_REGISTRY_IDS ($want)"
  else fail_case "TL3 scan vocabulary [$have] drifted from the wizard's registry ids [$want] — update both spellings"; fi
else
  echo "SKIP TL2/TL3 (no node on PATH — the producer + vocabulary pins were NOT verified)"
fi

must_trip() {
  if vm_guest_scan "$2" full >/dev/null 2>&1; then fail_case "TL$1 passed as clean (must trip the full scan)"
  else pass "TL$1 still trips the full scan"; fi
}
must_trip "f a key outside the profile shape (\"token\")" \
  "$(lane_fixture extrakey '{"lanes": [], "token": "STUB"}')"
must_trip "g a free-text value in the allowlist (credential-shaped id)" \
  "$(lane_fixture badid '{"lanes": [], "profileAllowlist": ["sk-live-0123456789abcdef"], "profileAllowlistScope": ["codex-exec"]}')"
must_trip "h an id outside the closed vocabulary in a lane entry" \
  "$(lane_fixture badentry '{"lanes": [{"id": "haiku", "probe": {"kind": "never"}}]}')"
must_trip "i1 an invalid probe kind alone (\"env\", no extra field)" \
  "$(lane_fixture badkind '{"lanes": [{"id": "codex-exec", "probe": {"kind": "env"}}]}')"
must_trip "i2 a VALID probe kind (\"always\") plus an extra field" \
  "$(lane_fixture badprobe '{"lanes": [{"id": "codex-exec", "probe": {"kind": "always", "name": "STUB"}}]}')"
must_trip "j an empty / non-JSON file" "$(lane_fixture empty '')"
K1="$WORK/lanes-otherpath"; mkdir -p "$K1/.claude" "$K1/scripts/lanes"
printf '%s\n' "$STUB_PROFILE" > "$K1/.claude/settings.local.json"
must_trip "k1 inert bytes at .claude/settings.local.json" "$K1"
K2="$WORK/lanes-othername"; mkdir -p "$K2/scripts/lanes"
printf '%s\n' "$STUB_PROFILE" > "$K2/scripts/lanes/other.local.json"
must_trip "k2 inert bytes at scripts/lanes/other.local.json" "$K2"
L1="$WORK/lanes-symlink"; mkdir -p "$L1/scripts/lanes"
printf '%s\n' "$STUB_PROFILE" > "$L1/real.json"; ln -s ../../real.json "$L1/scripts/lanes/lanes.local.json"
must_trip "l a symlink named lanes.local.json" "$L1"
M1=$(lane_fixture big "$STUB_PROFILE"); head -c 2048 /dev/zero | tr '\0' ' ' >> "$M1/scripts/lanes/lanes.local.json"
must_trip "m an inert shape padded past 1 KiB" "$M1"
must_trip "o1 a space inside a vocabulary string (\"codex- exec\")" \
  "$(lane_fixture innerspace '{"lanes": [], "profileAllowlist": ["codex- exec"]}')"
must_trip "o2 a tab inside a vocabulary string" \
  "$(lane_fixture innertab "$(printf '{"lanes": [], "profileAllowlist": ["codex\texec"]}')")"
must_trip "o3 a space padding a vocabulary string (\" codex-exec\")" \
  "$(lane_fixture padspace '{"lanes": [], "profileAllowlist": [" codex-exec"]}')"
must_pass() {
  if vm_guest_scan "$2" full >/dev/null 2>&1; then pass "TL$1 passes the full scan"
  else fail_case "TL$1 flagged: $(vm_guest_scan "$2" full 2>&1)"; fi
}
must_pass "p1 compact (no whitespace) inert profile" \
  "$(lane_fixture compact '{"lanes":[],"profileAllowlist":["codex-exec"],"profileAllowlistScope":["codex-exec","hermes-oneshot"]}')"
must_pass "p2 indent-2 multi-line inert profile" \
  "$(lane_fixture multiline "$(printf '{\n  "lanes": [\n    {\n      "id": "codex-exec",\n      "probe": {\n        "kind": "always"\n      }\n    }\n  ],\n  "profileAllowlist": [\n    "codex-exec"\n  ]\n}')")"
must_pass "p3 CRLF line endings" \
  "$(lane_fixture crlf "$(printf '{\r\n  "lanes": [],\r\n  "profileAllowlist": []\r\n}')")"
must_pass "p4 the base of the i1/i2 pair: a lane entry with a valid probe and no extra field" \
  "$(lane_fixture okprobe '{"lanes": [{"id": "codex-exec", "probe": {"kind": "always"}}]}')"
if vm_guest_scan "$(lane_fixture envprof '{"lanes": [], "token": "STUB"}')" env >/dev/null 2>&1; then
  pass "TLn env profile still ignores *.local.json"; else fail_case "TLn env profile changed"; fi

# shellcheck disable=SC2317,SC2329  # invoked indirectly by vm_guest_assert_clean
local_runner_early() { bash -c "$1"; }
SPD="$WORK/sp ace/tree"; mkdir -p "$SPD/sub"; echo x > "$SPD/sub/.env"
SPC="$WORK/sp ace/clean"; mkdir -p "$SPC"; echo keep > "$SPC/keep.txt"
if ! vm_guest_scan "$SPD" env >/dev/null 2>&1 && vm_guest_scan "$SPC" env >/dev/null 2>&1; then
  pass "T4d a spaced scan root is scanned: leak flagged, clean tree passes"
else fail_case "T4d spaced root refused or mis-scanned: $(vm_guest_scan "$SPD" env 2>&1 | head -2)"; fi
if vm_guest_assert_clean local_runner_early "$SPC" full >/dev/null 2>&1 \
   && ! vm_guest_assert_clean local_runner_early "$SPD" full >/dev/null 2>&1; then
  pass "T4d2 assert_clean works through a runner on a spaced root"
else fail_case "T4d2 assert_clean on a spaced root wrong"; fi

NST_T="$WORK/nest-target"; mkdir -p "$NST_T/proj"; echo x > "$NST_T/proj/.env"
NST_R="$WORK/nest-root"; mkdir -p "$NST_R/home"; ln -s "$NST_T" "$NST_R/home/checkout"
out=$(vm_guest_scan "$NST_R" env 2>&1); rc=$?
if [ "$rc" -ne 0 ] && grep -q '/proj/\.env$' <<< "$out"; then
  pass "T4e a .env behind a nested directory symlink is flagged"
else fail_case "T4e nested symlinked dir passed as clean (rc=$rc): $out"; fi

HOP_B="$WORK/hop-b"; mkdir -p "$HOP_B"; echo x > "$HOP_B/.env.prod"
HOP_A="$WORK/hop-a"; mkdir -p "$HOP_A"; ln -s "$HOP_B" "$HOP_A/next"
HOP_R="$WORK/hop-root"; mkdir -p "$HOP_R"; ln -s "$HOP_A" "$HOP_R/first"
if ! vm_guest_scan "$HOP_R" env >/dev/null 2>&1; then
  pass "T4f a .env two symlink hops away is flagged"
else fail_case "T4f a two-hop symlinked secret passed as clean"; fi

LP="$WORK/loop-root"; mkdir -p "$LP/a" "$LP/b"; echo keep > "$LP/a/keep.txt"
ln -s "$LP" "$LP/a/up"; ln -s "$LP/b" "$LP/a/to-b"; ln -s "$LP/a" "$LP/b/to-a"
# shellcheck disable=SC2016  # the -c script is meant to expand in the child
lp_out=$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 30} bash -c '. "$1"; vm_guest_scan "$2" env' _ "$LIB" "$LP" 2>&1); lp_rc=$?
if [ "$lp_rc" -eq 0 ] && [ -z "$lp_out" ]; then
  pass "T4g symlink loops (ancestor link, mutual links) terminate clean"
else fail_case "T4g loop scan did not finish clean (rc=$lp_rc): $lp_out"; fi

FL="$WORK/filelink-root"; mkdir -p "$FL"; echo keep > "$FL/plain.txt"
ln -s "$FL/plain.txt" "$FL/flink"; ln -s "$WORK/no-such-target" "$FL/dangling"
if vm_guest_scan "$FL" env >/dev/null 2>&1; then
  pass "T4h file symlinks and dangling symlinks do not fail or flag the scan"
else fail_case "T4h file/dangling symlink broke the scan: $(vm_guest_scan "$FL" env 2>&1)"; fi

FSTUB="$WORK/findstub"; mkdir -p "$FSTUB"
REAL_FIND=$(command -v find)
cat > "$FSTUB/find" <<EOS
#!/bin/sh
printf '%s\n' "\$*" >> "\$FIND_LOG"
exec "$REAL_FIND" "\$@"
EOS
chmod +x "$FSTUB/find"
BND_OK="$WORK/bound-ok"; mkdir -p "$BND_OK"; echo keep > "$BND_OK/keep.txt"
BND_R="$WORK/bound-root"; mkdir -p "$BND_R"
ln -s /usr "$BND_R/sys-link"; ln -s /proc "$BND_R/proc-link"; ln -s / "$BND_R/slash-link"; ln -s "$BND_OK" "$BND_R/ok-link"
: > "$WORK/find.log"
# shellcheck disable=SC2016  # the -c script is meant to expand in the child
bnd_out=$(PATH="$FSTUB:$PATH" FIND_LOG="$WORK/find.log" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 30} bash -c '. "$1"; vm_guest_scan "$2" env' _ "$LIB" "$BND_R" 2>&1); bnd_rc=$?
if [ "$bnd_rc" -eq 0 ] && grep -q -- "^-H $(cd -P "$BND_OK" && pwd -P) " "$WORK/find.log" \
   && ! grep -qE -- '^-H (/|/usr|/proc)( |$)' "$WORK/find.log"; then
  pass "T4i links into /usr, /proc and / are not followed; a normal link target is scanned"
else fail_case "T4i bound wrong (rc=$bnd_rc): $bnd_out; log: $(head -8 "$WORK/find.log")"; fi

if [ "$(id -u)" -ne 0 ]; then
  DN_T="$WORK/deny-target"; mkdir -p "$DN_T/locked"; chmod 000 "$DN_T/locked"
  DN_R="$WORK/deny-root"; mkdir -p "$DN_R"; ln -s "$DN_T" "$DN_R/link"
  dn_out=$(vm_guest_scan "$DN_R" env 2>&1); dn_rc=$?
  chmod 755 "$DN_T/locked"
  if [ "$dn_rc" -ne 0 ] && grep -q 'failed (find rc' <<< "$dn_out"; then
    pass "T4j an unreadable symlink target refuses (rc=$dn_rc) instead of scanning clean"
  else fail_case "T4j unreadable symlink target did not fail closed (rc=$dn_rc): $dn_out"; fi
else echo "SKIP T4j running as root (chmod 000 does not deny)"; fi

sk_cmd=$(vm_guest_scan_cmd "$FL" env)
sk_raw=$(sh -c "$sk_cmd" 2>&1 >/dev/null); sk_rc=$?
sk_std=$(sh -c "$sk_cmd" 2>/dev/null)
if [ "$sk_rc" -eq 0 ] && [ -z "$sk_std" ] && [ "$(grep -c '^scan-skipped: ' <<< "$sk_raw")" -eq 2 ]; then
  pass "T4k file and dangling links print one scan-skipped note each on stderr, stdout stays empty"
else fail_case "T4k skip notes wrong (rc=$sk_rc): std=[$sk_std] err=[$sk_raw]"; fi
sk_err=$(vm_guest_scan "$FL" env 2>&1 >/dev/null); sk_rc=$?
if [ "$sk_rc" -eq 0 ] && grep -q 'did not follow 2 nested link(s)' <<< "$sk_err"; then
  pass "T4k2 vm_guest_scan stays clean and reports the skipped-link count"
else fail_case "T4k2 skipped-link count not reported (rc=$sk_rc): $sk_err"; fi
sk_err=$(vm_guest_scan "$BND_R" env 2>&1 >/dev/null)
if grep -q 'did not follow 3 nested link(s)' <<< "$sk_err"; then
  pass "T4k3 system-tree links (/usr, /proc, /) are counted as skipped"
else fail_case "T4k3 system-tree skips not counted: $sk_err"; fi
SKH="$WORK/skip-hit"; mkdir -p "$SKH"; : > "$SKH/.env"; ln -s "$WORK/no-such-target" "$SKH/dangling"
sk_out=$(vm_guest_scan "$SKH" env 2>/dev/null); sk_rc=$?
if [ "$sk_rc" -eq 1 ] && [ "$sk_out" = "$(cd -P "$SKH" && pwd -P)/.env" ]; then
  pass "T4k4 a real hit still refuses beside skip notes, and the notes are not hits"
else fail_case "T4k4 hit beside skip notes wrong (rc=$sk_rc): $sk_out"; fi
if vm_guest_assert_clean local_runner_early "$FL" env >/dev/null 2>&1; then
  pass "T4k5 assert_clean is not refused by skip notes alone"
else fail_case "T4k5 assert_clean refused a tree with only skipped links"; fi

if [ "$(id -u)" -ne 0 ]; then
  UNS="$WORK/unsearchable"; UNL="$WORK/unsearch-root"; mkdir -p "$UNS/inner" "$UNL"; : > "$UNS/inner/.env"
  ln -s "$UNS/inner" "$UNL/behind"; ln -s "$WORK/no-such-target" "$UNL/dangling"
  UND="$WORK/dangle-only-root"; mkdir -p "$UND"; ln -s "$WORK/no-such-target" "$UND/dangling"
  chmod 000 "$UNS"
  un_raw=$(sh -c "$(vm_guest_scan_cmd "$UNL" env)" 2>&1); un_rc=$?
  un_err=$(vm_guest_scan "$UNL" env 2>&1 >/dev/null); un_src=$?
  ud_raw=$(sh -c "$(vm_guest_scan_cmd "$UND" env)" 2>&1); ud_rc=$?
  chmod 755 "$UNS"
  if [ "$un_rc" -ne 0 ] && [ "$un_src" -ne 0 ] && grep -q '^scan-unscanned: .*/behind$' <<< "$un_raw" \
     && grep -q 'failed (find rc' <<< "$un_err"; then
    pass "T4l link behind an unsearchable ancestor is reported scan-unscanned and REFUSES (rc=$un_rc)"
  else fail_case "T4l unsearchable-ancestor link not refused (rc=$un_rc/$un_src): raw=[$un_raw] err=[$un_err]"; fi
  if [ "$ud_rc" -eq 0 ] && grep -q '^scan-skipped: .*/dangling$' <<< "$ud_raw" && ! grep -q 'scan-unscanned' <<< "$ud_raw"; then
    pass "T4l2 a plain dangling link still does NOT refuse (skip note only)"
  else fail_case "T4l2 a plain dangling link refused or went unreported (rc=$ud_rc): $ud_raw"; fi
else echo "SKIP T4l running as root (chmod 000 does not deny)"; fi

if [ "$(id -u)" -ne 0 ]; then
  N4="$WORK/t4n"; mkdir -p "$N4/out/locked" "$N4/open"; : > "$N4/out/locked/secret"; : > "$N4/open/file"
  chmod 000 "$N4/out/locked"
  t4n_check() {
    local r="$N4/r-$1" raw rc got
    mkdir -p "$r"
    if ! ln -s "$3" "$r/L" 2>/dev/null; then echo "SKIP T4o $1 cannot create the fixture link here"; return 0; fi
    if [ "${4:-}" = exact ]; then
      got=$(readlink "$r/L"; printf x)
      if [ "$got" != "$3"$'\n'x ]; then
        echo "SKIP T4o $1 the platform did not store the target byte-exactly; readlink returned: $(printf %s "${got%x}" | od -An -tx1 | tr -s ' \n' ' ')"; return 0
      fi
    fi
    raw=$(sh -c "$(vm_guest_scan_cmd "$r" env)" 2>&1); rc=$?
    if [ "$2" = refuse ]; then
      if [ "$rc" -ne 0 ] && grep -q '^scan-unscanned: .*/L$' <<< "$raw"; then pass "T4o $1 REFUSES (scan-unscanned, rc=$rc)"
      else fail_case "T4o $1 not refused (rc=$rc): $raw"; fi
    else
      if [ "$rc" -eq 0 ] && grep -q '^scan-skipped: .*/L$' <<< "$raw" && ! grep -q 'scan-unscanned' <<< "$raw"; then pass "T4o $1 is skipped, not refused"
      else fail_case "T4o $1 wrongly refused or unreported (rc=$rc): $raw"; fi
    fi
  }
  nl_tgt=$(printf '%s/out/locked/\n_' "$N4"); nl_tgt=${nl_tgt%_}
  t4n_check newline refuse "$nl_tgt" exact
  pad=""; i=0; while [ "$i" -lt 2030 ]; do pad="$pad./"; i=$((i+1)); done
  if ! ln -s "${pad}../out/locked/secret" "$N4/probe-long" 2>/dev/null; then
    pad=""; i=0; while [ "$i" -lt 490 ]; do pad="$pad./"; i=$((i+1)); done
  fi
  t4n_check pathmax refuse "${pad}../out/locked/secret"
  t4n_check trailing-slash-file refuse "$N4/open/file/"
  ln -s "$N4/nowhere" "$N4/open/dang"
  t4n_check middle-dangling skip "$N4/open/dang/x"
  ln -s "$N4/out/locked/secret" "$N4/open/c2"; ln -s "$N4/open/c2" "$N4/open/c1"
  t4n_check chained-hop refuse "$N4/open/c1"
  ln -s "$N4/open/l2" "$N4/open/l1"; ln -s "$N4/open/l1" "$N4/open/l2"
  t4n_check hop-loop refuse "$N4/open/l1"
  chmod 755 "$N4/out/locked"
else echo "SKIP T4o running as root (chmod 000 does not deny)"; fi

CDB="$WORK/cdpath/base"; CDO="$WORK/cdpath/other"; mkdir -p "$CDB/a b" "$CDO/a b" "$CDB/c d" "$CDO/c d"
: > "$CDB/a b/.env"; : > "$CDO/c d/.env"
cd_hit=$(cd "$CDB" && CDPATH="$CDO" sh -c "$(vm_guest_scan_cmd 'a b' env)" 2>&1); cd_hrc=$?
cd_cln=$(cd "$CDB" && CDPATH="$CDO" sh -c "$(vm_guest_scan_cmd 'c d' env)" 2>&1); cd_crc=$?
if [ "$cd_hrc" -eq 0 ] && [ "$cd_hit" = "$(cd -P "$CDB/a b" && pwd -P)/.env" ] && [ "$cd_crc" -eq 0 ] && [ -z "$cd_cln" ]; then
  pass "T4m a relative root is resolved against the cwd, never through CDPATH"
else fail_case "T4m CDPATH redirected a relative root: hit(rc=$cd_hrc)=[$cd_hit] clean(rc=$cd_crc)=[$cd_cln]"; fi

LAY="$WORK/layers"; mkdir -p "$LAY/L10"; : > "$LAY/L10/keep.txt"
for k in 9 8 7 6 5 4 3 2 1 0; do
  mkdir -p "$LAY/L$k"; ln -s "$LAY/L$((k + 1))" "$LAY/L$k/a"; ln -s "$LAY/L$((k + 1))" "$LAY/L$k/b"
done
: > "$WORK/find.log"
# shellcheck disable=SC2016  # the -c script is meant to expand in the child
lay_out=$(PATH="$FSTUB:$PATH" FIND_LOG="$WORK/find.log" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 60} bash -c '. "$1"; vm_guest_scan "$2" env' _ "$LIB" "$LAY/L0" 2>&1); lay_rc=$?
lay_n=$(grep -c -- "^-H $(cd -P "$LAY/L10" && pwd -P) -xdev ( " "$WORK/find.log")
if [ "$lay_rc" -eq 0 ] && [ -z "$lay_out" ] && [ "$lay_n" -eq 1 ]; then
  pass "T4n a 10-layer shared-target fixture scans the innermost layer once (not 2^10)"
else fail_case "T4n shared targets rescanned: innermost scanned $lay_n time(s) (rc=$lay_rc): $(printf '%s' "$lay_out" | head -3)"; fi

if ! vm_guest_scan "$WORK/does-not-exist" env >/dev/null 2>&1; then
  pass "T5 scan of a missing root fails closed"
else fail_case "T5 missing root passed the scan"; fi
unsafe_ok=1
# shellcheck disable=SC2016  # literal metacharacters are the point
for r in 'a b;rm -rf x' "a b'c" 'a b$x' 'a b`x`' ' lead' '-a b' '~user a b' 'a b|c'; do
  vm_guest_scan_cmd "$r" env >/dev/null 2>&1 && { unsafe_ok=0; echo "  accepted: $r"; }
done
if [ "$unsafe_ok" -eq 1 ]; then pass "T5b unsafe root text refused (spaces alone are not unsafe)"
else fail_case "T5b an unsafe root was accepted"; fi
if ! vm_guest_scan "$GT" bogus >/dev/null 2>&1; then
  pass "T5c unknown profile refused"
else fail_case "T5c unknown profile accepted"; fi
hy_ok=1
for r in -quit -delete -H; do vm_guest_scan_cmd "$r" env >/dev/null 2>&1 && hy_ok=0; done
if [ "$hy_ok" -eq 1 ]; then pass "T5d leading-hyphen scan roots refused"
else fail_case "T5d a leading-hyphen scan root was accepted (find option injection)"; fi

# shellcheck disable=SC2317,SC2329  # invoked indirectly by vm_guest_assert_clean
local_runner() { bash -c "$1"; }
if vm_guest_assert_clean local_runner "$GT" full >/dev/null 2>&1; then
  pass "T6 assert_clean: clean tree -> rc 0"
else fail_case "T6 clean tree refused"; fi
if ! vm_guest_assert_clean local_runner "$PRE" full >"$WORK/t6.out" 2>&1 && grep -q 'REFUSING' "$WORK/t6.out"; then
  pass "T6b assert_clean: leaked tree -> REFUSING, rc != 0"
else fail_case "T6b leaked tree not refused: $(cat "$WORK/t6.out")"; fi
# shellcheck disable=SC2317,SC2329  # invoked indirectly by vm_guest_assert_clean
dead_runner() { return 255; }
if ! vm_guest_assert_clean dead_runner "$GT" full >/dev/null 2>&1; then
  pass "T6c assert_clean: unreachable guest (runner rc 255) fails closed"
else fail_case "T6c unreachable guest treated as clean"; fi

STUB="$WORK/stubbin"; mkdir -p "$STUB"
cat > "$STUB/ssh" <<'EOS'
#!/usr/bin/env bash
printf 'SSH %s\n' "$*" >> "$STUB_LOG"
# The tar-extract side keeps what the host's tar piped in, so a test can list it.
case "$*" in *"tar -C"*) cat > "$STUB_LOG.tar" 2>/dev/null || true ;; *) cat > /dev/null 2>&1 < /dev/stdin || true ;; esac
case "$*" in
  *"tar -C"*) if [ -n "${STUB_FAIL_FIRST_TAR:-}" ] && [ ! -e "$STUB_LOG.tarfail" ]; then : > "$STUB_LOG.tarfail"; exit 1; fi; exit 0 ;;
  *"command -v rsync"*) [ -n "${STUB_NO_GUEST_RSYNC:-}" ] && exit 1; exit 0 ;;
  *"find "*) [ -n "${STUB_LEAK:-}" ] && echo "$STUB_LEAK"; exit 0 ;;
esac
exit 0
EOS
cat > "$STUB/rsync" <<'EOS'
#!/usr/bin/env bash
printf 'RSYNC %s\n' "$*" >> "$STUB_LOG"
exit "${STUB_RSYNC_RC:-0}"
EOS
cat > "$STUB/scp" <<'EOS'
#!/usr/bin/env bash
printf 'SCP %s\n' "$*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$STUB"/ssh "$STUB"/rsync "$STUB"/scp

run_caller() {
  local script="$1" leak="$2"; shift 2
  : > "$WORK/stub.log"; rm -f "$WORK/stub.log.tarfail" "$WORK/stub.log.tar"
  PATH="$STUB:$PATH" STUB_LOG="$WORK/stub.log" STUB_LEAK="$leak" STUB_NO_GUEST_RSYNC="${STUB_NO_GUEST_RSYNC:-}" STUB_FAIL_FIRST_TAR="${STUB_FAIL_FIRST_TAR:-}" STUB_RSYNC_RC="${STUB_RSYNC_RC:-0}" HOME="$WORK/home" \
    ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 60} bash "${CALLER_ROOT:-$REPO_ROOT}/$script" "$@" </dev/null >"$WORK/caller.out" 2>&1
  echo $?
}
mkdir -p "$WORK/home/.ssh"

rc=$(run_caller scripts/test-install-symmetry-vm.sh "")
if [ "$rc" -eq 0 ]; then pass "T7g clean symmetry run completes rc=0"
else fail_case "T7g clean symmetry run failed rc=$rc: $(tail -3 "$WORK/caller.out")"; fi
if grep -qE '^RSYNC .*--exclude[= ]\.env( |$)' "$WORK/stub.log" \
   && grep -qE '^RSYNC .*--exclude[= ]\*\.local\.json( |$)' "$WORK/stub.log"; then
  pass "T7 test-install-symmetry-vm.sh rsync carries the shared secret excludes"
else
  fail_case "T7 symmetry rsync lacks secret excludes: $(grep '^RSYNC' "$WORK/stub.log")"
fi
if grep -q '^SCP .* -r ' "$WORK/stub.log"; then
  fail_case "T7b symmetry script still uses an exclude-free scp -r"
else pass "T7b symmetry script no longer uses scp -r"; fi
rc=$(run_caller scripts/test-install-symmetry-vm.sh "/tmp/himmel-symmetry-vm/scripts/.env")
if [ "$rc" -ne 0 ] && grep -q 'REFUSING' "$WORK/caller.out"; then
  pass "T7c symmetry script refuses (rc=$rc) when the guest scan finds a secret"
else
  fail_case "T7c symmetry script ran on a leaked guest (rc=$rc)"
fi

STUB_NO_GUEST_RSYNC=1; rc=$(run_caller scripts/test-install-symmetry-vm.sh ""); STUB_NO_GUEST_RSYNC=
if [ "$rc" -eq 0 ] && ! grep -q '^SCP .* -r ' "$WORK/stub.log" && grep -qE '^SSH .*tar .*-xf -' "$WORK/stub.log"; then
  pass "T7f no-rsync guest: symmetry script stages via tar pipe, not scp -r"
else
  fail_case "T7f no-rsync fallback failed or still unfiltered (rc=$rc): $(grep -E '^(SCP|SSH .*tar)' "$WORK/stub.log")"
fi
STAGE_NEED="scripts docs/setup/settings-template.json docs/setup/user-scope-claude-md-template.md marketplace/plugins/claude-hud/config/himmel-config.json .gitignore"
rc=$(run_caller scripts/test-install-symmetry-vm.sh "")
rs_miss=""; for p in $STAGE_NEED; do grep -qF "/./$p" <<< "$(grep '^RSYNC' "$WORK/stub.log")" || rs_miss="$rs_miss $p"; done
if [ "$rc" -eq 0 ] && [ -z "$rs_miss" ] && grep -qE '^RSYNC -[a-z]*R' "$WORK/stub.log"; then
  pass "T7n rsync path stages every SC6 input with -R (paths keep their directories)"
else fail_case "T7n rsync path missing:${rs_miss:- (or no -R)} (rc=$rc): $(grep '^RSYNC' "$WORK/stub.log")"; fi
STUB_NO_GUEST_RSYNC=1; rc=$(run_caller scripts/test-install-symmetry-vm.sh ""); STUB_NO_GUEST_RSYNC=
tar_list=$(tar -tf "$WORK/stub.log.tar" 2>/dev/null)
tar_miss=""; for p in $STAGE_NEED; do
  case "$p" in scripts) want='^scripts/test-uninstall\.sh$' ;; *) want="^$p\$" ;; esac
  grep -qE "$want" <<< "$tar_list" || tar_miss="$tar_miss $p"
done
tar_secret=$(grep -E '(^|/)(\.env|\.env\..*|[^/]*\.local\.json)$' <<< "$tar_list")
if [ "$rc" -eq 0 ] && [ -z "$tar_miss" ] && [ -z "$tar_secret" ]; then
  pass "T7n tar fallback stages every SC6 input too, and no secret-set file"
else fail_case "T7n tar fallback missing:${tar_miss:- none} secrets=[$tar_secret] (rc=$rc)"; fi
u_reads=$(grep -ohE '\.\./(docs|marketplace)/[A-Za-z0-9._/-]+' "$REPO_ROOT/scripts/test-uninstall.sh" "$REPO_ROOT/scripts/test-uninstall-b.sh" "$REPO_ROOT/scripts/tests/testlib-uninstall.sh" | sed 's#^\.\./##' | sort -u)
u_n=$(grep -c . <<< "$u_reads"); u_miss=""
staged=$(sed -n '/^STAGE_PATHS=(/,/)$/p' "$REPO_ROOT/scripts/test-install-symmetry-vm.sh" | sed 's/^STAGE_PATHS=(//; s/)$//' | tr -s ' ' '\n')
for p in $u_reads; do grep -qxF "$p" <<< "$staged" || u_miss="$u_miss $p"; done
if [ "$u_n" -ge 3 ] && [ -z "$u_miss" ]; then
  pass "T7o all $u_n repo-root reads of the test-uninstall parts are staged by the driver"
else fail_case "T7o the test-uninstall parts read $u_n repo-root path(s); not staged:${u_miss:- none}"; fi

TMPL_ARGS=()
rc=$(run_caller scripts/test-luna-upgrade-vm.sh "" "${TMPL_ARGS[@]+"${TMPL_ARGS[@]}"}")
if grep -q 'assertions ran (floor' "$WORK/caller.out" && ! grep -q 'REFUSING' "$WORK/caller.out"; then
  pass "T7h clean luna-upgrade run passes staging + scan (ends only on the stub guest's vacuity floor)"
else
  fail_case "T7h clean luna-upgrade run did not reach the post-stage phase (rc=$rc): $(tail -3 "$WORK/caller.out")"
fi
if grep -qE '^RSYNC .*--exclude[= ]\.env( |$)' "$WORK/stub.log"; then
  pass "T7d test-luna-upgrade-vm.sh rsync carries the shared secret excludes"
else
  fail_case "T7d luna-upgrade rsync lacks secret excludes: $(head -3 "$WORK/caller.out"); $(grep '^RSYNC' "$WORK/stub.log")"
fi
rc=$(run_caller scripts/test-luna-upgrade-vm.sh "/tmp/himmel-luna-upgrade-vm/luna-second-brain/.env")
if [ "$rc" -ne 0 ] && grep -q 'REFUSING' "$WORK/caller.out"; then
  pass "T7e luna-upgrade script refuses (rc=$rc) when the guest scan finds a secret"
else
  fail_case "T7e luna-upgrade script ran on a leaked guest (rc=$rc)"
fi

for script in scripts/test-install-symmetry-vm.sh scripts/test-luna-upgrade-vm.sh; do
  short=${script##*/}
  STUB_NO_GUEST_RSYNC=1 STUB_FAIL_FIRST_TAR=1; rc=$(run_caller "$script" ""); STUB_NO_GUEST_RSYNC='' STUB_FAIL_FIRST_TAR=''
  if [ "$rc" -ne 0 ] && grep -q 'STAGE FAILED' "$WORK/caller.out"; then
    pass "T7i $short stops (rc=$rc) when a tar stage transfer fails"
  else fail_case "T7i $short ran on past a failed tar transfer (rc=$rc): $(tail -2 "$WORK/caller.out")"; fi
  STUB_RSYNC_RC=1; rc=$(run_caller "$script" ""); STUB_RSYNC_RC=''
  if [ "$rc" -ne 0 ] && grep -q 'STAGE FAILED' "$WORK/caller.out"; then
    pass "T7k $short stops (rc=$rc) when the rsync stage fails"
  else fail_case "T7k $short ran on past a failed rsync (rc=$rc): $(tail -2 "$WORK/caller.out")"; fi
done

for script in scripts/test-install-symmetry-vm.sh scripts/test-luna-upgrade-vm.sh; do
  short=${script##*/}
  for variant in missing empty; do
    nh="$WORK/nohelper-$variant"; mkdir -p "$nh/scripts/lib"
    cp "$REPO_ROOT/$script" "$nh/$script"
    mkdir -p "$nh/templates/luna-second-brain/scripts"; : > "$nh/templates/luna-second-brain/scripts/upgrade.sh"
    if [ "$variant" = empty ]; then
      printf 'vm_guest_rsync_excludes() { :; }\nvm_guest_tar_excludes() { :; }\nvm_guest_assert_clean() { return 0; }\n' > "$nh/scripts/lib/vm-guest-excludes.sh"
    fi
    CALLER_ROOT="$nh"; rc=$(run_caller "$script" ""); CALLER_ROOT=''
    if [ "$rc" -ne 0 ] && ! grep -qE '^RSYNC |tar -C' "$WORK/stub.log"; then
      pass "T7m $short stops before any copy when the exclude helper is $variant (rc=$rc)"
    else fail_case "T7m $short copied / ran on with a $variant exclude helper (rc=$rc): $(grep -E '^RSYNC |tar -C' "$WORK/stub.log" | head -2)"; fi
  done
done

LP="$WORK/loop-profile"; mkdir -p "$LP"
loop_names=0; loop_missed=""
set -f
for g in $VM_GUEST_LOOP_NAMES; do
  f="${g//\*/x}"
  : > "$LP/$f"; loop_names=$((loop_names + 1))
  vm_guest_loop_refused_name "$f" || loop_missed="$loop_missed name:$f"
done
for g in $VM_GUEST_LOOP_PATHS; do
  f="${g//\*/x}"; mkdir -p "$LP/${f%/*}"; : > "$LP/$f"; loop_names=$((loop_names + 1))
  vm_guest_loop_refused_name "$f" || loop_missed="$loop_missed path:$f"
done
set +f
echo x > "$LP/.env.example"; echo x > "$LP/keep.txt"
scan_out=$(vm_guest_scan "$LP" loop 2>&1)
scan_missed=""
while IFS= read -r f; do
  [ -n "$f" ] || continue
  vm_guest_loop_refused_name "${f#"$LP"/}" || continue
  grep -qxF "$f" <<< "$scan_out" || scan_missed="$scan_missed ${f#"$LP"/}"
done < <(find "$LP" -type f)
refused_by_scan=""
while IFS= read -r f; do
  vm_guest_loop_refused_name "${f#"$LP"/}" || refused_by_scan="$refused_by_scan ${f#"$LP"/}"
done <<< "$scan_out"
if [ "$loop_names" -ge 10 ] && [ -z "$loop_missed" ] && [ -z "$scan_missed" ] && [ -z "$refused_by_scan" ] \
   && ! grep -q 'keep.txt\|\.env\.example' <<< "$scan_out"; then
  pass "T8a loop profile: every name refused is also found by the scan ($loop_names names)"
else
  fail_case "T8a loop profile: name-test misses [$loop_missed] scan misses [$scan_missed] scan-only [$refused_by_scan]: $scan_out"
fi

NP="$WORK/loop-npmrc"; mkdir -p "$NP/clean" "$NP/tok" "$NP/auth" "$NP/pw" "$NP/cmt"
printf 'registry=https://example.invalid/\n' > "$NP/clean/.npmrc"
printf '//example.invalid/:_authToken=abc\n' > "$NP/tok/.npmrc"
printf '_auth=abc\n' > "$NP/auth/.npmrc"
printf '//example.invalid/:_password=abc\n' > "$NP/pw/.npmrc"
printf '# _authToken=abc\nregistry=x\n' > "$NP/cmt/.npmrc"
np_scan=$(vm_guest_scan "$NP" loop 2>&1)
np_host=""
for d in clean tok auth pw cmt; do vm_guest_loop_npmrc_credential "$NP/$d/.npmrc" && np_host="$np_host $d"; done
if [ "$np_host" = " tok auth pw" ] && grep -q '/tok/.npmrc' <<< "$np_scan" && grep -q '/auth/.npmrc' <<< "$np_scan" \
   && grep -q '/pw/.npmrc' <<< "$np_scan" && ! grep -q '/clean/\|/cmt/' <<< "$np_scan"; then
  pass "T8b loop profile: .npmrc is found only with a credential (host and guest agree)"
else
  fail_case "T8b .npmrc host=[$np_host] scan: $np_scan"
fi
if vm_guest_scan "$NP/clean" loop >/dev/null 2>&1 && ! vm_guest_scan "$NP/tok" loop >/dev/null 2>&1; then
  pass "T8c loop profile: a clean .npmrc scans clean, a token one fails the scan"
else fail_case "T8c loop scan verdicts"; fi
NU="$WORK/loop-npmrc-url"; mkdir -p "$NU/url" "$NU/bare" "$NU/user" "$NU/port" "$NU/sp" "$NU/em"
printf 'registry=https://bvl:hunter2@example.invalid/\n' > "$NU/url/.npmrc"
printf '//bvl:hunter2@example.invalid/:always-auth=true\n' > "$NU/bare/.npmrc"
printf 'registry=https://bvl@example.invalid/\n' > "$NU/user/.npmrc"
printf 'registry=https://example.invalid:8443/a@b\n' > "$NU/port/.npmrc"
printf 'registry=https://bvl:hunter 2@example.invalid/\n' > "$NU/sp/.npmrc"
printf 'registry=https://build@example.invalid:secret@registry.example/\n' > "$NU/em/.npmrc"
mkdir -p "$NU/emport"; printf 'registry=https://build@example.invalid:8443/\n' > "$NU/emport/.npmrc"
mkdir -p "$NU/cmt"; printf 'registry=https://build@example.invalid:8443 # contact ops@example.org\nregistry=https://example.invalid:8443 ; ops@example.org\n' > "$NU/cmt/.npmrc"
nu_scan=$(vm_guest_scan "$NU" loop 2>&1)
nu_host=""
for d in url bare user port sp em emport cmt; do vm_guest_loop_npmrc_credential "$NU/$d/.npmrc" && nu_host="$nu_host $d"; done
if [ "$nu_host" = " url bare sp em" ] && grep -q '/url/.npmrc' <<< "$nu_scan" && grep -q '/bare/.npmrc' <<< "$nu_scan" \
   && grep -q '/sp/.npmrc' <<< "$nu_scan" && grep -q '/em/.npmrc' <<< "$nu_scan" \
   && ! grep -q 'loop-npmrc-url/\(user\|port\|emport\|cmt\)/' <<< "$nu_scan"; then
  pass "T8f loop profile: a password inside a registry URL in .npmrc is found (host and guest agree)"
else
  fail_case "T8f .npmrc URL password host=[$nu_host] scan: $nu_scan"
fi
out=$(vm_guest_scan_cmd /srv/x bogus 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grep -q 'full|env|loop' <<< "$out"; then pass "T8d an unknown profile names loop among the three"
else fail_case "T8d rc=$rc: $out"; fi

base_full="3585120558 2630"; base_env="918878200 1977"; base_full_sp="3851069134 2631"; base_env_sp="752350753 1978"
base_tar="791652474 55"; base_rsync="1078754068 78"; base_globs="1932557013 24"
got_full=$(vm_guest_scan_cmd /srv/x full | cksum); got_env=$(vm_guest_scan_cmd /srv/x env | cksum)
# shellcheck disable=SC2088  # the guest root is a literal ~/ path
got_full_sp=$(vm_guest_scan_cmd '~/a b' full | cksum)
# shellcheck disable=SC2088  # the guest root is a literal ~/ path
got_env_sp=$(vm_guest_scan_cmd '~/a b' env | cksum)
got_tar=$(vm_guest_tar_excludes | cksum); got_rsync=$(vm_guest_rsync_excludes | cksum)
got_globs=$(printf %s "$VM_GUEST_SECRET_GLOBS" | cksum)
if [ "$got_full" = "$base_full" ] && [ "$got_env" = "$base_env" ] && [ "$got_full_sp" = "$base_full_sp" ] \
   && [ "$got_env_sp" = "$base_env_sp" ] && [ "$got_tar" = "$base_tar" ] && [ "$got_rsync" = "$base_rsync" ] \
   && [ "$got_globs" = "$base_globs" ]; then
  pass "T8e full and env profiles unchanged (scan commands, tar and rsync excludes and the shared glob list match the base)"
else
  fail_case "T8e base drift: full=$got_full env=$got_env fullsp=$got_full_sp envsp=$got_env_sp tar=$got_tar rsync=$got_rsync globs=$got_globs"
fi

echo
if [ "$FAILED" -eq 0 ]; then echo "RESULT: all passed"; exit 0; fi
echo "RESULT: $FAILED failure(s)"; exit 1
