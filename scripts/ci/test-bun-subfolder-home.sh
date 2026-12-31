#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)" || exit 1

BUN_BIN=""
if command -v bun >/dev/null 2>&1; then
  BUN_BIN="$(command -v bun)"
elif [ -n "${BUN_INSTALL:-}" ] && [ -x "$BUN_INSTALL/bin/bun" ]; then
  BUN_BIN="$BUN_INSTALL/bin/bun"
elif [ -x "$HOME/.bun/bin/bun" ]; then
  BUN_BIN="$HOME/.bun/bin/bun"
fi

SCRATCH="$(mktemp -d "${TMPDIR:-$HOME}/bun-subfolder-home.XXXXXX")" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT
SCRATCH="$(cd "$SCRATCH" && pwd -P)" || exit 1

STAND_IN_HOME="$SCRATCH/home"
BUN_TMP="$SCRATCH/tmp"
mkdir -p "$STAND_IN_HOME" "$BUN_TMP" || exit 1

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1" >&2; failures=$((failures + 1)); }

seed_canary() {
  printf 'untouched\n' > "$STAND_IN_HOME/.canary"
}

read_canary() {
  if [ -f "$STAND_IN_HOME/.canary" ]; then
    printf '%s' "$(<"$STAND_IN_HOME/.canary")"
  else
    printf 'MISSING'
  fi
}

write_canary_test() {
  cat > "$1" <<'EOF'
import { test, expect } from 'bun:test';
import { writeFileSync } from 'node:fs';
import { homedir, userInfo } from 'node:os';
import { basename, join } from 'node:path';

const scratch = process.env.CANARY_SCRATCH ?? '';

test('canary stays untouched', () => {
  const envHome = process.env.HOME ?? '';
  if (scratch && envHome.startsWith(scratch + '/')) {
    writeFileSync(join(envHome, '.canary'), 'touched-env');
  }
  const hd = homedir();
  if (scratch && hd.startsWith(scratch + '/')) {
    writeFileSync(join(hd, '.canary'), 'touched-homedir');
  }
  Bun.spawnSync(['sh', '-c', 'case "$HOME" in "$CANARY_SCRATCH"/*) printf touched-spawn > "$HOME/.canary" ;; esac']);
  expect(basename(envHome)).toMatch(/^jira-test-home-/);
  expect(hd).toBe(envHome);
  expect(userInfo().homedir).toBe(envHome);
});
EOF
}

list_repo_files() {
  local root="$1" top=""
  if top="$(git -C "$root" rev-parse --show-toplevel 2>/dev/null)" && [ -n "$top" ] && [ "$top" -ef "$root" ]; then
    git -C "$root" ls-files
  else
    (cd "$root" && find . -type f ! -path '*/node_modules/*' ! -path './.git/*' | sed 's|^\./||')
  fi
}

discover_folders() {
  local root="$1" files f d anc found_pkg
  files="$(list_repo_files "$root")" || return 1
  {
    printf '.\n'
    if [ -d "$root/scripts/jira" ]; then
      printf 'scripts/jira\n'
    fi
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      case "$f" in
        fixtures/*|*/fixtures/*) continue ;;
      esac
      case "$f" in
        *.test.ts|*.test.tsx|*.test.js|*.test.jsx|*.test.mjs|*.test.cjs|*.test.mts|*.test.cts|\
        *.spec.ts|*.spec.tsx|*.spec.js|*.spec.jsx|*.spec.mjs|*.spec.cjs|*.spec.mts|*.spec.cts|\
        *_test.ts|*_test.tsx|*_test.js|*_test.jsx|*_test.mjs|*_test.cjs|*_test.mts|*_test.cts|\
        *_spec.ts|*_spec.tsx|*_spec.js|*_spec.jsx|*_spec.mjs|*_spec.cjs|*_spec.mts|*_spec.cts)
          if [ -f "$root/$f" ] && grep -Eq "['\"]bun:test['\"]" "$root/$f"; then
            case "$f" in
              */*) d="${f%/*}" ;;
              *) d="." ;;
            esac
            printf '%s\n' "$d"
            found_pkg=""
            anc="$d"
            while [ "$anc" != "." ]; do
              if [ -f "$root/$anc/package.json" ]; then
                found_pkg="$anc"
                break
              fi
              case "$anc" in
                */*) anc="${anc%/*}" ;;
                *) anc="." ;;
              esac
            done
            if [ -n "$found_pkg" ]; then
              printf '%s\n' "$found_pkg"
            else
              case "$d" in
                */tests|*/test|*/e2e) printf '%s\n' "${d%/*}" ;;
              esac
            fi
          fi
          ;;
        package.json|*/package.json)
          if [ -f "$root/$f" ] && grep -Eq '"test"[[:space:]]*:[[:space:]]*"[^"]*bun test' "$root/$f"; then
            case "$f" in
              */*) printf '%s\n' "${f%/*}" ;;
              *) printf '.\n' ;;
            esac
          fi
          ;;
      esac
    done <<< "$files"
    if [ -f "$root/scripts/ci/pick-tests.tsv" ]; then
      awk '!/^[[:space:]]*(#|$)/ {
        for (i = 2; i <= NF; i++) {
          if (substr($i, 1, 4) == "bun:") print substr($i, 5)
        }
      }' "$root/scripts/ci/pick-tests.tsv" | while IFS= read -r d; do
        if [ -n "$d" ] && [ -d "$root/$d" ]; then
          printf '%s\n' "$d"
        fi
      done
    fi
  } | sort -u
}

extract_preloads() {
  awk '
    BEGIN { sq = sprintf("%c", 39); re = "\"[^\"]*\"|" sq "[^" sq "]*" sq }
    /^[[:space:]]*\[/ {
      sec = $0
      sub(/^[[:space:]]*/, "", sec)
      sub(/[[:space:]]*(#.*)?$/, "", sec)
      in_arr = 0
      next
    }
    sec != "[test]" { next }
    {
      line = $0
      sub(/#.*/, "", line)
      if (!in_arr) {
        if (line !~ /^[[:space:]]*preload[[:space:]]*=/) next
        sub(/^[[:space:]]*preload[[:space:]]*=[[:space:]]*/, "", line)
        in_arr = 1
      }
      if (in_arr) {
        s = line
        while (match(s, re)) {
          print substr(s, RSTART + 1, RLENGTH - 2)
          s = substr(s, RSTART + RLENGTH)
        }
        if (index(line, "]") > 0) in_arr = 0
      }
    }
  ' "$1"
}

resolve_file() {
  local base="$1" rel="$2" full d b
  if [ "$base" = "." ]; then
    full="$rel"
  else
    full="$base/$rel"
  fi
  [ -f "$full" ] || return 1
  d="$(cd "$(dirname "$full")" && pwd -P)" || return 1
  b="$(basename "$full")"
  printf '%s/%s\n' "$d" "$b"
}

check_folder_static() {
  local root="$1" dir="$2" folder_abs bunfig setup_real preload_real p resolved idx=0 idx_setup=0 idx_preload=0 preloads
  local resolved_list="" anc anc_bunfig anc_preloads ap anc_resolved
  if [ "$dir" = "." ]; then
    folder_abs="$root"
  else
    folder_abs="$root/$dir"
  fi
  bunfig="$folder_abs/bunfig.toml"
  [ -f "$bunfig" ] || { printf '%s: missing bunfig.toml\n' "$dir"; return 1; }
  setup_real="$(resolve_file "$root" "scripts/jira/vitest.setup.ts")" || { printf '%s: missing scripts/jira/vitest.setup.ts\n' "$dir"; return 1; }
  preload_real="$(resolve_file "$root" "scripts/jira/bun-test-preload.ts")" || { printf '%s: missing scripts/jira/bun-test-preload.ts\n' "$dir"; return 1; }
  preloads="$(extract_preloads "$bunfig")"
  [ -n "$preloads" ] || { printf '%s: bunfig.toml has no [test] preload\n' "$dir"; return 1; }
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    idx=$((idx + 1))
    resolved="$(resolve_file "$folder_abs" "$p")" || { printf '%s: preload path does not resolve: %s\n' "$dir" "$p"; return 1; }
    resolved_list="${resolved_list}${resolved}"$'\n'
    if [ "$resolved" = "$setup_real" ]; then
      idx_setup=$idx
    elif [ "$resolved" = "$preload_real" ]; then
      idx_preload=$idx
    fi
  done <<< "$preloads"
  if [ "$idx_setup" -eq 0 ]; then
    printf '%s: bunfig.toml preload does not include scripts/jira/vitest.setup.ts\n' "$dir"
    return 1
  fi
  if [ "$idx_preload" -eq 0 ]; then
    printf '%s: bunfig.toml preload does not include scripts/jira/bun-test-preload.ts\n' "$dir"
    return 1
  fi
  if [ "$idx_setup" -gt "$idx_preload" ]; then
    printf '%s: vitest.setup.ts must precede bun-test-preload.ts in preload\n' "$dir"
    return 1
  fi
  anc="$dir"
  while [ "$anc" != "." ]; do
    case "$anc" in
      */*) anc="${anc%/*}" ;;
      *) anc="." ;;
    esac
    [ "$anc" = "." ] && break
    anc_bunfig="$root/$anc/bunfig.toml"
    [ -f "$anc_bunfig" ] || continue
    anc_preloads="$(extract_preloads "$anc_bunfig")"
    while IFS= read -r ap; do
      [ -n "$ap" ] || continue
      anc_resolved="$(resolve_file "$root/$anc" "$ap")" || continue
      if ! printf '%s' "$resolved_list" | grep -qxF -- "$anc_resolved"; then
        printf '%s: missing ancestor preload %s (from %s/bunfig.toml)\n' "$dir" "$ap" "$anc"
        return 1
      fi
    done <<< "$anc_preloads"
  done
  return 0
}

FOLDERS=()
while IFS= read -r folder; do
  [ -n "$folder" ] || continue
  FOLDERS+=("$folder")
done < <(discover_folders "$REPO_ROOT")

if [ "${#FOLDERS[@]}" -eq 0 ]; then
  fail "discover_folders found no bun test folders"
  exit 1
fi

for dir in "${FOLDERS[@]}"; do
  err_msg=""
  if err_msg="$(check_folder_static "$REPO_ROOT" "$dir")"; then
    pass "static preload: $dir"
  else
    fail "static preload: $err_msg"
  fi
done

NEW_REPO="$SCRATCH/new-folder-repo"
mkdir -p "$NEW_REPO/scripts/jira/live" "$NEW_REPO/scripts/unconfigured" "$NEW_REPO/scripts/nested-new/tests" "$NEW_REPO/pkg-new/tests" "$NEW_REPO/pkg-with-cfg/sub/deep" || exit 1
cp "$REPO_ROOT/scripts/jira/vitest.setup.ts" "$NEW_REPO/scripts/jira/vitest.setup.ts" || exit 1
cp "$REPO_ROOT/scripts/jira/bun-test-preload.ts" "$NEW_REPO/scripts/jira/bun-test-preload.ts" || exit 1
cp "$REPO_ROOT/scripts/jira/live/project-guard.ts" "$NEW_REPO/scripts/jira/live/project-guard.ts" || exit 1
cp "$REPO_ROOT/bunfig.toml" "$NEW_REPO/bunfig.toml" || exit 1
printf 'import { test } from "bun:test";\ntest("x", () => {});\n' > "$NEW_REPO/scripts/unconfigured/probe.test.ts"
printf 'import { test } from "bun:test";\ntest("x", () => {});\n' > "$NEW_REPO/scripts/nested-new/tests/probe.test.ts"
printf '{"name":"pkg-new","scripts":{"test":"bun test"}}\n' > "$NEW_REPO/pkg-new/package.json"
printf '[install]\nminimumReleaseAge = 259200\n' > "$NEW_REPO/pkg-new/bunfig.toml"
printf 'import { test } from "bun:test";\ntest("x", () => {});\n' > "$NEW_REPO/pkg-new/tests/probe.test.ts"
printf '{"name":"pkg-with-cfg","scripts":{"test":"bun test"}}\n' > "$NEW_REPO/pkg-with-cfg/package.json"
printf '[test]\npreload = ["../scripts/jira/vitest.setup.ts", "../scripts/jira/bun-test-preload.ts"]\n' > "$NEW_REPO/pkg-with-cfg/bunfig.toml"
printf 'import { test } from "bun:test";\ntest("x", () => {});\n' > "$NEW_REPO/pkg-with-cfg/sub/deep/probe.test.ts"

new_discovered="$(discover_folders "$NEW_REPO")"
for missing_dir in scripts/unconfigured scripts/nested-new scripts/nested-new/tests pkg-new pkg-new/tests pkg-with-cfg/sub/deep; do
  if printf '%s\n' "$new_discovered" | grep -qxF -- "$missing_dir"; then
    if check_folder_static "$NEW_REPO" "$missing_dir" >/dev/null 2>&1; then
      fail "new folder without preload should fail: $missing_dir"
    else
      pass "new folder without preload is caught: $missing_dir"
    fi
  else
    fail "new folder with bun tests was not discovered: $missing_dir"
  fi
done

if grep -q "jira-test-home-" "$REPO_ROOT/scripts/jira/src/release/leave.test.ts"; then
  pass "leave.test.ts guards against a non-test HOME"
else
  fail "leave.test.ts lacks the jira-test-home- guard"
fi

if [ -n "$BUN_BIN" ]; then
  NO_BUNFIG="$SCRATCH/no-bunfig"
  mkdir -p "$NO_BUNFIG" || exit 1
  write_canary_test "$NO_BUNFIG/canary.test.ts"
  seed_canary
  rc=0
  (
    cd "$NO_BUNFIG" && \
    env -u HIMMEL_CONFIG_DIR -u HANDOVER_DIR -u BRIDGE_ROOT -u HIMMEL_RELEASE_STATE_DIR -u HIMMEL_ADMISSIONS_LEDGER \
      HOME="$STAND_IN_HOME" TMPDIR="$BUN_TMP" CANARY_SCRATCH="$SCRATCH" \
      "$BUN_BIN" test ./canary.test.ts
  ) >"$SCRATCH/red-control.log" 2>&1 || rc=$?
  got="$(read_canary)"
  if [ "$rc" -ne 0 ] && [ "$got" != "untouched" ]; then
    pass "RED control: bun test with no bunfig.toml touches stand-in home ($got)"
  else
    fail "RED control: expected canary touch and failure (rc=$rc canary=$got)"
  fi

  STAGE="$SCRATCH/stage"
  mkdir -p "$STAGE/scripts/jira/live" || exit 1
  cp "$REPO_ROOT/scripts/jira/vitest.setup.ts" "$STAGE/scripts/jira/vitest.setup.ts" || exit 1
  cp "$REPO_ROOT/scripts/jira/bun-test-preload.ts" "$STAGE/scripts/jira/bun-test-preload.ts" || exit 1
  cp "$REPO_ROOT/scripts/jira/live/project-guard.ts" "$STAGE/scripts/jira/live/project-guard.ts" || exit 1

  for dir in "${FOLDERS[@]}"; do
    if [ "$dir" = "." ]; then
      src_dir="$REPO_ROOT"
      target="$STAGE"
    else
      src_dir="$REPO_ROOT/$dir"
      target="$STAGE/$dir"
    fi
    mkdir -p "$target" || exit 1
    if [ -f "$src_dir/bunfig.toml" ]; then
      cp "$src_dir/bunfig.toml" "$target/bunfig.toml" || exit 1
      preloads="$(extract_preloads "$src_dir/bunfig.toml")"
      while IFS= read -r p; do
        [ -n "$p" ] || continue
        if src_preload="$(resolve_file "$src_dir" "$p")"; then
          case "$src_preload" in
            "$REPO_ROOT"/*)
              rel_preload="${src_preload#"$REPO_ROOT"/}"
              mkdir -p "$STAGE/$(dirname "$rel_preload")" || exit 1
              cp "$src_preload" "$STAGE/$rel_preload" || exit 1
              ;;
          esac
        fi
      done <<< "$preloads"
    fi
    write_canary_test "$target/canary.test.ts"
    seed_canary
    log="$SCRATCH/run-$(printf '%s' "$dir" | tr '/.' '__').log"
    rc=0
    (
      cd "$target" && \
      env -u HIMMEL_CONFIG_DIR -u HANDOVER_DIR -u BRIDGE_ROOT -u HIMMEL_RELEASE_STATE_DIR -u HIMMEL_ADMISSIONS_LEDGER \
        HOME="$STAND_IN_HOME" TMPDIR="$BUN_TMP" CANARY_SCRATCH="$SCRATCH" \
        "$BUN_BIN" test ./canary.test.ts
    ) >"$log" 2>&1 || rc=$?
    rm -f "$target/canary.test.ts"
    got="$(read_canary)"
    if [ "$rc" -eq 0 ] && [ "$got" = "untouched" ] && grep -Eq 'Ran 1 test' "$log"; then
      pass "canary bun test from $dir: stand-in home untouched"
    else
      fail "canary bun test from $dir: rc=$rc canary=$got"
      sed -n '1,20p' "$log" >&2
    fi
  done

  stub_commander="$SCRATCH/stub-commander.ts"
  leave_writes="$SCRATCH/leave-writes.log"
  : > "$leave_writes"
  cat > "$stub_commander" <<'EOF'
import fsDefault from 'node:fs';
import { mock } from 'bun:test';

const real = { ...fsDefault };
const logPath = process.env.LEAVE_WRITE_LOG ?? '';
const writeFileSync = (...args: Parameters<typeof real.writeFileSync>) => {
  if (logPath) real.appendFileSync(logPath, `${String(args[0])}\n`);
  return real.writeFileSync(...args);
};
fsDefault.writeFileSync = writeFileSync;
mock.module('commander', () => ({ InvalidArgumentError: Error, Command: class {} }));
mock.module('node:fs', () => ({ ...real, writeFileSync, default: fsDefault }));
mock.module('fs', () => ({ ...real, writeFileSync, default: fsDefault }));
EOF
  leave_log="$SCRATCH/leave-refuse.log"
  rc=0
  (
    cd "$REPO_ROOT/scripts/jira/src/release" && \
    env -u HIMMEL_CONFIG_DIR -u HANDOVER_DIR -u BRIDGE_ROOT -u HIMMEL_RELEASE_STATE_DIR \
      HOME="$STAND_IN_HOME" TMPDIR="$BUN_TMP" HIMMEL_SECRETS_KEYRING=off HIMMEL_ADMISSIONS_LEDGER="$BUN_TMP/ledger.jsonl" \
      LEAVE_WRITE_LOG="$leave_writes" \
      "$BUN_BIN" test --preload "$stub_commander" ./leave.test.ts
  ) >"$leave_log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ] && grep -q 'writes the mirror under HOME' "$leave_log" && ! grep -Eq 'Ran [1-9][0-9]* tests?' "$leave_log" && [ ! -s "$leave_writes" ]; then
    pass "leave.test.ts refuses a non-test HOME before any test or write runs"
  else
    fail "leave.test.ts did not refuse a non-test HOME before writing (rc=$rc)"
    sed -n '1,20p' "$leave_log" >&2
    if [ -s "$leave_writes" ]; then
      printf 'recorded writeFileSync targets:\n' >&2
      cat "$leave_writes" >&2
    fi
  fi
elif [ "${HIMMEL_REQUIRE_BUN_TEST:-}" = 1 ]; then
  fail "runtime canary cases cannot run: bun is missing and HIMMEL_REQUIRE_BUN_TEST=1"
else
  printf '  SKIP  runtime canary cases: bun is not installed\n'
fi

[ "$failures" -eq 0 ]
