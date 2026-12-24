import { Database } from "bun:sqlite";
import { chmodSync, mkdirSync, realpathSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { DIRECT, NEEDS_YOU, OPERATOR, PROJECT, REPO } from "./world";

export function scratchEnv(dir: string, token: string): Record<string, string> {
  const at = (...p: string[]) => join(dir, ...p);
  for (const d of ["home/.t3/bin", "home/.t3/userdata", "home/.himmel", "bin", "bridge/consoles", "handover/.locks/queue", "tmp", "state"]) mkdirSync(at(d), { recursive: true });
  const stub = (path: string, body: string) => { writeFileSync(at(path), `#!/bin/sh\n${body}\n`); chmodSync(at(path), 0o755); };
  const t3 = `exec "${process.execPath}" --no-env-file "${join(import.meta.dir, "fake-t3.ts")}" "$@"`;
  stub("home/.t3/bin/t3", t3);
  stub("bin/t3", t3);
  stub("bin/gh", `cat "${at("gh.json")}"`);
  stub("bin/curl", `echo "$@" >> "${at("curl.log")}"; echo '{"ok":true,"result":{"message_id":1}}'`);
  stub("bin/claude", "exit 1");
  stub("bin/sudo", "exit 1");
  stub("bin/ffmpeg", `for last; do :; done; : > "$last"`);
  stub("bin/whisper-cli", `cat "${at("transcript.txt")}"`);
  const db = new Database(at("home/.t3/userdata/statev2.sqlite"));
  db.run("CREATE TABLE projection_projects (project_id TEXT, workspace_root TEXT, deleted_at TEXT)");
  db.run("INSERT INTO projection_projects VALUES (?, ?, NULL)", [PROJECT, realpathSync(REPO)]);
  db.close();
  writeFileSync(at("home/.t3/userdata/settings.json"), JSON.stringify({ providerInstances: {} }));
  writeFileSync(at("access.json"), JSON.stringify({ allowFrom: [String(OPERATOR)], groups: { [DIRECT]: {}, [NEEDS_YOU]: { mode: "reply" } } }));
  writeFileSync(at("telegram.env"), `TELEGRAM_BOT_TOKEN=${token}\n`);
  return {
    PATH: `${at("bin")}:${process.env.PATH}`, HOME: at("home"), TMPDIR: at("tmp"), LANG: process.env.LANG ?? "C.UTF-8",
    BRIDGE_ROOT: at("bridge"), HIMMEL_CONFIG_DIR: at("home", ".himmel"), XDG_STATE_HOME: at("state"), XDG_RUNTIME_DIR: at("tmp"),
    TELEGRAM_ACCESS_PATH: at("access.json"), TELEGRAM_ENV: at("telegram.env"), TELEGRAM_FLUSH_MS: "50", TELEGRAM_TRIAGE: "off",
    HANDOVER_DIR: at("handover"), HIMMEL_REPO: REPO, WHISPER_CLI: at("bin", "whisper-cli"), WHISPER_MODEL: at("model"), FFMPEG_BIN: at("bin", "ffmpeg"),
    T3_SEND_PROJECT: realpathSync(REPO), MERGE_BLOCK_ALERT_DIR: at("state", "merge-block"), E2E_T3_DIR: dir, T3_SEND_BIN: at("bin", "t3"), TELEGRAM_BOT_TOKEN: token,
  };
}
