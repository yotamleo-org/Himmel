// Promise: an activated station with tampered or missing grants stays locked
import { afterAll, describe, expect, test } from "bun:test";
import { createHash, generateKeyPairSync, sign, type KeyObject } from "node:crypto";
import { chmodSync, mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { liveGrant, loadGrants, parsePin, SIGNING_DOMAIN, type GrantsDoc } from "./authz";

const scratch = realpathSync(mkdtempSync(join(tmpdir(), "authz-")));
afterAll(() => rmSync(scratch, { recursive: true, force: true }));

function keypair() {
  const { publicKey, privateKey } = generateKeyPairSync("ed25519");
  const raw = publicKey.export({ format: "der", type: "spki" }).subarray(12);
  const keyId = createHash("sha256").update(raw).digest("hex").slice(0, 16);
  return { privateKey, keyId, pinLine: `ed25519 ${keyId} ${raw.toString("base64url")}\n` };
}
const current = keypair();
const stranger = keypair();

function baseDoc(): GrantsDoc {
  return {
    schema: 2,
    seq: 5,
    issued_event: 10,
    issued_at: "2026-12-19T10:00:00Z",
    station_id: "st_test",
    operator: "111",
    bots: {
      "7000000001": {
        username: "main_bot",
        kind: "two_way",
        role: "main",
        primary: true,
        bridge_root: "bridge",
        created_event: 2,
        chats: {
          "222": { kind: "private", grants: { "user:222": { tier: "approve", tool_prompts: true, expires_at: "2027-01-31T00:00:00Z" } } },
          "-1001": { kind: "supergroup", grants: { members: { tier: "observe" } } },
        },
      },
    },
    roles: { main: ["7000000001"], bridge: [], monitor: [], relay: [], notice: ["7000000004"], pending: [] },
    external: { "7000000004": { role: "notice", pending: false, source: "bots.json" } },
    roots: { bridge: { bot_id: "7000000001", created_event: 2 } },
    routes: [{ event_class: "decision_needed", scope_repo: "*", sink: "both", bot_id: "7000000001", chat_id: "111", topic_id: 0, t3_thread: null }],
  };
}

function envelope(doc: unknown, key: { privateKey: KeyObject; keyId: string } = current, domain = SIGNING_DOMAIN) {
  const bytes = Buffer.from(JSON.stringify(doc));
  return {
    v: 1,
    key_id: key.keyId,
    sig: sign(null, Buffer.concat([Buffer.from(domain), bytes]), key.privateKey).toString("base64url"),
    doc_b64: bytes.toString("base64url"),
  };
}

type Station = { activated?: boolean; pin?: string | null; grants?: unknown; highWater?: string; sudo?: string; stationId?: string };
let n = 0;
function station(opts: Station = {}) {
  const dir = join(scratch, `s${n++}`);
  mkdirSync(dir, { mode: 0o700 });
  const put = (name: string, body: string) => {
    const path = join(dir, name);
    writeFileSync(path, body);
    chmodSync(path, 0o644);
    return path;
  };
  if (opts.activated !== false) put("telegram.activated", "himmel-telegram-activated v1\n");
  if (opts.pin !== null) put("approval.pub", opts.pin ?? current.pinLine);
  const grants = opts.grants === undefined ? envelope(baseDoc()) : opts.grants;
  if (grants !== null) put("himmel-grants.json", typeof grants === "string" ? grants : JSON.stringify(grants));
  put("access.json", JSON.stringify({ allowFrom: ["999"] }));
  if (opts.highWater !== undefined) put("grants.hw", opts.highWater);
  if (opts.sudo !== undefined) put("afk-sudo.json", opts.sudo);
  return {
    dir,
    load: (checkOwner = false) =>
      loadGrants("7000000001", { path: join(dir, "approval.pub"), checkOwner }, {
        stationId: opts.stationId ?? "st_test",
        grantsPath: join(dir, "himmel-grants.json"),
        accessPath: join(dir, "access.json"),
        highWaterPath: join(dir, "grants.hw"),
        sudoConfigPath: join(dir, "afk-sudo.json"),
      }),
  };
}

describe("mode selector", () => {
  test("unmanaged without an activation file, with or without a pin or grants", async () => {
    for (const s of [station({ activated: false }), station({ activated: false, pin: null, grants: null })]) {
      expect(await s.load()).toMatchObject({ mode: "unmanaged", operator: "999", doc: null });
    }
  });

  test("unmanaged has no operator when allowFrom[0] is the anonymous admin", async () => {
    const s = station({ activated: false });
    writeFileSync(join(s.dir, "access.json"), JSON.stringify({ allowFrom: ["1087968824"] }));
    expect(await s.load()).toMatchObject({ mode: "unmanaged", operator: null });
  });

  test("managed when activation, pin and grants all hold", async () => {
    expect(await station({ sudo: '{"operator_id": 111}', highWater: "5\n" }).load()).toMatchObject({
      mode: "managed",
      operator: "111",
      seq: 5,
      access: null,
    });
  });

  test("an omitted highWaterPath still enforces the grants.hw in the state dir", async () => {
    const s = station({ highWater: "6" });
    const previous = process.env.TELEGRAM_STATE_DIR;
    process.env.TELEGRAM_STATE_DIR = s.dir;
    try {
      const ctx = await loadGrants("7000000001", { path: join(s.dir, "approval.pub"), checkOwner: false }, {
        stationId: "st_test",
        sudoConfigPath: join(s.dir, "afk-sudo.json"),
      });
      expect(ctx).toMatchObject({ mode: "locked", reason: "seq-rollback" });
    } finally {
      if (previous === undefined) delete process.env.TELEGRAM_STATE_DIR;
      else process.env.TELEGRAM_STATE_DIR = previous;
    }
  });

  test("accepts a document signed by an archived pin key", async () => {
    const s = station({ pin: stranger.pinLine + current.pinLine });
    expect((await s.load()).mode).toBe("managed");
  });

  const good = () => envelope(baseDoc());
  const flipped = () => {
    const e = good();
    const sig = Buffer.from(e.sig, "base64url");
    sig[0] ^= 1;
    return { ...e, sig: sig.toString("base64url") };
  };
  const swapped = () => ({ ...good(), doc_b64: Buffer.from(JSON.stringify({ ...baseDoc(), operator: "555" })).toString("base64url") });

  test.each<[string, Station, string]>([
    ["missing pin", { pin: null }, "ENOENT"],
    ["missing grants", { grants: null }, "ENOENT"],
    ["grants not JSON", { grants: "{" }, "error"],
    ["empty pin", { pin: "" }, "pin-malformed"],
    ["31-byte pin key", { pin: `ed25519 ${current.keyId} ${Buffer.alloc(31).toString("base64url")}\n` }, "pin-malformed"],
    ["pin key_id mismatch", { pin: current.pinLine.replace(current.keyId, stranger.keyId) }, "pin-key-mismatch"],
    ["flipped signature bit", { grants: flipped() }, "bad-signature"],
    ["tampered payload", { grants: swapped() }, "bad-signature"],
    ["no domain prefix", { grants: envelope(baseDoc(), current, "") }, "bad-signature"],
    ["unpinned key", { grants: envelope(baseDoc(), stranger) }, "unknown-key-id"],
    ["stranger claiming the pinned key_id", { grants: envelope(baseDoc(), { privateKey: stranger.privateKey, keyId: current.keyId }) }, "bad-signature"],
    ["short signature", { grants: { ...good(), sig: Buffer.alloc(63).toString("base64url") } }, "sig-length"],
    ["missing sig", { grants: { ...good(), sig: undefined } }, "sig-encoding"],
    ["other envelope version", { grants: { ...good(), v: 2 } }, "envelope-shape"],
    ["another station", { stationId: "st_other" }, "station"],
    ["rolled-back seq", { highWater: "6" }, "seq-rollback"],
    ["garbled high-water mark", { highWater: "x" }, "high-water-malformed"],
    ["unsafe-integer high-water mark", { highWater: "9007199254740993" }, "high-water-malformed"],
    ["afk-sudo operator differs", { sudo: '{"operator_id": "555"}' }, "operator-mismatch"],
  ])("locked, never unmanaged: %s", async (_name, opts, reason) => {
    expect(await station(opts).load()).toEqual({ mode: "locked", botId: "7000000001", operator: null, doc: null, access: null, seq: 0, reason });
  });

  const main = (d: any) => d.bots["7000000001"];
  test.each<[string, (d: any) => void, string]>([
    ["missing operator", (d) => delete d.operator, "operator"],
    ["anonymous admin operator", (d) => (d.operator = "1087968824"), "operator"],
    ["missing routes", (d) => delete d.routes, "doc-fields"],
    ["missing tier", (d) => delete main(d).chats["222"].grants["user:222"].tier, "grant-tier"],
    ["impossible expiry", (d) => (main(d).chats["222"].grants["user:222"].expires_at = "2027-02-30T00:00:00Z"), "grant-expiry"],
    ["operator as grantee", (d) => (main(d).chats["-1001"].grants["user:111"] = { tier: "full" }), "grant-operator"],
    ["members above observe", (d) => (main(d).chats["-1001"].grants.members.tier = "full"), "grant-members"],
    ["group tool_prompts", (d) => (main(d).chats["-1001"].grants["user:3"] = { tier: "full", tool_prompts: true }), "grant-tool-prompts"],
    ["no primary", (d) => ((main(d).primary = false), (d.routes = [])), "primary-count"],
    ["unmapped root", (d) => delete d.roots.bridge, "bot-root-unmapped"],
    ["ungranted route", (d) => (d.routes[0].chat_id = "333"), "route-ungranted"],
    ["external entry with role main", (d) => (d.external["7000000001"] = { role: "main", pending: false, source: "bots.json" }), "external-role"],
    ["pending without external", (d) => ((d.external = {}), (d.roles.pending = ["7000000004"])), "pending-without-external"],
  ])("locked on a validly signed but invalid document: %s", async (_name, mutate, reason) => {
    const doc = baseDoc();
    mutate(doc);
    expect(await station({ grants: envelope(doc) }).load()).toMatchObject({ mode: "locked", operator: null, reason });
  });

  test("production owner check refuses a fixture pin not owned by root", async () => {
    if (process.getuid?.() === 0) return;
    expect(await station().load(true)).toMatchObject({ mode: "locked", reason: "activation-owner" });
  });

  test("group-writable or symlinked activation and pin lock", async () => {
    const writable = station();
    chmodSync(join(writable.dir, "approval.pub"), 0o664);
    expect((await writable.load()).reason).toBe("pin-writable");
    const linked = station({ activated: false });
    symlinkSync(join(linked.dir, "absent"), join(linked.dir, "telegram.activated"));
    expect(await linked.load()).toMatchObject({ mode: "locked", reason: "activation-not-regular" });
  });

  test("an unreadable afk-sudo config locks", async () => {
    const s = station();
    mkdirSync(join(s.dir, "afk-sudo.json"));
    expect(await s.load()).toMatchObject({ mode: "locked", reason: "sudo-unreadable" });
  });

  test("no station id locks", async () => {
    expect((await station({ stationId: "" }).load()).reason).toBe("station-unknown");
  });
});

describe("grant expiry", () => {
  test("an expired grant still verifies but is not live", async () => {
    const ctx = await station().load();
    expect(liveGrant(ctx, "222", "user:222", new Date("2027-01-30T23:59:59Z"))?.tier).toBe("approve");
    expect(liveGrant(ctx, "222", "user:222", new Date("2027-01-31T00:00:00Z"))).toBeNull();
    expect(liveGrant(ctx, "-1001", "members", new Date("2030-01-01T00:00:00Z"))?.tier).toBe("observe");
    expect(liveGrant({ ...ctx, mode: "locked" }, "-1001", "members", new Date())).toBeNull();
  });

  test("an inherited property name is never a grant", async () => {
    const ctx = await station().load();
    expect(liveGrant(ctx, "222", "constructor", new Date())).toBeNull();
    expect(liveGrant(ctx, "__proto__", "user:222", new Date())).toBeNull();
  });

  test("parsePin reads every line", () => {
    expect([...parsePin(current.pinLine + stranger.pinLine).keys()]).toEqual([current.keyId, stranger.keyId]);
  });
});
