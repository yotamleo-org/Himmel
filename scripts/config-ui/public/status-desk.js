// What the person at this computer feels: what programs wait for, how many start, and what comes back slowly.
import { make } from "./status.js";

const AGAIN_MS = 60_000, READ_LIMIT_MS = 10_000, STARTS_MANY = 1000, SLOW_MS = 1000;
const whole = (n) => Math.round(n).toLocaleString("en-US");

function row(id, warn, text, small) {
  const li = make("li", "w21-note"), words = make("div");
  li.dataset.desk = id;
  if (warn) li.dataset.tone = "warn";
  words.append(make("span", "", text));
  if (small) words.append(make("small", "", small));
  li.append(words);
  return li;
}

/** The heading with its lines, and what the closed box says of them. Null without a fresh sample. */
export function deskLines({ desk }) {
  if (!desk) return null;
  const { processor, memory, startsPerS, from, pushedOut } = desk, rows = [], early = [];
  const add = (id, warn, text, small) => {
    rows.push(row(id, warn, text, small));
    if (warn) early.push(`${text}.`);
  };
  if (processor !== null && memory !== null) add("waits", false, `Programs waited ${whole(processor)}% of the last minute for the processor`, `For memory: ${whole(memory)}%.`);
  if (startsPerS !== null) add("starts", startsPerS >= STARTS_MANY, `${whole(startsPerS)} programs started per second`, `${whole(STARTS_MANY)} or more is a lot.${from.length ? ` Most come from ${from.join(", ").replace(/, (?=[^,]*$)/, " and ")}.` : ""}`);
  if (pushedOut?.mb) add("back", pushedOut.back_ms >= SLOW_MS, `Slowest to answer: ${pushedOut.name}, about ${(pushedOut.back_ms / 1000).toFixed(1)} seconds`, `${whole(pushedOut.mb)} MB of it were moved out of fast memory.`);
  if (!rows.length) return null;
  const list = make("ul");
  list.append(...rows);
  return { rows: [make("h3", "", "This computer"), list], early: early.join(" ") };
}

/** Reads the figures at most once a minute and calls changed only when they differ. */
export function deskFigures(token, changed) {
  let next = 0, asked = null, text = "", figures = null;
  return {
    lines: () => figures && deskLines(figures),
    async read() {
      if (asked === token() && Date.now() < next) return;
      asked = token();
      next = Date.now() + AGAIN_MS;
      let got = "";
      try {
        const r = await fetch("/api/desk", { headers: { "X-Himmel-Token": asked }, cache: "no-store", signal: AbortSignal.timeout(READ_LIMIT_MS) });
        if (r.ok) got = await r.text();
      } catch (_) { got = ""; }
      if (got === text) return;
      figures = got ? JSON.parse(got) : null;
      text = got;
      changed();
    },
  };
}
