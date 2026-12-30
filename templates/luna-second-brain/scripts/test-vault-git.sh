#!/usr/bin/env bash
# Tests for C4: the single-writer git bootstrap (setup.sh git-state step) and opt-in vault-autosync.sh, against throwaway vault fixtures and a LOCAL bare remote.
# The whole suite SKIPs loud (never false-greens) if `pre-commit` is not installed, since the secret hooks must actually fire.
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

offline_sandbox() {
  [ "${GITHUB_ACTIONS:-}" != true ] || return 1
  local m=/run/.himmel-suite-sandbox
  [ -f "$m" ] && [ ! -L "$m" ] && [ ! -w "$m" ] || return 1
  [ "$(cat "$m" 2>/dev/null)" = "himmel-suite-sandbox v1" ] && [ "$(wc -c <"$m")" -le 24 ] || return 1
  ! git ls-remote --exit-code https://github.com/pre-commit/pre-commit-hooks HEAD >/dev/null 2>&1
}
if offline_sandbox; then
  echo "SKIP: NO VERDICT: all rows — the vault's pre-commit hooks are fetched from github.com, and the closed test sandbox has no network; GitHub runs this in full"
  exit 0
fi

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
  cp -r "$TEMPLATE_ROOT/.obsidian" "$TEMPLATE_ROOT/docs" "$v/"
  cp "$TEMPLATE_ROOT/CLAUDE.md" "$TEMPLATE_ROOT/AGENTS.md" "$v/"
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

  mkdir -p "$VA/docs"
  printf 'probe\n' >"$VA/docs/probe.md"
  (cd "$VA" && git add docs/probe.md) >/dev/null 2>&1
  assert_ok "A6a staging the docs/ probe succeeds" "$?"
  probe_out=$(cd "$VA" && git commit -q -m "chore: probe" 2>&1); probe_rc=$?
  assert_nz "A6b .single-writer present: a docs/ commit on main is refused" "$probe_rc"
  case "$probe_out" in *"Two-lane rule"*) pass "A6c the refusal names the two-lane rule" ;; *) fail "A6c the refusal names the two-lane rule" "got: $probe_out" ;; esac
  (cd "$VA" && git restore --staged docs/probe.md) >/dev/null 2>&1
  rm -f "$VA/docs/probe.md"
  printf 'note control\n' >"$VA/00-Inbox/n-control.md"
  (cd "$VA" && git add 00-Inbox/n-control.md && git commit -q -m "chore: content control") >/dev/null 2>&1
  assert_ok "A6d control: a vault content note commit on main still passes" "$?"
  tabname=$(printf 'docs/tab\there.md')
  printf 'seed\n' >"$VA/docs/del.md"
  printf 'seed\n' >"$VA/docs/mv.md"
  printf 'seed\n' >"$VA/$tabname"
  (cd "$VA" && git add docs && SKIP=pr-lane-isolation git commit -q -m "chore: seed docs files") >/dev/null 2>&1
  assert_ok "A6e seeding docs/ files with the deliberate SKIP passes" "$?"
  (cd "$VA" && git rm -q docs/del.md) >/dev/null 2>&1
  assert_ok "A6f staging the docs/ deletion succeeds" "$?"
  del_out=$(cd "$VA" && git commit -q -m "chore: delete docs file" 2>&1); del_rc=$?
  assert_nz "A6g .single-writer present: deleting a docs/ file on main is refused" "$del_rc"
  case "$del_out" in *"Two-lane rule"*) pass "A6h the deletion refusal names the two-lane rule" ;; *) fail "A6h the deletion refusal names the two-lane rule" "got: $del_out" ;; esac
  (cd "$VA" && git restore --staged docs/del.md && git restore docs/del.md) >/dev/null 2>&1
  (cd "$VA" && git mv docs/mv.md 00-Inbox/mv.md) >/dev/null 2>&1
  assert_ok "A6i staging the move out of docs/ succeeds" "$?"
  (cd "$VA" && git commit -q -m "chore: move docs file") >/dev/null 2>&1
  assert_nz "A6j moving a docs/ file out on main is refused" "$?"
  (cd "$VA" && git reset -q) >/dev/null 2>&1
  (cd "$VA" && git checkout -q -- docs && rm -f 00-Inbox/mv.md) >/dev/null 2>&1
  (cd "$VA" && git rm -q "$tabname") >/dev/null 2>&1
  assert_ok "A6k staging the deletion of a tab-named docs/ file succeeds" "$?"
  (cd "$VA" && git commit -q -m "chore: delete tab file") >/dev/null 2>&1
  assert_nz "A6l deleting a docs/ file whose name holds a tab is refused" "$?"
  (cd "$VA" && git reset -q && git checkout -q -- docs) >/dev/null 2>&1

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
  mkdir -p "$VC/.obsidian"
  cp "$VC/.obsidian/community-plugins.json" "$TMP/c2-plugins.bak" 2>/dev/null
  printf '["github-sync"]\n' >"$VC/.obsidian/community-plugins.json"
  gs_out=$( (cd "$VC" && LUNA_VAULT_AUTOSYNC=1 bash "$VC/scripts/vault-autosync.sh") 2>&1 )
  assert_ok "C2d github-sync enabled: exit 0" "$?"
  assert_eq "C2e github-sync enabled: says why, and no more" \
    "[vault-autosync] Another sync tool is enabled for this vault. Automatic commits are off." "$gs_out"
  if [ -f "$TMP/c2-plugins.bak" ]; then cp "$TMP/c2-plugins.bak" "$VC/.obsidian/community-plugins.json"
  else rm "$VC/.obsidian/community-plugins.json"; fi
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

VI="$TMP/lane"
make_vault "$VI"
run_setup "$VI"
autosync_in() { (cd "$1" && LUNA_VAULT_AUTOSYNC=1 bash "$1/scripts/vault-autosync.sh") 2>&1; }
if [ ! -f "$VI/.git/hooks/pre-commit" ]; then
  echo "SKIP I — .git/hooks/pre-commit absent (Precondition B)"
else
  assert_eq "I1 the scaffold commit leaves no PR-lane path untracked (plugin data.json aside)" "" \
    "$(git_in "$VI" status --porcelain -uall -- .obsidian docs _Templates CLAUDE.md _CLAUDE.md .gitignore | grep -v '/data\.json$')"
  BARE_I="$TMP/lane-bare.git"
  git init --bare -b main "$BARE_I" >/dev/null 2>&1
  git_in "$VI" remote add origin "$BARE_I"
  printf 'first note\n' >"$VI/00-Inbox/i1.md"
  i_out=$(autosync_in "$VI"); i_rc=$?
  assert_ok "I2 a freshly scaffolded vault autosyncs" "$i_rc"
  assert_eq "I2b its note is committed" "1" "$(git_in "$VI" ls-files -- 00-Inbox/i1.md | grep -c i1)"

  printf 'local edit\n' >>"$VI/docs/contributing.md"
  printf '[]\n' >"$VI/.obsidian/community-plugins.json"
  printf 'probe\n' >"$VI/docs/probe new.md"
  printf 'second note\n' >"$VI/00-Inbox/i2.md"
  i_out=$(autosync_in "$VI"); i_rc=$?
  assert_ok "I3 dirty PR-lane paths do not stall autosync" "$i_rc"
  assert_eq "I3b the commit holds the note and no PR-lane path" "00-Inbox/i2.md" "$(git_in "$VI" show --name-only --format= HEAD)"
  for i_p in docs/contributing.md "docs/probe new.md" .obsidian/community-plugins.json; do
    case "$i_out" in *"PR lane"*"$i_p"*) pass "I3c the run names $i_p" ;; *) fail "I3c the run names $i_p" "got: $i_out" ;; esac
  done
  assert_eq "I3d the lane edits stay on disk, unstaged" "3" \
    "$(git_in "$VI" status --porcelain -- docs .obsidian/community-plugins.json | grep -c '^[ ?][M?] ')"
  assert_eq "I3e the content commit was pushed" "$(git_in "$VI" rev-parse HEAD)" "$(git_in "$BARE_I" rev-parse main 2>/dev/null)"

  i_before=$(git_in "$VI" rev-parse HEAD)
  i_out=$(autosync_in "$VI"); i_rc=$?
  assert_ok "I4 only PR-lane paths dirty: exit 0" "$i_rc"
  assert_eq "I4b only PR-lane paths dirty: no commit" "$i_before" "$(git_in "$VI" rev-parse HEAD)"
  assert_eq "I4c only PR-lane paths dirty: no stall episode" "no" "$(yn "$([ -f "$VI/.git/vault-autosync-stall" ] && echo 0 || echo 1)")"
  case "$i_out" in *"PR lane"*docs/contributing.md*) pass "I4d only PR-lane paths dirty: they are named" ;; *) fail "I4d only PR-lane paths dirty: they are named" "got: $i_out" ;; esac

  git_in "$VI" checkout -q -- docs .obsidian
  rm -f "$VI/docs/probe new.md"

  mv "$VI/00-Inbox/i1.md" "$VI/docs/i1-moved.md"
  printf 'third note\n' >"$VI/00-Inbox/i3.md"
  i_out=$(autosync_in "$VI"); i_rc=$?
  assert_ok "I8 a note moved into the PR lane: exit 0" "$i_rc"
  assert_eq "I8b its deletion is not committed" "00-Inbox/i3.md" "$(git_in "$VI" show --name-only --no-renames --format= HEAD)"
  assert_eq "I8c the note is still in the pushed tree" "1" "$(git_in "$BARE_I" ls-tree -r main --name-only | grep -c '^00-Inbox/i1\.md$')"
  case "$i_out" in *"PR lane"*00-Inbox/i1.md*) pass "I8d the held source is named" ;; *) fail "I8d the held source is named" "got: $i_out" ;; esac
  mv "$VI/docs/i1-moved.md" "$VI/00-Inbox/i1.md"

  git_in "$VI" switch -q -c side
  printf 'from side\n' >"$VI/docs/side.md"
  git_in "$VI" add docs/side.md && git_in "$VI" commit -q -m "chore: side docs"
  git_in "$VI" switch -q main
  git_in "$VI" merge -q --no-ff --no-commit side >/dev/null 2>&1
  printf 'unrelated\n' >"$VI/00-Inbox/mid-merge.md"
  autosync_in "$VI" >/dev/null; i_rc=$?
  assert_nz "I5 a merge in progress is left to the hook" "$i_rc"
  assert_eq "I5b the merged PR-lane change stays staged" "docs/side.md" "$(git_in "$VI" diff --cached --name-only)"
  assert_eq "I5c mid-merge nothing else is staged" "?? 00-Inbox/mid-merge.md" "$(git_in "$VI" status --porcelain -- 00-Inbox/mid-merge.md)"
  git_in "$VI" merge --abort
fi

VR="$TMP/recover"
make_vault "$VR"
printf '[user]\n\tuseConfigOnly = true\n' >"$TMP/gitconfig-noident"
r_out=$( (cd "$VR" && env -u GIT_AUTHOR_NAME -u GIT_AUTHOR_EMAIL -u GIT_COMMITTER_NAME -u GIT_COMMITTER_EMAIL -u EMAIL \
  GIT_CONFIG_GLOBAL="$TMP/gitconfig-noident" HANDOVER_DIR="$VR/handovers" bash "$VR/scripts/setup.sh") 2>&1 )
if [ ! -f "$VR/.git/hooks/pre-commit" ]; then
  echo "SKIP I6 — .git/hooks/pre-commit absent (Precondition B)"
else
  r_cmd=$(printf '%s\n' "$r_out" | sed -n "s/^      Then run: //p")
  case "$r_cmd" in *"git commit"*) pass "I6a setup prints a recovery command" ;; *) fail "I6a setup prints a recovery command" "got: $r_out" ;; esac
  (cd "$VR" && eval "${r_cmd:-false}") >/dev/null 2>&1
  assert_ok "I6b the printed recovery commits the scaffold through the hooks" "$?"
  git_in "$VR" rev-parse --verify -q HEAD >/dev/null
  assert_ok "I6c HEAD exists after the recovery" "$?"
fi

SKILL_MD="$TEMPLATE_ROOT/../../marketplace/plugins/obsidian-triage/skills/luna-upgrade/SKILL.md"
if [ -f "$SKILL_MD" ]; then
  step7=$(sed -n '/^## Step 7/,/^## Exit codes/p' "$SKILL_MD")
  case "$step7" in *"add -A"*"&&"*commit*) fail "I7a the runbook's commit step never runs add -A then commit" "it does" ;; *) pass "I7a the runbook's commit step never runs add -A then commit" ;; esac
  case "$step7" in *"switch -c"*) pass "I7b the runbook commits on a branch" ;; *) fail "I7b the runbook commits on a branch" "no 'switch -c' in Step 7" ;; esac
fi

echo ""
if [ "$FAILED" -eq 0 ]; then
  echo "All vault-git C4 tests passed."
else
  echo "$FAILED test(s) failed."
  exit 1
fi
