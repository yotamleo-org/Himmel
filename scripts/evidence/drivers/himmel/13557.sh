#!/usr/bin/env bash
# evidence: the status check for speech to text names the model the bridge uses, not a model typed into the installer's config, and a model set in the environment wins.
# not-shown: the installer's questions, a real bridge and a real speech program (https://github.com/ggml-org/whisper.cpp), and macOS
# verify: fix
# mutate: scripts/himmelctl/lib/probes.js::const model = require('./behaviour-config.js').envOrConf('WHISPER_MODEL'
set -u

setup() { echo "setup: $1"; exit 2; }
lib="$PWD/scripts/himmelctl/lib/probes.js"
[ -f "$lib" ] || setup "the status library is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-13557.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w"
dir="$w/models"
mkdir -p "$dir" "$w/empty" || setup "no fixture folders"
printf 'stub' > "$dir/whisper-cli"
chmod +x "$dir/whisper-cli"
for m in ggml-small.bin typed.bin chosen.bin; do printf 'stub' > "$dir/$m"; done
printf 'console.log(JSON.stringify({ model: "fixture" }));\n' > "$w/route.mjs" || setup "cannot write the route file"
cfg="$w/config.json"
case "$cfg" in "$w"/*) ;; *) setup "the settings path lies outside the scratch folder" ;; esac
printf '{"version":1,"bridge":{"enabled":true,"whisper":{"cli":null,"model":"typed.bin"}}}\n' > "$cfg" || setup "cannot write the installer config"

ask() {
    LUNA_CONFIG_ROUTE_MJS="$w/route.mjs" EV_LIB="$lib" EV_W="$w" EV_MODEL="$1" node -e '
const { runProbe } = require(process.env.EV_LIB);
const w = process.env.EV_W;
const env = { HOME: w, WHISPER_DIR: w + "/models", PATH: w + "/empty", HIMMEL_LUNA_CONFIG_PATH: w + "/config.json", WHISPER_MODEL: process.env.EV_MODEL };
const r = runProbe({ id: "whisper-transcription", probe: { type: "cmd:whisper_ready" } },
  { repoRoot: w, targetPath: w, scope: "user", platform: "linux", env: env });
console.log(r.actual + " " + String(r.detail).split("/").pop());
'
}

echo "== config names typed.bin, nothing set in the environment"
plain="$(ask '')"
echo "$plain"
echo "== the environment names another model"
set_one="$(ask "$dir/chosen.bin")"
echo "$set_one"

if [ "$plain" = "present ggml-small.bin" ] && [ "$set_one" = "present chosen.bin" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
if [ "$plain" = "present typed.bin" ]; then echo "EVIDENCE-CLAIM fails: the status check named another model"
else echo "EVIDENCE-CLAIM fails: the status check gave neither expected answer"; fi
exit 1
