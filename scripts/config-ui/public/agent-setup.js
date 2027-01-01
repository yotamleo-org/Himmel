import { esc } from "./render.js";

const VERDICT = {
  unapproved: ["unapproved", "not on scripts/lib/approved-user-scope.json"],
  approved: ["approved", "on scripts/lib/approved-user-scope.json, or an env key that list does not forbid"],
  "no-list": ["no list", "himmel has no approved list for this harness, so it only shows what is there"],
};
const mark = (v) => `<span class="mk ${esc(v)}" title="${esc((VERDICT[v] || [v, ""])[1])}">${esc((VERDICT[v] || [v])[0])}</span>`;
const ORDER = { unapproved: 0, "no-list": 1, approved: 2 };

const srcLine = (s) => `<li><span class="mk ${esc(s.state)}">${esc(s.state)}</span> ${esc(s.harness)} <code>${esc(s.path)}</code></li>`;

function table(harness, rows) {
  const sorted = [...rows].sort((a, b) => (ORDER[a.verdict] ?? 3) - (ORDER[b.verdict] ?? 3));
  const bad = rows.filter((r) => r.verdict === "unapproved").length;
  const body = sorted.map((r) =>
    `<tr data-verdict="${esc(r.verdict)}"><td>${esc(r.kind)}</td><td class="item"><code>${esc(r.item)}</code></td><td>${mark(r.verdict)}</td>` +
    `<td class="mute">${esc(r.fix)}</td><td class="mute">${esc(r.source)}</td></tr>`).join("");
  return `<section class="card"><div class="card-h"><h2>${esc(harness)}</h2><span class="sub">${rows.length} item${rows.length === 1 ? "" : "s"}${bad ? `, ${bad} unapproved` : ""}</span></div>` +
    `<div class="tw"><table class="tbl" aria-label="${esc(harness)} user-scope items"><thead><tr><th>kind</th><th>item</th><th>verdict</th><th class="hs">suggested fix</th><th class="hs">read from</th></tr></thead>` +
    `<tbody>${body}</tbody></table></div></section>`;
}

function boundaries(p) {
  if (p.inherited) return "Operator settings";
  const denied = (p.denied ?? []).filter((t) => !(p.readOnly && ["Write", "Edit", "NotebookEdit"].includes(t)));
  return [p.probeOnly && "Probe tools only", p.readOnly && "Read-only", p.gate && "Worker gates", p.chief && "Chief gates",
    p.vm && "VM launch", p.workflowsDisabled && "Workflows disabled",
    denied.length && `Tools denied: ${denied.join(", ")}`].filter(Boolean).join(", ") || "Standard";
}

function roleCatalog(catalog) {
  const heading = `<div class="card-h"><h2>Roles &amp; Profiles</h2></div>`;
  if (!catalog) return `<section class="card">${heading}<p class="sub">The role catalog is unavailable.</p></section>`;
  const { routes, profiles } = catalog;
  const roles = routes.map((r) =>
    `<tr><td>${esc(r.kind)} <span class="mute">${esc(r.rule)}</span></td><td>${esc(r.agent || "Dynamic")}</td>` +
    `<td>${esc(r.model || "Unavailable")}</td><td>${esc(r.effort || "Caller")}</td>` +
    `<td>${esc(r.profiles === null ? "Unrestricted" : r.profiles.join(", ") || "None listed")}</td><td>${esc(r.review || "—")}</td></tr>`).join("");
  const permissions = profiles.map((p) => {
    const listed = routes.filter((r) => r.profiles?.includes(p.name));
    const kinds = [...new Set(listed.map((r) => r.kind))];
    const defaults = [...new Set(listed.map((r) => `${r.model || "Unavailable"} ${r.effort || "Caller"}`))];
    return `<tr><td>${esc(p.name)}</td><td>${esc(kinds.join(", ") || "—")}</td><td>${esc(defaults.join(", ") || "Set by the role or caller")}</td><td>${esc(boundaries(p))}</td></tr>`;
  }).join("");
  return `<section class="card">${heading}<p class="sub">The role sets the default model and effort. The assigned agent can use any listed Claude profile. Actual assignments depend on availability. Each row is one rule on its own: when several rules match a task, such as a large change to protected files, the review or effort can differ.</p>` +
    `<details data-setup="routes"><summary>Role routes (${routes.length})</summary><div class="tw"><table class="tbl" aria-label="Role routes"><thead><tr><th>Role and rule</th><th>Assigned agent</th><th>Model</th><th>Effort</th><th>Claude profiles</th><th>Review</th></tr></thead><tbody>${roles}</tbody></table></div></details>` +
    `<details data-setup="profiles"><summary>Profile permissions (${profiles.length})</summary><div class="tw"><table class="tbl" aria-label="Profile permissions"><thead><tr><th>Profile</th><th>Explicitly listed for</th><th>Model and effort by role</th><th>Permission flags</th></tr></thead><tbody>${permissions}</tbody></table></div></details></section>`;
}

export function renderAgentSetup(model) {
  const head = `<section class="card"><div class="card-h"><h2>Agent setup</h2></div>` +
    `<p class="sub">How this machine's user-scope agent setup differs from what himmel approves. This page only reads: himmel changes nothing here, and a fix is yours to make.</p></section>`;
  if (!model) return head + `<p class="sub">loading…</p>`;
  const catalog = roleCatalog(model.catalog);
  if (model.state === "error") return head + catalog + `<p class="sub">The scan could not read the machine's setup just now.</p>`;
  const harnesses = [...new Set(model.rows.map((r) => r.harness))];
  const tables = harnesses.map((h) => table(h, model.rows.filter((r) => r.harness === h))).join("");
  const none = model.rows.length ? "" : `<p class="sub">${esc(model.reason || (model.sources.some((s) => s.state === "error") ? "Nothing could be read from a source that failed; see What was read below." : "Nothing was found in the user scope."))}</p>`;
  const bad = model.rows.filter((r) => r.verdict === "unapproved").length;
  const sum = model.rows.length ? `<p class="sub" id="agent-setup-sum">${bad ? `${bad} unapproved item${bad === 1 ? "" : "s"}` : model.sources.some((s) => s.state === "error") ? "No unapproved items among what could be read" : "No unapproved items"} across ${harnesses.length} harness${harnesses.length === 1 ? "" : "es"}.</p>` : "";
  return head + sum + none + catalog + tables +
    `<section class="card"><div class="card-h"><h2>What was read</h2></div><ul class="plain">${model.sources.map(srcLine).join("")}</ul>` +
    `<p class="foot">scanned ${esc(model.scanned_at)}</p></section>`;
}
