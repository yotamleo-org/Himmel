#!/usr/bin/env bash
# verify: fix
# mutate: scripts/handover/chief-kit/gen-briefs.py::print(json.dumps(writer_keys_of_doc(sys.argv[2])))
# tools: bun
# evidence: a design row whose key is at next=closure is refused by writer_round_gate and a build row over the same key is not, and gen-briefs.py --writer-keys names the keys and specs root the gate asks the real round-status about (https://github.com/yotamleo-org/Himmel).
# not-shown: the arm-resume.sh exit 27 refusal and the other legs gen-briefs.py refuses, which scripts/handover/test-arm-resume-closure.sh and scripts/handover/chief-kit/test-gen-briefs.sh cover (https://github.com/yotamleo-org/Himmel)
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-11679.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
route="scripts/telegram/chief-route.ts"
gb="scripts/handover/chief-kit/gen-briefs.py"
[ -f "$route" ] && [ -f "$gb" ] || { echo "setup: chief-route.ts or gen-briefs.py is absent"; exit 2; }

key=WIDGET-9711
specs="$w/specs"
mkdir -p "$specs/designs" "$specs/plans"
printf -- '---\ntickets: %s\n---\n# A\n' "$key" > "$specs/designs/$key-a.md"
printf -- '---\ntickets: %s\n---\n# P\n' "$key" > "$specs/plans/$key-a-plan.md"
for n in 1 2 3 4 5; do
    printf 'critic return\n- **M1** (major) still open\nSPEC FINDINGS 1\n' > "$specs/designs/$key-a.md.critic-spec-r$n.md"
    printf 'critic return\n- **M1** (major) still open\nPLAN FINDINGS 1\n' > "$specs/plans/$key-a-plan.md.critic-plan-r$n.md"
done
bun "$route" round-seed --all "$specs" >/dev/null || { echo "setup: the fixture ledger did not seed"; exit 2; }
case "$(bun "$route" round-status "$key" --specs "$specs" --json)" in
    *'"next":"closure"'*) ;;
    *) echo "setup: the fixture key is not at next=closure"; exit 2 ;;
esac

cat > "$w/route.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$w/route.log"
exec bun "$PWD/$route" "\$@"
EOF
chmod +x "$w/route.sh"
cat > "$w/probe.py" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location('gb', sys.argv[1])
gb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gb)
key, kind, writes, doc = sys.argv[2:6]
leg = {'label': 'N1', 'keys': [key], 'writes': writes, 'leg_kind': kind}
try:
    gb.writer_round_gate(leg, {})
    print('GATE accepted')
except SystemExit:
    print('GATE refused')
open(doc, 'w').write('# %s \u2014 t \u2014 worker N1\n\n> **Leg kind:** %s\n\n> **Writes:** %s\n' % (key, kind, writes))
EOF

export GEN_BRIEFS_ROUTE_CMD="$w/route.sh"
bad=""
dw="$specs/designs/$key-a.md"
echo "== a design row at next=closure"
out="$(python3 -I "$w/probe.py" "$PWD/$gb" "$key" design "$dw" "$w/d.md" 2>&1)"
echo "${out//"$w"/<scratch>}"
case "$out" in *'GATE refused'*) ;; *) bad="$bad design-row-not-refused" ;; esac
echo "== a build row over the same key"
out="$(python3 -I "$w/probe.py" "$PWD/$gb" "$key" build "scripts/x/ $dw" "$w/b.md" 2>&1)"
echo "${out//"$w"/<scratch>}"
case "$out" in *'GATE accepted'*) ;; *) bad="$bad build-row-refused" ;; esac
echo "== --writer-keys against the key and root the gate asked round-status for"
want="{\"keys\": [\"$key\"], \"specs_root\": \"$specs\", \"leg_kind\": \"build\"}"
keys="$(python3 -I "$PWD/$gb" --writer-keys "$w/b.md" 2>&1)"
echo "${keys//"$w"/<scratch>}"
[ "$keys" = "$want" ] || bad="$bad writer-keys-differs"
grep -qxF "round-status $key --specs $specs --json" "$w/route.log" || bad="$bad gate-asked-another-key-or-root"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
exit 0
