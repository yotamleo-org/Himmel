#!/usr/bin/env bash
# evidence: replacement pull requests at one commit get separate proof folders and release tags, and retrying the original selects its first folder.
# verify: fix
# mutate: scripts/evidence/compose.mjs::const comparison = sha256
# not-shown: publishing a release or recording the two sides. The sides are hand-written and the machine and user names are stand-ins.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" EVIDENCE_STATE_DIR="$w/state" EVIDENCE_RUN_DIR="$w/run"
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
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

g() { git -C "$fx" -c user.name=t -c user.email=t "$@"; }
commit() { g add -A && g commit -q -m "$1" && g rev-parse HEAD; }
g init -q -b main || fail "no fixture repository"
printf 'v1\n' >"$fx/app.txt"
base="$(commit base)" || fail "no base"
drv="$fx/scripts/evidence/drivers/test"
mkdir -p "$drv"
printf '#!/usr/bin/env bash\n# evidence: the fixture claim\n# not-shown: the fixture path\necho fixture\n' >"$drv/1.sh"
head="$(commit driver)" || fail "no head"
blob="$(g rev-parse "HEAD:scripts/evidence/drivers/test/1.sh")"
g update-ref refs/remotes/origin/main "$head" || fail "no main ref"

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
    W="$w" SIDE="$1" REF="$2" MAIN="$head" BLOB="$blob" node -e '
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
compose() {
    local pr=$1
    shift
    node "$fx/scripts/evidence/compose.mjs" build --ticket TEST-1 --pr "$pr" --slug fixture-org/fixture-repo --base "$base" --head "$head" \
        --before "$w/before" --after "$w/after" "$@"
}
build() {
    local out
    if ! out="$(compose "$1" 2>&1)"; then
        [[ "$out" != *"EVIDENCE-REFUSED unsafe-out-dir"* ]] || fail "the default folder is already taken"
        fail "could not build request $1"
    fi
    bundle=${out##*EVIDENCE-BUILD ok }
    node "$fx/scripts/evidence/compose.mjs" verify "$bundle" >/dev/null 2>&1 || fail "request $1 did not verify"
    tag="$(jq -er --argjson pr "$1" 'select(.pr == $pr) | .tag | select(type == "string" and length > 0)' "$bundle/manifest.json")" || fail "missing release tag for request $1"
    echo "Verified request $1"
}

side before "$base" || fail "no before side"
side after "$head" || fail "no after side"
build 31
first=$bundle
original=$tag
cp "$first/manifest.json" "$w/first.json" || fail "cannot save original manifest"
build 32
[ "$first" != "$bundle" ] && [ "$original" != "$tag" ] || fail "replacement reused the folder or release tag"
cmp -s "$first/manifest.json" "$w/first.json" || fail "replacement changed the original manifest"
echo "The replacement has its own folder and release tag."
out="$(compose 32 --out "$first" 2>&1)"
rc=$?
[ "$rc" -eq 2 ] && [[ "$out" == *"EVIDENCE-REFUSED unsafe-out-dir"* ]] || fail "expected a refusal for the occupied folder"
cmp -s "$first/manifest.json" "$w/first.json" || fail "refusal changed the original manifest"
echo "An explicit collision was refused and the original manifest stayed intact."
build 31
[ "$first" = "$bundle" ] && [ "$original" = "$tag" ] || fail "retry lost the original folder or release tag"
echo "EVIDENCE-CLAIM holds"
