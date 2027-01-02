// The Alerts block of Now: every cause that needs the operator once, with how often and since when. The ones that ended within a day are folded.
// What the chief has is one line for each kind in Fleet health, with its list behind it.
import { fmt, make } from "./status.js";
import { ageWords, block, more } from "./status-now.js";

let unfolded = false;
const day = (at) => new Date(at).toLocaleDateString("en-GB", { day: "numeric", month: "long" });
const capital = (s) => s.charAt(0).toUpperCase() + s.slice(1);

function rowOf(a, now) {
  const li = make("li"), words = make("div"), side = make("span", a.over || a.who !== "you" ? "" : "w21-warn");
  li.dataset.alert = a.id;
  const often = `${fmt(a.count)} ${a.count === 1 ? "time" : "times"} since ${day(a.first)}`;
  words.append(make("b", "", capital(a.text)), make("small", "", `${a.over ? "" : a.who === "you" ? "Needs you · " : "The chief has it · "}${a.worker} · ${often}`),
    ...more({ id: a.id, said: [a.why && `Cause: ${a.why}`, a.todo && `Do: ${a.todo}`, a.log && `Log: ${a.log}`] }));
  const at = Date.parse(a.over || a.since);
  side.append(make("span", "", a.over ? "over" : "open"), make("small", "", Number.isFinite(at) ? (a.over ? `ended ${ageWords(now - at)} ago` : `for ${ageWords(now - at)}`) : ""));
  li.append(words, side);
  return li;
}

const forChief = (a) => a.who !== "you";
/** What the chief has, for Fleet health: [id, one line, the rows behind it]. */
export function chiefAlerts(alerts, now) {
  const open = (alerts ?? []).filter((a) => !a.over && forChief(a)), doctor = open.filter((a) => a.worker === "himmel-doctor"), others = open.filter((a) => a.worker !== "himmel-doctor");
  return [["doctor", doctor, doctor.length === 1 ? "finding of the doctor" : "findings of the doctor"], ["alerts", others, others.length === 1 ? "alert of another check" : "alerts of other checks"]]
    .filter(([, of]) => of.length).map(([id, of, name]) => [id, `${fmt(of.length)} ${name}`, of.map((a) => rowOf(a, now))]);
}

/** `mine`: this reader has Fleet health, so only what needs them stands here. */
export function alertBlock(alerts, ui, go, now, mine = false) {
  if (mine) alerts = alerts.filter((a) => !forChief(a));
  const open = alerts.filter((a) => !a.over), over = alerts.filter((a) => a.over);
  const you = open.filter((a) => a.who === "you").length;
  const box = block({ id: "alerts", title: "Alerts", count: open.length, lead: !open.length ? "Nothing is open." : you ? `${fmt(you)} of them ${you === 1 ? "needs" : "need"} you.` : "None of them needs you.",
    written: [], rows: open.map((a) => rowOf(a, now)), all: ui.all, go });
  if (over.length) {
    const b = make("details", "w21-over"), ul = make("ul");
    ul.append(...over.map((a) => rowOf(a, now)));
    b.open = unfolded;
    b.ontoggle = () => { unfolded = b.open; };
    b.append(make("summary", "", `Over within the last day: ${fmt(over.length)}`), ul);
    box.append(b);
  }
  return box;
}
