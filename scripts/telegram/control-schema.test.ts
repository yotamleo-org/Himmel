// Promise: a control database that drifts from the committed schema is refused
import { afterAll, describe, expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { checkControlDb, openControlDb } from "./testlib-control-schema";

const scratch = mkdtempSync(join(tmpdir(), "control-schema-"));
afterAll(() => rmSync(scratch, { recursive: true, force: true }));

let n = 0;
function seeded(): Database {
  const db = openControlDb(join(scratch, `db-${n++}.sqlite`));
  db.exec(`
    INSERT INTO events(id, kind) VALUES (1, 'seed');
    INSERT INTO telegram_operator VALUES (1, '111', 1);
    INSERT INTO telegram_bots VALUES ('7000000001','main_bot','','two_way','main',1,'TELEGRAM_BOT_TOKEN_7000000001','${"0".repeat(16)}',1,'bridge',1,1);
    INSERT INTO telegram_chats(bot_id, chat_id, kind, event_id) VALUES ('7000000001','222','private',1);
    INSERT INTO telegram_chats(bot_id, chat_id, kind, event_id) VALUES ('7000000001','-1001','supergroup',1);
    INSERT INTO telegram_grants(bot_id, chat_id, subject, tier, granted_event, event_id) VALUES ('7000000001','222','user:222','approve',1,1);
    INSERT INTO telegram_projection VALUES (1, '{}', '${"a".repeat(64)}', 's', '${"b".repeat(16)}', 1);
  `);
  return db;
}

const count = (db: Database, type: string) =>
  (db.query("SELECT count(*) AS c FROM sqlite_master WHERE type = ? AND sql IS NOT NULL AND name <> 'events'").get(type) as { c: number }).c;

describe("openControlDb", () => {
  test("compiles 8 tables, 4 indexes and 29 triggers with the required pragmas", () => {
    const db = seeded();
    expect([count(db, "table"), count(db, "index"), count(db, "trigger")]).toEqual([8, 4, 29]);
    expect(db.query("PRAGMA foreign_keys").get()).toEqual({ foreign_keys: 1 });
    expect(db.query("PRAGMA journal_mode").get()).toEqual({ journal_mode: "wal" });
    expect(db.query("PRAGMA integrity_check").all()).toEqual([{ integrity_check: "ok" }]);
    expect(db.query("PRAGMA foreign_key_check").all()).toEqual([]);
    db.close();
  });

  test("reopens an existing database without rewriting it", () => {
    const db = seeded();
    const path = db.filename;
    db.close();
    const again = openControlDb(path);
    expect(again.query("SELECT user_id FROM telegram_operator").get()).toEqual({ user_id: "111" });
    again.close();
  });

  test("refuses a database missing a trigger, or holding a foreign schema", () => {
    const db = seeded();
    db.exec("DROP TRIGGER telegram_operator_no_delete");
    expect(() => checkControlDb(db)).toThrow("schema does not match");
    const path = db.filename;
    db.close();
    expect(() => openControlDb(path)).toThrow("schema does not match");
    const other = join(scratch, "other.sqlite");
    const foreign = new Database(other);
    foreign.exec("CREATE TABLE unrelated(x)");
    foreign.close();
    expect(() => openControlDb(other)).toThrow("schema does not match");
  });

  test.each([
    ["DELETE FROM telegram_operator", "the operator row is replaced"],
    ["INSERT INTO telegram_grants(bot_id, chat_id, subject, tier, granted_event, event_id) VALUES ('7000000001','-1001','user:111','full',1,1)", "not a grantable tier"],
    ["INSERT INTO telegram_grants(bot_id, chat_id, subject, tier, granted_event, event_id) VALUES ('7000000001','-1001','members','full',1,1)", "CHECK constraint"],
    ["INSERT INTO telegram_grants(bot_id, chat_id, subject, tier, granted_event, event_id) VALUES ('7000000001','333','user:333','full',1,1)", "FOREIGN KEY"],
    ["INSERT INTO telegram_grants(bot_id, chat_id, subject, tier, granted_event, event_id) VALUES ('7000000001','-1001','user:333','full',1,99)", "FOREIGN KEY"],
    ["UPDATE telegram_bots SET bridge_root = 'bridge-7000000001'", "never changes hands"],
    ["UPDATE telegram_chats SET chat_id = '333' WHERE chat_id = '222'", "never edited"],
    ["REPLACE INTO telegram_projection VALUES (1, 'x', '" + "a".repeat(64) + "', 's', '" + "b".repeat(16) + "', 1)", "last + 1"],
    ["UPDATE telegram_projection SET doc = 'x'", "append-only"],
    ["INSERT INTO telegram_bindings(bot_id, chat_id, topic_id, event_id) VALUES ('7000000001','-1001',3,1)", "forum chat"],
  ])("rejects %s", (sql, reason) => {
    const db = seeded();
    expect(() => db.exec(sql)).toThrow(reason);
    db.close();
  });
});
