#!/usr/bin/env bash
# evidence: SectionsStrip emits sections_error as a plain-text status element beside the Chief notes strip with no HTML sink and omits it when absent, and Fleet.tsx passes board.sections_error (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/config-ui/agui-web/src/Board.tsx::bd-notes-err
# tools: bun
# not-shown: React SSR HTML escaping (covered by agui-board-model.test.ts) and live browser rendering (covered by board-sections.e2e.ts) (https://bun.sh)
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
import { mock } from "bun:test";

const Fragment = Symbol.for("react.fragment");
const jsx = (type, props) => ({ type, props: props ?? {} });
const noop = () => {};
mock.module("react", () => ({
  Fragment,
  createContext: noop,
  useContext: noop,
  useEffect: noop,
  useMemo: (fn) => fn(),
  useReducer: noop,
  useRef: () => ({ current: null }),
  useState: (v) => [v, noop],
}));
mock.module("react/jsx-runtime", () => ({ Fragment, jsx, jsxs: jsx }));
mock.module("react/jsx-dev-runtime", () => ({ Fragment, jsxDEV: jsx }));

const { SectionsStrip } = await import("./src/Board.tsx");

const walk = (n, out = []) => {
  if (!n || typeof n !== "object") return out;
  if (Array.isArray(n)) { for (const c of n) walk(c, out); return out; }
  if ("type" in n && "props" in n) { out.push(n); walk(n.props.children, out); }
  return out;
};
const errOf = (nodes) => nodes.find((n) => n.type === "p" && String(n.props.className || "").includes("bd-notes-err"));
const hasDetails = (nodes) => nodes.some((n) => n.type === "details" && n.props.className === "bd-notes");
const hasSink = (nodes) => nodes.some((n) => "dangerouslySetInnerHTML" in n.props);

const note = [{ id: "n1", title: "Note", body: "body", tone: "info" }];
const errOnly = walk(SectionsStrip({ sections: [], error: "<img src=x onerror=1> bad json" }));
const withNotes = walk(SectionsStrip({ sections: note, error: "truncated" }));
const empty = SectionsStrip({ sections: [], error: undefined });
const notesOnly = walk(SectionsStrip({ sections: note, error: undefined }));

const e1 = errOf(errOnly);
const e2 = errOf(withNotes);
console.log(JSON.stringify({
  errOnly: e1 ? { role: e1.props.role, text: e1.props.children } : null,
  withNotes: { details: hasDetails(withNotes), err: e2 ? e2.props.children : null },
  empty,
  notesOnly: { details: hasDetails(notesOnly), hasErr: Boolean(errOf(notesOnly)) },
}));

if (!e1 || e1.props.role !== "status" || e1.props.children !== "Chief notes: <img src=x onerror=1> bad json" || hasDetails(errOnly) || hasSink(errOnly)) process.exit(1);
if (!hasDetails(withNotes) || !e2 || e2.props.role !== "status" || e2.props.children !== "Chief notes: truncated" || hasSink(withNotes)) process.exit(1);
if (empty !== null) process.exit(1);
if (!hasDetails(notesOnly) || errOf(notesOnly) || hasSink(notesOnly)) process.exit(1);
JS

echo "EVIDENCE-CLAIM holds"
