#!/usr/bin/env bash
# evidence: removing station facts preserves other bytes in all three instruction files and refuses edited blocks
# verify: feature
# mutate: scripts/lib/station-facts-block.sh::need(hashlib.sha256(body).hexdigest().encode() == checksum
# not-shown: terminal installation, update, doctor and uninstall are exercised in scripts/test-station-facts.sh
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
echo "Remove a previously installed block from three temporary instruction files."
[ -f scripts/station-facts.sh ] || fail "station-facts.sh is missing"
python3 -I - <<'PY' || fail "removal did not protect the original text"
import hashlib, os, pathlib, subprocess, tempfile

body = b"Facts about this computer, for work in Himmel and the vault only.\nscratch: Example folder\n"
block = (b"<!-- BEGIN HIMMEL:station-facts " + hashlib.sha256(body).hexdigest().encode()
         + b" 1 0 -->\n" + body + b"<!-- END HIMMEL:station-facts -->\n")

with tempfile.TemporaryDirectory() as folder:
    home = pathlib.Path(folder)
    paths = [home / p for p in (".codex/AGENTS.md", ".gemini/GEMINI.md", ".claude/CLAUDE.md")]
    for path in paths:
        path.parent.mkdir()
        path.write_bytes(b"mine\n" + block)
    def remove():
        return subprocess.run(["bash", "scripts/station-facts.sh", "--remove"],
                              env=dict(os.environ, HOME=folder), capture_output=True)

    paths[-1].write_bytes(block.replace(b"Example", b"Edited"))
    before = [p.read_bytes() for p in paths]
    refused = remove()
    if not refused.returncode or b"checksum" not in refused.stderr or before != [p.read_bytes() for p in paths]:
        raise SystemExit(1)
    print("An edited block leaves all three files untouched.")
    paths[-1].write_bytes(b"mine\n" + block + b"later")
    if remove().returncode or [p.read_bytes() for p in paths] != [b"mine", b"mine", b"mine\nlater"]:
        raise SystemExit(1)
    print("The last line and later additions survive removal byte for byte.")
PY
echo "EVIDENCE-CLAIM holds"
