#!/usr/bin/env bash
# evidence: The owner sampler reads a cloud session as next-dispatchable.sh does: a 60-hour-old session with no PR still owns its ticket, and a session whose PR merged does not.
# verify: fix
# mutate: scripts/handover/chief-kit/trust-owner-sample.sh::open_rows = [r for r in open_rows if
set -u
# not-shown: the live fleet and real PR reads, gh is a stand-in for https://cli.github.com/manual/gh_pr_list here

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
sut="$PWD/scripts/handover/chief-kit/trust-owner-sample.sh"
[ -f "$sut" ] || fail "no sampler at this ref"

d="$(mktemp -d "${TMPDIR:-$HOME}/ev-11580.XXXXXX")" || fail "no scratch dir"  # prim-ok: the driver sources nothing from the ref it judges
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/mirror" "$d/bucket" "$d/config/sessions"
for n in 1 2; do
    printf -- '---\nstatus: "In Progress"\n---\n' >"$d/mirror/FIX-$n.md"
done
printf '{"schema":1,"workers":[]}\n' >"$d/bucket/c.fleet.json"
printf '2026-11-23T13:00:00Z\tFIX-1\tsession_1\n2026-11-26T00:00:00Z\tFIX-2\tsession_2\n' >"$d/bucket/cloud-sessions.tsv"
cat >"$d/gh" <<'GH'
#!/usr/bin/env bash
case " $* " in
    *" --search FIX-2 "*) printf '[{"number":2,"body":"cloud-pilot: FIX-2","state":"MERGED","createdAt":"2026-11-26T00:30:00Z"}]\n' ;;
    *) printf '[]\n' ;;
esac
GH
chmod +x "$d/gh"

echo "1. trust-owner-sample.sh: FIX-1 launched 60 h ago with no PR, FIX-2 launched 1 h ago with a merged PR"
out="$(TRUST_OWNER_GH_CMD="$d/gh" TICKET_STATUS_STATE_DIR="$d" bash "$sut" --mirror "$d/mirror" --bucket "$d/bucket" \
    --config-dir "$d/config" --now 2026-11-26T01:00:00Z 2>&1)"
rc=$?
got="$(printf '%s\n' "$out" | jq -r '"\(.key)=\(.owner_kind)"' 2>/dev/null | paste -sd' ' -)"
echo "   ${got:-$out}"
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the sampler did not run"
[ "$got" = "FIX-1=cloud FIX-2=UNOWNED" ] || fail "the sampler's cloud owners differ from the dispatcher's rule"
echo "EVIDENCE-CLAIM holds"
