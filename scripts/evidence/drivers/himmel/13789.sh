#!/usr/bin/env bash
# evidence: two halves recorded on one main commit still build into a bundle after main has moved on, and two halves that name different main commits are still refused.
# verify: fix
# mutate: scripts/evidence/compose.mjs::return [...TOOLCHAIN_SET, ...RECORD_ONLY_SET,
# not-shown: the recording itself, which needs the sandbox of https://github.com/containers/bubblewrap inside this one; the two halves are written by hand and stand-ins answer for the user and machine name
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" EVIDENCE_STATE_DIR="$w/state" EVIDENCE_RUN_DIR="$w/run"
null=/dev/null
export GIT_CONFIG_GLOBAL="$null" GIT_CONFIG_SYSTEM="$null"
fx="$w/fx"
mkdir -p "$HOME" "$EVIDENCE_STATE_DIR" "$EVIDENCE_RUN_DIR" "$fx/scripts/handover" "$w/media" || fail "no scratch layout"
for d in evidence lib guardrails; do cp -R "$src/scripts/$d" "$fx/scripts/$d" || fail "no tools"; done
cp -R "$src/scripts/handover/chief-kit" "$fx/scripts/handover/" || fail "no tools"
cp "$src/.gitleaks.toml" "$fx/" || fail "no tools"

mkdir -p "$w/bin" || fail "no stand-ins"
# shellcheck disable=SC2016
printf '#!/bin/sh\ncase "$1" in -un) echo zzrunner ;; *) exec /usr/bin/id "$@" ;; esac\n' >"$w/bin/id"
for c in hostname getent; do printf '#!/bin/sh\necho zzmachine\n' >"$w/bin/$c"; done
# shellcheck disable=SC2016
printf '#!/bin/sh\ncase "$1" in -n) echo zzmachine ;; *) exec /usr/bin/uname "$@" ;; esac\n' >"$w/bin/uname"
chmod +x "$w"/bin/*
export PATH="$w/bin:$PATH"

g() { git -C "$fx" -c user.name=t -c user.email=t@t.invalid "$@"; }
commit() { g add -A && g commit -q -m "$1" && g rev-parse HEAD; }
g init -q -b main || fail "no fixture repository"
printf 'v1\n' >"$fx/app.txt"
base="$(commit base)"
drv="$fx/scripts/evidence/drivers/test"
mkdir -p "$drv"
printf '#!/usr/bin/env bash\n# evidence: the fixture claim\n# not-shown: the fixture path\necho fixture\n' >"$drv/1.sh"
head="$(commit driver)"
blob="$(g rev-parse "HEAD:scripts/evidence/drivers/test/1.sh")"
printf 'v2\n' >"$fx/app.txt"
moved="$(commit moved)"
g update-ref refs/remotes/origin/main "$moved"

(
    cd "$w/media" || exit 1
    q=(-v error -y -map_metadata -1)
    x=(-fflags +bitexact -movflags +faststart)
    enc=(-metadata:s:v:0 encoder= -flags:v +bitexact)
    ffmpeg -v error -f lavfi -i color=c=black:s=1920x1080 -frames:v 1 -y shot.png &&
        printf "ffconcat version 1.0\nfile shot.png\nduration 0.125\nfile shot.png\nduration 0.125\nfile shot.png\n" >list &&
        ffmpeg -f concat -safe 0 -i list -c:v libx264 -pix_fmt yuv420p -r 8 "${q[@]}" "${enc[@]}" "${x[@]}" -bsf:v filter_units=remove_types=6 raw.mp4 &&
        ffmpeg -i raw.mp4 -c copy "${q[@]}" -map_metadata:s:v -1 "${enc[@]:0:2}" "${x[@]}" rec.mp4
) || fail "no media"

side() {
    # shellcheck disable=SC2016
    W="$w" SIDE="$1" REF="$2" MAIN="$3" BLOB="$blob" node -e '
const fs = require("node:fs"), h = require("node:crypto"), E = process.env;
const d = `${E.W}/${E.SIDE}`, before = E.SIDE === "before", sha = (b) => h.createHash("sha256").update(b).digest("hex");
fs.mkdirSync(`${d}/frames`, { recursive: true });
const text = "label\nrow two\nrow three\n", frames = {};
for (const n of ["00000", "00001"]) { fs.writeFileSync(`${d}/frames/${n}.txt`, text); frames[`${n}.txt`] = sha(text); }
fs.writeFileSync(`${d}/final.txt`, text);
fs.writeFileSync(`${d}/transcript.txt`, before ? "EVIDENCE-CLAIM fails: missing\n" : "EVIDENCE-CLAIM holds\n");
fs.copyFileSync(`${E.W}/media/shot.png`, `${d}/screenshot.png`);
fs.copyFileSync(`${E.W}/media/rec.mp4`, `${d}/recording.mp4`);
const files = {};
for (const f of ["transcript.txt", "screenshot.png", "recording.mp4"]) files[f] = sha(fs.readFileSync(`${d}/${f}`));
fs.writeFileSync(`${d}/side.json`, JSON.stringify({
  schema: 1, mode: "pr", side: E.SIDE, recorded_at: "2026-01-01T00:00:00Z", ref: E.REF, driver_path: "scripts/evidence/drivers/test/1.sh",
  driver_blob: E.BLOB, not_shown: ["the fixture path"], exit: before ? 1 : 0, claim: before ? "fails: missing" : "holds", duration_ms: 1000,
  size: "160x45", sandbox: "bwrap", toolchain: `main@${E.MAIN}`, test: false, stable: { captures: 2, gap_ms: 500, byte_identical: true },
  text_hashes: { "final.txt": sha(text), frames }, files,
}));
'
}
build() {
    out="$(node "$fx/scripts/evidence/compose.mjs" build --ticket TEST-1 --pr 12 --slug fixture-org/fixture-repo --base "$base" --head "$head" \
        --before "$w/before" --after "$w/after" --out "$EVIDENCE_STATE_DIR/$1" 2>&1)"
    rc=$?
    printf '%s\n' "$out" | head -n 6 | sed "s|$w|W|g" | cut -c1-150 | sed 's/^/   | /'
    echo "   build exit code: $rc"
}

echo "1. both halves recorded on one main commit; main has moved since"
{ side before "$base" "$head" && side after "$head" "$head"; } || fail "no halves"
build one
first=$rc
echo "2. halves that name different main commits"
side after "$head" "$moved" || fail "no halves"
build two
[ "$rc" -ne 0 ] || fail "different commits exited 0"
case "$out" in *"EVIDENCE-REFUSED stamp-mismatch"*) ;; *) fail "different commits were not refused" ;; esac
[ "$first" -eq 0 ] || fail "the bundle did not build after main moved"
echo "EVIDENCE-CLAIM holds"
