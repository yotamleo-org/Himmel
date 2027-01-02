// settings.js: the settings as the page holds them until Save, and the one way every setup page saves them.
// The page knows no single setting: names, words and choices come from the server, which reads `himmelctl config list`.
const isForm = (row) => row?.page.input === "lines";
const formLabel = (row, value) => (row.page.blocked ? "Not available" : value !== null && value !== row.page.default ? "Your own" : row.page.from ?? "Himmel's own");
export const labelOf = (row, value) => isForm(row) ? formLabel(row, value) : (row.page.options || []).find((o) => o.value === value)?.label ?? value ?? "Not set";
/** What holds now: the saved value, else the default. */
export const holds = (row) => row.choice ?? row.page.default ?? null;
export const AS_ALL = "As for all projects";
/** A project has its own value for this one. */
export const isOwn = (row) => row.layer === "project.conf";

/** One person has an own value in this project. It comes before the project's, so the page shows it and does not change it. */
const isPersons = (row) => row.layer === "project.conf.local";

const waiting = (changes, project, path) => changes.find((c) => c.project === project && c.path === path);

/** What a row shows with the changes that wait: its value, the value for all projects, and whether the project has its own. project null: all projects. */
export function shown(row, project, changes) {
  const all = waiting(changes, null, row.path);
  const common = all ? all.value ?? row.page.default ?? null : project === null || row.common === undefined ? holds(row) : row.common ?? row.page.default ?? null;
  if (project === null) return { value: common, common, own: false };
  if (isPersons(row)) return { value: holds(row), common, own: true, person: true };
  const one = waiting(changes, project, row.path), own = one ? one.value !== null : isOwn(row);
  return { value: own ? (one ? one.value : holds(row)) : common, common, own };
}

/** The changes after one more choice. A choice that brings back what is saved leaves no change; in a project, null and the value of all projects mean "as for all projects". */
export function choose(changes, row, project, value, title) {
  const rest = changes.filter((c) => c.project !== project || c.path !== row.path), now = shown(row, project, rest);
  const next = project !== null && value === now.common ? null : value, was = project === null ? holds(row) : isOwn(row) ? row.choice : null;
  if (next === was || (next === null && project === null && row.choice === null)) return rest;
  const say = (v) => (v === null && project !== null ? AS_ALL : labelOf(row, v ?? row.page.default));
  const ask = (row.page.options || []).find((o) => o.value === next)?.ask;
  return [...rest, { project, path: row.path, item: row.page.item, title, value: next, back: project === null ? row.choice : was, from: say(was), to: isForm(row) && say(was) === say(next) ? "Changed" : say(next), ...(ask ? { ask } : {}) }];
}

/** What the text in the field of a form means: empty or Himmel's own text takes the user's form away. */
export function typedForm(row, text) {
  const form = text.trim();
  return !form || form === row.page.default ? null : form === row.choice ? form : text;
}

/** An old value of the history as a change that waits for Save. view: the project that is shown, which is what the row speaks of; what holds now in another one is not known. */
export function putBack(changes, line, row, view) {
  const project = line.projectName ?? null, none = project === null ? "Himmel's default" : AS_ALL;
  const value = isForm(row) ? line.from : line.fromLabel ? row?.page.options?.find((o) => o.label === line.fromLabel)?.value : null;
  const now = row && shown(row, view, []), from = now && (project === null ? labelOf(row, now.common) : project !== view ? undefined : now.own ? labelOf(row, now.value) : AS_ALL);
  return [...changes.filter((c) => c.id !== line.id && (c.project !== project || c.path !== line.path)),
    { id: line.id, project, ...(line.layer === "project-local" ? { person: true } : {}), path: line.path, item: line.item, title: line.item ?? line.title ?? line.path, value: value ?? null, from, to: line.fromLabel ?? line.from ?? none }];
}

/** What brings the rows back to how they stood before, also one that changed along with a saved one. A value that came from elsewhere is not written down again. */
export function undoOf(before, after, results) {
  const undo = {}, saved = results.filter((r) => r.ok).map((r) => r.path);
  const written = after.filter((r) => saved.includes(r.path)).map((r) => r.layer);
  for (const was of before) {
    const now = after.find((r) => r.path === was.path);
    if (!now || (!saved.includes(was.path) && now.choice === was.choice && now.layer === was.layer)) continue;
    undo[was.path] = was.choice !== null && (now.choice === null || was.layer === now.layer || written.includes(was.layer)) ? was.choice : null;
  }
  return undo;
}

const isOf = (r) => (c) => (c.id ? r.path === c.id : r.path === c.path && r.project === c.project);

/** Saves the changes and answers in the sight of one project, or of all (null): {model, left, undo, error}. left: what was not saved; undo: changes that bring the old values back. */
export async function saveChanges(post, model, changes) {
  const { ok, j } = await post("/api/settings", { project: model.project ?? "*", changes: changes.filter((c) => !c.id).map(({ project, path, value }) => ({ project, path, value })),
    putBack: changes.flatMap((c) => c.id ?? []), yes: changes.filter((c) => c.ask).map((c) => c.path) });
  if (!ok) return { model, left: changes, undo: null, error: j.error || "the settings could not be saved" };
  const done = changes.filter((c) => j.results.some((r) => r.ok && isOf(r)(c))), left = changes.filter((c) => !done.includes(c));
  const error = j.results.filter((r) => !r.ok).map((r) => r.error).join(" ");
  return { model: { ...model, ...j }, left, undo: done.length && !done.some((c) => c.id) ? undoneBy(model, j, done) : null, error };
}

/** The changes that take a Save back. In the project one looks at, also what changed along with a saved value. */
function undoneBy(model, after, done) {
  const here = done.filter((c) => c.project === model.project), elsewhere = new Set(done.filter((c) => c.project !== model.project).map((c) => c.path));
  const along = undoOf(model.rows.filter((r) => !elsewhere.has(r.path)), after.rows, here.map((c) => ({ path: c.path, ok: true })));
  const back = new Map(done.map((c) => [`${c.project ?? ""}|${c.path}`, { project: c.project, path: c.path, value: c.back }]));
  for (const [path, value] of Object.entries(along)) back.set(`${model.project ?? ""}|${path}`, { project: model.project, path, value });
  return [...back.values()];
}

/** Puts one key into the keyring. The answer carries its state, never the key. */
export async function saveKey(post, name, value) {
  const { ok, j } = await post("/api/setup/secret", { name, op: "set", value });
  return ok ? { ok: true, status: j.status } : { ok: false, error: j.error || "the key could not be saved" };
}

const pause = (ms) => new Promise((done) => setTimeout(done, ms));

/** What a step would change: {previewId, plan}, or {error}. */
export async function previewStep(post, project, step, args = {}) {
  const { ok, j } = await post("/api/step/preview", { project, step, args });
  return ok ? j : { error: j.error || "the preview did not come" };
}

/** Runs a previewed step to its end. `onLines` gets its last lines while it runs. Ends with {ok, result, error}. */
export async function runStep(post, get, project, previewId, onLines = () => {}, every = 700) {
  const begun = await post("/api/step/run", { project, previewId });
  if (!begun.ok) return { ok: false, result: null, error: begun.j.error || "the step did not start" };
  for (;;) {
    const { ok, j } = await get(`/api/step?run=${begun.j.runId}`);
    if (!ok) return { ok: false, result: null, error: j.error || "the step gives no answer" };
    if (j.state !== "running") return { ok: j.state === "done", result: j.result, error: j.error };
    onLines(j.lines);
    await pause(every);
  }
}
