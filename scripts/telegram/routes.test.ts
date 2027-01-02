import { expect, test } from "bun:test";
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { PROFILE_NAMES } from "./profiles";
import { CHAT_KEYS, discoverText, getChat, groupChat, matchKey, ping, readBotProject, readRoutes, routeRows, seenIds, showText, type ChatInfo, type Routes } from "./routes";

const DM = 7;
const dir = () => mkdtempSync(join(tmpdir(), "routes-"));
const rowsOf = (r: string, session: string) => {
  const f = join(r, "sessions", session, "outbox.jsonl");
  return existsSync(f) ? readFileSync(f, "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l)) : [];
};
const withConfig = (config: object, conf = "") => {
  const d = dir();
  writeFileSync(join(d, "config.json"), JSON.stringify(config));
  if (conf) writeFileSync(join(d, "himmel.conf"), conf);
  return readRoutes(d);
};

test("docs/setup/telegram.example.json is the schema readRoutes reads: every chat key, a known state or profile, the default chief", () => {
  const example = JSON.parse(readFileSync(join(import.meta.dir, "..", "..", "docs", "setup", "telegram.example.json"), "utf8"));
  const routes = withConfig(example);
  expect(routes.problem).toBeNull();
  expect(routes.defaultChief).toBe("chief:himmel");
  expect(Object.keys(routes.chats).sort()).toEqual([...CHAT_KEYS].sort());
  expect(Object.keys(example.telegram).sort()).toEqual(["chats", "default_chief"]);
  for (const [key, e] of Object.entries(example.telegram.chats) as [string, Record<string, unknown>][]) {
    expect(Object.keys(e).every((k) => ["id", "state", "profile"].includes(k)), key).toBe(true);
    if (e.state !== undefined) expect(["reply", "out"], key).toContain(e.state);
    if (e.profile !== undefined) expect(PROFILE_NAMES as readonly unknown[], key).toContain(e.profile);
    expect(routes.chats[key as keyof typeof routes.chats]?.value).toBe(String(e.id));
  }
});

test("readBotProject: telegram.project names one folder; unset or unreadable is no project, a folder that cannot be used says why", () => {
  const d = dir();
  const home = realpathSync(dir());
  const shop = join(home, "shop");
  mkdirSync(shop);
  symlinkSync(shop, join(home, "link"));
  writeFileSync(join(home, "file"), "");
  const read = (project: unknown) => { writeFileSync(join(d, "config.json"), JSON.stringify({ telegram: { project } })); return readBotProject(d, home); };
  expect(readBotProject(d, home)).toEqual({ path: null, problem: null });
  for (const unset of [undefined, null, ""]) expect(read(unset)).toEqual({ path: null, problem: null });
  expect(read(shop)).toEqual({ path: shop, problem: null });
  expect(read(join(home, "link"))).toEqual({ path: shop, problem: null });
  for (const [bad, why] of [["shop", "full path"], [7, "full path"], [join(home, "gone"), "not there"], [join(home, "file"), "not a folder"], [home, "home folder"], ["/", "home folder"]] as const) {
    const r = read(bad);
    expect(r.path, String(bad)).toBeNull();
    expect(r.problem, String(bad)).toContain(why);
  }
  mkdirSync(join(shop, ".claude"));
  writeFileSync(join(shop, ".claude", "settings.json"), "{ not json");
  expect(read(shop)).toMatchObject({ path: null, problem: expect.stringContaining("not valid JSON") });
  const main = join(home, "main");
  const tree = join(home, "tree");
  const git = (...a: string[]) => expect(spawnSync("git", ["-C", main, "-c", "user.name=t", "-c", "user.email=t@example.com", ...a]).status, a.join(" ")).toBe(0);
  mkdirSync(join(main, ".claude"), { recursive: true });
  git("init", "-q");
  git("commit", "-q", "--allow-empty", "-m", "start");
  git("worktree", "add", "-q", tree);
  expect(read(tree)).toEqual({ path: tree, problem: null });
  writeFileSync(join(main, ".claude", "settings.local.json"), "{ not json");
  expect(read(tree)).toMatchObject({ path: null, problem: expect.stringContaining("not valid JSON") });
  const inner = join(home, "work", "inner");
  mkdirSync(inner, { recursive: true });
  expect(read(inner)).toEqual({ path: inner, problem: null });
  mkdirSync(join(home, "work", ".claude"));
  writeFileSync(join(home, "work", ".claude", "settings.json"), "{ not json");
  expect(read(inner)).toMatchObject({ path: null, problem: expect.stringContaining("not valid JSON") });
  writeFileSync(join(d, "config.json"), "{ not json");
  expect(readBotProject(d, home)).toEqual({ path: null, problem: null });
});

test("matchKey names each group from its chat title, and leaves other titles unmatched", () => {
  expect(matchKey("himmel needs you")).toBe("needs-you");
  expect(matchKey("himmel errors")).toBe("errors");
  expect(matchKey("himmel go grants")).toBe("go-grants");
  expect(matchKey("himmel sign in requests")).toBe("sign-in");
  expect(matchKey("himmel spec copy")).toBe("spec-copy");
  expect(matchKey("himmel front desk")).toBe("front-desk");
  expect(matchKey("himmel direct chief")).toBe("direct-chief");
  expect(matchKey("Luna clippings")).toBe("clippings");
  expect(matchKey("himmel alerts")).toBe("alerts");
  expect(matchKey("himmel sudo asks")).toBe("sudo");
  expect(matchKey("small tent")).toBeNull();
  expect(matchKey("terrors of the deep")).toBeNull();
});

test("seenIds takes group ids from the gated-out log lines and the session dirs, once each", () => {
  const journal = "[poller] gated out chat -5412364578 (add to groups)\n[poller] gated out chat -5412364578 (add)\nnoise -1\n[poller] gated out chat -100123\n";
  expect(seenIds(journal, ["group_-5400649570", "__chat__", "group_-100123", "group_abc"]).sort()).toEqual([-5412364578, -5400649570, -100123].sort());
});

test("getChat reads a title, a migrated group's new id, and a refusal, and never puts the token in its answer", async () => {
  const urls: string[] = [];
  const f = (body: object, status = 200) => (async (u: string) => { urls.push(String(u)); return new Response(JSON.stringify(body), { status }); }) as unknown as typeof fetch;
  expect(await getChat("T0K", -1, f({ ok: true, result: { title: "himmel errors", type: "supergroup" } }))).toEqual({ id: -1, ok: true, title: "himmel errors", type: "supergroup" });
  const moved = await getChat("T0K", -2, f({ ok: false, description: "group chat was upgraded", parameters: { migrate_to_chat_id: -1002 } }, 400));
  expect(moved).toEqual({ id: -2, ok: false, why: "group chat was upgraded", movedTo: -1002 });
  const thrown = await getChat("T0K", -3, (async () => { throw new TypeError("down"); }) as unknown as typeof fetch);
  expect(thrown).toEqual({ id: -3, ok: false, why: "TypeError" });
  expect(urls[0]).toContain("/getChat?chat_id=-1");
  expect(JSON.stringify([moved, thrown])).not.toContain("T0K");
});

test("discover prints the config section, the access lines, the monitor line and the sudo placeholder, and notes what it could not place", () => {
  const infos: ChatInfo[] = [
    { id: -11, ok: true, title: "himmel needs you", type: "group" },
    { id: -12, ok: true, title: "himmel spec copy", type: "group" },
    { id: -13, ok: true, title: "himmel front desk", type: "supergroup" },
    { id: -14, ok: true, title: "himmel alerts", type: "group" },
    { id: -15, ok: true, title: "himmel sudo asks", type: "group" },
    { id: -16, ok: true, title: "small tent", type: "group" },
    { id: -17, ok: false, why: "upgraded", movedTo: -1017 },
    { id: -18, ok: true, title: "a channel", type: "channel" },
    { id: -19, ok: true, title: "himmel needs you too", type: "group" },
  ];
  const out = discoverText(infos, DM, null);
  const json = out.slice(out.indexOf("{"), out.indexOf("\n}\n") + 2);
  expect(JSON.parse(json)).toEqual({ telegram: { default_chief: "<the chief name>", chats: { "needs-you": { id: -11, state: "reply" }, "spec-copy": { id: -12, state: "out" }, "front-desk": { id: -13, profile: "front-desk" } } } });
  expect(out).toContain(`"-11": {"mode":"reply","allowFrom":["7"]},`);
  expect(out).toContain(`"-13": {"allowFrom":["7"]},`);
  expect(out).not.toContain(`"-12": `);
  expect(out).toContain("TELEGRAM_MONITOR_CHAT_ID=-14");
  expect(out).toContain(`"notice_chat_id": -15 in /etc/himmel/afk-sudo.json`);
  expect(out).toContain(`# not matched: -16 "small tent"`);
  expect(out).toContain("# -17 moved to -1017");
  expect(out).toContain(`# -18 "a channel" is a channel, not a group`);
  expect(out).toContain(`# -19 "himmel needs you too" also matches needs-you; kept -11`);
});

test("discover with nothing found still prints every part, and keeps a configured default chief", () => {
  const out = discoverText([], null, "chief:himmel");
  expect(out).toContain(`"default_chief": "chief:himmel"`);
  expect(out).toContain("TELEGRAM_MONITOR_CHAT_ID stays as it is");
  expect(out).toContain("# no sudo group found");
});

test("groupChat: unset, invalid and ok, and a listed chat only in reply mode on both sides", () => {
  const access = { allowFrom: ["7"], groups: { "-20": {}, "-21": { mode: "reply" as const } } };
  expect(groupChat(undefined, access).state).toBe("unset");
  expect(groupChat({ value: "", from: "config.json" }, access).state).toBe("unset");
  expect(groupChat({ value: "-30", from: "config.json" }, access)).toEqual({ state: "ok", chat: -30 });
  expect(groupChat({ value: "30", from: "config.json" }, access).state).toBe("invalid");
  expect(groupChat({ value: "-20", state: "reply", from: "config.json" }, access).state).toBe("invalid");
  expect(groupChat({ value: "-21", state: "reply", from: "config.json" }, access)).toEqual({ state: "ok", chat: -21 });
  expect(groupChat({ value: "-21", from: "TELEGRAM_ALERTS_CHAT_ID" }, access).state).toBe("invalid");
  expect(groupChat({ value: "-40", state: "reply", from: "config.json" }, access, "go-grants").state).toBe("invalid");
  expect(groupChat({ value: "-40", state: "reply", from: "config.json" }, access, "errors")).toEqual({ state: "ok", chat: -40 });
  expect(groupChat({ value: "-21", state: "reply", from: "config.json" }, access, "go-grants")).toEqual({ state: "ok", chat: -21 });
});

test("readRoutes reads the default chief, the state and the profile, and ignores unknown keys", () => {
  const r = withConfig({ telegram: { default_chief: "chief:himmel", chats: { errors: { id: -5, state: "reply" }, clippings: { id: -6, profile: "clip" }, "small-tent": { id: -9 } } } });
  expect(r).toEqual({ chats: { errors: { value: "-5", state: "reply", from: "config.json" }, clippings: { value: "-6", profile: "clip", from: "config.json" } }, defaultChief: "chief:himmel", problem: null });
});

test("show marks a group that falls back to the DM and names where each value came from", () => {
  const routes = withConfig({ telegram: { chats: { errors: { id: -5 } } } }, "TELEGRAM_STATUS_CHAT_ID=-6\n");
  const text = showText(routeRows({ allowFrom: ["7"] }, routes, DM), routes);
  expect(text).toContain("errors chat=-5 state=ok from=config.json");
  expect(text).toContain("needs-you chat=-6 state=ok from=TELEGRAM_STATUS_CHAT_ID");
  expect(text).toContain("go-grants chat=7 state=unset (its lines go to the DM) from=none");
  expect(text).toContain("alerts chat=none state=monitor from=TELEGRAM_MONITOR_CHAT_ID in the bridge env");
  expect(text).toContain("default_chief=none");
});

test("ping queues one line per configured group with a DM fallback, one to the monitor spool, and none to an unset or invalid group", async () => {
  const r = dir();
  const routes: Routes = { chats: { errors: { value: "-5", from: "config.json" }, "sign-in": { value: "5", from: "config.json" }, clippings: { value: "-6", from: "config.json" } }, defaultChief: null, problem: null };
  const out = await ping(r, { allowFrom: ["7"] }, routes, DM);
  expect(rowsOf(r, "group_-5")).toEqual([{ text: "route-ping: this is the errors group; its lines land here.", format: true, fallback_chat: DM, fallback_group: "errors" }]);
  expect(rowsOf(r, "group_-6")).toHaveLength(1);
  expect(rowsOf(r, "__chat__")).toEqual([]);
  const spooled = readFileSync(join(r, "monitor", "outbox.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l));
  expect(spooled.map((x) => [x.kind, x.text])).toEqual([["route-ping", "route-ping: this is the alerts group; its lines land here."]]);
  expect(out).toContain("sign-in: invalid, no ping sent");
  expect(out).toContain("needs-you: unset, no ping sent");
  expect(out).toContain("errors: queued to -5");
});

test("ping refuses when there is no operator chat to take a refused line", async () => {
  await expect(ping(dir(), null, { chats: {}, defaultChief: null, problem: null }, null)).rejects.toThrow("no operator chat");
});
