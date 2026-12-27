#!/usr/bin/env bash
# selfcheck.sh — prove the test isolation works. Runs inside netns.sh: selfcheck.sh <case-dir>.
# Prints one "ok <name>" or "bad <name>" per check; exit 0 only when all are ok.
set -u
CASE="$1"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bad=0
t() { local n="$1"; shift; if "$@"; then echo "ok $n"; else echo "bad $n"; bad=1; fi; }

key="boat""_0123456789abcdefghijklmnop"
printf '{"account_id":"acct_1","key_sha256":"%s"}' "$(printf %s "$key" | sha256sum | cut -d' ' -f1)" >"$CASE/fake.json"
node "$HERE/fake-boat-api.mjs" "$CASE" &
FAKE=$!
for _ in $(seq 100); do [ -s "$CASE/fake.port" ] && break; sleep 0.05; done
url="http://127.0.0.1:$(cat "$CASE/fake.port")/api/v1/me"
printf %s "$key" >"$CASE/observe.key"
got="$(env -i PATH=/usr/bin:/bin HOME="$CASE" /usr/bin/curl -q -sS --config <(printf 'header = "Authorization: Bearer %s"\n' "$key") "$url")"
t positive-exchange test "$got" = '{"ok":true,"type":"user.info","user":{"id":"acct_1"}}'
t observer-records grep -qx 'argv0=/usr/bin/curl first=-q env=HOME,PATH key_in_argv=false body_in_argv=false' "$CASE/exec.log"
/usr/bin/curl -q -sS -o /dev/null -H "x-leak: $key" "$url" 2>/dev/null
t observer-sees-argv-leak grep -q 'key_in_argv=true' "$CASE/exec.log"
/usr/bin/curl -q -sS --max-time 3 -o /dev/null http://203.0.113.7:80/ 2>/dev/null
for _ in $(seq 40); do [ -s "$CASE/sink/log" ] && break; sleep 0.05; done
t sinkhole-logs grep -qx '203.0.113.7:80' "$CASE/sink/log"
t private-passwd test "$(getent passwd 0 | cut -d: -f6)" = "$CASE/home-root"
kill "$FAKE" 2>/dev/null

SSH_DIR="$CASE/ssh"
bash "$HERE/sshd-fixture.sh" start "$SSH_DIR" 2222 3901 || { echo "bad sshd-start"; exit 1; }
node -e 'require("net").createServer(c=>c.end("nonce-7f31\n")).listen(3900,"127.0.0.1")' &
NONCE=$!
opts=(-F none -i "$SSH_DIR/job" -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes
    -o StrictHostKeyChecking=yes -o GlobalKnownHostsFile=/dev/null -o ExitOnForwardFailure=yes -p 2222)
good=(-o "UserKnownHostsFile=$SSH_DIR/known_hosts")
t ssh-job-key test "$(ssh "${opts[@]}" "${good[@]}" user@127.0.0.1 id -u 2>"$CASE/ssh.err")" = 1000
got="$(ssh "${opts[@]}" "${good[@]}" -R 127.0.0.1:3901:127.0.0.1:3900 user@127.0.0.1 'bash -c "sleep 0.3; exec 3<>/dev/tcp/127.0.0.1/3901; cat <&3"' 2>>"$CASE/ssh.err")"
t ssh-reverse-forward test "$got" = nonce-7f31
ssh "${opts[@]}" "${good[@]}" -R 127.0.0.1:3999:127.0.0.1:3900 -N user@127.0.0.1 2>"$CASE/refused.err"
t ssh-forward-refused test "$?" -eq 255
t ssh-forward-refused-reason grep -q 'remote port forwarding failed' "$CASE/refused.err"
ssh "${opts[@]}" -o "UserKnownHostsFile=$SSH_DIR/known_hosts.wrong" user@127.0.0.1 true 2>/dev/null
t ssh-host-key-mismatch test "$?" -eq 255
kill "$NONCE" "$(cat "$SSH_DIR/sshd.pid")" 2>/dev/null
sleep 0.3
t no-listener-left bash -c '! (exec 3<>/dev/tcp/127.0.0.1/2222) 2>/dev/null && ! (exec 3<>/dev/tcp/127.0.0.1/3901) 2>/dev/null'
exit "$bad"
