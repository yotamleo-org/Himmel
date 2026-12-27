#!/usr/bin/env bash
# evidence: approving station facts in a fixture terminal puts the scoped observation in all three user instruction files
# verify: feature
# mutate: scripts/lib/station-facts-block.sh::lines.append(f"{ident}: {text}")
# not-shown: fresh sessions on the operator's two computers
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
echo "Install a made-up station fact using a temporary home and terminal."
[ -f scripts/station-facts.sh ] || fail "station-facts.sh is missing"
python3 -I - <<'PY' || fail "the three instruction files did not receive the scoped fact"
import os, pathlib, pty, shutil, subprocess, tempfile

with tempfile.TemporaryDirectory() as folder:
    home = pathlib.Path(folder)
    (home / ".himmel").mkdir()
    shutil.copyfile("policy/fixtures/station.example.json", home / ".himmel/station.json")
    master, slave = pty.openpty()
    with subprocess.Popen(["bash", "scripts/station-facts.sh", "--install"],
                          env=dict(os.environ, HOME=folder), stdin=slave, stdout=slave) as cmd:
        os.write(master, b"yes\n")
        if cmd.wait(timeout=10):
            raise SystemExit(1)
    for name in (".codex/AGENTS.md", ".gemini/GEMINI.md", ".claude/CLAUDE.md"):
        lines = (home / name).read_bytes().splitlines()
        if lines[1:3] != [b"Facts about this computer, for work in Himmel and the vault only.",
                          b"scratch: The example workstation stores scratch files in ~/sandbox."]:
            raise SystemExit(1)
        print(name, "contains the scope and the example fact")
PY
echo "EVIDENCE-CLAIM holds"
