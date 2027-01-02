// settings-find.test.ts: what the search over the setup pages finds, without a browser. That every page's things are found is shown in e2e/setup.e2e.ts.
// Promise: a setting that a setup page shows cannot be found by its name, its other names, or with a typing mistake.
import { expect, test } from "bun:test";
import { findIn, indexed, marked, nearest } from "../public/settings-find.js";

const tickets = { id: "tickets", name: "Tickets", group: "Tickets and commits", also: "issues tracker", near: "linear trello" };
const titles = { id: "commit-titles", name: "Commit titles", group: "Tickets and commits", also: "git message", near: "" };
const other = { id: "other", name: "All other settings", group: "", also: "login password key code review reviewer", href: "#/config" };
const things = [
  indexed(tickets, { title: "Tickets", help: "Where your work is written down" }),
  indexed(tickets, { n: 0, title: "Where are the tickets of this project?", value: "Jira", name: "TRACKER" }),
  indexed(tickets, { n: 1, part: "Where are the tickets of this project?", title: "Jira", help: "Commits name one like GAME-12." }),
  indexed(titles, { title: "Commit titles" }),
  indexed(titles, { n: 0, title: "Which are checked?", help: "Commits and pull requests", name: "CONVENTIONAL_COMMITS" }),
  indexed(other, { title: "All other settings" }),
];
const first = (q: string) => { const t = findIn(things, q)[0]; return t && `${t.page.id} ${t.n}`; };

test("the search takes words in any order, parts of words, small typing mistakes, other names and the name in himmel.conf", () => {
  expect(Object.fromEntries(["jira", "JIRA", "jria", "tick", "commit titles", "titles commit", "comit", "login", "reviewer", "code review", "conventional_commits", "game-12"].map((q) => [q, first(q)]))).toEqual({
    jira: "tickets 1", JIRA: "tickets 1", jria: "tickets 1", tick: "tickets -1", "commit titles": "commit-titles -1", "titles commit": "commit-titles -1", comit: "commit-titles -1",
    login: "other -1", reviewer: "other -1", "code review": "other -1", conventional_commits: "commit-titles 0", "game-12": "tickets 1",
  });
});

test("plain typing is never a pattern, and all words must fit", () => {
  expect(findIn(things, "j.ra")).toEqual([]);
  expect(findIn(things, "jira(")[0]?.title).toBe("Jira");
  expect(findIn(things, "jira zebra")).toEqual([]);
  expect(findIn(things, "  ")).toEqual([]);
});

test("nothing found names the nearest page", () => {
  expect(nearest(things, "trello").map((t) => t.page.id)).toEqual(["tickets"]);
  expect(nearest(things, "jira zebra")[0]?.title).toBe("Jira");
});

test("the found places are marked, the rest of a long text is cut, and no text becomes markup", () => {
  expect(marked("<b>Jira</b>", [[3, 7]])).toBe("&lt;b&gt;<mark>Jira</mark>&lt;/b&gt;");
  const cut = marked(`${"word ".repeat(40)}Jira ${"word ".repeat(40)}`, [[200, 204]], 60);
  expect(cut).toMatch(/^… (word )+<mark>Jira<\/mark>( word)+ …$/);
});
