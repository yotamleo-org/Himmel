// The T3 rows the agent tests need on top of the shared status fixture: an end time per run and one harness session id.
import { DatabaseSync } from "node:sqlite";

export const BUILD_RUN = "11111111-2222-4333-8444-555555555555";
export const IDLE_END = "2026-01-15T09:30:00.000Z";

export function seedAgents(store: string) {
  const db = new DatabaseSync(store);
  db.exec(`ALTER TABLE orchestration_v2_projection_runs ADD COLUMN completed_at TEXT;
    CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, driver TEXT, payload_json TEXT)`);
  db.prepare("UPDATE orchestration_v2_projection_runs SET completed_at = ? WHERE status = 'completed'").run(IDLE_END);
  db.prepare("INSERT INTO orchestration_v2_projection_provider_threads VALUES ('p-build', 't-build', 'claudeAgent', ?)").run(JSON.stringify({ nativeThreadRef: { nativeId: BUILD_RUN } }));
  db.prepare("UPDATE orchestration_v2_projection_threads SET active_provider_thread_id = 'p-build' WHERE thread_id = 't-build'").run();
  db.close();
}
