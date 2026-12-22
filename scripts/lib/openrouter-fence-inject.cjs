"use strict";
const object = (v) => v && typeof v === "object" && !Array.isArray(v);
const ours = (h) => object(h) && typeof h.command === "string" && /^bash '(?:[^']|'\\'')*\/guardrails\/openrouter-read-fence\.sh'( \|\| exit 2)?$/.test(h.command);
const grouped = (e) => object(e) && Array.isArray(e.hooks);

function inject(j, fence) {
  if (!object(j) || (j.hooks !== undefined && !object(j.hooks))) throw Error("invalid settings object");
  j.hooks = j.hooks || {};
  if (j.hooks.PreToolUse !== undefined && !Array.isArray(j.hooks.PreToolUse)) throw Error("invalid PreToolUse list");
  const keep = (j.hooks.PreToolUse || [])
    .map((e) => (grouped(e) ? { ...e, hooks: e.hooks.filter((h) => !ours(h)) } : e))
    .filter((e) => (grouped(e) ? e.hooks.length > 0 : !ours(e)));
  const q = "'" + fence.replace(/'/g, "'\\''") + "'";
  j.hooks.PreToolUse = [{ matcher: "*", hooks: [{ type: "command", command: "bash " + q + " || exit 2", timeout: 10 }] }, ...keep];
  delete j.disableAllHooks;
  return j;
}

module.exports = { inject };
