// settings-faces.js: what a setup page says beyond the settings list: its first sentence, its example, what it takes.
// power: the setting whose "off" is the switch beside the title. also: other names the page is found by. near: what Himmel has nothing for, and this page comes closest to.
import { esc } from "./render.js";

const log = (branch, rows, refused, why) => `<div class="show show-log"><div class="show-top">${esc(branch)}</div><div class="refused"><code>${esc(refused)}</code><span>${esc(why)}</span></div><ol>${rows.map(([id, title]) => `<li><code>${esc(id)}</code><code>${esc(title)}</code></li>`).join("")}</ol></div>`;
export const side = (example, does, takes) => `<aside class="set-side" aria-label="Example"><h3>Example</h3>${example}<p class="show-does">${esc(does)}</p><h3>What it takes</h3><dl class="facts">${Object.entries(takes).map(([k, v]) => `<dt>${esc(k)}</dt><dd>${esc(v)}</dd>`).join("")}</dl></aside>`;

const TITLE_TAKES = { "Leaves this computer": "Nothing", Cost: "None", "To undo it": "Switch it off." };

export const FACES = {
  "Commit titles": {
    sign: "Codex",
    also: "git message changelog",
    near: "gitlab bitbucket gerrit",
    power: "commit.conventional",
    heading: "Which are checked?",
    now: (value) => ({ off: "Any title is fine", "pull-requests": "Only pull requests" })[value] ?? "Commits and pull requests",
    lead: "A title starts with the kind of change, like “fix:” or “feat:”. When off, any title is fine.",
    example: (value) => value === "pull-requests" ? side(log("Pull requests", [["#41", "fix: book refund once"], ["#38", "feat: refund reasons"], ["#35", "docs: refund rules"]], "refund stuff", "Refused: no kind of change in front"),
      "Himmel reads the title when your agent merges. The commits in it may be called anything.", TITLE_TAKES) : side(log("main", [["a41f0c2", "fix: book refund once"], ["77be310", "feat: refund reasons"], ["51d2aa8", "docs: refund rules"]], "refund stuff", "Refused: no kind of change in front"),
      "Himmel reads every title before the commit is made. Your agent corrects a refused one by itself.", TITLE_TAKES),
  },
  Vault: { also: "luna obsidian notes" },
  Clips: { also: "bookmarks web clipper links", lead: "Which pages and posts become notes in your vault. The choices belong to the vault, so they count for every project that uses it." },
  "Form of a note": { also: "template clip", lead: "How a saved link looks as a note. Himmel fills in {{title}}, {{link}}, {{date}}, {{sent}} (all you sent), {{why}} (the same without the link) and {{text}} (the text that was read). A note in your own form stays as it is: nothing is added to it at night. Empty a field to take your own form away." },
  Tickets: { also: "issues tracker", near: "linear trello asana monday clickup youtrack", lead: "Where your work is written down, and whether a commit must name its ticket." },
};
