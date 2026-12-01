#!/usr/bin/env bash
# scripts/upstreams/test-upstream-watch.sh — hermetic suite for the daily
# upstream-watch delta scan (including report bucketing and the null-row
# guard).
#
# Never touches the real gh/state/handover/registry: gh is replaced by a fake
# driven by a $STATE/world.json fixture (UPSTREAM_WATCH_GH), state lands in a
# scratch dir (UPSTREAM_WATCH_STATE_DIR), the report lands in a scratch
# HANDOVER_DIR, the report BUCKET resolves via a scratch registry.json
# (HANDOVER_REGISTRY), and UPSTREAM_WATCH_HIMMEL_ROOT points at an empty dir
# so send_telegram's .env lookup can never reach the real one (it also doubles
# as the checkout path matched against the registry).
#
# bash 3.2-safe: no mapfile, no associative arrays.
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
WATCH="$SCRIPT_DIR/upstream-watch.sh"

# shellcheck source=../lib/himmel-tmp.sh
. "$SCRIPT_DIR/../lib/himmel-tmp.sh" || exit 1
fixture=$(himmel_tmp_mkdir upstream-watch-code) || exit 1
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/upstreams" "$fixture/lib" || exit 1
cp "$WATCH" "$fixture/upstreams/upstream-watch.sh" || exit 1
for lib in "$SCRIPT_DIR"/../lib/*.sh; do
  [ "${lib##*/}" != gh-read.sh ] || continue
  ln -s "$lib" "$fixture/lib/${lib##*/}" || exit 1
done
printf '. %q\n' "$SCRIPT_DIR/../lib/gh-read.sh" > "$fixture/lib/gh-read.sh" || exit 1
cat >> "$fixture/lib/gh-read.sh" <<'LOADER' || exit 1
_ghr_fetch() {
  printf 'fixture_read\nfixture_read2\nend'
}
LOADER
WATCH="$fixture/upstreams/upstream-watch.sh"
export HIMMEL_QUOTA_DIR="$fixture/quota" GH_TOKEN=fixture_main GITHUB_TOKEN=fixture_main

fails=0
pass() { echo "  ok   — $1"; }
fail() { echo "  FAIL — $1"; fails=$((fails + 1)); }

assert_eq() {
  local want="$1" got="$2" label="$3"
  if [ "$want" = "$got" ]; then pass "$label"
  else fail "$label — expected '$want' got '$got'"; fi
}

assert_has() {
  local hay="$1" needle="$2" label="$3"
  case "$hay" in
    *"$needle"*) pass "$label" ;;
    *) fail "$label — '$needle' not found in: $hay" ;;
  esac
}

assert_not_has() {
  local hay="$1" needle="$2" label="$3"
  case "$hay" in
    *"$needle"*) fail "$label — unexpected '$needle' found in: $hay" ;;
    *) pass "$label" ;;
  esac
}

# assert_no_cr_in_file <file> <label> -- inspects the FILE's actual bytes
# (not a command-substitution-mangled variable) for a literal CR. Pins the
# CRLF root cause directly: `tr -d '\r'` round-trips identically iff
# no \r byte was present.
assert_no_cr_in_file() {
  local file="$1" label="$2"
  # shellcheck disable=SC2094  # read-only, twice: no write touches $file here
  if LC_ALL=C tr -d '\r' < "$file" | cmp -s - "$file"; then
    pass "$label"
  else
    fail "$label — CR byte(s) found in $file"
  fi
}

# --- fake gh, driven by $1/world.json -------------------------------------
make_fake_gh() {
  local state="$1" f="$1/gh"
  cat > "$f" <<'FAKE'
#!/usr/bin/env bash
set -uo pipefail
state="$(cd "$(dirname "$0")" && pwd)"
world="$state/world.json"
echo "$*" >> "$state/calls"
lane=main
case "${GH_TOKEN:-}" in fixture_read) lane=read ;; fixture_read2) lane=read2 ;; esac
echo "$lane $*" >> "$state/routes"

fail_call() { echo "fake gh: simulated failure for $1" >&2; exit 1; }
rate_limit() {
  case " $* " in *' --include '*)
    if [ -f "$state/lane_retry_after" ]; then
      printf 'HTTP/2 403\n'
      case "$lane" in
        main) printf 'Retry-After: 120\n' ;;
        read) [ ! -f "$state/pool_longer_retry" ] || printf 'Retry-After: 180\n' ;;
        read2)
          if [ -f "$state/pool_later_reset" ]; then
            printf 'X-RateLimit-Reset: %s\n' "$(( $(date +%s) + 600 ))"
          fi ;;
      esac
      printf '\n{}\n'
    elif [ -f "$state/missing_reset" ]; then
      printf 'HTTP/2 200\nx-ratelimit-reset: %s\n\n{}\nHTTP/2 403\n\n{}\n' "$(( $(date +%s) + 100 ))"
    else
      printf 'HTTP/2 403\nx-ratelimit-resource: search\nx-ratelimit-reset: %s\n' "$(( $(date +%s) + 2 ))"
      [ ! -f "$state/retry_after_zero" ] || printf 'Retry-After: 08\n'
      printf '\n{}\n'
    fi ;;
  esac
  echo 'API rate limit exceeded' >&2
  exit 1
}

if [ "$1 $2" = 'api rate_limit' ]; then
  echo "$*" >> "$state/rate_queries"
  extra=0
  [ ! -f "$state/refuse_reads_once" ] || extra=100
  if [ -f "$state/parked_read2" ] && [ "$lane" != read2 ]; then extra=100; fi
  if [ -f "$state/staggered_gate" ] && [ "$lane" != main ]; then extra=100; fi
  jq -n --argjson reset "$(( $(date +%s) + 2 ))" --argjson extra "$extra" \
    '{resources:{core:{reset:($reset+$extra)},search:{reset:$reset},graphql:{reset:$reset}}}' | jq -r "${4}"
  exit 0
fi
if [ "$1 $2" = 'api -i' ]; then
  remaining=5000
  if [ -f "$state/gate_low" ] && [ ! -f "$state/slept" ]; then remaining=0; fi
  if [ "$lane" = main ] && [ -f "$state/main_gate_low" ]; then remaining=0; fi
  if [ "$lane" = read2 ] && [ "$3" = user ] && [ -f "$state/parked_read2" ]; then remaining=0; fi
  delay=2
  if [ -f "$state/staggered_gate" ] && [ "$lane" != main ]; then delay=102; fi
  printf 'HTTP/2 200\nx-ratelimit-remaining: %s\nx-ratelimit-limit: 5000\nx-ratelimit-reset: %s\n\n{}\n' \
    "$remaining" "$(( $(date +%s) + delay ))"
  exit 0
fi

if [ "$1" = "api" ] && [ "$2" = "user" ]; then
  [ "$lane" = main ] || { echo pool-account; exit 0; }
  if [ -f "$state/refuse_identity_once" ] && [ ! -f "$state/slept" ]; then rate_limit; fi
  [ -f "$state/fail_user" ] && fail_call user
  jq -r '.me' "$world"
  exit 0
fi

[ ! -f "$state/refuse_all" ] || rate_limit "$@"
if [ "$lane" = main ] && [ -f "$state/refuse_main" ]; then rate_limit "$@"; fi
if [ "$lane" = main ] && [ -f "$state/refuse_main_once" ] && [ ! -f "$state/slept" ]; then rate_limit "$@"; fi
if [ "$lane" = read ] && [ -f "$state/refuse_read" ]; then rate_limit "$@"; fi
if [ -f "$state/refuse_reads_once" ] && [ ! -f "$state/slept" ]; then rate_limit "$@"; fi

if [ "$1" = api ]; then
  case "$2" in search/issues\?*)
    kind=issues
    case "$2" in *is%3Apr*) kind=prs ;; esac
    if [ "$lane" = main ] && [ -f "$state/refuse_main_$kind" ]; then rate_limit "$@"; fi
    [ ! -f "$state/fail_search_$kind" ] || fail_call "search $kind"
    if [ "$lane" != main ] && [ -f "$state/pool_stall" ]; then echo 'pool read timed out' >&2; exit 124; fi
    slurp=0; filter=0; paginate=false; public=false; shared=false; include=false
    for arg in "$@"; do case "$arg" in --slurp) slurp=1 ;; --jq|-q|--template) filter=1 ;; --paginate) paginate=true ;; --include) include=true ;; esac; done
    if [ "$slurp" -eq 1 ] && [ "$filter" -eq 1 ]; then fail_call 'slurp cannot be combined with jq'; fi
    case "$2" in *is%3Apublic*) public=true ;; esac
    [ ! -f "$state/pool_private" ] || shared=true
    incomplete=false
    [ ! -f "$state/incomplete_search" ] || incomplete=true
    while IFS= read -r page; do
      [ "$include" != true ] || printf 'HTTP/2 200\n\n'
      printf '%s\n' "$page"
    done < <(jq -c --arg k "$kind" --arg lane "$lane" --argjson incomplete "$incomplete" \
      --argjson paginate "$paginate" --argjson public "$public" --argjson shared "$shared" \
      '[.[$k][] | select((.private // false | not) or (($lane == "main" or $shared) and ($public | not))) | {repository_url:("https://api.github.com/repos/" + .repository.nameWithOwner),number,title,html_url:.url,updated_at:.updatedAt,state}] | [{items: .[:1], incomplete_results:$incomplete}, {items: .[1:], incomplete_results:$incomplete}] | if $paginate then .[] else .[0] end' "$world")
    exit 0 ;;
  esac
fi

if [ "$1" = "search" ]; then
  kind="$2"
  [ -f "$state/fail_search_$kind" ] && fail_call "search $kind"
  jq -c --arg k "$kind" '.[$k] // []' "$world"
  exit 0
fi

if [ "$1" = "api" ]; then
  path=""
  for a in "$@"; do
    case "$a" in
      api|--paginate) ;;
      *) path="$a"; break ;;
    esac
  done
  case "$path" in
    repos/*/commits/*/check-runs)
      rest="${path#repos/}"
      nwo="${rest%%/commits/*}"
      sha="${rest#*/commits/}"; sha="${sha%%/check-runs}"
      key="$nwo@$sha"
      if [ -f "$state/parked_read2" ] && [ ! -f "$state/slept" ]; then rate_limit "$@"; fi
      [ -f "$state/fail_checkruns" ] && fail_call checkruns
      jq -c --arg k "$key" '(.check_runs[$k] // [])[]' "$world" 2>/dev/null
      exit 0
      ;;
    repos/*/commits/*/status)
      rest="${path#repos/}"
      nwo="${rest%%/commits/*}"
      sha="${rest#*/commits/}"; sha="${sha%%/status}"
      key="$nwo@$sha"
      [ -f "$state/fail_status" ] && fail_call status
      # real gh applies --jq to the combined-status body; do the same so the
      # script's state -> status/conclusion mapping is what the test exercises.
      expr=""; prev=""
      for a in "$@"; do [ "$prev" = "--jq" ] && expr="$a"; prev="$a"; done
      jq -c --arg k "$key" '{statuses: (.statuses[$k] // [] | map({context: .name, state}))}' "$world" | jq -c "$expr"
      exit 0
      ;;
  esac
  fail_call "unhandled api $path"
fi

# gh pr/issue view takes ONE positional selector plus --repo OWNER/REPO
# (real gh rejects a second positional arg) — mirror that shape here so a
# regression back to the old two-positional-arg form fails this fake
# immediately instead of silently "working" against a fixture that never
# modeled the real CLI contract.
if [ "$1" = "pr" ] && [ "$2" = "view" ]; then
  num="$3"; nwo=""; jsonfields=""; prev=""
  for a in "$@"; do
    if [ "$prev" = "--repo" ]; then nwo="$a"; fi
    if [ "$prev" = "--json" ]; then jsonfields="$a"; fi
    prev="$a"
  done
  if [ -z "$nwo" ]; then fail_call "pr view missing --repo"; fi
  key="$nwo#$num"
  if [ "$lane" != main ] && [ ! -f "$state/pool_private" ] && jq -e --arg k "$key" '.pr_views[$k].private // false' "$world" >/dev/null; then fail_call 'HTTP 404 private PR'; fi
  if [ -f "$state/fail_prview_$num" ]; then fail_call "pr view $num"; fi
  case "$jsonfields" in
    *headRefOid*) jq -c --arg k "$key" '.pr_views[$k]' "$world" ;;
    *) [ ! -f "$state/refuse_disposition" ] || rate_limit "$@"
       jq -c --arg k "$key" '.dispositions[$k]' "$world" ;;
  esac
  exit 0
fi

if [ "$1" = "issue" ] && [ "$2" = "view" ]; then
  num="$3"; nwo=""; jsonfields=""; prev=""
  for a in "$@"; do
    if [ "$prev" = "--repo" ]; then nwo="$a"; fi
    if [ "$prev" = "--json" ]; then jsonfields="$a"; fi
    prev="$a"
  done
  if [ -z "$nwo" ]; then fail_call "issue view missing --repo"; fi
  key="$nwo#$num"
  if [ "$lane" != main ] && [ ! -f "$state/pool_private" ] && jq -e --arg k "$key" '.issue_views[$k].private // false' "$world" >/dev/null; then fail_call 'HTTP 404 private issue'; fi
  case "$jsonfields" in
    *mergedAt*) fail_call "issue view requested invalid field mergedAt" ;;
    *comments*) jq -c --arg k "$key" '.issue_views[$k]' "$world" ;;
    *) jq -c --arg k "$key" '.dispositions[$k]' "$world" ;;
  esac
  exit 0
fi

fail_call "unhandled invocation: $*"
FAKE
  chmod +x "$f"
  printf '%s' "$f"
}

# A baseline world: one open PR (2 comments, success CI, mergeable) plus one
# open issue that stays constant across delta tests — the issue's presence
# keeps total item count > 0 when a vanished-item test drops the PR, so that
# case exercises the vanished path rather than the positive-control refusal.
# Also the ONLY fixture with two authored items sorted alphabetically as
# "acme/other#7" then "acme/widget#12" — that ordering is what reproduced the
# CRLF defect (see assert_no_cr_in_file below): native Windows jq
# writes CRLF per LINE of a multi-line `jq -r` array dump, and bash's `$(...)`
# strips only the FINAL trailing newline, so every non-last line keeps its \r.
base_world() {
  jq -n '{
    me: "me",
    prs: [ {repository:{nameWithOwner:"acme/widget"}, number:12, title:"fix thing", url:"https://github.com/acme/widget/pull/12", updatedAt:"2026-08-01T00:00:00Z", state:"open"} ],
    issues: [ {repository:{nameWithOwner:"acme/other"}, number:7, title:"steady issue", url:"https://github.com/acme/other/issues/7", updatedAt:"2026-08-01T00:00:00Z", state:"open"} ],
    pr_views: {
      "acme/widget#12": {headRefOid:"deadbeef", mergeable:"MERGEABLE", mergeStateStatus:"CLEAN", state:"OPEN", updatedAt:"2026-08-01T00:00:00Z",
        title:"fix thing", url:"https://github.com/acme/widget/pull/12",
        comments:[{author:{login:"other"}, createdAt:"2026-07-30T00:00:00Z"},{author:{login:"other"}, createdAt:"2026-07-31T00:00:00Z"}],
        reviews:[{author:{login:"other"}}]}
    },
    issue_views: {
      "acme/other#7": {comments:[], state:"OPEN", updatedAt:"2026-08-01T00:00:00Z", closedAt:null, title:"steady issue", url:"https://github.com/acme/other/issues/7"}
    },
    check_runs: { "acme/widget@deadbeef": [ {name:"build", status:"completed", conclusion:"success"} ] },
    dispositions: {}
  }'
}

# seed_baseline <state> -- prime the state file with one successful first run.
# Every caller depends on the snapshot this leaves behind, so a FAILED baseline
# must NOT be swallowed. This used to be `run_watch "$state" >/dev/null 2>&1`,
# and when a loaded box made the baseline exit 2 (state untouched, no report)
# the NEXT run legitimately reported "## New" again -- which surfaced two lines
# later as an inexplicable "report shows +1 comment" failure whose real cause
# had been discarded. Fail here, where the message says what actually happened.
seed_baseline() {
  local out rc=0
  out=$(run_watch "$1" 2>&1) || rc=$?
  [ "$rc" -eq 10 ] && return 0
  fail "baseline run: expected exit 10 (delta on a first run), got $rc — output: $out"
  return 1
}

run_watch() {
  local state="$1"; shift
  UPSTREAM_WATCH_GH="$state/gh" \
    UPSTREAM_WATCH_STATE_DIR="$state/himmel-state" \
    UPSTREAM_WATCH_HIMMEL_ROOT="$state/empty-root" \
    HANDOVER_DIR="$state/handover" \
    HANDOVER_REGISTRY="$state/registry.json" \
    HOME="$state/home" \
    HIMMEL_CONFIG_DIR="$state/home/.himmel" \
    HIMMEL_QUOTA_DIR="$state/quota" \
    UPSTREAM_WATCH_SLEEP="$state/stubbin/sleep" \
    GH_TOKEN=fixture_main \
    GITHUB_TOKEN=fixture_main \
    CREDENTIALS_DIRECTORY="" \
    PATH="$state/stubbin:$PATH" \
    bash "$WATCH" "$@"
}

# report_path <state> -- the report the SCRIPT actually just wrote, in the
# location the fixture registry (user "testuser", bucket "himmel") predicts.
# This must not compute today's date itself at ASSERT time, which
# can disagree with the RUN-time date `upstream-watch.sh` named the file
# with (a midnight boundary crossed mid-run, or a stale report left behind by
# an earlier call in the same case) -- so instead take the newest matching
# file by mtime; the report dir is per-case, so that is always the one this
# run just wrote.
report_path() {
  # shellcheck disable=SC2012  # mtime order, not lexical -- see the note above
  ls -t "$1/handover/testuser/himmel/specs/reports/upstream-watch-"*.md 2>/dev/null | head -n1
}

new_scratch() {
  local state
  state=$(mktemp -d "${TMPDIR:-/tmp}/upstream-watch-test.XXXXXX")
  make_fake_gh "$state" >/dev/null
  mkdir -p "$state/empty-root" "$state/handover" "$state/home/.himmel" "$state/stubbin"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/curl.log"\nexit 0\n' "$state" > "$state/stubbin/curl"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/bun.log"\nexit 0\n' "$state" > "$state/stubbin/bun"
  chmod +x "$state/stubbin/bun"
  printf '#!/bin/sh\nexit 1\n' > "$state/stubbin/secret-tool"
  chmod +x "$state/stubbin/curl" "$state/stubbin/secret-tool"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\necho "$1" >> "%s/waits"\ntouch "%s/slept"\nrm -f "%s/quota/quota.tsv"\n' "$state" "$state" "$state" > "$state/stubbin/sleep"
  chmod +x "$state/stubbin/sleep"
  jq -n --arg path "$state/empty-root" \
    '{repos: {himmel: {path: $path, user: "testuser", bucket_name: "himmel"}}}' \
    > "$state/registry.json"
  printf '%s' "$state"
}

# make_date_stub <dir> -- writes a PATH-shadowing `date` into <dir> that
# counts its own calls in <dir>/.date_calls and, ONLY for the exact
# `-u +%Y-%m-%d` form upstream-watch.sh and report_path() use, returns a
# DIFFERENT day on the first call vs every call after (a midnight boundary
# crossed mid-run); every other invocation shape passes through to the real
# date (pins the assert-time/run-time date seam).
make_date_stub() {
  local dir="$1" real_date
  real_date=$(command -v date) || return 1
  cat > "$dir/date" <<STUB
#!/usr/bin/env bash
counter_file="$dir/.date_calls"
real_date="$real_date"
count=\$(( \$(cat "\$counter_file" 2>/dev/null || echo 0) + 1 ))
echo "\$count" > "\$counter_file"
if [ "\$1" = "-u" ] && [ "\$2" = "+%Y-%m-%d" ]; then
  if [ "\$count" -eq 1 ]; then echo "2026-09-12"; else echo "2026-09-13"; fi
  exit 0
fi
exec "\$real_date" "\$@"
STUB
  chmod +x "$dir/date"
}

echo "== test: main refused, read pool still reports =="
state=$(new_scratch)
base_world > "$state/world.json"
touch "$state/refuse_main"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "main refused: pool completes the report"
assert_has "$(cat "$(report_path "$state")" 2>/dev/null)" "fix thing" "pool report has the upstream item"
assert_has "$(cat "$state/routes")" 'main api user --jq .login' "identity uses main with pool configured"
assert_not_has "$(cat "$state/routes")" 'read api user --jq .login' "pool does not supply identity"
assert_not_has "$(cat "$state/routes")" 'read2 api user --jq .login' "second pool token does not supply identity"
assert_has "$out" 'public-only' "main search refused: public-only fallback is loud"

echo "== test: main search preserves private upstream inventory =="
state=$(new_scratch)
base_world | jq '.prs[0].private = true | .pr_views["acme/widget#12"].private = true' > "$state/world.json"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "main search: private upstream still reported"
assert_has "$(cat "$(report_path "$state")" 2>/dev/null)" 'fix thing' "main search keeps main-only visibility"
assert_not_has "$out" 'public-only' "main search success: no fallback warning"
assert_has "$(cat "$state/routes")" 'main pr view' "private enrichment falls back to main"

echo "== test: partial fallback retains previously visible private items =="
touch "$state/refuse_main"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 0 "$rc" "partial fallback does not invent a vanished item"
assert_eq 2 "$(jq '.items | length' "$state/himmel-state/last_seen.json")" "partial fallback preserves the private baseline item"

for visibility_case in other_kind main_retry; do
  echo "== test: complete PR search reports a closure after $visibility_case =="
  state=$(new_scratch)
  base_world > "$state/world.json"
  seed_baseline "$state"
  base_world | jq '.prs = [] | .dispositions["acme/widget#12"] = {state:"MERGED", mergedAt:"2026-08-05T00:00:00Z"}' > "$state/world.json"
  case "$visibility_case" in
    other_kind) touch "$state/refuse_main_issues" ;;
    main_retry) touch "$state/refuse_reads_once" ;;
  esac
  out=$(run_watch "$state" 2>&1); rc=$?
  assert_eq 10 "$rc" "$visibility_case: report changed"
  assert_has "$(cat "$(report_path "$state")" 2>/dev/null)" '(merged)' "$visibility_case: PR closure reported"
  assert_eq 1 "$(jq '.items | length' "$state/himmel-state/last_seen.json")" "$visibility_case: closed PR removed from baseline"
done

echo "== test: pool fallback explicitly excludes pool-visible private items =="
state=$(new_scratch)
base_world | jq '.prs[0].private = true | .pr_views["acme/widget#12"].private = true' > "$state/world.json"
touch "$state/refuse_main" "$state/pool_private"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "public fallback reports the public issue"
assert_eq 1 "$(jq '.items | length' "$state/himmel-state/last_seen.json" 2>/dev/null)" "public fallback excludes pool-visible private PR"

echo "== test: pool timeout does not erase main's rate-limit retry =="
state=$(new_scratch)
base_world > "$state/world.json"
touch "$state/refuse_main_once" "$state/pool_stall"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "main retry survives unrelated pool failure"
assert_eq 1 "$(cat "$state/waits" 2>/dev/null | wc -l | tr -d ' ')" "main refusal still waits once"

for retry_case in headerless_pool pool_longer_retry; do
  echo "== test: longest refused lane Retry-After survives $retry_case =="
  state=$(new_scratch)
  base_world > "$state/world.json"
  touch "$state/refuse_reads_once" "$state/lane_retry_after"
  minimum=120
  if [ "$retry_case" = pool_longer_retry ]; then
    touch "$state/pool_longer_retry"
    minimum=180
  fi
  out=$(run_watch "$state" 2>&1); rc=$?
  assert_eq 10 "$rc" "$retry_case: report completes"
  assert_eq "$((minimum + 2))" "$(cat "$state/waits" 2>/dev/null)" "$retry_case: longest refusal controls the wait, including the buffer"
done

echo "== test: later pool quota reset wins over main Retry-After =="
state=$(new_scratch)
base_world > "$state/world.json"
touch "$state/refuse_reads_once" "$state/lane_retry_after" "$state/pool_later_reset"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "mixed headers: report completes"
waited=$(cat "$state/waits" 2>/dev/null)
if [ "${waited:-0}" -ge 590 ] 2>/dev/null && [ "$waited" -le 602 ]; then
  pass "mixed headers: waits for the later quota reset"
else
  fail "mixed headers: waited ${waited:-nothing}s, expected the later quota reset (about 600s)"
fi

for header_case in retry_after_zero missing_reset; do
  echo "== test: refused response header $header_case =="
  state=$(new_scratch)
  base_world > "$state/world.json"
  touch "$state/refuse_reads_once" "$state/$header_case"
  out=$(run_watch "$state" 2>&1); rc=$?
  assert_eq 10 "$rc" "$header_case: retry completes"
  want=10
  [ "$header_case" != missing_reset ] || want=60
  assert_eq "$want" "$(cat "$state/waits" 2>/dev/null)" "$header_case: only the refused response determines the wait"
done

echo "== test: all parked lanes wait for the earliest shared-gate reset =="
state=$(new_scratch)
base_world > "$state/world.json"
touch "$state/gate_low" "$state/staggered_gate"
out=$(UPSTREAM_WATCH_ME=me run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "all parked: completes after first lane returns"
waited=$(cat "$state/waits" 2>/dev/null)
if [ "${waited:-999}" -le 5 ] 2>/dev/null; then pass "all parked: earliest gate reset"; else fail "all parked: waited ${waited:-nothing}"; fi

echo "== test: parked token reset does not shorten a refused lane's wait =="
state=$(new_scratch)
base_world > "$state/world.json"
touch "$state/parked_read2"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "parked early reset: completes after wait"
waited=$(cat "$state/waits" 2>/dev/null)
if [ "${waited:-0}" -ge 100 ] 2>/dev/null; then pass "parked early reset: wait belongs to the attempted lane"; else fail "parked early reset: waited ${waited:-nothing}"; fi

echo "== test: first read token refused, second read token reports =="
state=$(new_scratch)
base_world > "$state/world.json"
touch "$state/refuse_main" "$state/refuse_read"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "second read token: report completes"
assert_has "$(cat "$state/routes")" 'read2 pr view' "second read token handles enrichment"

echo "== test: main identity rate limit waits and retries =="
state=$(new_scratch)
base_world > "$state/world.json"
touch "$state/refuse_identity_once"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "identity rate limit: completes after reset"
assert_eq 2 "$(grep -c '^main api user --jq .login$' "$state/routes")" "identity retries only on main"
assert_has "$(cat "$state/rate_queries" 2>/dev/null)" '.resources.core.reset' "identity wait reads core reset"

echo "== test: recorded login skips identity even when refused =="
state=$(new_scratch)
base_world > "$state/world.json"
touch "$state/fail_user"
out=$(UPSTREAM_WATCH_ME=me run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "recorded login: report completes"
assert_not_has "$(cat "$state/routes")" 'api user --jq .login' "recorded login: no identity lookup"

echo "== test: search rate limit waits on search, not core =="
state=$(new_scratch)
base_world > "$state/world.json"
touch "$state/refuse_reads_once"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "search rate limit: completes after reset"
assert_not_has "$(cat "$state/rate_queries" 2>/dev/null)" '.resources.search.reset' "search uses refusal header rather than another token's reset"
waited=$(cat "$state/waits" 2>/dev/null)
if [ "${waited:-999}" -le 5 ] 2>/dev/null; then pass "search does not wait for core's later reset"; else fail "search waited ${waited:-nothing}"; fi

echo "== test: all tokens refused fails loud and preserves state =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
before=$(cat "$state/himmel-state/last_seen.json")
touch "$state/refuse_all"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 2 "$rc" "all tokens refused: exit code"
assert_has "$out" 'rate limit' "all tokens refused: diagnostic"
assert_eq "$before" "$(cat "$state/himmel-state/last_seen.json")" "all tokens refused: state untouched"
assert_eq 1 "$(cat "$state/waits" 2>/dev/null | wc -l | tr -d ' ')" "all tokens refused: one bounded retry"

echo "== test: refused pool and parked main still wait once =="
state=$(new_scratch)
base_world > "$state/world.json"
touch "$state/refuse_all" "$state/main_gate_low"
out=$(UPSTREAM_WATCH_ME=me run_watch "$state" 2>&1); rc=$?
assert_eq 2 "$rc" "parked main with refused pool: fails loud"
assert_eq 1 "$(cat "$state/waits" 2>/dev/null | wc -l | tr -d ' ')" "parked main with refused pool: one reset wait"

echo "== test: quota gate waits before reads =="
state=$(new_scratch)
base_world > "$state/world.json"
touch "$state/gate_low"
out=$(UPSTREAM_WATCH_ME=me run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "quota gate: completes after reset"
if [ -f "$state/slept" ]; then pass "quota gate: waited"; else fail "quota gate: did not wait"; fi
waited=$(cat "$state/waits" 2>/dev/null)
if [ "${waited:-999}" -le 5 ] 2>/dev/null; then pass "quota gate: uses actual reset while core reads are parked"; else fail "quota gate: waited ${waited:-nothing} instead of the reset"; fi

echo "== test: incomplete search preserves the previous baseline =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
before=$(cat "$state/himmel-state/last_seen.json")
touch "$state/incomplete_search"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 2 "$rc" "incomplete search: instrument failure"
assert_eq "$before" "$(cat "$state/himmel-state/last_seen.json")" "incomplete search: state untouched"

echo "== test: multiple pages and vanished lookups share one reset wait =="
state=$(new_scratch)
base_world | jq '.prs += [.prs[0] | .number = 14] | .pr_views["acme/widget#14"] = .pr_views["acme/widget#12"]' > "$state/world.json"
seed_baseline "$state"
assert_eq 3 "$(jq '.items | length' "$state/himmel-state/last_seen.json" 2>/dev/null)" "multiple pages: both PRs and the issue recorded"
base_world | jq '.prs = []' > "$state/world.json"
touch "$state/refuse_disposition"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "vanished failures retain best-effort report"
assert_eq 1 "$(cat "$state/waits" 2>/dev/null | wc -l | tr -d ' ')" "vanished failures: one shared reset wait"

echo "== test: first-run delta =="
state=$(new_scratch)
base_world > "$state/world.json"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "first run: delta exit code"
report="$(report_path "$state")"
if [ -f "$report" ]; then pass "first run: report file written"; else fail "first run: report file missing"; fi
found_report=$(find "$state/handover" -name 'upstream-watch-*.md' 2>/dev/null | head -1)
assert_has "$found_report" "/testuser/himmel/specs/reports/" "first run: report lands under <user>/<repo-bucket>/specs/reports (resolved via registry)"
assert_has "$(cat "$report" 2>/dev/null)" "## New" "first run: report has New section"
# Positive control: the real title/url must render,
# not "(null)" — see base_world's comment on why two sorted authored items
# are required to expose the CRLF defect this pins.
assert_has "$(cat "$report" 2>/dev/null)" "[acme/widget#12](https://github.com/acme/widget/pull/12) — fix thing" "first run: New row carries the real url+title (positive control)"
assert_has "$(cat "$report" 2>/dev/null)" "[acme/other#7](https://github.com/acme/other/issues/7) — steady issue" "first run: New row for the alphabetically-first item also carries its real url+title"
assert_no_cr_in_file "$report" "first run: no CR byte survives into the rendered report"
if [ -f "$state/himmel-state/last_seen.json" ]; then pass "first run: state file written"; else fail "first run: state file missing"; fi

echo "== test: no-delta re-run =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
before=$(cat "$state/himmel-state/last_seen.json")
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 0 "$rc" "no-delta rerun: exit code"
after=$(cat "$state/himmel-state/last_seen.json")
items_before=$(printf '%s' "$before" | jq -c '.items')
items_after=$(printf '%s' "$after" | jq -c '.items')
assert_eq "$items_before" "$items_after" "no-delta rerun: state items unchanged"

echo "== test: comment-count delta =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
base_world | jq '.pr_views["acme/widget#12"].comments += [{author:{login:"other"}, createdAt:"2026-08-02T00:00:00Z"}]' > "$state/world.json"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "comment delta: exit code"
report="$(report_path "$state")"
assert_has "$(cat "$report" 2>/dev/null)" "comments +1" "comment delta: report shows +1 comment"

echo "== test: CI-flip delta =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
base_world | jq '.check_runs["acme/widget@deadbeef"] = [{name:"build", status:"completed", conclusion:"failure"}]' > "$state/world.json"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "CI-flip delta: exit code"
report="$(report_path "$state")"
assert_has "$(cat "$report" 2>/dev/null)" "CI: success -> failure" "CI-flip delta: report shows CI change"

echo "== test: legacy commit-status folds into the CI conclusion =="
for case in "failure:failure" "error:failure" "pending:pending" "success:success"; do
  st="${case%%:*}"; want="${case##*:}"
  state=$(new_scratch)
  base_world | jq --arg st "$st" '.statuses["acme/widget@deadbeef"] = [{name:"legacy-ci", state:$st}]' > "$state/world.json"
  out=$(run_watch "$state" 2>&1); rc=$?
  assert_eq 10 "$rc" "legacy status $st: exit code"
  got=$(jq -r '.items["acme/widget#12"].ci_conclusion' "$state/himmel-state/last_seen.json" 2>/dev/null)
  assert_eq "$want" "$got" "legacy status $st with green check-runs: ci_conclusion"
done

echo "== test: legacy status alone (no check-runs) is not 'none' =="
state=$(new_scratch)
base_world | jq '.check_runs = {} | .statuses["acme/widget@deadbeef"] = [{name:"legacy-ci", state:"failure"}]' > "$state/world.json"
out=$(run_watch "$state" 2>&1); rc=$?
got=$(jq -r '.items["acme/widget#12"].ci_conclusion' "$state/himmel-state/last_seen.json" 2>/dev/null)
assert_eq "failure" "$got" "status-only failure: ci_conclusion"

echo "== test: status API failure => instrument-failure exit 2 =="
state=$(new_scratch)
base_world > "$state/world.json"
: > "$state/fail_status"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 2 "$rc" "status API failure: exit code"
assert_has "$out" "commit status" "status API failure: error names the status call"

echo "== test: vanished-item delta (merged) =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
base_world | jq '.prs = [] | .dispositions["acme/widget#12"] = {state:"MERGED", mergedAt:"2026-08-05T00:00:00Z", closedAt:"2026-08-05T00:00:00Z"}' > "$state/world.json"
# Regression: force the script's date (REPORT_FILE naming, then
# the report header) to disagree with an assert-time date, reproducing the
# midnight-boundary flake from main CI run 34726530679 where the assert read
# a file the script never wrote.
date_stub_dir="$state/date-stub"
mkdir -p "$date_stub_dir"
make_date_stub "$date_stub_dir"
old_path="$PATH"
PATH="$date_stub_dir:$PATH"
out=$(run_watch "$state" 2>&1); rc=$?
PATH="$old_path"
assert_eq 10 "$rc" "vanished delta: exit code"
date_calls=$(cat "$date_stub_dir/.date_calls" 2>/dev/null || echo 0)
if [ "${date_calls:-0}" -ge 2 ] 2>/dev/null; then
  pass "vanished delta: date stub intercepted >=2 calls (not vacuous)"
else
  fail "vanished delta: date stub intercepted only ${date_calls:-0} call(s) — control is vacuous"
fi
report="$(report_path "$state")"
assert_has "$(cat "$report" 2>/dev/null)" "## Closed / merged" "vanished delta: report has Closed/merged section"
assert_has "$(cat "$report" 2>/dev/null)" "(merged)" "vanished delta: item labeled merged"

echo "== test: positive-control refusal (0 items vs nonzero last-seen) =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
before=$(cat "$state/himmel-state/last_seen.json")
jq -n '{me:"me", prs: [], issues: [], pr_views:{}, issue_views:{}, check_runs:{}, dispositions:{}}' > "$state/world.json"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 2 "$rc" "positive control: exit code"
assert_has "$out" "instrument failure suspected" "positive control: error names instrument failure"
after=$(cat "$state/himmel-state/last_seen.json")
assert_eq "$before" "$after" "positive control: state file untouched"

echo "== test: gh auth failure =="
state=$(new_scratch)
base_world > "$state/world.json"
touch "$state/fail_user"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 2 "$rc" "auth failure: exit code"
assert_has "$out" "could not resolve identity" "auth failure: error names identity resolution"
if [ -f "$state/himmel-state/last_seen.json" ]; then fail "auth failure: state file should not exist"; else pass "auth failure: no state file written"; fi

echo "== test: node dependency guard (HIMMEL-2470, shape from HIMMEL-2426) =="
state=$(new_scratch)
base_world > "$state/world.json"

# A curated allowlist PATH -- a scratch dir holding ONLY forwarding shims for
# the tools the script needs before its own node check (bash itself, dirname
# -- used at SCRIPT_DIR resolution -- jq, tr, git), each resolved from THIS
# host's live PATH rather than a hardcoded /usr/bin, and NO node.
#
# A directory-stripping approach (the prior version of this test) breaks on
# any host where node shares a directory with bash/jq/tr/git -- a stock
# Linux box has all of them in /usr/bin: stripping that directory kills the
# invoking `bash` before it can even reach the script (rc 127, wrong
# failure), or -- if bash is invoked by absolute path to dodge that -- trips
# the jq/tr guard first instead of the node guard (still the wrong failure).
# An allowlist has neither failure mode: node is simply never placed in it.
#
# Each shim is a tiny wrapper script (`exec "$real_path" "$@"`), not a
# symlink/copy of the binary itself -- MSYS/Cygwin binaries (bash, tr,
# dirname under Git for Windows) resolve their sibling runtime DLL relative
# to argv0's invocation path, so a copy or symlink dropped in a foreign
# directory fails to load ("error while loading shared libraries") even
# though the real binary works fine. A wrapper whose shebang points at the
# real absolute bash and whose body execs the real absolute tool path never
# relocates anything, so it has no such failure mode on Windows and works
# identically (if trivially) on Linux/macOS.
node_free_bin="$state/no-node-bin"
mkdir -p "$node_free_bin"
missing_tool=""
real_bash=$(command -v bash 2>/dev/null) || missing_tool="bash"
if [ -n "$real_bash" ]; then
  for tool in jq tr dirname git; do
    tpath=$(command -v "$tool" 2>/dev/null) || { missing_tool="$tool"; break; }
    printf '#!%s\nexec "%s" "$@"\n' "$real_bash" "$tpath" > "$node_free_bin/$tool"
    chmod +x "$node_free_bin/$tool"
  done
fi
cp "$state/gh" "$node_free_bin/gh" 2>/dev/null && chmod +x "$node_free_bin/gh"

if [ -n "$missing_tool" ]; then
  echo "  SKIP — could not resolve '$missing_tool' on this host's PATH to build a node-free PATH"
else
  out=$(UPSTREAM_WATCH_GH="$state/gh" \
      UPSTREAM_WATCH_STATE_DIR="$state/himmel-state" \
      UPSTREAM_WATCH_HIMMEL_ROOT="$state/empty-root" \
      HANDOVER_DIR="$state/handover" \
      HANDOVER_REGISTRY="$state/registry.json" \
      PATH="$node_free_bin" \
      "$real_bash" "$WATCH" 2>&1); rc=$?
  assert_eq 2 "$rc" "node guard: exit code"
  assert_has "$out" "node is required but not on PATH" "node guard: error names node"
  assert_not_has "$out" "no handover registry entry" "node guard: does NOT misreport as an unmatched registry entry"
fi

echo "== test: report-write failure leaves state untouched (retries next run) =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
before=$(cat "$state/himmel-state/last_seen.json")
base_world | jq '.pr_views["acme/widget#12"].comments += [{author:{login:"other"}, createdAt:"2026-08-02T00:00:00Z"}]' > "$state/world.json"
out=$(UPSTREAM_WATCH_GH="$state/gh" \
    UPSTREAM_WATCH_STATE_DIR="$state/himmel-state" \
    UPSTREAM_WATCH_HIMMEL_ROOT="$state/empty-root" \
    HANDOVER_DIR="$state/nonexistent-handover-dir" \
    bash "$WATCH" 2>&1); rc=$?
assert_eq 2 "$rc" "report-write failure: exit code"
assert_has "$out" "handover_root failed" "report-write failure: error names handover_root"
after=$(cat "$state/himmel-state/last_seen.json")
assert_eq "$before" "$after" "report-write failure: state file untouched (delta retried next run)"

echo "== test: report bucket unresolvable (registry missing) => fail closed =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
before=$(cat "$state/himmel-state/last_seen.json")
base_world | jq '.pr_views["acme/widget#12"].comments += [{author:{login:"other"}, createdAt:"2026-08-02T00:00:00Z"}]' > "$state/world.json"
rm -f "$state/registry.json"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 2 "$rc" "bucket unresolvable (missing registry): exit code"
assert_has "$out" "registry not found" "bucket unresolvable (missing registry): error names the registry file"
after=$(cat "$state/himmel-state/last_seen.json")
assert_eq "$before" "$after" "bucket unresolvable (missing registry): state file untouched"

echo "== test: report bucket unresolvable (no matching registry entry) => fail closed =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
before=$(cat "$state/himmel-state/last_seen.json")
base_world | jq '.pr_views["acme/widget#12"].comments += [{author:{login:"other"}, createdAt:"2026-08-02T00:00:00Z"}]' > "$state/world.json"
jq -n '{repos: {"other-repo": {path: "/somewhere/else", user: "someone", bucket_name: "other-repo"}}}' > "$state/registry.json"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 2 "$rc" "bucket unresolvable (no matching entry): exit code"
assert_has "$out" "no handover registry entry" "bucket unresolvable (no matching entry): error names the mismatch"
after=$(cat "$state/himmel-state/last_seen.json")
assert_eq "$before" "$after" "bucket unresolvable (no matching entry): state file untouched"

echo "== test: registry path matching is case-SENSITIVE off Windows (HIMMEL-2426) =="
# The registry entry's path differs from the checkout ONLY by the case of its
# last segment. Windows must still match it (NTFS is case-insensitive and the
# registry stores these paths lowercased, which is why norm() folds case
# there); Linux/macOS must NOT (two checkouts differing only by case are two
# different checkouts, and matching the wrong one routes the report to another
# repo's bucket). So this asserts the platform-appropriate outcome rather than
# one universal answer. Non-vacuity control: the EXACT-case form of this same
# fixture registry is what "registry user/bucket_name valid still resolves the
# report" above exercises, and it exits 10 -- so a refusal here can only come
# from the case difference.
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
before=$(cat "$state/himmel-state/last_seen.json")
base_world | jq '.pr_views["acme/widget#12"].comments += [{author:{login:"other"}, createdAt:"2026-08-02T00:00:00Z"}]' > "$state/world.json"
jq -n --arg path "$state/EMPTY-ROOT" '{repos: {himmel: {path: $path, user: "testuser", bucket_name: "himmel"}}}' > "$state/registry.json"
out=$(run_watch "$state" 2>&1); rc=$?
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*)
    assert_eq 10 "$rc" "case-only path difference: Windows still matches (case-insensitive FS)" ;;
  *)
    # Measure the scratch filesystem rather than infer it from the OS: a
    # case-insensitive volume (default macOS APFS) resolves EMPTY-ROOT to the
    # real directory, so the identity compare must match it there.
    if [ -d "$state/EMPTY-ROOT" ]; then
      assert_eq 10 "$rc" "case-only path difference: matched on a case-insensitive FS (identity compare)"
    else
      assert_eq 2 "$rc" "case-only path difference: refused on a case-sensitive FS"
      assert_has "$out" "no handover registry entry" "case-only path difference: names the mismatch"
      after=$(cat "$state/himmel-state/last_seen.json")
      assert_eq "$before" "$after" "case-only path difference: state file untouched"
    fi ;;
esac

echo "== test: registry entry that is a symlink to the checkout matches by identity (HIMMEL-2449) =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
base_world | jq '.pr_views["acme/widget#12"].comments += [{author:{login:"other"}, createdAt:"2026-08-02T00:00:00Z"}]' > "$state/world.json"
if ln -s "$state/empty-root" "$state/link-root" 2>/dev/null; then
  jq -n --arg path "$state/link-root" '{repos: {himmel: {path: $path, user: "testuser", bucket_name: "himmel"}}}' > "$state/registry.json"
  out=$(run_watch "$state" 2>&1); rc=$?
  assert_eq 10 "$rc" "symlinked registry path: matches the checkout by dev+ino"
  assert_not_has "$out" "no handover registry entry" "symlinked registry path: not reported as unmatched"
else
  echo "  SKIP — cannot create a symlink on this host"
fi

echo "== test: registry entry naming a nonexistent path is skipped, later entry still matches (HIMMEL-2449) =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
base_world | jq '.pr_views["acme/widget#12"].comments += [{author:{login:"other"}, createdAt:"2026-08-02T00:00:00Z"}]' > "$state/world.json"
jq -n --arg root "$state/empty-root" --arg gone "$state/does-not-exist" \
  '{repos: {"aaa-gone": {path: $gone, user: "nobody", bucket_name: "aaa-gone"}, himmel: {path: $root, user: "testuser", bucket_name: "himmel"}}}' > "$state/registry.json"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "nonexistent registry path: skipped, no fatal error, next entry matches"

echo "== test: an unstattable checkout root never matches an unstattable registry path (HIMMEL-6093) =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
base_world | jq '.pr_views["acme/widget#12"].comments += [{author:{login:"other"}, createdAt:"2026-08-02T00:00:00Z"}]' > "$state/world.json"
jq -n --arg gone "$state/does-not-exist" '{repos: {himmel: {path: $gone, user: "testuser", bucket_name: "himmel"}}}' > "$state/registry.json"
out=$(UPSTREAM_WATCH_GH="$state/gh" UPSTREAM_WATCH_STATE_DIR="$state/himmel-state" \
  UPSTREAM_WATCH_HIMMEL_ROOT="$state/root-gone" HANDOVER_DIR="$state/handover" \
  HANDOVER_REGISTRY="$state/registry.json" bash "$WATCH" 2>&1); rc=$?
assert_eq 2 "$rc" "unstattable root + nonexistent registry path: two failed stats are not an identity match"
assert_has "$out" "no handover registry entry" "unstattable root: reported as unmatched"

echo "== test: two stat results with inode 0 are no identity, never a match (HIMMEL-6093) =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
base_world | jq '.pr_views["acme/widget#12"].comments += [{author:{login:"other"}, createdAt:"2026-08-02T00:00:00Z"}]' > "$state/world.json"
mkdir -p "$state/other-root"
jq -n --arg other "$state/other-root" '{repos: {himmel: {path: $other, user: "testuser", bucket_name: "himmel"}}}' > "$state/registry.json"
# Node-side stub: every bigint stat answers dev 1n, ino 0n (a file system that
# reports no inode numbers), so two UNRELATED directories look identical.
cat > "$state/zero-ino.js" <<'EOF'
const fs = require("fs");
const real = fs.statSync;
fs.statSync = function (p, o) {
  if (o && o.bigint) return { dev: 1n, ino: 0n };
  return real.apply(this, arguments);
};
EOF
out=$(NODE_OPTIONS="--require $state/zero-ino.js" run_watch "$state" 2>&1); rc=$?
assert_eq 2 "$rc" "inode 0 on both sides: no identity match"
assert_has "$out" "no handover registry entry" "inode 0: reported as unmatched"

echo "== test: malformed registry entry (null) is a validation error, NOT a non-match (HIMMEL-2426) =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
before=$(cat "$state/himmel-state/last_seen.json")
base_world | jq '.pr_views["acme/widget#12"].comments += [{author:{login:"other"}, createdAt:"2026-08-02T00:00:00Z"}]' > "$state/world.json"
# Structurally valid JSON whose FIRST repo entry is null. Dereferencing it used
# to throw an uncaught TypeError (rc=1), which the caller reported as "no
# handover registry entry matches this checkout" -- malformed structure wearing
# a benign verdict. The GOOD entry that follows it is the non-vacuity control:
# without the null this registry resolves the bucket and the run would exit 10,
# so a rc=2 here can only come from the malformed entry.
jq -n --arg root "$state/empty-root" '{repos: {"aaa-broken": null, "himmel": {path: $root, user: "testuser", bucket_name: "himmel"}}}' > "$state/registry.json"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 2 "$rc" "malformed registry entry: exit code"
assert_has "$out" "aaa-broken" "malformed registry entry: error names the offending key"
assert_not_has "$out" "no handover registry entry" "malformed registry entry: NOT misreported as an unmatched registry entry"
after=$(cat "$state/himmel-state/last_seen.json")
assert_eq "$before" "$after" "malformed registry entry: state file untouched"

echo "== test: registry bucket_name '..' is rejected as an unsafe path component (HIMMEL-2426) =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
before=$(cat "$state/himmel-state/last_seen.json")
base_world | jq '.pr_views["acme/widget#12"].comments += [{author:{login:"other"}, createdAt:"2026-08-02T00:00:00Z"}]' > "$state/world.json"
jq -n --arg path "$state/empty-root" \
  '{repos: {himmel: {path: $path, user: "testuser", bucket_name: ".."}}}' \
  > "$state/registry.json"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 2 "$rc" "bucket_name '..': exit code"
assert_has "$out" "bucket_name" "bucket_name '..': error names the bucket_name field"
assert_has "$out" "'..'" "bucket_name '..': error names the offending value"
after=$(cat "$state/himmel-state/last_seen.json")
assert_eq "$before" "$after" "bucket_name '..': state file untouched"

echo "== test: registry bucket_name containing '/' is rejected as an unsafe path component (HIMMEL-2426) =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
before=$(cat "$state/himmel-state/last_seen.json")
base_world | jq '.pr_views["acme/widget#12"].comments += [{author:{login:"other"}, createdAt:"2026-08-02T00:00:00Z"}]' > "$state/world.json"
jq -n --arg path "$state/empty-root" \
  '{repos: {himmel: {path: $path, user: "testuser", bucket_name: "foo/bar"}}}' \
  > "$state/registry.json"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 2 "$rc" "bucket_name with '/': exit code"
assert_has "$out" "bucket_name" "bucket_name with '/': error names the bucket_name field"
after=$(cat "$state/himmel-state/last_seen.json")
assert_eq "$before" "$after" "bucket_name with '/': state file untouched"

echo "== test: registry user '..' is rejected as an unsafe path component (HIMMEL-2426) =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
before=$(cat "$state/himmel-state/last_seen.json")
base_world | jq '.pr_views["acme/widget#12"].comments += [{author:{login:"other"}, createdAt:"2026-08-02T00:00:00Z"}]' > "$state/world.json"
jq -n --arg path "$state/empty-root" \
  '{repos: {himmel: {path: $path, user: "..", bucket_name: "himmel"}}}' \
  > "$state/registry.json"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 2 "$rc" "user '..': exit code"
assert_has "$out" "REPORT_USER" "user '..': error names the REPORT_USER field"
after=$(cat "$state/himmel-state/last_seen.json")
assert_eq "$before" "$after" "user '..': state file untouched"

echo "== test: registry user/bucket_name valid still resolves the report (positive control, HIMMEL-2426) =="
state=$(new_scratch)
base_world > "$state/world.json"
seed_baseline "$state"
base_world | jq '.pr_views["acme/widget#12"].comments += [{author:{login:"other"}, createdAt:"2026-08-02T00:00:00Z"}]' > "$state/world.json"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "valid user/bucket_name: exit code (positive control)"
report="$(report_path "$state")"
if [ -f "$report" ]; then pass "valid user/bucket_name: report file written"; else fail "valid user/bucket_name: report file missing"; fi

echo "== test: required render field null/empty => refuse, never render (null) =="
state=$(new_scratch)
base_world | jq '.pr_views["acme/widget#12"].title = null' > "$state/world.json"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 2 "$rc" "null field: exit code"
assert_has "$out" "required field" "null field: error names the required-field guard"
if [ -f "$state/himmel-state/last_seen.json" ]; then fail "null field: state file should not exist"; else pass "null field: no state file written"; fi
assert_not_has "$out" "(null)" "null field: never renders a literal (null) row"

echo "== test: own-org items are excluded, outside items kept (HIMMEL-10814) =="
state=$(new_scratch)
own_prs=$(jq -n '[range(1;5)] | map({repository:{nameWithOwner:"yotamleo-org/Himmel"}, number:., title:"own pr", url:("https://github.com/yotamleo-org/Himmel/pull/"+(.|tostring)), updatedAt:"2026-08-01T00:00:00Z", state:"open"})')
base_world | jq --argjson own "$own_prs" '.prs = $own | .issues = [{repository:{nameWithOwner:"ggml-org/llama.cpp"}, number:99, title:"gpu bug", url:"https://github.com/ggml-org/llama.cpp/issues/99", updatedAt:"2026-08-01T00:00:00Z", state:"open"}] | .issue_views = {"ggml-org/llama.cpp#99": {comments:[], state:"OPEN", updatedAt:"2026-08-01T00:00:00Z", closedAt:null, title:"gpu bug", url:"https://github.com/ggml-org/llama.cpp/issues/99"}}' > "$state/world.json"
out=$(run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "own-org: delta exit code"
assert_eq 1 "$(jq '.items | length' "$state/himmel-state/last_seen.json")" "own-org: only the one outside item is tracked"
report="$(report_path "$state")"
assert_has "$(cat "$report" 2>/dev/null)" "ggml-org/llama.cpp#99" "own-org: outside item is reported (control, not a blanket drop)"
assert_not_has "$(cat "$report" 2>/dev/null)" "yotamleo-org/Himmel" "own-org: no own-org item in the report"
assert_eq 0 "$(cat "$state/curl.log" 2>/dev/null | grep -c 'api.telegram.org')" "delta run: zero Telegram calls reach curl"
assert_eq 0 "$(cat "$state/bun.log" 2>/dev/null | grep -c 'chief-route.ts reply')" "delta run with no operator chat: nothing reaches the bridge"

echo "== test: a configured operator chat gets the line through the bridge as upstream-watch (control, HIMMEL-10859) =="
state=$(new_scratch)
base_world > "$state/world.json"
mkdir -p "$state/home/.claude/channels/telegram"
printf '{"allowFrom":["1"]}' > "$state/home/.claude/channels/telegram/access.json"
out=$(TELEGRAM_BOT_TOKEN=tok TELEGRAM_CHAT_ID=-5 BRIDGE_ROOT="$state/bridge" run_watch "$state" 2>&1); rc=$?
assert_eq 10 "$rc" "stub control: delta exit code"
assert_eq 1 "$(grep -c 'chief-route.ts reply --kind upstream-watch 1 upstream-watch: ' "$state/bun.log" 2>/dev/null || true)" "stub control: one upstream-watch line to the operator chat through the bridge"
assert_eq 0 "$(cat "$state/curl.log" 2>/dev/null | grep -c 'api.telegram.org')" "stub control: nothing curls Telegram, and TELEGRAM_CHAT_ID is never read"

echo
if [ "$fails" -eq 0 ]; then
  echo "SUMMARY: all tests passed"
  exit 0
else
  echo "SUMMARY: $fails test(s) FAILED"
  exit 1
fi
