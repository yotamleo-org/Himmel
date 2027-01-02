// Follow a real change: which one is picked, where it stands now, what it went through, and what comes next.
import { collectOpenPrs, make, plainTitle, prBucket } from "./status.js";
import { tint } from "./status-live.js";
import { STEPS } from "./status-flow-list.js";

const AGAIN_MS = 60_000, READ_LIMIT_MS = 30_000, MERGED = 5;
const WORKER = { stuck: true, at: "checks" };
/** Where a pull request stands by the group it is counted in, so the bar and the numbers of the chart never differ. */
const PLACES = {
  upload: { at: "upload", say: "Uploaded. Its checks have not begun, or it is a draft.", next: "The checks, once the worker says it is ready." },
  checks: { at: "checks", say: "The checks run.", next: "Green checks, then it is handed in." },
  "red-check": { ...WORKER, say: "Stuck. A check is red, the worker has to repair it.", next: "A repair, then the checks again." },
  conflict: { ...WORKER, say: "Stuck. Main changed the same lines, the worker has to join both.", next: "The worker joins both, then the checks again." },
  operator: { at: "checks", stuck: true, say: "Waits for your approval.", next: "Your approval, then the check runs again." },
  hold: { at: "merge", stuck: true, say: "On hold.", next: "When it is free again, it goes on." },
  passed: { at: "merge", say: "Green, not handed in yet.", next: "The chief hands it in." },
  queue: { at: "merge", say: "Handed in. It goes in by itself.", next: "On main, as soon as nothing speaks against it." },
  merged: { at: "full", say: "On main.", next: "The full test runs over it, then the next update brings it." },
};
const WENT = { "red-check": "red", conflict: "clash", operator: "approval" };

/** The changes one can pick: the newest on main, then every open one. */
export function choices(model) {
  const repo = model.prBase?.split("/").slice(-2).join("/") ?? "";
  const merged = [...(model.work?.merged ?? [])].sort((a, b) => b.number - a.number).slice(0, MERGED).map((p) => ({ ref: `${repo}#${p.number}`, number: p.number, title: p.title, place: "merged" }));
  const open = (collectOpenPrs(model) ?? []).filter((p) => p.number && PLACES[prBucket(p)]).sort((a, b) => b.number - a.number).map((p) => ({ ref: `${p.repo}#${p.number}`, number: p.number, title: p.title ?? "", place: prBucket(p), ci: p.ci }));
  return { merged, open };
}

/** The picked change as the charts need it, or null. */
export function followed(model, ref, read) {
  const { merged, open } = choices(model), pick = [...merged, ...open].find((c) => c.ref === ref);
  if (!pick) return null;
  const events = read?.events ?? null, went = new Set((events ?? []).map((e) => e.went).filter(Boolean));
  if (WENT[pick.place]) went.add(WENT[pick.place]);
  const unseen = [...(events?.some((e) => e.step === "read") ? [] : ["read"]), ...(pick.place !== "merged" && pick.ci !== "green" ? ["checks"] : [])];
  return { ...pick, ...PLACES[pick.place], stuck: !!PLACES[pick.place].stuck, went: [...went], unseen, events, read };
}

const clock = (iso) => {
  const d = new Date(iso), time = d.toTimeString().slice(0, 5);
  return d.toDateString() === new Date().toDateString() ? time : `${d.toLocaleDateString("en-GB", { day: "numeric", month: "short" })}, ${time}`;
};
const optionOf = (c) => {
  const o = make("option", "", `${plainTitle(c.title) || "Pull request"} (#${c.number})`);
  o.value = c.ref;
  return o;
};

export function followBar(model, change, go) {
  const bar = make("div", "w21-way-follow"), label = make("label", "", "Follow a real change "), select = make("select", "w21-pick"), none = make("option", "", "None"), all = choices(model);
  none.value = "";
  select.append(none);
  for (const [name, list] of [["Newest on main", all.merged], ["Open", all.open]]) {
    if (!list.length) continue;
    const group = make("optgroup");
    group.setAttribute("label", name);
    group.append(...list.map(optionOf));
    select.append(group);
  }
  select.value = change?.ref ?? "";
  select.onchange = () => go({ wf: select.value });
  label.append(select);
  bar.append(label);
  if (!change) return bar;
  const list = make("ol");
  const item = (when, text, step, bad) => {
    const li = tint(make("li"), STEPS.find((s) => s.id === step).c);
    if (bad) li.dataset.bad = "1";
    li.append(make("small", "", when), text);
    return li;
  };
  list.append(...(change.events ?? []).map((e) => item(clock(e.at), e.text, e.step, e.bad)));
  const next = item("next", change.next, change.at);
  next.dataset.next = "1";
  list.append(next);
  bar.append(make("p", "", change.say));
  if (!change.events) bar.append(make("span", "", change.read ? "What it went through could not be read here." : "Reading what it went through…"));
  bar.append(list);
  return bar;
}

/** Reads the way of the picked change, at most once a minute, and calls changed only when it differs. */
export function followReader(token, changed) {
  let ref = "", next = 0, got = null, turn = 0;
  const read = async (mine) => {
    const answer = await fetch(`/api/status?${new URLSearchParams({ part: "follow", pr: ref })}`, { headers: { "X-Himmel-Token": token() }, cache: "no-store", signal: AbortSignal.timeout(READ_LIMIT_MS) })
      .then((r) => (r.ok ? r.json() : { events: null })).catch(() => ({ events: null }));
    if (mine !== turn || JSON.stringify(answer) === JSON.stringify(got)) return;
    got = answer;
    changed();
  };
  return (wanted) => {
    if (wanted !== ref) [ref, next, got, turn] = [wanted, 0, null, turn + 1];
    if (ref && Date.now() >= next) {
      next = Date.now() + AGAIN_MS;
      turn += 1;
      read(turn);
    }
    return got;
  };
}
