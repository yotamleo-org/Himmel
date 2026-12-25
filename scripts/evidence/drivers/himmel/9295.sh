#!/usr/bin/env bash
# evidence: SectionsStrip renders sections_error as an escaped plain-text status line beside the Chief notes strip and omits it when absent, and Fleet.tsx passes board.sections_error (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/config-ui/agui-web/src/Board.tsx::bd-notes-err
# tools: bun
# not-shown: live browser rendering, covered by board-sections.e2e.ts (https://bun.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/agui-web/src/Board.tsx ] || fail "no Board.tsx at this ref"
[ -f scripts/config-ui/agui-web/src/Fleet.tsx ] || fail "no Fleet.tsx at this ref"
command -v bun >/dev/null || fail "bun is not installed"

grep -Fq '<SectionsStrip sections={board.sections} error={board.sections_error} />' scripts/config-ui/agui-web/src/Fleet.tsx \
    || fail "Fleet.tsx does not pass board.sections_error to SectionsStrip"

w="$(mktemp -d "${TMPDIR:?}/ev-9295.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat > "$w/check.mjs" <<'EOF'
import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { SectionsStrip } from "./src/Board";

const note = [{ id: "n1", title: "Note", body: "body", tone: "info" }];
const errOnly = renderToStaticMarkup(createElement(SectionsStrip, { sections: [], error: "<img src=x onerror=1> bad json" }));
const withNotes = renderToStaticMarkup(createElement(SectionsStrip, { sections: note, error: "truncated" }));
const empty = renderToStaticMarkup(createElement(SectionsStrip, { sections: [], error: undefined }));
const notesOnly = renderToStaticMarkup(createElement(SectionsStrip, { sections: note, error: undefined }));

console.log(JSON.stringify({ errOnly, withNotes, empty, notesOnly }));
if (!errOnly.includes('role="status"') || errOnly.includes("<img") || !errOnly.includes("&lt;img src=x onerror=1&gt; bad json")) process.exit(1);
if (!withNotes.includes("Chief notes (1)") || !withNotes.includes("truncated")) process.exit(1);
if (empty !== "") process.exit(1);
if (!notesOnly.includes("Chief notes (1)") || notesOnly.includes("bd-notes-err")) process.exit(1);
EOF

out="$(cd scripts/config-ui/agui-web && bun "$w/check.mjs")" || fail "SectionsStrip check failed: $out"
echo "$out"
echo "EVIDENCE-CLAIM holds"
