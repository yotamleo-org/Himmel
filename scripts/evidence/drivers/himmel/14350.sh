#!/usr/bin/env bash
# evidence: ready-check item 17b passes a script whose only new long flag stands in a stand-in command it writes into a file, and still fails a new flag the script parses itself.
# verify: fix
# mutate: scripts/handover/chief-kit/ready-check.sh::held[++n] = $0
# not-shown: the ready check against a live pull request (https://cli.github.com/manual/gh_pr_view), and every item other than 17b
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
kit="$(pwd -P)/scripts/handover/chief-kit"
[ -f "$kit/tests/testlib-ready-check.sh" ] || fail "no ready-check test library at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-14350.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

cat > "$w/rows.sh" <<'ROWS'
. "$1"
seed="$tmp/seed"
git init -q --bare "$tmp/pw.git"
git -C "$tmp/pw.git" symbolic-ref HEAD refs/heads/main
git init -q -b main "$seed"
git -C "$seed" config user.email t@example.com
git -C "$seed" config user.name tester
git -C "$seed" remote add origin "$tmp/pw.git"
put() { mkdir -p "$(dirname "$seed/$1")"; printf '%b' "$2" > "$seed/$1"; }
put .github/workflows/ci.yml 'name: ci\non: [push]\njobs:\n  t:\n    runs-on: ubuntu-latest\n    steps:\n      - run: bash scripts/cr/panel-first-pass.sh\n'
put scripts/cr/panel-first-pass.sh '#!/usr/bin/env bash\nset -u\n'
git -C "$seed" add -A && git -C "$seed" commit -q -m "chore: base" && git -C "$seed" push -q origin HEAD:refs/heads/main || exit 3
base=$(git -C "$seed" rev-parse HEAD)
row() {
    put scripts/cr/panel-first-pass.sh "$2"
    git -C "$seed" commit -q -a -m "feat(x): [$KP-100] $1" || return 1
    SHA=$(git -C "$seed" rev-parse HEAD); STUB_HEAD=$SHA
    git -C "$seed" push -q -f origin "HEAD:refs/pull/$PR/head" || return 1
    git -C "$seed" reset -q --hard "$base"
    REPO="$tmp/run-$1"
    git clone -q --no-local "$tmp/pw.git" "$REPO" || return 1
    echo "== $1"
    STUB_BODY='## Ticket coverage\n- ask one: done\n' RUN_FLAGS="--observe --contract no" run 2>&1 |
        awk '/\] 17b\./ { f = 1; print; next } f && /^       / { print; next } { f = 0 }'
}
stand='#!/usr/bin/env bash\nset -u\ncat > gh <<EOF\ncase x in\n  *"--state open"*) ;;\nesac\nEOF\n'
row stand-in "$stand"
row real-flag "${stand}case x in\n  --shadow-log) shift ;;\nesac\n"
ROWS
out="$(bash -c '. "$2"' "$kit/14350" "$kit/tests/testlib-ready-check.sh" "$w/rows.sh")" || fail "the rows did not run"
printf '%s\n' "$out"

part() { printf '%s\n' "$out" | awk -v h="== $1" '$0 == h { f = 1; next } /^== / { f = 0 } f'; }
case "$(part stand-in)" in *"[PASS] 17b."*) ;; *) fail "a flag in a written stand-in is refused" ;; esac
case "$(part real-flag)" in *"panel-first-pass.sh adds --shadow-log and nothing passes it"*) ;; *) fail "a real new flag without a caller is not refused" ;; esac
case "$(part real-flag)" in *"adds --state"*) fail "the stand-in's flag is named beside the real one" ;; esac
echo "EVIDENCE-CLAIM holds"
