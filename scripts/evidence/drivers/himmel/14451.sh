#!/usr/bin/env bash
# evidence: A git fetch from a server that stops answering ends by itself with the settings of ci.yml, and a fetch from a server that answers still works (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: .github/workflows/ci.yml::GIT_HTTP_LOW_SPEED_TIME
# not-shown: a stalled fetch on GitHub's own machines, and the second try, which actions/checkout makes itself
# not-shown: a fetch that keeps trickling above the limit, which is not cut off
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1" >&2; exit 2; }

cd "${EVIDENCE_REPO:-.}" || setup "no checkout"
w="$(mktemp -d "${TMPDIR:?}/14451.XXXXXX")" || setup "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
server=""
trap '[ -z "$server" ] || kill "$server" 2>/dev/null; rm -rf "$w"' EXIT

# shellcheck source=/dev/null
. scripts/lib/git-clean.sh || setup "no git cleaner"
git_env_scrub || setup "the git environment cannot be cleared"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 no_proxy=127.0.0.1
unset GIT_HTTP_LOW_SPEED_LIMIT GIT_HTTP_LOW_SPEED_TIME

settings=()
for name in GIT_HTTP_LOW_SPEED_LIMIT GIT_HTTP_LOW_SPEED_TIME; do
    value="$(sed -n "s/^  $name: '\([0-9][0-9]*\)'\$/\1/p" .github/workflows/ci.yml)"
    [ -z "$value" ] || settings+=("$name=$value")
done
echo "ci.yml sets: ${settings[*]:-nothing}"

git -c init.defaultBranch=main init -q "$w/source" || setup "no source repository"
git -C "$w/source" -c user.name=proof -c user.email=proof@example.invalid commit -q --allow-empty -m one || setup "no commit"
git clone -q --bare "$w/source" "$w/www/ok.git" || setup "no served copy"
git -C "$w/www/ok.git" update-server-info || setup "the copy cannot be served"

cat >"$w/server.py" <<'PY'
import functools
import http.server
import sys
import time


class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path.startswith("/ok.git/"):
            return super().do_GET()
        if self.path.startswith("/midway"):
            self.send_response(200)
            self.send_header("Content-Type", "application/x-git-upload-pack-advertisement")
            self.end_headers()
            self.wfile.write(b"001e# service=git-upload-pack\n")
            self.wfile.flush()
        time.sleep(600)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=sys.argv[1]))
server.daemon_threads = True
with open(sys.argv[2], "w") as out:
    out.write(str(server.server_address[1]))
server.serve_forever()
PY
python3 -I "$w/server.py" "$w/www" "$w/port" &
server=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
    [ ! -s "$w/port" ] || break
    sleep 1
done
[ -s "$w/port" ] || setup "the server did not start"
url="http://127.0.0.1:$(cat "$w/port")"

fetch() {
    local start=$SECONDS rc=0
    git init -q "$w/$1" || return 2
    env ${settings[@]+"${settings[@]}"} timeout 100 git -C "$w/$1" fetch "$url/$2" >"$w/$1.out" 2>&1 || rc=$?
    echo "$rc $((SECONDS - start))" >"$w/$1.rc"
}

fetch ok ok.git
read -r rc secs <"$w/ok.rc" || setup "no result from the answering server"
echo "server that answers: exit $rc after $secs s"
[ "$rc" -eq 0 ] || fail "a fetch from a server that answers failed: $(cat "$w/ok.out")"

fetch silent silent &
one=$!
fetch midway midway &
two=$!
wait "$one" "$two"
for case in silent midway; do
    read -r rc secs <"$w/$case.rc" || setup "no result for $case"
    echo "$case server: exit $rc after $secs s: $(tail -1 "$w/$case.out")"
    [ "$rc" -ne 124 ] || fail "the fetch from the $case server was still waiting after 100 s"
    [ "$rc" -ne 0 ] || fail "the fetch from the $case server succeeded"
    grep -qi 'too slow' "$w/$case.out" || fail "the fetch from the $case server did not end as too slow"
done

echo "EVIDENCE-CLAIM holds"
