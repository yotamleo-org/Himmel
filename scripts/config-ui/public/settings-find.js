// settings-find.js: one search over all setup pages. What can be found is read from the pages as they are drawn, so a new setting needs no entry here.
// A page's other names stand with the page, in settings-faces.js (also, near).
import { esc } from "./render.js";

/** What counts as one thing on a page. */
const ITEMS = ".ask, .opt, .field, .select > button, .facts dt, .hist li";
const SAME_MEANING = [
  ["key keys password sign", "login log signin account token secret credential api auth"],
  ["review reviewer reviews reviewers", "reviewer critic judge second opinion"],
  ["ticket tickets issues", "issue issues task tasks tracker board"],
  ["commit commits title titles", "git message conventional changelog"],
  ["vault luna notes note", "obsidian wiki memory notebook markdown"],
  ["clip clips link links", "bookmark article webpage"],
  ["telegram bot chat", "messenger message"],
  ["history", "undo log audit revert"],
  ["pull request requests", "pr prs merge mr"],
];
const plainly = (s) => String(s ?? "").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
const wordsOf = (s) => plainly(s).match(/[\p{L}\p{N}]+/gu) ?? [];
const said = (el) => el?.textContent.replace(/\s+/g, " ").trim() ?? "";

/** How many letters are wrong, missing, too many or swapped; 9 when that is more than one may mistype. */
export function slips(a, b) {
  const most = a.length < 4 ? 0 : a.length < 8 ? 1 : 2;
  if (!most || Math.abs(a.length - b.length) > most) return 9;
  const d = Array.from({ length: a.length + 1 }, (_, i) => [i, ...Array(b.length).fill(0)]);
  for (let j = 1; j <= b.length; j++) d[0][j] = j;
  for (let i = 1; i <= a.length; i++) for (let j = 1; j <= b.length; j++) {
    d[i][j] = Math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
    if (i > 1 && j > 1 && a[i - 1] === b[j - 2] && a[i - 2] === b[j - 1]) d[i][j] = Math.min(d[i][j], d[i - 2][j - 2] + 1);
  }
  const n = d[a.length][b.length];
  return n <= most ? n : 9;
}

const READ = [
  [".ask", (el) => ({ title: said(el.querySelector("h3")), help: said(el.querySelector(":scope > header + p")), value: said(el.querySelector("input:checked ~ b")), name: el.dataset.name })],
  [".opt", (el) => ({ title: said(el.querySelector("b")), help: said(el.querySelector("small")), value: el.querySelector("input:checked") ? "Chosen" : "" })],
  [".field", (el) => ({ title: said(el.querySelector("label, b")), help: said(el.querySelector("small")), value: el.querySelector("input[type=text], textarea")?.value ?? "", name: el.dataset.name })],
  [".select > button", (el) => ({ title: el.getAttribute("aria-label")?.split(":")[0], value: said(el.querySelector("span")) })],
  ["dt", (el) => ({ title: said(el), help: said(el.nextElementSibling) })],
  ["li", (el) => ({ title: said(el.querySelector("b")), help: said(el.querySelector(".turned")), value: said(el.querySelector("time")) })],
];
/** The things in the body of one page. A field for a password is never read. */
export function thingsIn(body) {
  return [...body.querySelectorAll(ITEMS)].flatMap((el, n) => {
    if (!el.matches(".ask") && el.querySelector("input[type=password]")) return [];
    const part = el.matches(".ask, .hist li") ? "" : said(el.closest(".ask")?.querySelector("h3")) || (el.closest(".facts") ? "What it takes" : "");
    const one = READ.find(([of]) => el.matches(of))[1](el);
    return one.title ? [{ n, part, ...one }] : [];
  });
}
/** One thing, ready to be searched. page: {id, name, group, also, near, href}. Without n: the page itself. */
export function indexed(page, thing) {
  const t = { n: -1, title: "", part: "", help: "", value: "", name: "", ...Object.fromEntries(Object.entries(thing).filter(([, v]) => v !== undefined)), page };
  return { ...t, words: { title: wordsOf(t.title), called: wordsOf(t.n < 0 ? page.also : ""), name: wordsOf(t.name), value: wordsOf(t.value), help: wordsOf(t.help), around: wordsOf(`${t.part} ${page.name} ${page.group}`) } };
}

const WORTH = { title: 10, called: 11, name: 7, value: 6, help: 4, around: 1 };
const LIKE = [
  [3, (word, w) => w === word],
  [2.5, (word, w) => w.startsWith(word)],
  [2, (word, w) => word.length > 2 && w.includes(word)],
  [1.2, (_, w, also) => also.includes(w)],
  [1, (word, w) => slips(word, w) < 9],
];
/** How well one word fits one thing: {points, hits}, hits being the words to mark. */
function fit(word, words) {
  const also = SAME_MEANING.flatMap(([is, ask]) => (ask.split(" ").some((a) => a === word || (word.length > 3 && a.startsWith(word))) ? is.split(" ") : []));
  let points = 0, hits = [];
  for (const [where, worth] of Object.entries(WORTH)) for (const w of words[where]) {
    const n = LIKE.findIndex(([, is]) => is(word, w, also)), now = n < 0 ? 0 : worth * LIKE[n][0];
    if (!now || now < points) continue;
    if (now > points) hits = [];
    points = now;
    hits.push(n < 3 ? word : w);
  }
  return { points, hits };
}
/** All words must fit, in any order, and at least one the thing itself, not only the page around it. */
export function findIn(things, question) {
  const ask = wordsOf(question);
  if (!ask.length) return [];
  return things.flatMap((t) => {
    const fits = ask.map((w) => fit(w, t.words));
    if (!fits.every((f) => f.points) || !fits.some((f) => f.points > 3)) return [];
    return [{ ...t, points: fits.reduce((n, f) => n + f.points, t.n < 0 ? 4 : 0), marks: [...new Set(fits.flatMap((f) => f.hits))] }];
  }).sort((a, b) => b.points - a.points);
}
/** The nearest things when nothing fits: pages of the same kind, one word alone, then what is spelled alike. */
export function nearest(things, question, most = 3) {
  const ask = wordsOf(question), pages = things.filter((t) => t.n < 0);
  const pairs = (s) => new Set([...s].slice(1).map((c, n) => s[n] + c)), mine = pairs(ask.join(""));
  const kin = pages.filter((t) => wordsOf(t.page.near).some((w) => ask.includes(w)));
  const some = ask.length > 1 ? ask.flatMap((w) => (w.length > 2 ? findIn(things, w).slice(0, 2) : [])) : [];
  const like = (t) => { const other = pairs(t.words.title.join("")); return 2 * [...mine].filter((x) => other.has(x)).length / (mine.size + other.size || 1); };
  const alike = pages.map((t) => [like(t), t]).filter(([n]) => n > 0.25).sort((a, b) => b[0] - a[0]).map(([, t]) => t);
  return [...new Set([...kin, ...some, ...alike].map((t) => things.find((x) => x.page.id === t.page.id && x.n === t.n)))].slice(0, most);
}

const LOOKED = { title: 40, name: 28, value: 24, help: 16 }, WHERE = Object.keys(LOOKED);
/** Looks for a regular expression. done gets {hits}, or {hits: [], odd: "wrong" | "long"}. Gives back a way to stop it. */
export function seek(things, pattern, done, most = 1_000) {
  try { new RegExp(pattern, "gi"); } catch { done({ hits: [], odd: "wrong" }); return () => {}; }
  const worker = new Worker("/settings-seek.js");
  let clock = 0;
  const stop = () => { clearTimeout(clock); worker.terminate(); };
  const fail = () => { stop(); done({ hits: [], odd: "long" }); };
  worker.onerror = fail;
  worker.onmessage = ({ data }) => {
    if (data === "ready") {
      clock = setTimeout(fail, most);
      worker.postMessage({ pattern, rows: things.map((t) => WHERE.map((w) => t[w])) });
      return;
    }
    stop();
    done({ hits: things.flatMap((t, k) => {
      const fits = Object.fromEntries(WHERE.map((w, n) => [w, data[k][n]])), points = WHERE.reduce((sum, w) => sum + (fits[w].length ? LOOKED[w] : 0), 0);
      return points ? [{ ...t, fits, points: points + (t.n < 0 ? 4 : 0) }] : [];
    }).sort((a, b) => b.points - a.points) });
  };
  return stop;
}

/** The search of the setup pages. things(): all that can be found now; paint() draws the page. */
export function newFind(things, paint) {
  let stop = null;
  const find = { q: "", on: false, pattern: false, hits: [], near: [], odd: "", far: false, busy: false, more: new Set() };
  const show = (found) => { stop = null; Object.assign(find, { near: [], odd: "", far: false, busy: false }, found); paint(); };
  const halt = () => { stop?.(); stop = null; find.busy = false; };
  /** Searches again, for the same words or for new ones. */
  find.ask = (q = find.q) => {
    halt();
    if (q !== find.q) find.more.clear();
    find.q = q;
    if (!(find.pattern ? q : wordsOf(q).length)) { show({ on: false, hits: [] }); return; }
    const all = things();
    if (find.pattern) {
      find.busy = true;
      const halted = seek(all, q, (found) => show({ on: true, ...found }));
      if (find.busy) stop = halted;
      return;
    }
    const hits = findIn(all, q), near = hits.length ? [] : nearest(all, q), far = !hits.length && !near.length;
    show({ on: true, hits, near: far ? all.filter((t) => t.n < 0) : near, far });
  };
  /** Away from the results. What was typed stays, until it is cleared. */
  find.close = (clear = false) => { halt(); find.on = false; if (clear) Object.assign(find, { q: "", pattern: false }); };
  find.cut = () => find.on && find.hits.length > 0;
  find.count = (id) => find.hits.filter((t) => t.page.id === id).length;
  find.at = (k) => (find.hits.length ? find.hits : find.near)[k];
  return find;
}

/** Where the words stand in a text, as [from, to]. */
function spots(text, marks = []) {
  const words = [...marks].sort((a, b) => b.length - a.length).map((w) => (w.length < 3 ? `(?<![\\p{L}\\p{N}])${w}` : w));
  return words.length ? [...text.matchAll(new RegExp(words.join("|"), "giu"))].map((m) => [m.index, m.index + m[0].length]) : [];
}
/** The text with these places marked; long: cut to about that many letters around the first one. */
export function marked(text, at, long = 0) {
  const k = (at[0]?.[0] ?? 0) - 40, from = long && text.length > long && k > 0 ? Math.min(text.indexOf(" ", k) + 1, at[0][0]) : 0;
  const to = long && text.length > from + long ? Math.max(text.lastIndexOf(" ", from + long), from + 1) : text.length;
  let out = from ? "… " : "", last = from;
  for (const [a, b] of at) {
    if (a >= to) break;
    out += `${esc(text.slice(last, a))}<mark>${esc(text.slice(a, Math.min(b, to)))}</mark>`;
    last = Math.min(b, to);
  }
  return `${out}${esc(text.slice(last, to))}${to < text.length ? " …" : ""}`;
}

const LOUPE = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="10.5" cy="10.5" r="6"/><path d="m15 15 5 5"/></svg>';
export const findField = (find) => `<div class="find">${LOUPE}<input class="input" type="search" id="find" aria-label="Search all settings" placeholder="Search" autocomplete="off" spellcheck="false" value="${esc(find.q)}"${find.pattern ? " data-pattern" : ""}><button type="button" id="find-pattern" class="pat" data-do="pattern" aria-pressed="${find.pattern}" aria-label="Search with a regular expression" title="Regular expression">.*</button>${find.q ? '<button type="button" data-do="unfind" aria-label="Clear the search">✕</button>' : "<kbd>/</kbd>"}</div>`;
export const findButton = `<button type="button" class="find-go" data-do="find" aria-label="Search all settings">${LOUPE}</button>`;

/** So many things of a page are shown at first. */
export const FIRST = 4;
function row(t, k, address, group = false) {
  const put = (where, long) => marked(t[where], t.fits?.[where] ?? spots(t[where], t.marks), long);
  const way = [group && t.page.group, t.page.name, t.part !== t.title && t.part].filter(Boolean);
  return `<li><a class="hit" href="${esc(t.page.href ?? address(t.page.id))}" data-hit="${k}"><span><b>${put("title")}</b>${t.help ? `<small>${put("help", 130)}</small>` : ""}</span><span class="way"><small>${way.map((w) => `<span>${marked(w, t.n < 0 ? [] : spots(w, t.marks))}</span>`).join("")}</small>${t.value ? `<em>${put("value", 80)}</em>` : ""}${t.name ? `<code>${put("name")}</code>` : ""}</span></a></li>`;
}
function nothing(find, address) {
  const q = `“${esc(find.q.trim())}”`;
  if (find.odd === "wrong") return ["Not a full pattern yet", "This regular expression is not finished or has a mistake in it.", ""];
  if (find.odd === "long") return ["This takes too long", "The search was stopped. Try a simpler regular expression.", ""];
  if (find.pattern) return ["Nothing found", `No setting fits the regular expression ${q}.`, ""];
  return ["Nothing found", `No setting is called ${q}. ${find.far ? "These are the pages:" : "This comes closest:"}`, `<ol class="rows">${find.near.map((t, k) => row(t, k, address, true)).join("")}</ol>`];
}
function byPage(find, address) {
  const pages = new Map(), n = find.hits.length;
  find.hits.forEach((t, k) => pages.set(t.page.id, [...(pages.get(t.page.id) ?? []), [t, k]]));
  const part = ([id, rows]) => {
    const { name, group } = rows[0][0].page, all = find.more.has(id);
    return `<section class="ask"><header><h3>${esc(name)}</h3><em class="whom">${esc(group)}</em></header><ol class="rows">${rows.slice(0, all ? rows.length : FIRST).map(([t, k]) => row(t, k, address)).join("")}</ol>${rows.length > FIRST && !all ? `<button class="btn" data-variant="link" type="button" data-do="more:${esc(id)}">${rows.length - FIRST} more on this page</button>` : ""}</section>`;
  };
  return [`Found for “${esc(find.q.trim())}”`, `${n} ${n === 1 ? "place" : "places"}.<span class="keys"> Enter opens the first one.</span>`, [...pages].map(part).join("")];
}
/** What was found, by page, the best page first. address(id): where a page is. */
export function findings(find, address) {
  const [title, lead, body] = find.hits.length ? byPage(find, address) : nothing(find, address);
  return `<div class="set-head"><h2 id="set-name" tabindex="-1">${title}</h2></div><p class="set-lead" role="status">${lead}</p><div class="set-wide finds">${body}</div>`;
}

/** The element of a found thing on the page that is open; the title for the page itself. */
export const placeOf = (t) => (t.n < 0 ? null : document.querySelectorAll(`.set :is(.set-main, .set-side, .set-wide) :is(${ITEMS})`)[t.n]) ?? document.querySelector(".set-head");
