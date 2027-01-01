// How long the plans for rented test machines last: one line for each service under Fleet health.
import { make } from "./status.js";

const AGAIN_MS = 600_000, RETRY_MS = 60_000, READ_LIMIT_MS = 150_000;
const dayWords = (day) => new Date(`${day}T00:00:00Z`).toLocaleDateString("en-GB", { day: "numeric", month: "long", timeZone: "UTC" });
const daysWords = (n) => `${n} ${n === 1 ? "day" : "days"}`;
const whole = (n) => Math.floor(n).toLocaleString("en-US");
const dollars = (n) => `$${n.toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const leftWords = (m) => (m.unit === "dollars" ? `${dollars(m.left)} of ${dollars(m.total)} left` : `${whole(m.left)} of ${whole(m.total)} hours left`);

function lastsWords(m) {
  const renews = dayWords(m.renews);
  if (m.left <= 0) return `Used up. Renews ${renews}.`;
  if (!m.lasts) return `No pace yet: fewer than 3 days counted. Renews ${renews}.`;
  const pace = `at the pace since ${dayWords(m.since)}`;
  return m.early > 0 ? `Lasts until ${dayWords(m.lasts)} ${pace}, ${daysWords(m.early)} before it renews on ${renews}.` : `Lasts past the renewal on ${renews} ${pace}.`;
}

function rowOf(m) {
  const li = make("li", "w21-note"), words = make("div");
  li.dataset.machine = m.name;
  words.append(make("span", "", m.read ? `${m.name}: ${leftWords(m)}` : `${m.name}: what is left cannot be read just now`));
  if (m.read) words.append(make("small", "", lastsWords(m)));
  if (m.read && m.early > 0) li.dataset.tone = "warn";
  li.append(words);
  return li;
}

/** The heading with its lines, and the words of the closed line when a plan ends too soon. Null when no service is set up. */
export function machineLines({ listed, machines }) {
  if (listed && !machines.length) return null;
  const list = make("ul");
  list.append(...(listed ? machines.map(rowOf) : [make("li", "w21-note", "The list of rented machines cannot be read just now")]));
  const early = machines.filter((m) => m.read && m.early > 0).map((m) => `${m.name} ${m.left <= 0 ? "is used up" : "runs out"} ${daysWords(m.early)} before it renews.`);
  return { rows: [make("h3", "", "Rented machines"), list], early: early.join(" ") };
}

/** Reads the figures at most every ten minutes and calls changed only when they differ. */
export function machineFigures(token, changed) {
  let next = 0, asked = null, text = "", figures = null;
  return {
    lines: () => figures && machineLines(figures),
    async read() {
      if (asked === token() && Date.now() < next) return;
      asked = token();
      next = Date.now() + AGAIN_MS;
      let got = "";
      try {
        const r = await fetch("/api/machines", { headers: { "X-Himmel-Token": asked }, cache: "no-store", signal: AbortSignal.timeout(READ_LIMIT_MS) });
        if (r.ok) got = await r.text();
      } catch (_) { got = ""; }
      if (!got) next = Date.now() + RETRY_MS;
      if (!got || got === text) return;
      figures = JSON.parse(got);
      text = got;
      changed();
    },
  };
}
