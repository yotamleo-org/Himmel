// The bell, View settings and Needs you, for every page. It imports nothing, so /agui/ bundles this file alone.
const SEEN = "himmel-status-seen";
const VIEW = "himmel-status-view";
/** Fired on the window after a setting changes, so an open Status page draws itself again. */
export const VIEW_EVENT = "himmel-status-view";
const DAY = 86_400_000;
const INCOMPLETE = "Some places could not be read, so this list may be incomplete.";
const NO_LEDGER = "There is no owed ledger on this machine.";
const PART = { github: "GitHub is still being read.", questions: "The open questions are still being read." };
const asking = (needs) => !!needs?.owed.reading?.includes("questions");
const failedWords = (owed) => `This list could not be read${owed.reason ? `: ${owed.reason.replace(/[.\s]+$/, "")}` : ""}.`;

function seen(storage) {
  try { return JSON.parse(storage.getItem(SEEN)) ?? {}; } catch (_) { return {}; }
}
function save(storage, key, value) {
  try { storage.setItem(key, JSON.stringify(value)); } catch (_) { return false; }
  return true;
}

const markOf = (ask, now) => JSON.stringify([ask.text, ask.todo, ask.due, now - Date.parse(ask.due) >= DAY]);

export function newAsks(asks, storage, now = Date.now()) {
  const past = seen(storage);
  return asks.filter((a) => past[a.id] !== markOf(a, now));
}

const unreadNeeds = () => ({ asks: [], notReady: [], notes: [], owed: { state: "failed" } });

const AGAIN_MS = 2_000, TRIES = 20;

export async function loadNeeds(token) {
  try {
    let got;
    for (let i = 0; ; i++) {
      const r = await fetch("/api/status?part=needs", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
      if (!r.ok) return unreadNeeds();
      got = await r.json();
      if (!asking(got) || i === TRIES) break;
      await new Promise((done) => setTimeout(done, AGAIN_MS)); // t13b-ok: at most TRIES waits of one read
    }
    const { asks, notReady, notes, owed } = got;
    return [asks, notReady, notes].every(Array.isArray) && typeof owed?.state === "string" ? { asks, notReady, notes, owed } : unreadNeeds();
  } catch (_) { return unreadNeeds(); }
}

const make = (tag, cls, text) => {
  const el = document.createElement(tag);
  if (cls) el.className = cls;
  if (text != null) el.textContent = text;
  return el;
};
const btn = (cls, text, fn) => {
  const b = make("button", cls, text);
  b.type = "button";
  b.onclick = fn;
  return b;
};
const seg = (label, options, value, fn) => {
  const g = make("div", "w21-seg");
  g.setAttribute("role", "group");
  g.setAttribute("aria-label", label);
  for (const [v, text] of options) {
    const b = btn("", text, () => fn(v));
    b.setAttribute("aria-pressed", String(v === value));
    g.append(b);
  }
  return g;
};
const panel = (label, ...kids) => {
  const el = make("div", "w21-panel");
  el.setAttribute("role", "group");
  el.setAttribute("aria-label", label);
  el.append(...kids);
  return el;
};

/** null needs = the browser has no answer yet. */
export function bellPanel(needs, storage, onChange, now = Date.now()) {
  const body = panel("Notifications");
  function draw() {
    const rows = make("ul"), fresh = needs ? newAsks(needs.asks, storage, now) : [], state = needs?.owed.state, say = [];
    for (const a of fresh) {
      const li = make("li", "w21-note"), words = make("div");
      li.dataset.tone = "warn";
      li.dataset.ask = a.id;
      words.append(make("span", "", a.text), make("small", "", [dueWords(a.due, now), a.key].filter(Boolean).join(" · ")));
      li.append(words, btn("w21-btn", "Mark as seen", () => {
        save(storage, SEEN, { ...seen(storage), [a.id]: markOf(a, now) });
        draw();
        onChange?.();
      }));
      rows.append(li);
    }
    if (!needs) say.push("Reading…");
    else if (state === "failed") say.push(failedWords(needs.owed), ...(fresh.length ? ["These are from the last good read."] : []));
    else if (state === "absent") say.push(NO_LEDGER);
    else if (asking(needs)) say.push(PART.questions);
    else say.push(...(fresh.length ? [] : ["Nothing new for you."]), ...(needs.owed.outsideMissing ? [INCOMPLETE] : []));
    const words = say.map((t) => make("p", "", t));
    body.replaceChildren(
      make("h2", "", "New for you"), ...(state === "failed" ? [...words, rows] : [rows, ...words]),
      make("p", "", "Seen ones stay in Needs you until they are done. Fleet problems are on the Status page, under Fleet health."),
    );
  }
  draw();
  return body;
}

const LOOKS = [["fill", "Bars"], ["heat", "Heat"], ["stack", "Stacked"], ["num", "Numbers"]];
const BARS = [["row", "Its row"], ["col", "Its column"]];
const PER = [[0, "Show more as you go"], [25, "25"], [50, "50"], [100, "100"]];
const known = (options, v) => (options.some(([o]) => o === v) ? v : options[0][0]);

export function viewSettings(storage) {
  let kept = null;
  try { kept = JSON.parse(storage.getItem(VIEW)); } catch (_) { kept = null; }
  return { look: known(LOOKS, kept?.look), bar: known(BARS, kept?.bar), pct: kept?.pct === true, per: known(PER, kept?.per) };
}

export function settingsPanel(storage, onChange) {
  const body = panel("View settings");
  const keep = (patch) => {
    save(storage, VIEW, { ...viewSettings(storage), ...patch });
    draw();
    globalThis.dispatchEvent?.(new Event(VIEW_EVENT));
    onChange?.();
  };
  const field = (label, control) => {
    const f = make("div");
    f.append(make("span", "", label), control);
    return f;
  };
  function draw() {
    const now = viewSettings(storage), per = make("select");
    per.setAttribute("aria-label", "Tickets per page");
    for (const [v, text] of PER) {
      const o = make("option", "", text);
      o.value = String(v);
      per.append(o);
    }
    per.value = String(now.per);
    per.onchange = () => keep({ per: Number(per.value) });
    body.replaceChildren(
      make("h2", "", "View settings"),
      field("Draw numbers as", seg("Draw numbers as", LOOKS, now.look, (look) => keep({ look }))),
      field("A bar measures", seg("A bar measures", BARS, now.bar, (bar) => keep({ bar }))),
      field("Show", seg("Numbers or percent", [[false, "Numbers"], [true, "Percent"]], now.pct, (pct) => keep({ pct }))),
      field("Tickets per page", per),
      make("p", "", "Your choice is kept in this browser."),
    );
  }
  draw();
  return body;
}

/** "Due 14 Dec, 8 days late" */
function dueWords(due, now) {
  const at = Date.parse(due), late = Math.floor((now - at) / DAY);
  if (!Number.isFinite(at)) return "";
  const date = new Date(at).toLocaleString("en-GB", { day: "numeric", month: "short", timeZone: "UTC" });
  return `Due ${date}${late > 0 ? `, ${late} ${late === 1 ? "day" : "days"} late` : late === 0 ? ", today" : ""}`;
}

const counted = (n, one, many) => `${n} ${n === 1 ? one : many}`;
const ticketLink = (key) => {
  const a = make("a", "", key);
  a.href = `#/status?t=${encodeURIComponent(key)}`;
  return a;
};

export function needsLine(needs) {
  if (needs?.owed.state !== "ok" || asking(needs) || !needs.asks.length) return "";
  const n = needs.asks.length;
  return `${counted(n, "thing", "things")} only you can do. ${n === 1 ? "It is ready." : "Each one is ready."}`;
}

/** Only the console mounts this one and fleetHealth, so their addresses are the console's. */
export function needsPage(needs, now = Date.now()) {
  const el = make("div");
  const say = (text) => {
    const p = make("p", "", text);
    el.append(p);
    return p;
  };
  if (!needs) {
    say("Reading…");
    return el;
  }
  const { asks, notReady, owed } = needs, old = owed.state === "failed";
  if (old) {
    say(failedWords(owed));
    if (asks.length) say("The cards below are from the last good read.");
  } else if (asking(needs)) say(PART.questions);
  else if (owed.state === "absent") say(NO_LEDGER);
  else if (!asks.length && notReady.length) {
    const p = say(`Nothing is ready for you yet. The chief is still preparing ${counted(notReady.length, "item", "items")} marked for you. `), a = make("a", "", "See them under Fleet health");
    a.href = "#/status?health=1";
    p.append(a);
    if (owed.outsideMissing) say(INCOMPLETE);
  } else if (!asks.length) say(owed.outsideMissing ? `Nothing is ready for you. ${INCOMPLETE}` : "Nothing needs you.");
  for (const ask of asks) {
    const card = make("article"), todo = make("div"), foot = make("p");
    card.dataset.ask = ask.id;
    if (old) card.dataset.old = "1";
    todo.dataset.todo = "1";
    todo.append(make("small", "", "What to do"), make("p", "", ask.todo));
    foot.append(make("span", "", `Why you: ${ask.why}`), make("span", "", dueWords(ask.due, now)));
    if (ask.key) foot.append(ticketLink(ask.key));
    card.append(make("h2", "", ask.text), todo, foot);
    if (ask.also.length) card.append(make("p", "", `Also open on this ticket: ${ask.also.join(" · ")}`));
    el.append(card);
  }
  return el;
}

const NOT_WRITTEN = "The chief has not written what you should do.";
const WHY_NOT = {
  "a step row": NOT_WRITTEN, "action next-step": NOT_WRITTEN, next_action: NOT_WRITTEN,
  "a reason": "The chief has not said why it has to be you.", "a due date": "The chief has not set a date.", "its question is closed": "Its question is already closed.",
};
const SHOWN = 4;
const linkOf = (ref) => {
  if (/^[A-Z][A-Z0-9]*-\d+$/.test(ref)) return ticketLink(ref);
  const pr = /^([\w.-]+\/[\w.-]+)#(\d+)$/.exec(ref);
  if (!pr) return make("span", "", ref);
  const a = make("a", "", ref);
  a.href = `https://github.com/${pr[1]}/pull/${pr[2]}`;
  a.target = "_blank";
  a.rel = "noopener noreferrer";
  return a;
};
const refList = (refs) => [...refs.slice(0, SHOWN).flatMap((ref, i) => (i ? [", ", linkOf(ref)] : [linkOf(ref)])), ...(refs.length > SHOWN ? [` and ${refs.length - SHOWN} more`] : [])];

export function fleetHealth(needs) {
  const box = make("details"), summary = make("summary"), rows = make("ul");
  box.dataset.health = "1";
  const { notes, notReady, owed } = needs;
  const line = (id, tone, text, small) => {
    const li = make("li", "w21-note"), words = make("div"), under = make("small");
    li.dataset.tone = tone;
    li.dataset.note = id;
    under.append(...small);
    words.append(make("span", "", text), under);
    li.append(words, make("span", "", "Chief acts"));
    rows.append(li);
  };
  for (const n of notes) line(n.id, n.tone, n.text, refList(n.refs));
  if (notReady.length) {
    const why = new Map();
    for (const item of notReady) {
      const words = Object.hasOwn(WHY_NOT, item.reason) ? WHY_NOT[item.reason] : item.reason;
      why.set(words, [...(why.get(words) ?? []), item.key ?? item.text]);
    }
    line("not-ready", "info", notReady.length === 1 ? "1 item is marked for you, but is not ready" : `${notReady.length} items are marked for you, but are not ready`,
      [...why].flatMap(([words, refs], i) => [...(i ? [" "] : []), ...refList(refs), `. ${words}`]));
  }
  const n = notes.length + (notReady.length ? 1 : 0);
  const reading = owed.reading ?? [];
  summary.append(make("b", "", "Fleet health"), " ", make("span", "", reading.length ? reading.map((p) => PART[p]).join(" ") : n ? `${counted(n, "thing", "things")} for the chief. You need to do nothing here.` : "nothing to look at."));
  if (owed.state === "failed" || owed.outsideMissing) summary.append(" ", make("span", "", "The list may be incomplete."));
  box.append(summary, rows);
  return box;
}
