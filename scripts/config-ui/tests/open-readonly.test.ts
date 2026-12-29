// Promise: the shared opener reads a WAL database that no writer has open, and never changes or creates one
import { afterEach, expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import { DatabaseSync } from "node:sqlite";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { copyFileSync, existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { openReadOnly } from "../../state/open-readonly.mjs";

const dirs: string[] = [];
afterEach(() => { for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true }); });
const scratch = () => { const d = mkdtempSync(join(tmpdir(), "open-readonly-")); dirs.push(d); return d; };
const hash = (file: string) => createHash("sha256").update(readFileSync(file)).digest("hex");

function closedWal(file: string, sql: string) {
  const db = new Database(file);
  db.exec(`PRAGMA journal_mode=WAL; ${sql}`);
  db.query("PRAGMA wal_checkpoint(TRUNCATE)").get();
  db.close();
  for (const side of ["-wal", "-shm"]) rmSync(file + side, { force: true });
  return file;
}
const oneRow = () => closedWal(join(scratch(), "d.db"), "CREATE TABLE t(a); INSERT INTO t VALUES(1)");

for (const [name, Sqlite] of [["bun:sqlite", Database], ["node:sqlite", DatabaseSync]] as const) {
  test(`${name}: a closed WAL database is read, a write fails and the bytes stay`, () => {
    const file = oneRow(), before = hash(file);
    const db: any = openReadOnly(Sqlite, file);
    expect(db.prepare("SELECT a FROM t").all()).toEqual([{ a: 1 }]);
    expect(() => db.exec("INSERT INTO t VALUES(2)")).toThrow(/readonly/);
    expect(() => db.exec("PRAGMA query_only=0; DELETE FROM t")).toThrow(/readonly/);
    db.close();
    expect(hash(file)).toBe(before);
    for (const side of ["-wal", "-shm"]) if (existsSync(file + side)) expect(statSync(file + side).mode & 0o777).toBe(statSync(file).mode & 0o777);
  });
}

test("rows a crashed writer left in the WAL file are read, and neither file changes", () => {
  const live = oneRow(), file = join(scratch(), "crashed.db");
  const writer = new Database(live);
  writer.exec("INSERT INTO t VALUES(2)");
  for (const side of ["", "-wal"]) copyFileSync(live + side, file + side);
  writer.close();
  const before = [hash(file), hash(file + "-wal")];
  const db = openReadOnly(Database, file) as Database;
  expect(db.query("SELECT a FROM t").all()).toEqual([{ a: 1 }, { a: 2 }]);
  db.close();
  expect([hash(file), hash(file + "-wal")]).toEqual(before);
});

test("a missing database is not created, and a file that is no database is not read as empty", () => {
  const dir = scratch(), missing = join(dir, "missing.db"), junk = join(dir, "junk.db");
  expect(() => openReadOnly(Database, missing)).toThrow();
  expect(existsSync(missing)).toBe(false);
  writeFileSync(junk, "not a database");
  expect(() => (openReadOnly(Database, junk) as Database).query("SELECT * FROM sqlite_master").all()).toThrow(/not a database/);
});

test("node:sqlite: a database that vanishes before the second open is not created", () => {
  const file = oneRow();
  class Vanishing extends DatabaseSync {
    constructor(path: any, options?: any) {
      if (options?.readOnly) throw Object.assign(new Error("cannot open"), { errcode: 14 });
      rmSync(file, { force: true });
      super(path, options ?? {});
    }
  }
  expect(() => openReadOnly(Vanishing, file)).toThrow();
  expect(existsSync(file)).toBe(false);
});

test("bun:sqlite: a database that vanishes before the second open is not created", () => {
  const file = oneRow();
  class Vanishing extends Database {
    constructor(path: any, options?: any) {
      if (options?.readonly) throw Object.assign(new Error("cannot open"), { errno: 14 });
      rmSync(file, { force: true });
      super(path, options);
    }
  }
  expect(() => openReadOnly(Vanishing, file)).toThrow();
  expect(existsSync(file)).toBe(false);
});

test("node:sqlite: the second open is read-only and leaves a crashed writer's database and WAL file as they were", () => {
  const live = oneRow(), file = join(scratch(), "crashed.db");
  const writer = new Database(live);
  writer.exec("INSERT INTO t VALUES(2)");
  for (const side of ["", "-wal"]) copyFileSync(live + side, file + side);
  writer.close();
  const before = [hash(file), hash(file + "-wal")];
  let refused = false;
  class FirstRefused extends DatabaseSync {
    constructor(path: any, options?: any) {
      if (options?.readOnly && !refused) { refused = true; throw Object.assign(new Error("cannot open"), { errcode: 14 }); }
      super(path, options ?? {});
    }
  }
  const db: any = openReadOnly(FirstRefused, file);
  expect(db.prepare("SELECT a FROM t").all()).toEqual([{ a: 1 }, { a: 2 }]);
  expect(() => db.exec("PRAGMA query_only=0; DELETE FROM t")).toThrow(/readonly/);
  db.close();
  expect([refused, hash(file), hash(file + "-wal")]).toEqual([true, ...before]);
});

test("node:sqlite: a first open that cannot open is retried and the rows are read", () => {
  const file = oneRow();
  let refused = false;
  class FirstRefused extends DatabaseSync {
    constructor(path: any, options?: any) {
      if (options?.readOnly && !refused) { refused = true; throw Object.assign(new Error("cannot open"), { errcode: 14 }); }
      super(path, options ?? {});
    }
  }
  const db: any = openReadOnly(FirstRefused, file);
  expect([refused, db.prepare("SELECT a FROM t").all()]).toEqual([true, [{ a: 1 }]]);
  db.close();
});

test("a locked database is not waited for when the caller asks for no wait", () => {
  const file = join(scratch(), "locked.db"), writer = new Database(file);
  writer.exec("CREATE TABLE t(a); BEGIN EXCLUSIVE");
  const started = performance.now();
  (openReadOnly(Database, file, 0) as Database).close();
  expect(performance.now() - started).toBeLessThan(1000);
  writer.close();
});

test("reads stay right while a writer keeps starting, writing and stopping", async () => {
  const file = oneRow();
  const writer = spawn("node", ["--disable-warning=ExperimentalWarning", "--input-type=module", "-e", `import { DatabaseSync } from "node:sqlite";
    for (let i = 0; i < 100; i++) {
      const db = new DatabaseSync(${JSON.stringify(file)});
      db.exec("PRAGMA busy_timeout=5000; INSERT INTO t VALUES(1)");
      db.close();
    }`], { stdio: ["ignore", "ignore", "pipe"] });
  let stderr = "", done = false;
  writer.stderr.on("data", (d) => { stderr += d; });
  const code = new Promise<number | null>((ok) => writer.on("close", (c) => { done = true; ok(c); }));
  let last = 0, reads = 0;
  while (!done) {
    const db = openReadOnly(Database, file) as Database;
    db.exec("PRAGMA busy_timeout=5000");
    const { n } = db.query("SELECT count(*) AS n FROM t").get() as { n: number };
    db.close();
    expect(n).toBeGreaterThanOrEqual(last);
    last = n; reads++;
    await new Promise((ok) => setImmediate(ok));
  }
  expect([await code, stderr]).toEqual([0, ""]);
  expect(reads).toBeGreaterThan(0);
  const db = openReadOnly(Database, file) as Database;
  expect(db.query("SELECT count(*) AS n FROM t").get()).toEqual({ n: 101 });
  db.close();
});
