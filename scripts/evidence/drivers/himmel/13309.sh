#!/usr/bin/env bash
# evidence: The Status page shows a path on an external Mac disk, under /Volumes, as "(file)", and leaves a route such as /api/status as it is.
# not-shown: the page on a real Mac with its work folders on an external disk (https://developer.apple.com/library/archive/documentation/FileManagement/Conceptual/FileSystemProgrammingGuide/FileSystemOverview/FileSystemOverview.html)
# verify: fix
# mutate: scripts/config-ui/status-reader.ts::usr|private|Volumes))
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v bun >/dev/null || fail "bun is not installed"

echo "text: a file under /Volumes, then the route /api/status"
got="$(MASKER="$PWD/scripts/config-ui/status-reader.ts" bun -e 'const { noPaths } = await import(process.env.MASKER); console.log(noPaths("Read /Volumes/Disk/a/b.txt, then /api/status"));' 2>/dev/null)" || fail "the masker could not be loaded"
case "$got" in
    "Read (file), then /api/status") echo "shown: $got" ;;
    *Volumes*) fail "the path under /Volumes is shown in full" ;;
    *) fail "the answer is not the text with one path replaced and the route kept" ;;
esac
echo "EVIDENCE-CLAIM holds"
