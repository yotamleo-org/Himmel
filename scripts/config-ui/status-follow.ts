// What one pull request went through, in the steps of the Workflow view. It says only what the state database recorded, with the time of the record.
import { PR_REF, type Db } from "./status-db";
import { openReader, resolveRoot } from "../state/db.mjs";

type Env = Record<string, string | undefined>;
/** step and went are names of the list public/status-flow-list.js. */
export type FollowEvent = { at: string; step: "build" | "upload" | "checks" | "merge"; text: string; bad?: true; went?: "still" | "red" | "clash" | "new-version" };
export type PullState = { at: string; head: string; checks: string; conflict: string; queued: string; step: string; merged_at: string };
export type GateLine = { at: string; gate: string; head: string; state: string };

const PROVEN = { small: "Lint and secret scan", proof: "The proof" } as Record<string, string>;

/** Each change of its record becomes one event; what stayed the same says nothing. */
export function eventsOf(created: string, states: PullState[], gates: GateLine[]): FollowEvent[] {
  const out: FollowEvent[] = gates.filter((g) => PROVEN[g.gate] && (g.state === "no" || (g.gate === "proof" && g.state === "yes")))
    .map((g) => ({ at: g.at, step: "build", ...(g.state === "no" ? { text: `${PROVEN[g.gate]} failed`, bad: true as const, went: "still" as const } : { text: "The proof passed" }) }));
  if (created) out.push({ at: created, step: "upload", text: "Uploaded, the pull request is open" });
  let was: PullState | null = null;
  for (const s of states) {
    const fresh = !was || was.head !== s.head, turned = (k: "checks" | "conflict" | "queued", v: string) => s[k] === v && (fresh || was?.[k] !== v);
    if (was && fresh) out.push({ at: s.at, step: "build", text: "A new version, the checks start again", went: "new-version" });
    if (s.step === "Merged") {
      if (was?.step !== "Merged") out.push({ at: s.merged_at || s.at, step: "merge", text: "On main" });
    } else {
      if (turned("checks", "failed")) out.push({ at: s.at, step: "checks", text: "A check is red", bad: true, went: "red" });
      if (turned("checks", "passed")) out.push({ at: s.at, step: "checks", text: "All checks are green" });
      if (s.conflict === "yes" && was?.conflict !== "yes") out.push({ at: s.at, step: "checks", text: "Main changed the same lines", bad: true, went: "clash" });
      if (s.queued === "yes" && was?.queued !== "yes") out.push({ at: s.at, step: "merge", text: "Handed in" });
    }
    was = s;
  }
  return out.sort((a, b) => Date.parse(a.at) - Date.parse(b.at));
}

/** null = this is no pull request that the database knows. */
export function followOf(db: Db, ref: string): FollowEvent[] | null {
  const m = PR_REF.exec(ref);
  if (!m) return null;
  const repo = m[1].toLowerCase(), number = Number(m[2]), pr = db.prepare("SELECT branch, created_at FROM prs WHERE lower(repo) = ? AND number = ?").all(repo, number)[0];
  if (!pr) return null;
  const states = db.prepare(`SELECT ts, body FROM events WHERE kind IN ('row.open','row.set') AND subject IN
      (SELECT id FROM rows WHERE type = 'pull' AND lower(json_extract(body,'$.repo')) = ? AND CAST(json_extract(body,'$.number') AS INTEGER) = ?) ORDER BY id`).all(repo, number)
    .map((e) => ({ at: e.ts, ...JSON.parse(e.body).data }));
  const gates = db.prepare(`SELECT state, changed AS at, json_extract(body,'$.gate') AS gate, json_extract(body,'$.head') AS head FROM rows
      WHERE type = 'gate' AND json_extract(body,'$.branch') = ? AND lower(json_extract(body,'$.repo')) = ? ORDER BY changed`).all(pr.branch, repo);
  return eventsOf(pr.created_at, states, gates as GateLine[]);
}

/** events null = the database could not be read here, or does not know the pull request. */
export function readFollow(env: Env, ref: string): { events: FollowEvent[] | null } {
  let db: Db | null = null;
  try {
    db = openReader(resolveRoot({ env }).dbPath) as Db;
    return { events: followOf(db, ref) };
  } catch {
    return { events: null };
  } finally {
    db?.close();
  }
}
