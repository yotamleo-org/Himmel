// Prints version, came in, done and open of the running version, counted by the Status page's own code from the local Jira copy, or nothing and the reason on stderr.
import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";
import { runningVersion } from "../config-ui/roadmap";
import { createMirror } from "../config-ui/status-jira";
import { buildStatus } from "../config-ui/status-model";
import type { Src } from "../config-ui/status-types";
import { mirrorState } from "../jira/src/mirror-cursor";
import { now } from "./db.mjs";

const LIMIT_MS = 2 * 3_600_000;
const none = (why: string): never => { console.error(`no version count: ${why}`); process.exit(0); };

const [copy, project] = process.argv.slice(2);
if (!copy || !project) { console.error("usage: version-count.ts <jira-copy> <project>"); process.exit(2); }
const dir = resolve(copy);
const { complete, lastSync, project: of } = mirrorState(dir, project);
const { issues, bad } = await createMirror(dir, project).read();
if (bad) none(`the Jira copy has ${bad} unreadable issue${bad === 1 ? "" : "s"}`);
if (!issues.size) none("there is no local Jira copy");
const versions = `${dir}.versions.tsv`;
if (!existsSync(versions) || !/^v1(?!\.0\.0\t)\.\d+\.\d+[a-z]?\t(true|false)\b/m.test(readFileSync(versions, "utf8"))) none("the Jira copy has no versions list");
if (!lastSync) none("the Jira copy has no sync time");
if (of !== null && of !== project) none(`the Jira copy was last synced for another project (${of})`);
if (complete !== "yes") none("the Jira copy is incomplete");
const at = Date.parse(now());
if (!(at - Date.parse(lastSync!) <= LIMIT_MS)) none(`the Jira copy is older than two hours (last sync ${lastSync})`);
const { current, list } = runningVersion(dir, project, issues.values());
if (mirrorState(dir, project).lastSync !== lastSync) none("the Jira copy was synced while it was read");
if (!current) none("no version is running");
const absent: Src = { state: "absent", stale: false };
const { counts } = buildStatus({
  jira: { issues, versions: list, current }, db: null, git: null, t3: null, workers: null, promises: null, owed: null, github: null, slug: null,
  sources: { jira: { state: "ok", stale: false }, db: absent, git: absent, t3: absent, workers: absent, promises: absent, owed: absent, github: absent },
}, current, at).model;
console.log([current, counts.total, counts.done, counts.open].join("\t"));
