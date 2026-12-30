#!/usr/bin/env bash
# evidence: With the hold file present and empty, the first video with sound is let through and named in it, every other one is held, and without the file nothing is held.
# not-shown: the generated runner with 40 clips and the 1200 s budget (the two edited suites show it), and a live night, which needs the merge and a re-armed station
# verify: fix
# mutate: marketplace/plugins/obsidian-triage/tools/x-media-fetch.py::    return names[:1] != [clip]
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tool="$PWD/marketplace/plugins/obsidian-triage/tools/x-media-fetch.py"
tmp="$(mktemp -d "${TMPDIR:?}/ev14554.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT

echo "the hold functions of x-media-fetch.py in a scratch user folder"
HOME="$tmp" PYTHONUTF8=1 python3 - "$tool" <<'PY' || fail "the hold did not behave as claimed"
import importlib.util, pathlib, sys
tool = pathlib.Path(sys.argv[1])
sys.path.insert(0, str(tool.parent))
spec = importlib.util.spec_from_file_location("xm", tool)
xm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(xm)
hold = xm._sound_hold_file()
assert not xm._sound_held("a.md"), "held without the file"
assert not hold.exists(), "the check created the file"
hold.parent.mkdir(parents=True)
hold.write_text("")
assert not xm._sound_held("a.md"), "the first clip was held"
print("   named:", hold.read_text().strip())
assert not xm._sound_held("a.md"), "the named clip was held"
assert xm._sound_held("b.md"), "a second clip was let through"
print("   b.md held")
assert hold.read_text().strip() == "a.md", "the name was overwritten"
real, reads = pathlib.Path.read_text, iter(["a.md\n", ""])
pathlib.Path.read_text = lambda self, *a, **k: next(reads)
assert xm._sound_held("b.md"), "a hold emptied between the two reads let a clip through"
pathlib.Path.read_text = real
print("   b.md held while the hold is emptied under it")
hold.unlink()
assert not xm._sound_held("b.md"), "held after the file was removed"
assert not hold.exists(), "the removed file came back"
PY
echo "EVIDENCE-CLAIM holds"
