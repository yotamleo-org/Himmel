// The bell, View settings and Needs you, for every page. It imports nothing, so /agui/ bundles this file alone.
const RESOLVED = "himmel-status-notes";

function resolved(storage) {
  try { return JSON.parse(storage.getItem(RESOLVED)) ?? {}; } catch (_) { return {}; }
}

export function openNotes(notes, storage) {
  const past = resolved(storage);
  return notes.filter((n) => !Object.hasOwn(past, n.id) || past[n.id]?.text !== n.text);
}

export async function loadNeeds(token) {
  try {
    const r = await fetch("/api/status?part=needs", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    if (!r.ok) return null;
    const { notes, asks } = await r.json();
    return Array.isArray(notes) && Array.isArray(asks) ? { notes, asks } : null;
  } catch (_) { return null; }
}

const panel = () => {
  const el = document.createElement("div");
  el.className = "w21-panel";
  return el;
};

export function bellPanel(_notes, _storage, _onChange) {
  return panel();
}

export function settingsPanel(_storage, _onChange) {
  return panel();
}

export function needsPage(_asks) {
  return panel();
}
