// The bell, View settings and Needs you, for every page. It imports nothing, so /agui/ bundles this file alone.
const SEEN = "himmel-status-seen";
const VIEW = "himmel-status-view";
/** Fired on the window after a setting changes, so an open Status page draws itself again. */
export const VIEW_EVENT = "himmel-status-view";
const DAY = 86_400_000;
const UNREAD = "This list could not be read.";
const INCOMPLETE = "Some places could not be read, so this list may be incomplete.";
const UNSAVED = "This browser could not save that, so the item stays here.";
const PART = { github: "GitHub is still being read.", questions: "The open questions are still being read." };
const asking = (needs) => !!needs?.owed.reading?.includes("questions");
/** "" when the whole list was read. */
const unreadWords = (owed) => (owed.state === "failed" ? UNREAD : owed.outsideMissing ? INCOMPLETE : "");
/** Why an empty list does not mean that nothing needs the operator, or "". */
export const unreadList = (needs) => unreadWords(needs.owed) || (asking(needs) ? PART.questions : "");

function seen(storage) {
  try { return JSON.parse(storage.getItem(SEEN)) ?? {}; } catch (_) { return {}; }
}
function save(storage, key, value) {
  try { storage.setItem(key, JSON.stringify(value)); } catch (_) { return false; }
  return true;
}

const markOf = (ask, now) => JSON.stringify([ask.text, ask.todo, ask.due, now - Date.parse(ask.due) >= DAY, ...(ask.mark ? [ask.mark] : [])]);

export function newAsks(asks, storage, now = Date.now()) {
  const past = seen(storage);
  return asks.filter((a) => a.now !== false && past[a.id] !== markOf(a, now));
}

/** What a page that is not the operator's has of this list. */
export const NOT_SHOWN = { asks: [], notReady: [], notes: [], owed: { state: "off" } };
const unreadNeeds = () => ({ asks: [], notReady: [], notes: [], owed: { state: "failed" } });

const AGAIN_MS = 2_000, TRIES = 20, READ_LIMIT_MS = 30_000;

const validNeeds = (v) => !!v && [v.asks, v.notReady, v.notes].every(Array.isArray) && typeof v.owed?.state === "string";

export async function loadNeeds(token, onPartial) {
  let good = null;
  for (let i = 0; ; i++) {
    let got;
    try {
      const r = await fetch("/api/status?part=needs", { headers: { "X-Himmel-Token": token }, cache: "no-store", signal: AbortSignal.timeout(READ_LIMIT_MS) });
      if (!r.ok) break;
      got = await r.json();
    } catch (_) { break; }
    if (got?.userView) return NOT_SHOWN;
    if (!validNeeds(got)) break;
    good = { asks: got.asks, notReady: got.notReady, notes: got.notes, owed: got.owed };
    if (!asking(good) || i === TRIES) break;
    onPartial?.(good);
    await new Promise((done) => setTimeout(done, AGAIN_MS)); // t13b-ok: at most TRIES waits of one read
  }
  return good ?? unreadNeeds();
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
const healthLink = (href) => {
  const a = make("a", "", "See Fleet health");
  a.href = href;
  return a;
};
const panel = (label, ...kids) => {
  const el = make("div", "w21-panel");
  el.setAttribute("role", "group");
  el.setAttribute("aria-label", label);
  el.append(...kids);
  return el;
};

/** null needs = the browser has no answer yet. */
export function bellPanel(needs, storage, onChange, clock = () => Date.now()) {
  const body = panel("Notifications");
  function draw(saved = true) {
    const now = clock(), rows = make("ul"), fresh = needs ? newAsks(needs.asks, storage, now) : [], state = needs?.owed.state, say = [];
    for (const a of fresh) {
      const li = make("li", "w21-note"), words = make("div");
      li.dataset.tone = "warn";
      li.dataset.ask = a.id;
      words.append(make("span", "", a.text), make("small", "", [dueWords(a.due, now), a.key].filter(Boolean).join(" · ")));
      const mark = btn("w21-btn", "Mark as seen", () => {
        draw(save(storage, SEEN, { ...seen(storage), [a.id]: markOf(a, clock()) }));
        onChange?.(a.id);
      });
      mark.dataset.seen = a.id;
      li.append(words, mark);
      rows.append(li);
    }
    const unread = needs ? unreadWords(needs.owed) : "";
    if (!needs) say.push("Reading…");
    else if (unread) say.push(`${unread} `);
    else if (asking(needs)) say.push(PART.questions);
    else if (!fresh.length) say.push("Nothing new for you.");
    const words = say.map((t) => make("p", "", t));
    if (unread) words[0].append(healthLink("/#/status?view=breakdown&health=1"));
    if (!saved) words.push(make("p", "", UNSAVED));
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
  if (!needs || needs.owed.state === "failed" || asking(needs) || !needs.asks.length) return "";
  if (needs.asks.some((a) => a.part)) {
    const now = needs.asks.filter((a) => a.now).length, later = needs.asks.length - now;
    if (!now && needs.owed.outsideMissing) return "";
    return `${now ? `${counted(now, "thing", "things")} you can do now` : "Nothing to do now"}${later ? `, ${later} for later` : ""}.`;
  }
  const n = needs.asks.length;
  return `${counted(n, "thing", "things")} only you can do. ${n === 1 ? "It is ready." : "Each one is ready."}`;
}

const HIDDEN = /(?![\n\t ])[\p{C}\p{Z}\p{Default_Ignorable_Code_Point}]/gu, MASKED = "\u2039redacted\u203a";
/** Only a whole line that shows every character it has can be copied. */
function uncopied(command, why) {
  const line = make("div"), shown = command.replace(HIDDEN, (c) => `<U+${c.codePointAt(0).toString(16).toUpperCase().padStart(4, "0")}>`);
  line.dataset.command = "1";
  line.append(make("code", "", shown));
  return [line, make("p", "", why)];
}
function commandLine(command) {
  const line = make("div"), copy = btn("w21-btn", "Copy", async () => {
    try { await navigator.clipboard.writeText(command); copy.textContent = "Copied"; } catch (_) { copy.textContent = "Not copied: mark the line and copy it"; }
  });
  line.dataset.command = "1";
  copy.setAttribute("aria-label", `Copy: ${command}`);
  line.append(make("code", "", command), copy);
  return line;
}
/** What stands between backticks in the text is a line to run; \u2424 is a line break. */
function stepCard(ask, owed) {
  const card = make("article");
  card.dataset.ask = ask.id;
  if (owed.state === "failed") card.dataset.old = "1";
  card.append(make("h3", "", `${ask.no}. ${ask.text}`));
  if (ask.todo.includes("``")) {
    card.append(...uncopied(ask.todo.replaceAll("\u2424", "\n"), "This line is written with double backticks, so no part of it can be copied here. The whole line is in your own list."));
    return card;
  }
  ask.todo.split("`").forEach((words, i, all) => {
    if (i % 2) {
      const command = words.replaceAll("\u2424", "\n");
      if (i === all.length - 1) return card.append(...uncopied(command, "The end of this line is missing here, so do not run it. The whole line is in your own list."));
      if (command.includes(MASKED)) return card.append(...uncopied(command, "A secret is hidden in this line, so do not run it as it is. The whole line is in your own list."));
      if (command.search(HIDDEN) >= 0) return card.append(...uncopied(command, "This line has hidden characters, shown here by their codes, so do not run it as it is."));
      return card.append(commandLine(command));
    }
    for (const line of words.split("\u2424")) {
      const text = line.replace(/^[\s,.;:]+/, "").trim();
      if (text) card.append(make("p", "", text.charAt(0).toUpperCase() + text.slice(1)));
    }
  });
  return card;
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
  const { asks, owed } = needs, unread = unreadWords(owed);
  if (unread) say(`${unread} `).append(healthLink("#/status?view=breakdown&health=1"));
  else if (asking(needs)) say(PART.questions);
  else if (!asks.length) say("Nothing needs you.");
  let part = "";
  for (const ask of asks) {
    if (ask.part) {
      if (ask.part !== part) el.append(make("h2", "", ask.part));
      part = ask.part;
      el.append(stepCard(ask, owed));
      continue;
    }
    const card = make("article"), todo = make("div"), foot = make("p");
    card.dataset.ask = ask.id;
    if (owed.state === "failed") card.dataset.old = "1";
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
  "not on the list": "It is not on the operator\u2019s own list yet.",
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

/** alerts: [id, one line, the rows behind it] of what the chief has. */
export function fleetHealth(needs, rented = null, alerts = []) {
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
  for (const [id, text, behind] of alerts) {
    const list = make("details"), ul = make("ul");
    ul.append(...behind);
    list.append(make("summary", "", "Show them"), ul);
    line(id, "warn", text, [list]);
  }
  if (notReady.length) {
    const why = new Map();
    for (const item of notReady) {
      const words = Object.hasOwn(WHY_NOT, item.reason) ? WHY_NOT[item.reason] : item.reason;
      why.set(words, [...(why.get(words) ?? []), item.key ?? item.text]);
    }
    line("not-ready", "info", notReady.length === 1 ? "1 item is marked for you, but is not ready" : `${notReady.length} items are marked for you, but are not ready`,
      [...why].flatMap(([words, refs], i) => [...(i ? [" "] : []), ...refList(refs), `. ${words}`]));
  }
  const why = owed.state === "failed" && owed.reason ? `${UNREAD.slice(0, -1)}: ${owed.reason.replace(/[.\s]+$/, "")}.` : unreadWords(owed);
  if (why) line("unread", "warn", why, []);
  const n = rows.children.length;
  const reading = owed.reading ?? [];
  summary.append(make("b", "", "Fleet health"), " ", make("span", "", reading.length ? reading.map((p) => PART[p]).join(" ") : n ? `${counted(n, "thing", "things")} for the chief. You need to do nothing here.` : rented?.early || "nothing to look at."));
  if (n && rented?.early) summary.append(" ", make("span", "", rented.early));
  if (owed.state === "failed" || owed.outsideMissing) summary.append(" ", make("span", "", "The list may be incomplete."));
  box.append(summary, rows, ...(rented?.rows ?? []));
  return box;
}
