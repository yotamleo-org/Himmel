#!/usr/bin/env bash
# evidence: a plain dispatch list starts no cloud-or-local sorting, marks a scripts/hooks/ ticket hook, drops a ticket that is no longer To Do and prints one it cannot read as LOCAL?.
# verify: fix
# mutate: scripts/handover/chief-kit/next-dispatchable.sh::drop(i, 'live status ' + st)::+1
# not-shown: the real Jira and the station run; both CLIs are answered by a node shim (https://nodejs.org/api/cli.html)
set -u
export HIMMEL_SECRETS_KEYRING=off
ROOT="${EVIDENCE_REPO:-.}"
cd "$ROOT" || { echo "setup: no checkout"; exit 2; }
ROOT="$PWD"
KIT="$ROOT/scripts/handover/chief-kit"
SUT="$KIT/next-dispatchable.sh"
for tool in git node python3; do command -v "$tool" >/dev/null || { echo "setup: no $tool"; exit 2; }; done

W="$(mktemp -d -t ev11797.XXXXXX)" || { echo "setup: no scratch"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/home" "$W/h" "$W/bin" "$W/m/ACME" "$W/git"
{ git -C "$W/git" init -q -b main && git -C "$W/git" -c user.name=t -c user.email=t -c commit.gpgsign=false commit -q --allow-empty -m init; } \
    || { echo "setup: no fixture repo"; exit 2; }

ticket() {
    printf -- '---\nkey: "%s"\ntype: "Task"\nstatus: "To Do"\nstatusCategory: "To Do"\npriority: "Medium"\nparent: null\nlabels: []\nlinks: []\n---\n\n# %s: fixture\n\n## Description\n\nEdit %s only.\n\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n\n## Comments\n' \
        "$1" "$1" "$2" > "$W/m/ACME/$1.md"
}
ticket ACME-2001 scripts/hooks/ev-hook.sh
ticket ACME-2002 scripts/lib/ev-done.sh
ticket ACME-2003 scripts/lib/ev-unread.sh
ticket ACME-2004 'scripts/lib/ev-next.sh'

NODE="$(command -v node)"
cat > "$W/bin/node" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
    */scripts/lanes/cloud-route.mjs) echo sorted >> "$W/sorted"; exit 0 ;;
    */scripts/jira/dist/index.js)
        shift 2
        many=\$#
        [ "\$many" = 1 ] || printf '\036batch\n'
        for key; do
            case "\$key" in
                ACME-2002) st=Done ;;
                ACME-2003) exit 1 ;;
                *) st='To Do' ;;
            esac
            line="\$(printf '%s\tTask\t%s\tfixture' "\$key" "\$st")"
            [ "\$many" = 1 ] || printf '\036%s %d\n' "\$key" "\$((\${#line} + 1))"
            printf '%s\n' "\$line"
        done
        exit 0 ;;
esac
exec "$NODE" "\$@"
EOF
REAL_GIT="$(command -v git)"
cat > "$W/bin/git" <<EOF
#!/usr/bin/env bash
case "\$*" in *--git-common-dir*) echo "$ROOT/.git"; exit 0 ;; esac
exec "$REAL_GIT" "\$@"
EOF
cat > "$W/bin/gh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$W/core.js" <<'EOF'
const a = process.argv.slice(2);
for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
EOF
chmod +x "$W/bin/node" "$W/bin/git" "$W/bin/gh"

out="$(env -u WORKERS_FROM -u NEXT_DISPATCH_CLASSIFY_CMD -u NEXT_DISPATCH_JIRA_CMD \
    PATH="$W/bin:$PATH" HOME="$W/home" HANDOVER_DIR="$W/h" USER_SLUG=tester HIMMEL_CONFIG_DIR="$W/no-conf" \
    TICKET_STATUS_STATE_DIR="$W/ts" HIMMEL_ADMISSIONS_LEDGER="$W/ledger.jsonl" HIMMEL_QUOTA_DIR="$W/quota" \
    NEXT_DISPATCH_GIT_DIR="$W/git" NEXT_DISPATCH_MAIN_REF="main" \
    NEXT_DISPATCH_BODY_CACHE="off" NEXT_DISPATCH_PR_SNAPSHOT="off" \
    NEXT_DISPATCH_MIRROR="$W/m/ACME" NEXT_DISPATCH_GH_CMD="$W/bin/gh" NEXT_DISPATCH_JIRA_CLI="$W/core.js" \
    bash "$SUT" --top 3 --why 2>"$W/err")" || { cat "$W/err"; echo "EVIDENCE-CLAIM fails: the list did not run"; exit 1; }

bad=0
check() {
    if printf '%s\n' "$out" | grep -Eq "$2"; then echo "ok: $1"; else echo "missing: $1"; bad=1; fi
}
if [ -s "$W/sorted" ]; then echo "missing: no sorting is started"; bad=1; else echo "ok: no sorting is started"; fi
check "the hooks ticket prints LOCAL with hook" '^LOCAL	ACME-2001	.*	hook$'
if printf '%s\n' "$out" | grep -q '^[A-Z?]*	ACME-2002	'; then echo "missing: the Done ticket is dropped by its live status"; bad=1; else echo "ok: the Done ticket is dropped by its live status"; fi
check "the unreadable ticket prints LOCAL?" '^LOCAL\?	ACME-2003	'
check "the next ticket takes the dropped slot" '^LOCAL	ACME-2004	'

if [ "$bad" = 0 ]; then
    echo "EVIDENCE-CLAIM holds"
else
    printf '%s\n' "$out" | grep -E '^(LOCAL|CLOUD|SERIES|# drop )' | cut -f1-3
    echo "EVIDENCE-CLAIM fails: a plain run still sorts, or does not judge a row by its live status and files"
    exit 1
fi
