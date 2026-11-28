#!/usr/bin/env bash
# Tests for C4: luna-brain single-writer git bootstrap (setup.sh
# git-state step) + opt-in vault autosync (vault-autosync.sh). Each phase builds
# a throwaway vault fixture under a temp dir and runs the real scripts against
# it. No real network — pushes target a LOCAL bare remote.
#
# Precondition B (the secret hooks must actually fire): this template uses the
# `pre-commit` framework, so the whole suite SKIPs loud (never false-greens) if
# `pre-commit` is not installed.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TEMPLATE_ROOT="$(cd "$HERE/.." && pwd)"

FAILED=0
pass() { echo "PASS $1"; }
fail() {
  echo "FAIL $1 — $2"
  FAILED=$((FAILED + 1))
}
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected '$2', got '$3'"; fi; }
assert_ok() { if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1" "expected rc 0, got $2"; fi; }
assert_nz() { if [ "$2" -ne 0 ]; then pass "$1"; else fail "$1" "expected non-zero rc, got 0"; fi; }
yn() { if [ "$1" -eq 0 ]; then echo yes; else echo no; fi; }

command -v git >/dev/null 2>&1 || {
  echo "SKIP all — git not on PATH"
  exit 0
}
command -v pre-commit >/dev/null 2>&1 || {
  echo "SKIP all — pre-commit not on PATH (Precondition B: secret hooks can't fire)"
  exit 0
}
command -v python3 >/dev/null 2>&1 || {
  echo "SKIP all — python3 not on PATH (setup.sh needs it)"
  exit 0
}
command -v gitleaks >/dev/null 2>&1 || {
  echo "SKIP all — gitleaks not on PATH (the pre-commit hook fails closed without it)"
  exit 0
}

export USER_SLUG="${USER_SLUG:-luna-test}"
export GIT_AUTHOR_NAME="${GIT_AUTHOR_NAME:-luna-test}"
export GIT_AUTHOR_EMAIL="${GIT_AUTHOR_EMAIL:-luna-test@example.com}"
export GIT_COMMITTER_NAME="${GIT_COMMITTER_NAME:-luna-test}"
export GIT_COMMITTER_EMAIL="${GIT_COMMITTER_EMAIL:-luna-test@example.com}"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export GIT_CONFIG_GLOBAL="$TMP/gitconfig-isolated"
: >"$GIT_CONFIG_GLOBAL"

make_vault() {
  local v="$1"
  mkdir -p "$v"
  cp "$TEMPLATE_ROOT/.gitignore" "$TEMPLATE_ROOT/.gitattributes" \
    "$TEMPLATE_ROOT/.pre-commit-config.yaml" "$TEMPLATE_ROOT/.gitleaks.toml" \
    "$TEMPLATE_ROOT/.env.example" "$TEMPLATE_ROOT/.vault-template.json" "$v/"
  cp "$TEMPLATE_ROOT/README.md" "$TEMPLATE_ROOT/_CLAUDE.md" \
    "$TEMPLATE_ROOT/index.md" "$TEMPLATE_ROOT/log.md" "$TEMPLATE_ROOT/Welcome.md" "$v/"
  cp -r "$TEMPLATE_ROOT/scripts" "$v/scripts"
  mkdir -p "$v"/00-Inbox "$v"/10-Projects "$v"/20-Areas "$v"/30-Resources \
    "$v"/40-Archive "$v"/50-Journal "$v"/60-Maps "$v"/_Templates
}

run_setup() { (cd "$1" && HANDOVER_DIR="$1/handovers" bash "$1/scripts/setup.sh" >/dev/null 2>&1); }
git_in() { git -C "$1" "${@:2}"; }

VA="$TMP/gate"
make_vault "$VA"
run_setup "$VA"
assert_ok "A0 setup bootstraps a non-repo cleanly" "$?"
git_in "$VA" rev-parse HEAD >/dev/null 2>&1
assert_ok "A1 bootstrap commit exists (Precondition A: past unborn-HEAD exemption)" "$?"

if [ ! -f "$VA/.git/hooks/pre-commit" ]; then
  echo "SKIP A2-A7 — .git/hooks/pre-commit absent (Precondition B)"
else
  assert_eq "A2 .single-writer created for a local (no-remote) vault" "yes" \
    "$(yn "$([ -f "$VA/.single-writer" ] && echo 0 || echo 1)")"
  assert_eq "A3 .single-writer excluded from git (gitignored)" "0" \
    "$(git_in "$VA" ls-files | grep -c '^\.single-writer$' || true)"

  mv "$VA/.single-writer" "$VA/.single-writer.bak"
  printf 'note one\n' >"$VA/00-Inbox/n1.md"
  (cd "$VA" && git add 00-Inbox/n1.md) >/dev/null 2>&1
  assert_ok "A4a positive control: staging the change succeeds" "$?"
  (cd "$VA" && git commit -q -m "chore: positive control") >/dev/null 2>&1
  assert_nz "A4 positive control: on-main commit without marker is blocked" "$?"

  mv "$VA/.single-writer.bak" "$VA/.single-writer"
  (cd "$VA" && git commit -q -m "chore: marker present allows commit") >/dev/null 2>&1
  assert_ok "A5 marker present: on-main commit allowed through all hooks" "$?"
  assert_eq "A6 commit count >= 2 (bootstrap + marker commit)" "yes" \
    "$(yn "$([ "$(git_in "$VA" rev-list --count HEAD)" -ge 2 ] && echo 0 || echo 1)")"

  rm -f "$VA/.single-writer"
  printf 'note two\n' >"$VA/00-Inbox/n2.md"
  (cd "$VA" && git add 00-Inbox/n2.md && git commit -q -m "chore: blocked again") >/dev/null 2>&1
  assert_nz "A7 marker removed: on-main commit blocked again" "$?"
fi

git init --bare "$TMP/preexist.git" >/dev/null 2>&1
VB="$TMP/remote"
make_vault "$VB"
(cd "$VB" && git init -b main >/dev/null 2>&1 && git remote add origin "$TMP/preexist.git")
run_setup "$VB"
assert_eq "B1 repo+remote: setup does NOT auto-create .single-writer" "no" \
  "$(yn "$([ -f "$VB/.single-writer" ] && echo 0 || echo 1)")"

VC="$TMP/sync"
make_vault "$VC"
run_setup "$VC"

if [ ! -f "$VC/.git/hooks/pre-commit" ]; then
  echo "SKIP C/D — .git/hooks/pre-commit absent (Precondition B)"
else
  printf 'TOKEN_VALUE=x\n' >"$VC/.env"
  printf 'autosync content\n' >"$VC/00-Inbox/sync-note.md"
  base=$(git_in "$VC" rev-list --count HEAD)

  (cd "$VC" && LUNA_VAULT_AUTOSYNC='' bash "$VC/scripts/vault-autosync.sh") >/dev/null 2>&1
  assert_ok "C1 flag unset: exit 0 (no commit/push/network)" "$?"
  assert_eq "C1b flag unset: no new commit" "$base" "$(git_in "$VC" rev-list --count HEAD)"

  (cd "$VC" && LUNA_VAULT_AUTOSYNC=1 bash "$VC/scripts/vault-autosync.sh") >/dev/null 2>&1
  assert_ok "C2 flag set + no remote: exit 0 (logged no-op)" "$?"
  assert_eq "C2b no remote: no new commit" "$base" "$(git_in "$VC" rev-list --count HEAD)"
  assert_eq "C2c no remote no-op: working tree still dirty (nothing staged/discarded)" "yes" \
    "$(yn "$([ -n "$(git_in "$VC" status --porcelain)" ] && echo 0 || echo 1)")"

  BARE="$TMP/sync-bare.git"
  git init --bare -b main "$BARE" >/dev/null 2>&1
  (cd "$VC" && git remote add origin "$BARE")
  (cd "$VC" && LUNA_VAULT_AUTOSYNC=1 bash "$VC/scripts/vault-autosync.sh") >/dev/null 2>&1
  assert_ok "C3 flag set + bare remote: exit 0" "$?"
  assert_eq "C3b autosync commit landed" "yes" \
    "$(yn "$([ "$(git_in "$VC" rev-list --count HEAD)" -gt "$base" ] && echo 0 || echo 1)")"
  assert_eq "C3c .env NOT in committed tree (.gitignore layer)" "0" \
    "$(git_in "$VC" ls-tree -r HEAD --name-only | grep -c '^\.env$' || true)"
  assert_eq "C3d .single-writer NOT in committed tree" "0" \
    "$(git_in "$VC" ls-tree -r HEAD --name-only | grep -c single-writer || true)"
  assert_eq "C3e sync-note IS committed" "1" \
    "$(git_in "$VC" ls-tree -r HEAD --name-only | grep -c 'sync-note' || true)"
  git_in "$BARE" rev-parse --verify main >/dev/null 2>&1
  assert_ok "C3f bare remote received the pushed main" "$?"

  local_before=$(git_in "$VC" rev-parse HEAD)
  bare_before=$(git_in "$BARE" rev-parse main)
  _akp="AKIA"
  _aks="1234567890ABCDEF"
  printf 'aws_key = "%s%s"\n' "$_akp" "$_aks" >"$VC/30-Resources/leak.md"
  d_out=$(cd "$VC" && LUNA_VAULT_AUTOSYNC=1 bash "$VC/scripts/vault-autosync.sh" 2>&1)
  d_rc=$?
  assert_nz "D1 planted-secret autosync commit is blocked (non-zero)" "$d_rc"
  case "$d_out" in
  *gitleaks* | *Secret* | *secret*) pass "D2 gitleaks (secret hook) is the blocker" ;;
  *) fail "D2 gitleaks (secret hook) is the blocker" "no leak evidence in output" ;;
  esac
  assert_eq "D3 local HEAD unchanged (nothing committed)" "$local_before" "$(git_in "$VC" rev-parse HEAD)"
  assert_eq "D4 bare remote unchanged (nothing pushed)" "$bare_before" "$(git_in "$BARE" rev-parse main)"
  assert_eq "D5 planted key NOT in committed tree" "0" \
    "$(git_in "$VC" ls-tree -r HEAD --name-only | grep -c 'leak\.md' || true)"

  rm -f "$VC/30-Resources/leak.md"
  printf 'curl -H "Authorization: Bearer himmel-local-claudex"\n' >"$VC/30-Resources/proxy-token.md"
  (cd "$VC" && LUNA_VAULT_AUTOSYNC=1 bash "$VC/scripts/vault-autosync.sh") >/dev/null 2>&1
  assert_ok "D6 allowlisted local-proxy token: autosync commits (exit 0)" "$?"
  assert_eq "D7 allowlisted token IS in committed tree" "1" \
    "$(git_in "$VC" ls-tree -r HEAD --name-only | grep -c 'proxy-token\.md' || true)"

  d8_before=$(git_in "$VC" rev-parse HEAD)
  printf 'curl -H "Authorization: Bearer %s"\n' 'himmel-local-claudex-extra' >"$VC/30-Resources/proxy-token-extra.md"
  d8_out=$( (cd "$VC" && LUNA_VAULT_AUTOSYNC=1 bash "$VC/scripts/vault-autosync.sh") 2>&1 ); d8_rc=$?
  assert_nz "D8 near-miss token (suffixed) still blocked (non-zero)" "$d8_rc"
  case "$d8_out" in
  *gitleaks*"command not found"* | *gitleaks*"executable file not found"* | *"command not found"*gitleaks* | *Executable*gitleaks*not?found*)
    fail "D8b near-miss block attributable to gitleaks (secret scan)" \
      "gitleaks unavailable — the secret scan never ran"
    ;;
  *)
    printf '%s\n' "$d8_out" | grep -qE 'leaks found: *[1-9][0-9]*'
    assert_ok "D8b near-miss block attributable to gitleaks (secret scan)" "$?"
    ;;
  esac
  assert_eq "D9 near-miss token NOT in committed tree" "$d8_before" "$(git_in "$VC" rev-parse HEAD)"
  rm -f "$VC/30-Resources/proxy-token-extra.md"

  printf 'release-token: %s-%s-pid%s\n' cachyos x8664 199036 >"$VC/30-Resources/release-token.md"
  (cd "$VC" && LUNA_VAULT_AUTOSYNC=1 bash "$VC/scripts/vault-autosync.sh") >/dev/null 2>&1
  assert_ok "D10 release-token allowlist: autosync commits (exit 0)" "$?"
  assert_eq "D11 release-token note IS in committed tree" "1" \
    "$(git_in "$VC" ls-tree -r HEAD --name-only | grep -c 'release-token\.md' || true)"

  printf 'release-token: %s\n' 'cachyos-x8664-pid199037.' >"$VC/30-Resources/release-token-punct.md"
  (cd "$VC" && LUNA_VAULT_AUTOSYNC=1 bash "$VC/scripts/vault-autosync.sh") >/dev/null 2>&1
  assert_ok "D11b trailing-punctuation release-token allowlist: autosync commits (exit 0)" "$?"
  assert_eq "D11c trailing-punctuation release-token note IS in committed tree" "1" \
    "$(git_in "$VC" ls-tree -r HEAD --name-only | grep -c 'release-token-punct\.md' || true)"

  d11_before=$(git_in "$VC" rev-parse HEAD)
  printf 'release-token: %s\n' 'cachyos-x8664-pid199037-abc' >"$VC/30-Resources/release-token-nearmiss.md"
  d11d_out=$( (cd "$VC" && LUNA_VAULT_AUTOSYNC=1 bash "$VC/scripts/vault-autosync.sh") 2>&1 ); d11d_rc=$?
  assert_nz "D11d release-token near-miss (suffixed) still blocked (non-zero)" "$d11d_rc"
  d11e_leak=$(printf '%s\n' "$d11d_out" | grep -E 'leaks found: *[1-9][0-9]*')
  assert_ok "D11e release-token near-miss block attributable to gitleaks (secret scan)" "$([ -n "$d11e_leak" ] && echo 0 || echo 1)"
  assert_eq "D11f release-token near-miss NOT in committed tree" "$d11_before" "$(git_in "$VC" rev-parse HEAD)"
  rm -f "$VC/30-Resources/release-token-nearmiss.md"

  mkdir -p "$VC/handovers/x/himmel/specs/console-kit-02I"
  cat <<'CONSOLE_KIT_FIXTURE' >"$VC/handovers/x/himmel/specs/console-kit-02I/foo.sh"
#!/usr/bin/env bash
echo $HOME
CONSOLE_KIT_FIXTURE
  (cd "$VC" && LUNA_VAULT_AUTOSYNC=1 bash "$VC/scripts/vault-autosync.sh") >/dev/null 2>&1
  assert_ok "D12 console-kit shellcheck exclude: autosync commits (exit 0)" "$?"
  assert_eq "D13 console-kit script IS in committed tree" "1" \
    "$(git_in "$VC" ls-tree -r HEAD --name-only | grep -c 'console-kit-02I/foo\.sh' || true)"

  d14_before=$(git_in "$VC" rev-parse HEAD)
  cat <<'UNEXCLUDED_FIXTURE' >"$VC/check-something.sh"
#!/usr/bin/env bash
echo $HOME
UNEXCLUDED_FIXTURE
  d14_out=$( (cd "$VC" && LUNA_VAULT_AUTOSYNC=1 bash "$VC/scripts/vault-autosync.sh") 2>&1 ); d14_rc=$?
  assert_nz "D14 same violation outside console-kit path still blocked" "$d14_rc"
  case "$d14_out" in
  *shellcheck*"command not found"* | *shellcheck*"executable file not found"*)
    fail "D14b block attributable to shellcheck" "shellcheck unavailable — the lint never ran"
    ;;
  *)
    assert_eq "D14b block attributable to shellcheck" "yes" \
      "$(yn "$(grep -qE 'SC[0-9]{4}' <<< "$d14_out" && echo 0 || echo 1)")"
    ;;
  esac
  assert_eq "D15 unexcluded script NOT committed" "$d14_before" "$(git_in "$VC" rev-parse HEAD)"
  git_in "$VC" reset -- check-something.sh >/dev/null 2>&1
  rm -f "$VC/check-something.sh"

  printf 'retask-token: %s\n' 'V-N236b-1d281f74' >"$VC/30-Resources/retask-token.md"
  (cd "$VC" && LUNA_VAULT_AUTOSYNC=1 bash "$VC/scripts/vault-autosync.sh") >/dev/null 2>&1
  assert_ok "D16 fresh-leg RETASK-nonce allowlist: autosync commits (exit 0)" "$?"
  assert_eq "D17 RETASK-nonce note IS in committed tree" "1" \
    "$(git_in "$VC" ls-tree -r HEAD --name-only | grep -c 'retask-token\.md' || true)"

  d18_before=$(git_in "$VC" rev-parse HEAD)
  printf 'retask-token: %s\n' 'VVVV-N236b-1d281f74' >"$VC/30-Resources/retask-token-nearmiss.md"
  d18_out=$( (cd "$VC" && LUNA_VAULT_AUTOSYNC=1 bash "$VC/scripts/vault-autosync.sh") 2>&1 ); d18_rc=$?
  assert_nz "D18 RETASK-nonce near-miss (double letter) still blocked (non-zero)" "$d18_rc"
  d18_leak=$(printf '%s\n' "$d18_out" | grep -E 'leaks found: *[1-9][0-9]*')
  assert_ok "D18b RETASK-nonce near-miss block attributable to gitleaks (secret scan)" "$([ -n "$d18_leak" ] && echo 0 || echo 1)"
  assert_eq "D19 RETASK-nonce near-miss NOT in committed tree" "$d18_before" "$(git_in "$VC" rev-parse HEAD)"
  rm -f "$VC/30-Resources/retask-token-nearmiss.md"

  d20_before=$(git_in "$VC" rev-parse HEAD)
  _akp="AKIA"
  _aks="1234567890ABCDEF"
  printf 'aws_key = "%s%s"\n' "$_akp" "$_aks" >"$VC/30-Resources/retask-dir-secret.md"
  d20_out=$( (cd "$VC" && LUNA_VAULT_AUTOSYNC=1 bash "$VC/scripts/vault-autosync.sh") 2>&1 ); d20_rc=$?
  assert_nz "D20 genuine secret alongside RETASK-nonce fixture still blocked (non-zero)" "$d20_rc"
  d20_leak=$(printf '%s\n' "$d20_out" | grep -E 'leaks found: *[1-9][0-9]*')
  assert_ok "D20b genuine-secret block attributable to gitleaks (secret scan)" "$([ -n "$d20_leak" ] && echo 0 || echo 1)"
  assert_eq "D21 genuine secret NOT in committed tree" "$d20_before" "$(git_in "$VC" rev-parse HEAD)"
  rm -f "$VC/30-Resources/retask-dir-secret.md"

  VE="$TMP/clone"
  make_vault "$VE"
  run_setup "$VE"
  if [ -f "$VE/.git/hooks/pre-commit" ]; then
    rm -f "$VE/.single-writer"
    BARE_E="$TMP/clone-bare.git"
    git init --bare -b main "$BARE_E" >/dev/null 2>&1
    (cd "$VE" && git remote add origin "$BARE_E")
    e_base=$(git_in "$VE" rev-list --count HEAD)
    printf 'clone content\n' >"$VE/00-Inbox/clone-note.md"
    (cd "$VE" && LUNA_VAULT_AUTOSYNC=1 bash "$VE/scripts/vault-autosync.sh") >/dev/null 2>&1
    assert_ok "E1 clone+remote autosync: exit 0" "$?"
    assert_eq "E2 autosync recreated .single-writer (its opt-in)" "yes" \
      "$(yn "$([ -f "$VE/.single-writer" ] && echo 0 || echo 1)")"
    assert_eq "E3 autosync commit landed past unborn HEAD" "yes" \
      "$(yn "$([ "$(git_in "$VE" rev-list --count HEAD)" -gt "$e_base" ] && echo 0 || echo 1)")"
    git_in "$BARE_E" rev-parse --verify main >/dev/null 2>&1
    assert_ok "E4 clone autosync pushed to remote" "$?"
  fi

  VF="$TMP/pushfail"
  make_vault "$VF"
  run_setup "$VF"
  if [ -f "$VF/.git/hooks/pre-commit" ]; then
    SEED="$TMP/seedF"
    git init -b main "$SEED" >/dev/null 2>&1
    (cd "$SEED" && git commit -q --allow-empty -m "seed commit")
    (cd "$VF" && git remote add origin "$SEED")
    f_local_before=$(git_in "$VF" rev-parse HEAD)
    seed_before=$(git_in "$SEED" rev-parse HEAD)
    printf 'push fail content\n' >"$VF/00-Inbox/pf-note.md"
    (cd "$VF" && LUNA_VAULT_AUTOSYNC=1 bash "$VF/scripts/vault-autosync.sh") >/dev/null 2>&1
    assert_nz "F1 push rejected: autosync exits non-zero" "$?"
    assert_eq "F2 commit DID land locally (HEAD advanced)" "yes" \
      "$(yn "$([ "$(git_in "$VF" rev-parse HEAD)" != "$f_local_before" ] && echo 0 || echo 1)")"
    assert_eq "F3 remote unchanged (push refused, nothing leaked)" "$seed_before" "$(git_in "$SEED" rev-parse HEAD)"
  fi

  VG="$TMP/fixer"
  make_vault "$VG"
  run_setup "$VG"
  if [ -f "$VG/.git/hooks/pre-commit" ]; then
    BARE_G="$TMP/fixer-bare.git"
    git init --bare -b main "$BARE_G" >/dev/null 2>&1
    (cd "$VG" && git remote add origin "$BARE_G")
    g_base=$(git_in "$VG" rev-list --count HEAD)

    printf 'first line  \nsecond line' >"$VG/00-Inbox/md-fixer.md"
    cp "$VG/00-Inbox/md-fixer.md" "$TMP/md-fixer.orig"
    (cd "$VG" && LUNA_VAULT_AUTOSYNC=1 bash "$VG/scripts/vault-autosync.sh") >/dev/null 2>&1
    assert_ok "G1 autosync with a churny .md note: exit 0 (not blocked)" "$?"
    assert_eq "G2 autosync commit landed" "yes" \
      "$(yn "$([ "$(git_in "$VG" rev-list --count HEAD)" -gt "$g_base" ] && echo 0 || echo 1)")"
    cmp -s "$VG/00-Inbox/md-fixer.md" "$TMP/md-fixer.orig"
    assert_ok "G3 .md left UNMODIFIED by pre-commit (hard-breaks + no-final-newline preserved)" "$?"

    g2_base=$(git_in "$VG" rev-list --count HEAD)
    printf 'key = "value"   \n' >"$VG/00-Inbox/data.toml"
    (cd "$VG" && LUNA_VAULT_AUTOSYNC=1 bash "$VG/scripts/vault-autosync.sh") >/dev/null 2>&1
    assert_ok "G4 autosync recovers from a fixer-modified allowlisted file: exit 0" "$?"
    assert_eq "G5 retry committed after the fixer ran (HEAD advanced)" "yes" \
      "$(yn "$([ "$(git_in "$VG" rev-list --count HEAD)" -gt "$g2_base" ] && echo 0 || echo 1)")"
    assert_eq "G6 data.toml landed in the committed tree" "1" \
      "$(git_in "$VG" ls-tree -r HEAD --name-only | grep -c 'data\.toml' || true)"
    git_in "$BARE_G" rev-parse --verify main >/dev/null 2>&1
    assert_ok "G7 fixer-retry result pushed to remote" "$?"

    g8_local_before=$(git_in "$VG" rev-parse HEAD)
    g8_bare_before=$(git_in "$BARE_G" rev-parse main)
    _akp="AKIA"
    _aks="1234567890ABCDEF"
    printf 'note = "leaky data"   \naws_key = "%s%s"\n' "$_akp" "$_aks" >"$VG/30-Resources/leak.toml"
    (cd "$VG" && LUNA_VAULT_AUTOSYNC=1 bash "$VG/scripts/vault-autosync.sh") >/dev/null 2>&1
    assert_nz "G8 fixer-defect + secret (allowlisted): autosync blocked through the retry" "$?"
    assert_eq "G9 local HEAD unchanged (retry did not commit the secret)" "$g8_local_before" "$(git_in "$VG" rev-parse HEAD)"
    assert_eq "G10 bare remote unchanged (nothing pushed)" "$g8_bare_before" "$(git_in "$BARE_G" rev-parse main)"

    rm -f "$VG/30-Resources/leak.toml"
    h_base=$(git_in "$VG" rev-list --count HEAD)
    heb=$'\327\252\327\231\327\247.txt'
    printf 'verbatim line with trailing space   \nsecond line\n' >"$VG/00-Inbox/$heb"
    cp "$VG/00-Inbox/$heb" "$TMP/heb.orig"
    (cd "$VG" && LUNA_VAULT_AUTOSYNC=1 bash "$VG/scripts/vault-autosync.sh") >/dev/null 2>&1
    assert_ok "H1 autosync with a Hebrew-named .txt: exit 0 (no UnicodeEncodeError)" "$?"
    assert_eq "H2 autosync commit landed" "yes" \
      "$(yn "$([ "$(git_in "$VG" rev-list --count HEAD)" -gt "$h_base" ] && echo 0 || echo 1)")"
    cmp -s "$VG/00-Inbox/$heb" "$TMP/heb.orig"
    assert_ok "H3 Hebrew .txt left UNMODIFIED (no silent whitespace mangling)" "$?"
    (cd "$VG" && git ls-files --error-unmatch -- "00-Inbox/$heb") >/dev/null 2>&1
    assert_ok "H4 Hebrew .txt is tracked in the committed tree" "$?"
  fi
fi

echo ""
if [ "$FAILED" -eq 0 ]; then
  echo "All vault-git C4 tests passed."
else
  echo "$FAILED test(s) failed."
  exit 1
fi
