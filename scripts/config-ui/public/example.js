const safe = (text) => String(text).replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

// turns: [[who, text, "me"?], …]: who says it, what they say, "me" for the one who asks. does: what the setting does and where it goes.
export const example = (turns, does) => `<section class="eg" aria-labelledby="eg-name"><h3 id="eg-name">Example</h3><div class="eg-talk">${turns.map(([who, text, me]) => `<p${me ? ' class="me"' : ""}><b>${safe(who)}</b>${safe(text)}</p>`).join("")}</div><p class="eg-does">${safe(does)}</p></section>`;

// A list that fills from outside. state: new, looking, found, empty, failed. rows: [{ value, name, about, on, fresh }]
export function found({ name, state, rows = [], looked = "", none = "Nobody found yet.", empty = "", failed = "" }) {
  const say = { new: "Not looked yet.", looking: "Looking…", found: `Last looked ${safe(looked)}.`, empty: `${safe(none)} Last looked ${safe(looked)}.`, failed: safe(failed) }[state];
  const list = rows.map((r) => `<label class="opt"><input type="checkbox" name="${safe(name)}" value="${safe(r.value)}"${r.on ? " checked" : ""}><span><b>${safe(r.name)}</b>${r.fresh ? "<em>new</em>" : ""}<small>${safe(r.about)}</small></span></label>`).join("");
  return `<div class="found" data-state="${state}"${state === "looking" ? ' aria-busy="true"' : ""}><div class="found-top"><p role="status">${say}</p><button class="w21-btn" type="button" data-look="${safe(name)}" aria-label="Refresh ${safe(name)}"${state === "looking" ? " disabled" : ""}>Refresh</button></div>${list}${state === "empty" || state === "new" ? `<p class="found-how">${safe(empty)}</p>` : ""}</div>`;
}

// The switch beside the name of every setting that can be on. power: "on" or "off"
export const power = (name, now) => `<div class="w21-seg set-power" role="group" aria-label="${safe(name)}">${["on", "off"].map((v) => `<button type="button" data-power="${v}" aria-pressed="${v === now}">${v === "on" ? "On" : "Off"}</button>`).join("")}</div>`;
