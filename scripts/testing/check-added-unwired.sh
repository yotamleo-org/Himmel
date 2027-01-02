#!/usr/bin/env bash
# check-added-unwired.sh — fail when a file a PR ADDS is a hook, script, skill or
# suite that nothing reaches. Ready-check item 11 feeds it the
# diff's status-A files; existing debt is never judged.
#
# Everything is read from <ref>'s tree (the PR head), so wiring the PR adds in
# the same diff counts. "Wired" per kind:
#   hook   scripts/hooks/<name>.sh|js|mjs (not test-*, lib-*, *.test.*, runner tooling):
#          its basename appears in a file of the WIRING list parsed out of
#          scripts/testing/check-unwired-hooks.sh (the one notion of wired), or it
#          is on scripts/testing/unwired-hooks-allowlist.txt.
#   suite  test-*.sh: scripts/ci/run-shell-tests.sh finds it (scan roots scripts,
#          templates, marketplace, packaging) and suite-coverage.sh does not call it
#          SKIP_LIST; outside the scan roots, a .github/workflows run step names its
#          path (an adopter repo runs its suites from CI). *.test.*: another WIRED file names it (a wrapper suite runs
#          it), a .github/workflows job runs bun test (or scripts/ci/run-bun-tests.sh) /
#          node --test / vitest / jest
#          on a directory above it, or a package.json above it has a "test" script
#          whose runner's discovery reaches it (path args narrow; node --test
#          reaches only JS unless the script loads a TS transform; node may carry
#          flags before --test, e.g. node --import tsx --test; {a,b} groups in
#          a path arg are expanded, a nested brace group narrows by directory only).
#   hooklib scripts/hooks/<subdir>/*: a wired hook, another live library there, or
#          a WIRING-named scripts/ script's code line names it. Judged read-only.
#   skill  SKILL.md under <plugin>/skills/<name>/ where <plugin> has
#          .claude-plugin/plugin.json (a marketplace/plugins/<p> must also be named in
#          marketplace/.claude-plugin/marketplace.json), or under .claude/skills/ or
#          .agents/skills/ (discovered by directory).
#   script a .sh/.mjs/.js/.ts/.py file under scripts/, or any scripts/ file with the
#          executable bit: a live executable caller names its basename, as
#          check-live-caller.sh defines it (settings, workflow run step, runner, a wired
#          script's code line, a SKILL.md shell block). Never counted: prose or a
#          registry (.md .tsv ledgers.json), a comment line, a test or suite, a
#          handovers/ file, a fixtures/testdata/node_modules file.
#          A referencer that is itself an unwired added file does not count.
#          A "# standalone-cli: <operator|chief> — <when>" line (lines 2-8) exempts a manual CLI, never a check/guard/gate/policy/drift/budget name or scripts/{ci,hooks,lint}, nor under a Remaining: promising accumulation (ADDED_UNWIRED_PR_BODY). A generic TS/JS stem (index, utils) is matched by
#          directory/stem in an extensionless import, not the bare stem.
#          A test helper (a path the test row of scripts/lint/ticket-ref-allow.tsv
#          matches, the row the ticket-key gate reads) is also wired by a suite that
#          names it; an added suite still unwired does not count.
#          A proof check at scripts/proof/checks/<project>/<number>.sh is discovered by scripts/proof/run.sh.
# Standalone by design (no reference needed): fixtures/testdata paths, ALLOW_PATH_RE.
#
# Usage: check-added-unwired.sh <ref> <added-file>...   (run inside the repo)
#        check-added-unwired.sh --branch-diff           (pre-push: the pushed tip, $PRE_COMMIT_TO_REF
#          else HEAD, vs its merge-base with $ADDED_UNWIRED_BASE, else origin/main, else
#          main; the status-A files of that diff. No resolvable base or no added file: exit 0, nothing to judge.)
# Exit: 0 clean, 1 unwired file(s), 2 usage / unreadable ref / no test row beside the script.
# Platform guard: POSIX bash 3.2+, no mapfile.
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -uo pipefail

if [ "${1:-}" = "--branch-diff" ] && [ "$#" -eq 1 ]; then
  bd_tip="${PRE_COMMIT_TO_REF:-HEAD}"
  bd_base=""
  for bd_cand in "${ADDED_UNWIRED_BASE:-}" origin/main main; do
    [ -n "$bd_cand" ] && bd_base=$(git merge-base "$bd_cand" "$bd_tip" 2>/dev/null) && break
    bd_base=""
  done
  [ -n "$bd_base" ] || { echo "ADDED-UNWIRED SKIPPED (no base to diff against)"; exit 0; }
  bd_list=$(mktemp "${TMPDIR:-/tmp}/added-unwired-bd.XXXXXX") || exit 2
  git diff -z --name-only --diff-filter=A "$bd_base" "$bd_tip" > "$bd_list" || { rm -f "$bd_list"; exit 2; }
  bd_args=()
  while IFS= read -r -d '' bd_f; do bd_args+=("$bd_f"); done < "$bd_list"
  rm -f "$bd_list"
  [ "${#bd_args[@]}" -gt 0 ] || { echo "ADDED-UNWIRED OK (the branch adds no files)"; exit 0; }
  bd_rc=0
  bd_out=$(bash "${BASH_SOURCE[0]}" "$bd_tip" "${bd_args[@]}" 2>&1) || bd_rc=$?
  [ "$bd_rc" -eq 0 ] && { printf '%s\n' "$bd_out"; exit 0; }
  echo "added but unwired (wire it, or allowlist it in the diff):"
  printf '%s\n' "$bd_out" | sed 's/^/       /'
  exit "$bd_rc"
fi
if [ "$#" -lt 2 ]; then
  echo "usage: check-added-unwired.sh <ref> <added-file>..." >&2
  exit 2
fi
ref="$1"; shift
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
top=$(git rev-parse --show-toplevel) || exit 2

. "$HERE/check-live-caller.sh" || exit 2
lc_load_test_row || exit 2

# prim-ok: the suite copies this script into fixture trees that carry no scripts/lib, so it cannot source prim.sh
tmp=$(mktemp -d "${TMPDIR:-/tmp}/added-unwired.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT

show() { lc_show "$@"; }
exists() { lc_exists "$@"; }
bn_re() { lc_bn_re "$@"; }
is_pending() { lc_is_pending "$@"; }

brace_expand() {
  local w="$1" pre rest in post a
  case "$w" in *\{*,*\}*) ;; *) printf '%s\n' "$w"; return ;; esac
  pre="${w%%\{*}"; rest="${w#*\{}"; in="${rest%%\}*}"; post="${rest#*\}}"
  case "$in" in *\{*) printf '%s\n' "$w"; return ;; esac
  while :; do
    a="${in%%,*}"; brace_expand "$pre$a$post"
    case "$in" in *,*) in="${in#*,}" ;; *) break ;; esac
  done
}

node_flag='(--(import|loader|experimental-loader|require|conditions)([ =][^ -][^ ]*)|-r +[^ -][^ ]*|--[a-z-]+(=[^ ]*)?)'

pkg_runs() {
  local pd="$1" f="$2" ts rel tok tok0 prev="" pre reach have=0 hit=0 pj="package.json"
  [ -z "$pd" ] || pj="$pd/package.json"
  ts=$(show "$pj" | jq -r '.scripts.test // empty' 2>/dev/null)
  grep -qE "^(bun test|node( +$node_flag)* +--test|vitest|jest)([[:space:]]|\$)" < <(printf '%s\n' "$ts" | sed -E 's/&&|;|\|\|?/\n/g' | sed -E 's/^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]+[[:space:]]+)*((npx|bunx|pnpm exec|yarn)[[:space:]]+)?//') || return 1
  case "$ts" in
    *"bun test"*|*vitest*|*jest*) ;;
    *) case "${f##*/}" in *.js|*.mjs|*.cjs) ;; *) case "$ts" in *strip-types*|*tsx*|*--import*|*--loader*) ;; *) return 1 ;; esac ;; esac ;;
  esac
  rel="$f"; [ -z "$pd" ] || rel="${f#"$pd"/}"
  ts=$(printf '%s' "$ts" | sed -E "s/.*(bun test|node( +$node_flag)* +--test([[:space:]]|\$)|vitest( run)?|jest)//; s/(&&|;|\\|).*//")
  set -f
  for tok0 in $ts; do for tok in $(brace_expand "${tok0//[\"\']/}"); do
    tok="${tok#./}"
    case "$tok" in -*|'&&'|';'|'|'|'||'|'') prev="$tok"; continue ;; esac
    case "$tok" in *[/*?\{[]*) ;; *) exists "${pd:+$pd/}$tok" || case "$prev" in -*) prev="$tok"; continue ;; esac ;; esac
    prev="$tok"
    have=1
    case "$tok" in
      *[*?\{[]*) pre="${tok%%[*?\{[]*}"; case "$pre" in */) pre="${pre%/}" ;; */*) pre="${pre%/*}" ;; *) pre="" ;; esac ;;
      *) pre="${tok%/}" ;;
    esac
    [ "$pre" != . ] || pre=""
    case "$rel" in "$pre"|"$pre"/*) reach=1 ;; *) reach=0 ;; esac
    [ -n "$pre" ] || reach=1
    case "$tok" in
      *\{*) ;;
      *[*?[]*)
        # shellcheck disable=SC2254  # the glob is the point: the arg's wildcards match the file
        case "$rel" in $tok|${tok//\*\*\//}|$tok/*) ;; *) reach=0 ;; esac ;;
    esac
    [ "$reach" -eq 0 ] || hit=1
  done; done
  set +f
  [ "$have" -eq 0 ] || [ "$hit" -eq 1 ]
}

kind_of() {
  local p="$1" b="${1##*/}"
  case "$p" in *SKILL.md) printf skill; return ;; esac
  case "$b" in test-*.sh|*.test.*) printf suite; return ;; esac
  case "$p" in
    scripts/hooks/*/*) printf hooklib; return ;;
    scripts/hooks/*)
      case "$b" in lib-*|run-hook-with-bash.js|wire-hook-bash.mjs|wire-plugin-hook-bash.mjs|bench-hook-stack.mjs) printf none; return ;; esac
      case "$b" in *.sh|*.js|*.mjs) printf hook; return ;; esac ;;
    scripts/*)
      case "$b" in *.sh|*.mjs|*.js|*.ts|*.py) printf script; return ;; esac
      grep -q '^100755' < <(git ls-tree "$ref" -- "$p") && { printf script; return; } ;;
  esac
  printf none
}

wiring_text=""
if exists scripts/testing/check-unwired-hooks.sh; then
  wl=$(show scripts/testing/check-unwired-hooks.sh | sed -n '/^WIRING=(/,/^)/p' | grep -E '^[[:space:]]+[A-Za-z.]' | tr -d ' ')
  while IFS= read -r w; do
    [ -n "$w" ] && exists "$w" && wiring_text="$wiring_text$(show "$w")"$'\n'
  done <<EOF
$wl
EOF
fi
hook_allow=$(show scripts/testing/unwired-hooks-allowlist.txt | awk -F'|' '$1 !~ /^#/ && $2 != "" {print $1}')

runner="$tmp/run-shell-tests.sh"
show scripts/ci/run-shell-tests.sh > "$runner"
if exists scripts/ci/suite-tiers.tsv; then
  show scripts/ci/suite-tiers.tsv > "$tmp/suite-tiers.tsv" || exit 2
fi

repo_path() {
  awk -v p="$1" 'BEGIN {
    n = split(p, a, "/")
    for (i = 1; i <= n; i++) {
      if (a[i] == "" || a[i] == ".") continue
      if (a[i] == "..") { if (k == 0) exit 1; k-- } else s[++k] = a[i]
    }
    for (i = 1; i <= k; i++) printf "%s%s", (i > 1 ? "/" : ""), s[i]
  }'
}

playwright_collects() {
  local p="$1" d cfg text dir match root
  d="${p%/*}"
  while :; do
    cfg="$d/playwright.config.ts"
    if exists "$cfg"; then
      text=$(show "$cfg" 2>/dev/null) || return 1
      dir=$(sed -nE "s/^[[:space:]]*testDir:[[:space:]]*[\"']([^\"']+)[\"'],?[[:space:]]*\$/\\1/p" <<<"$text")
      match=$(sed -nE "s/^[[:space:]]*testMatch:[[:space:]]*[\"']([^\"'\\/]+)[\"'],?[[:space:]]*\$/\\1/p" <<<"$text")
      [ -n "$dir" ] && [ -n "$match" ] && ! grep -qF testIgnore <<<"$(sed -E 's,(^|[[:space:]])//.*,,' <<<"$text")" || return 1
      git grep -qE --all-match -e '^[^#]*playwright test' -e "^[^#]*(working-directory:|cd|-c)[[:space:]]+[\"']?(\./)?${d//./\\.}/?(playwright\.config\.ts)?([\"'[:space:];&]|\$)" "$ref" -- .github/workflows 2>/dev/null || return 1
      root=$(repo_path "$d/$dir") || return 1
      case "$p" in "$root"/*) ;; *) return 1 ;; esac
      # shellcheck disable=SC2254
      case "${p##*/}" in $match) return 0 ;; *) return 1 ;; esac
    fi
    [ "$d" != "${d%/*}" ] || return 1
    d="${d%/*}"
  done
}

judge() {
  local p="$1" k="$2" b="${1##*/}" d plug sa
  case "$p" in *.e2e.ts) ! playwright_collects "$p" || return 0 ;; esac
  case "$k" in
    hook)
      grep -qE -- "$(bn_re "$b")" <<<"$wiring_text" && return 0
      grep -qxF -- "$b" < <(printf '%s\n' "$hook_allow") && return 0
      echo "no hook wiring file names it and it is not on unwired-hooks-allowlist.txt" ;;
    suite)
      case "$b" in
        test-*.sh)
          case "$p" in scripts/*|templates/*|marketplace/*|packaging/*) ;; *) workflow_runs "$p" && return 0; echo "outside the runner's scan roots, so run-shell-tests.sh never finds it"; return 0 ;; esac
          [ -s "$runner" ] || { echo "cannot read scripts/ci/run-shell-tests.sh at $ref"; return 0; }
          crc=0; cov=$(bash "$HERE/../handover/suite-coverage.sh" --runner "$runner" --root "$top" "$p" 2>&1) || crc=$?
          if [ "$crc" -eq 0 ]; then
            case "$cov" in
              "$p: runs in PR CI ("*|"$p: superseded by "*|"$p: not in PR CI (tier daily:"*|"$p: not in PR CI for certain (tier quarantine:"*) return 0 ;;
            esac
          fi
          echo "run-shell-tests.sh skips it (SKIP_LIST) or cannot classify it (suite-coverage.sh rc=$crc: ${cov%%$'\n'*})" ;;
        *)
          git grep -lIE -e "$(bn_re "$b")" "$ref" -- . ':(exclude)handovers' 2>/dev/null | sed "s#^$ref:##" | grep -vxF "$p" > "$tmp/refs" || true
          while IFS= read -r r; do
            [ -n "$r" ] || continue
            is_pending "$r" || return 0
          done < "$tmp/refs"
          d="${p%/*}"
          while :; do
            dre=$(printf '%s' "$d" | sed 's/[.+]/\\&/g')
            git grep -qIE -e "((bun test|node --test|vitest|jest)|run-bun-tests\\.sh[ ]+[^ ]+)[^#]*[ '\"]${dre}(/?|/[^ /'\"]*\\*[^ '\"]*)( |\$|'|\")" -e "cd ${dre}/?[ ;&'\"][^#]*(bun test|run-bun-tests\\.sh|node --test|vitest|jest)" "$ref" -- .github/workflows 2>/dev/null && return 0
            [ "$d" = "${d%/*}" ] && break
            d="${d%/*}"
          done
          d="${p%/*}"
          while :; do
            exists "$d/package.json" && pkg_runs "$d" "$p" && return 0
            [ "$d" = "${d%/*}" ] && break
            d="${d%/*}"
          done
          exists package.json && pkg_runs "" "$p" && return 0
          echo "no wired file names it and no package.json test script above it runs a runner that discovers it" ;;
      esac ;;
    hooklib)
      pat="$(bn_re "$b")"
      git grep -lIE -e "$pat" "$ref" -- scripts/hooks 2>/dev/null | sed "s#^$ref:##" | grep -vxF "$p" > "$tmp/refs" || true
      while IFS= read -r r; do
        [ -n "$r" ] || continue
        rb="${r##*/}"
        case "$(kind_of "$r")" in
          hook) grep -qE -- "$(bn_re "$rb")" <<<"$wiring_text" && return 0
                grep -qxF -- "$rb" < <(printf '%s\n' "$hook_allow") && return 0 ;;
          suite) grep -qE "$TEST_HELPER_RE" <<< "$p" && { is_pending "$r" || return 0; } ;;
          *) is_pending "$r" || return 0 ;;
        esac
      done < "$tmp/refs"
      git grep -lIE -e "$pat" "$ref" -- scripts ':(exclude)scripts/hooks' 2>/dev/null | sed "s#^$ref:##" > "$tmp/refs" || true
      while IFS= read -r r; do
        [ -n "$r" ] || continue
        { lc_code_file "$r" && ! lc_test_file "$r" && ! lc_never_caller "$r" "$p" && ! is_pending "$r"; } || continue
        grep -qE -- "$(bn_re "$r")" <<<"$wiring_text" && lc_names "$r" "$pat" && return 0
      done < "$tmp/refs"
      echo "no wired hook (or live hook library) in scripts/hooks names it, and no wired script elsewhere" ;;
    skill)
      case "$p" in .claude/skills/*|.agents/skills/*) return 0 ;; esac
      plug="${p%%/skills/*}"
      if [ "$plug" = "$p" ] || ! exists "$plug/.claude-plugin/plugin.json"; then
        echo "not under .claude/skills, .agents/skills or a plugin with .claude-plugin/plugin.json"
      else
        case "$plug" in marketplace/plugins/*)
          { listed="$(show marketplace/.claude-plugin/marketplace.json)" && grep -qF "\"./plugins/${plug##*/}\"" <<< "$listed"; } \
            || echo "plugin ${plug##*/} is not listed in marketplace/.claude-plugin/marketplace.json" ;;
        esac
      fi ;;
    script)
      local LC_ALL=C proof_path='^scripts/proof/checks/[a-z][a-z0-9]*/[0-9]+[.]sh$'
      if [[ $p =~ $proof_path ]] &&
         show scripts/proof/run.sh | grep -Fx 'CHECKS=scripts/proof/checks' >/dev/null; then
        return 0
      fi
      local driver_path='^scripts/evidence/drivers/[a-z][a-z0-9]*/[0-9]+[.]sh$'
      if [[ $p =~ $driver_path ]] &&
         show scripts/evidence/record.sh | grep -Fx 'DRIVERS=scripts/evidence/drivers' >/dev/null; then
        return 0
      fi
      sa=$(standalone_verdict "$p")
      case "$sa" in ok) return 0 ;; refused:*) echo "${sa#refused:}"; return 0 ;; esac
      lc_live "$p" && return 0
      echo "no live executable caller names it (prose, comments, tests and dead islands do not count)" ;;
  esac
}

standalone_verdict() {
  local p="$1" b="${1##*/}" decl rem
  decl=$(show "$p" | sed -n '2,8p' | grep -E '^#[[:space:]]*standalone-cli:[[:space:]]*(operator|chief)[[:space:]]+(—|–|-+)[[:space:]]*[^[:space:]]') || return 0
  [ -n "$decl" ] || return 0
  case "$b" in
    check-*|guard-*|block-*|gate-*|policy-*|drift-*|budget-*|*-check.*|*-guard.*|*-block.*|*-gate.*|*-policy.*|*-drift.*|*-budget.*)
      echo "refused:a standalone-cli declaration is refused on check/guard/block/gate/policy/drift/budget scripts ($b): give it a live caller"; return 0 ;;
  esac
  case "$p" in
    scripts/ci/*|scripts/hooks/*|scripts/lint/*)
      echo "refused:a standalone-cli declaration is refused under scripts/ci, scripts/hooks and scripts/lint ($p): give it a live caller"; return 0 ;;
  esac
  rem=$(printf '%s\n' "${ADDED_UNWIRED_PR_BODY:-}" | awk 'f && /^[[:space:]]*#/ {f=0} tolower($0) ~ /^[[:space:]>*#-]*remaining:/ {f=1; h=($0 ~ /^[[:space:]]*#/ && tolower($0) ~ /remaining:[[:space:]]*$/)} f && !h && /^[[:space:]]*$/ {f=0} f' | tr '[:upper:]' '[:lower:]')
  if grep -qE '(^|[^a-z0-9])(accumulat[a-z]*|shadow[- ]?(log|eval|rows?|runs?|scor[a-z]*)|collect[a-z]* (rows|samples|data|telemetry)|telemetry rows|cutover once|after .* rows)([^a-z0-9]|$)' <<<"$rem"; then
    echo "refused:a standalone-cli declaration is refused when the PR's Remaining: line promises runtime accumulation ($p): wire a caller so rows can accumulate"; return 0
  fi
  echo ok
}

git cat-file -e "$ref^{commit}" 2>/dev/null || { echo "check-added-unwired: cannot read $ref" >&2; exit 2; }

: > "$tmp/added"; : > "$tmp/wired"; : > "$tmp/pending"
for f in "$@"; do
  printf '%s\n' "$f" >> "$tmp/added"
done
for f in "$@"; do
  k=$(kind_of "$f")
  [ "$k" = none ] && continue
  grep -qE "$ALLOW_PATH_RE" <<< "$f" && continue
  printf '%s|%s\n' "$k" "$f" >> "$tmp/pending"
done

report=""
changed=1
while [ "$changed" -eq 1 ]; do
  changed=0; : > "$tmp/next"; report=""
  while IFS='|' read -r k f; do
    [ -n "$f" ] || continue
    why=$(judge "$f" "$k")
    if [ -z "$why" ]; then
      printf '%s\n' "$f" >> "$tmp/wired"; changed=1
    else
      printf '%s|%s\n' "$k" "$f" >> "$tmp/next"
      report="$report$(printf 'UNWIRED %s (%s): %s' "$f" "$k" "$why")"$'\n'
    fi
  done < "$tmp/pending"
  # prim-ok: scratch file inside this run's private tmpdir, no reader to protect
  mv "$tmp/next" "$tmp/pending"
done
if [ -s "$tmp/pending" ]; then
  printf '%s' "$report"
  exit 1
fi
echo "ADDED-UNWIRED OK"
exit 0
