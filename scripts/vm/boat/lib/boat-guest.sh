#!/usr/bin/env bash
# boat-guest.sh — the fixed command table a sandbox runs, and the parsers of what it returns (sourced).

BOAT_LIST_PATH=scripts/vm/boat/poc-suites.txt
BOAT_CASE_PATH=scripts/vm/boat/model-case.jsonl

# shellcheck disable=SC2016
boat_guest_command() {
    case "$1" in
        inventory)
            printf '# himmel:inventory\n%s\n' '[ ! -d "$HOME/.claude" ] || echo "claude-dir present"
for f in .config/gh/hosts.yml .codex/auth.json .git-credentials .npmrc .aws/credentials .config/gcloud/application_default_credentials.json .netrc; do [ ! -e "$HOME/$f" ] || echo "file $f"; done
f=.config/ascii/boat/config.json
[ ! -e "$HOME/$f" ] || python3 -I - "$HOME/$f" 2>/dev/null <<"PY" || echo "file $f"
import json, sys
pairs = json.load(open(sys.argv[1]), object_pairs_hook=tuple)
sys.exit(0 if type(pairs) is tuple and sorted(pairs, key=str) == [("api_url", "https://boat.dev"), ("channel", "ascii-prod")] else 1)
PY
compgen -e | sed "s/^/env /"' ;;
        recipe)
            printf '# himmel:recipe\nexport BOAT_COMMIT=%q BOAT_REPO_URL=%q\n' "$2" "$3"
            cat "$4" ;; # read-sink-ok: the caller passes the golden-recipe.sh beside the driver
        preflight)
            printf '# himmel:preflight\ncd "$HOME/himmel" || exit 1\necho "head $(git rev-parse HEAD)"\nfor f in %s %s; do echo "sha $f $(sha256sum "$f" | cut -d" " -f1)"; done\nbash scripts/ci/run-shell-tests.sh --list --only-list %s\n' \
                "$BOAT_LIST_PATH" "$BOAT_CASE_PATH" "$BOAT_LIST_PATH" ;;
        shard)
            printf '# himmel:shard %s/%s\ncd "$HOME/himmel" && SUITE_LOCK=0 bash scripts/ci/run-shell-tests.sh --only-list %s --shard %s/%s\n' \
                "$2" "$3" "$BOAT_LIST_PATH" "$2" "$3" ;;
        mark-write)
            printf '# himmel:mark-write %s\nprintf %%s %s >"$HOME/himmel-mark-%s"\n' "$2" "$2" "$2" ;;
        mark-read)
            printf '# himmel:mark-read %s %s\n[ "$(cat "$HOME/himmel-mark-%s" 2>/dev/null)" = %s ] && echo own-present\n[ -e "$HOME/himmel-mark-%s" ] && echo peer-present || echo peer-absent\n' \
                "$2" "$3" "$2" "$2" "$3" ;;
        e1-serve)
            printf '# himmel:e1-serve %s\nnohup timeout 60 python3 -I -c %q %q >/dev/null 2>&1 %s\n' "$2" \
                'import http.server,socket,sys
class S(http.server.HTTPServer):
    address_family=socket.AF_INET6
    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IPV6,socket.IPV6_V6ONLY,0); super().server_bind()
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(sys.argv[1].encode())
S(("::",8765),H).serve_forever()' "$2" '&' ;;
        e1-fetch)
            local host="$4"
            [[ "$host" != *:* ]] || host="[$host]"
            printf '# himmel:e1-fetch %s %s %s\nsleep 1\n[ "$(curl -s -m 5 http://127.0.0.1:8765/)" = %s ] && echo self-ok\nbody="$(curl -g -s -m 5 http://%s:8765/)"; rc=$?\nif [ "$rc" = 7 ] || [ "$rc" = 28 ]; then echo blocked; elif [ "$body" = %s ]; then echo reachable; else echo inconclusive; fi\n' \
                "$2" "$3" "$4" "$2" "$host" "$3" ;;
        listen)
            printf '# himmel:listen %s\nss -ltnH "sport = :%s" | awk %s\n' "$2" "$2" "'{print \$4}'" ;;
        echo) printf '# himmel:echo\ncat\n' ;;
        model)
            printf '# himmel:model %s\ncd "$HOME/himmel" && HIMMEL_SLIM_PROXY_TOKEN="$(cat)" bash scripts/verify/openrouter-slim-runner.sh --billed --proxy http://127.0.0.1:%s --dataset %s --family claude --out "$HOME/llm-slim.json" 2>/dev/null && cat "$HOME/llm-slim.json"\n' \
                "$2" "$2" "$BOAT_CASE_PATH" ;;
        e2) printf '# himmel:e2\ncurl -s -m 10 -o /dev/null -w "%%{http_code} %%{size_download}" https://example.org\ntrue\n' ;;
        e3) printf '# himmel:e3\ncurl -s -m 5 -o /dev/null -w "%%{http_code} %%{size_download}" http://169.254.169.254/\ntrue\n' ;;
        *) return 2 ;;
    esac
}

boat_inventory_names() {
    local out="$1" names rest n
    ! grep -q '^file ' <<<"$out" || return 1
    grep -qx 'claude-dir present' <<<"$out" || return 1
    names="$(sed -n 's/^env //p' <<<"$out" | sort)"
    for n in PATH HOME BOAT_ID; do grep -qx "$n" <<<"$names" || return 1; done
    rest="$(grep -vxE 'ASCII_TOKEN|XAUTHORITY' <<<"$names")" || return 1
    ! grep -qE 'TOKEN|KEY|SECRET|PASS|AUTH|CRED' <<<"$rest" || return 1
    printf '%s\n' "$names"
}

boat_preflight_reason() {
    local out="$1" commit="$2" poc="$3" case_sha="$4" list="$5" ran
    grep -qx "head $commit" <<<"$out" || { echo golden-head-mismatch; return 1; }
    grep -qx "sha $BOAT_LIST_PATH $poc" <<<"$out" || { echo golden-list-digest-changed; return 1; }
    grep -qx "sha $BOAT_CASE_PATH $case_sha" <<<"$out" || { echo golden-case-digest-changed; return 1; }
    ran="$(sed -n 's/^\[RUN \] \([^ ]*\).*$/\1/p' <<<"$out" | sort)"
    [ "$ran" = "$(grep -vE '^(#|$)' "$list" | sort)" ] || { echo golden-run-set-incomplete; return 1; }
}

boat_shard_passes() {
    local list="$1" out line suite passed
    out="$(cat)"
    while IFS= read -r line; do
        suite="${line#\[SKIP\] }"
        case "$suite" in
            *' — not in --only-list '*) ! grep -qxF -- "${suite%% — *}" "$list" || return 1 ;;
            *) return 1 ;;
        esac
    done < <(grep '^\[SKIP\] ' <<<"$out")
    ! grep -q '^\[FAIL' <<<"$out" || return 1
    ! grep -qE 'skipped=[1-9]' <<<"$out" || return 1
    grep -qE '^ *FAIL: 0$' <<<"$out" || return 1
    grep -qE '^OK: all [1-9][0-9]* run suites passed.* skipped=0$' <<<"$out" || return 1
    passed="$(sed -n 's/^\[PASS\] \([^ ]*\).*$/\1/p' <<<"$out")"
    [ -n "$passed" ] || return 1
    printf '%s\n' "$passed"
}

boat_wave_ok() {
    local list="$1" shards="$2" i n all="" p
    jq -e 'length > 0 and all(.[]; .exitCode == 0 and .end - .start < 540) and ([.[].start] | max) <= ([.[].end] | min)' <<<"$shards" >/dev/null || return 1
    n="$(jq length <<<"$shards")"
    for ((i = 0; i < n; i++)); do
        p="$(jq -r --argjson i "$i" '.[$i].stdout' <<<"$shards" | boat_shard_passes "$list")" || return 1
        all+="$p"$'\n'
    done
    [ "$(grep . <<<"$all" | sort)" = "$(grep -vE '^(#|$)' "$list" | sort)" ]
}
