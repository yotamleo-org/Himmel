#!/usr/bin/env bash
# evidence: the live-caller check accepts a registered evidence driver and a registered proof check, and still refuses paths that do not match the registry pattern and matching paths whose runner has no registry line.
# not-shown: the chief ready-check that calls the live-caller check and the added-unwired CI gate that sources it
set -u

src="$PWD/scripts/testing/check-live-caller.sh"
[ -f "$src" ] || { echo "setup: $src is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-12727.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t HOME="$w/home"
mkdir -p "$w/home"
unset LIVE_CALLER_PENDING

r="$w/repo"
drv=scripts/evidence/drivers
chk=scripts/proof/checks
mkdir -p "$r/$drv/himmel" "$r/$chk/himmel" "$r/scripts/proof"
for f in "$drv/himmel/9001.sh" "$drv/himmel/helper.sh" "$chk/himmel/9001.sh" "$chk/himmel/helper.sh"; do
    printf '#!/usr/bin/env bash\n:\n' > "$r/$f"
done
printf 'DRIVERS=scripts/evidence/drivers\n' > "$r/scripts/evidence/record.sh"
printf 'CHECKS=scripts/proof/checks\n' > "$r/scripts/proof/run.sh"
git init -q -b main "$r" || { echo "setup: no fixture repository"; exit 2; }
git -C "$r" add -A || { echo "setup: no index"; exit 2; }
git -C "$r" commit -q -m registered || { echo "setup: no commit"; exit 2; }
printf ':\n' > "$r/scripts/evidence/record.sh"
printf ':\n' > "$r/scripts/proof/run.sh"
git -C "$r" commit -q -a -m unregistered || { echo "setup: no second commit"; exit 2; }

bad=""
expect() {
    local want="$1" ref="$2" path="$3" label="$4" rc=0
    (cd "$r" && bash "$src" "$ref" "$path" >/dev/null 2>&1) || rc=$?
    echo "   $label: $path exit=$rc"
    [ "$rc" -eq "$want" ] || bad="$bad $label-exit-$rc"
}

echo "== with the registry lines"
expect 0 HEAD~1 "$drv/himmel/9001.sh" registered-driver
expect 0 HEAD~1 "$chk/himmel/9001.sh" registered-check
expect 1 HEAD~1 "$drv/himmel/helper.sh" non-numeric-driver
expect 1 HEAD~1 "$chk/himmel/helper.sh" non-numeric-check
echo "== without the registry lines"
expect 1 HEAD "$drv/himmel/9001.sh" driver-no-registry
expect 1 HEAD "$chk/himmel/9001.sh" check-no-registry

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
