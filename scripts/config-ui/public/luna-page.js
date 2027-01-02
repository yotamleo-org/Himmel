// luna-page.js: the group Luna at work. It keeps what is picked for each project until Save, which runs `himmelctl vault` in that project.
import { lunaArgs, lunaChoice, lunaForAll, lunaInput, lunaItems, lunaPower, lunaUnread, lunaWaits } from "./luna.js";
import { previewStep, runStep } from "./settings.js";

const RUNS_EVERY_MS = 700;

/** get and post answer {ok, j}; paint() draws the page again; address(id, project) is where a thing stands. */
export function lunaPage({ get, post, paint, address, every = RUNS_EVERY_MS }) {
  const held = new Map();
  let project = null, projects = [], asked = 0, gone = null;
  const is = () => held.get(project);
  const waits = (name) => { const h = held.get(name), one = h?.data && lunaWaits(h.data, h.c); return one ? { ...one, project: name } : null; };
  const begun = (name) => { const h = held.get(name); return Boolean(h?.data) && JSON.stringify(h.c) !== JSON.stringify(lunaChoice(h.data)); };
  const waiting = () => [...held.keys()].filter(waits);

  async function read(name, at) {
    const { ok, j } = await get(`/api/vault?${new URLSearchParams({ project: name, ...(at ? { at } : {}) })}`);
    return ok ? j : { error: j.error || "The vaults on this computer could not be read." };
  }
  const keep = (name, data) => held.set(name, data.error ? { error: data.error } : { data, c: lunaChoice(data) });
  const put = (more) => { Object.assign(is().c, more); paint(); };

  async function take(folder) {
    const name = project, mine = ++asked, found = await read(name, folder), h = held.get(name);
    if (mine !== asked || !h?.data) return;
    const typed = folder.replace(/^~(?=\/)/, found.home).replace(/(.)\/+$/, "$1");
    const at = found.error ? null : found.vaults.find((v) => v.path === folder || v.path === typed);
    if (!found.error) h.data = found;
    h.c = at ? lunaInput({ luna: "place", value: at.path }, h.c) : { ...h.c, dir: folder, error: found.error ?? "This folder is a link. Type the folder it points to." };
    paint();
  }

  async function open(at) {
    const { ok, j } = await get(`/api/folders?at=${encodeURIComponent(at)}`);
    put(ok ? { pick: j, error: "" } : { error: j.error });
  }

  async function saveOne(name, h, onLine) {
    const step = h.c.on ? ["vault.connect", lunaArgs(h.data, h.c)] : ["vault.disconnect", {}];
    const plan = await previewStep(post, name, ...step);
    const done = plan.error ? { ok: false, error: plan.error } : await runStep(post, get, name, plan.previewId, (lines) => onLine(lines.at(-1)), every);
    let now = await read(name);
    if (!done.ok && h.c.place.startsWith("/") && !now.vaults?.some((v) => v.path === h.c.place)) now = await read(name, h.c.place);
    if (done.ok) keep(name, now);
    else if (!now.error) h.data = now;
    return done.ok ? null : `${name}: ${done.error}`;
  }

  const DO = { on: () => put({ on: true }), again: () => put({ again: true }), pick: () => (is().c.pick ? put({ pick: null }) : open("~")), at: open, take };
  return {
    async load(name, all) {
      project = name; projects = all;
      if (name === null || begun(name)) return;
      const mine = ++asked, data = await read(name);
      if (mine !== asked || begun(name)) return;
      keep(name, data);
      paint();
    },
    items() {
      if (project === null) return projects.length ? lunaForAll(projects, address) : [];
      const h = is();
      return !h ? [] : h.error ? lunaUnread(h.error) : lunaItems(h.data, h.c);
    },
    changes: () => waiting().map(waits),
    change(input) {
      const h = is();
      h.c = lunaInput({ luna: input.dataset.luna, value: input.value, checked: input.checked }, h.c);
      if (input.dataset.luna === "dir") void take(h.c.dir.trim());
    },
    flip: (name, on) => { is().c = lunaPower(is().c, name, on); },
    act(what) { const cut = what.indexOf("="); void (cut < 0 ? DO[what]() : DO[what.slice(0, cut)](what.slice(cut + 1))); },
    discard(only) {
      gone = waiting().filter((name) => only === undefined || only === name).map((name) => [name, held.get(name).c]);
      for (const [name] of gone) held.get(name).c = lunaChoice(held.get(name).data);
    },
    again() { for (const [name, c] of gone ?? []) held.get(name).c = c; },
    async save(onLine = () => {}) {
      const wrong = [];
      for (const name of waiting()) wrong.push(await saveOne(name, held.get(name), onLine));
      return wrong.filter(Boolean).join(" ");
    },
  };
}
