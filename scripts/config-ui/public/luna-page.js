import { lunaArgs, lunaChoice, lunaGroup, lunaInput, lunaPower, unread } from "./luna.js";
import { previewStep, runStep } from "./settings.js";

const RUNS_EVERY_MS = 700;

export function lunaPage({ get, post, paint, every = RUNS_EVERY_MS }) {
  let project = null, data = null, c = null, status = {}, asked = 0;

  async function read(at) {
    const mine = ++asked;
    const query = new URLSearchParams({ ...(project ? { project } : {}), ...(at ? { at } : {}) });
    const { ok, j } = await get(`/api/vault?${query}`);
    if (mine !== asked) return null;
    return ok ? j : { error: j.error || "The vaults on this computer could not be read." };
  }

  async function load(name) {
    if (name !== project) data = c = null;
    project = name;
    const found = await read();
    if (!found) return;
    data = found;
    if (!found.error) { c = lunaChoice(found); status = {}; }
    paint();
  }

  async function take(folder) {
    const found = await read(folder);
    if (!found) return;
    if (found.error) c = { ...c, dir: folder, error: found.error };
    else {
      data = found;
      const at = found.vaults.find((v) => v.path === folder) ?? found.vaults.find((v) => v.path === folder.replace(/^~(?=\/)/, found.home).replace(/(.)\/+$/, "$1"));
      c = at ? lunaInput({ name: "luna-place", value: at.path }, c) : { ...c, dir: folder, error: "This folder is a link. Type the folder it points to." };
    }
    paint();
  }

  async function open(at) {
    const { ok, j } = await get(`/api/folders?at=${encodeURIComponent(at)}`);
    c = ok ? { ...c, pick: j, error: "" } : { ...c, error: j.error };
    paint();
  }

  async function save() {
    const step = c.place === "none" ? ["vault.disconnect", {}] : ["vault.connect", lunaArgs(data, c)];
    status = { state: "saving" };
    paint();
    const plan = await previewStep(post, project, ...step);
    const done = plan.error ? { ok: false, error: plan.error } : await runStep(post, get, project, plan.previewId, (lines) => { status = { state: "saving", text: lines.at(-1) }; paint(); }, every);
    const now = await read();
    if (now && !now.error) data = now;
    if (done.ok) c = lunaChoice(data);
    status = done.ok ? { state: "saved" } : { state: "failed", text: done.error };
    paint();
  }

  return {
    load,
    visit: (name) => (c && name === project ? undefined : load(name)),
    group: () => (c ? lunaGroup(data, c, status) : data ? unread(data.error) : null),
    change(input) {
      const next = c && status.state !== "saving" ? lunaInput(input, c) : null;
      if (!next) return false;
      c = next;
      status = {};
      if (input.id === "luna-dir") void take(c.dir.trim());
      else paint();
      const { id, name, value } = input;
      document.querySelector(id ? `#${id}` : `input[name="${name}"][value="${CSS.escape(value)}"]`)?.focus({ preventScroll: true });
      return true;
    },
    flip(id, value) {
      const next = c && status.state !== "saving" ? lunaPower(data, c, id, value === "on") : null;
      if (next) { c = next; status = {}; paint(); }
      return Boolean(next);
    },
    click(button, section) {
      const { luna, lunaAt, lunaDir, power } = button.dataset;
      if (power && this.flip(section ?? "luna", power)) { document.querySelector(`[data-power="${power}"]`)?.focus(); return true; }
      if (!c || status.state === "saving" || !(luna || lunaAt || lunaDir)) return false;
      if (luna === "save") void save();
      else if (luna === "discard") { c = lunaChoice(data); status = {}; paint(); }
      else if (luna === "pick" && c.pick) { c = { ...c, pick: null }; paint(); }
      else if (lunaDir) void take(lunaDir);
      else void open(lunaAt ?? "~");
      return true;
    },
  };
}
