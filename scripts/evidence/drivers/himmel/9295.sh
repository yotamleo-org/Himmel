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

cd scripts/config-ui/agui-web || fail "no agui-web at this ref"
NO_COLOR=1 bun --no-install - <<'JS' || fail "SectionsStrip check failed"
import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { SectionsStrip } from "./src/Board.tsx";

const note = [{ id: "n1", title: "Note", body: "body", tone: "info" }];
const errOnly = renderToStaticMarkup(createElement(SectionsStrip, { sections: [], error: "<img src=x onerror=1> bad json" }));
const withNotes = renderToStaticMarkup(createElement(SectionsStrip, { sections: note, error: "truncated" }));
const empty = renderToStaticMarkup(createElement(SectionsStrip, { sections: [], error: undefined }));
const notesOnly = renderToStaticMarkup(createElement(SectionsStrip, { sections: note, error: undefined }));

console.log(JSON.stringify({ errOnly, withNotes, empty, notesOnly }));
if (!errOnly.includes("bd-notes-err") || !errOnly.includes('role="status"') || errOnly.includes("<img") || !errOnly.includes("&lt;img src=x onerror=1&gt; bad json")) process.exit(1);
if (!withNotes.includes("Chief notes (1)") || !withNotes.includes("truncated")) process.exit(1);
if (empty !== "") process.exit(1);
if (!notesOnly.includes("Chief notes (1)") || notesOnly.includes("bd-notes-err")) process.exit(1);
JS

echo "EVIDENCE-CLAIM holds"
