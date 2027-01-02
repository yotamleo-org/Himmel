import { spawn, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";

const LIMIT = 1 << 29;

export function run(program, args, { input, cwd, timeout, env } = {}) {
  const r = spawnSync(program, args, { input, cwd, timeout, env, maxBuffer: LIMIT, encoding: "utf8", stdio: [input === undefined ? "ignore" : "pipe", "pipe", "pipe"] });
  return { ok: r.status === 0, status: r.status, out: r.stdout ?? "", err: r.stderr ?? "" };
}

export const git = (args, options) => run("git", args, options);

export const lines = (text) => text.split("\n").filter((line) => line !== "");

export function runLater(program, args, timeout) {
  return new Promise((done) => {
    const child = spawn(program, args, { stdio: ["ignore", "pipe", "ignore"], detached: Boolean(timeout) });
    const parts = [];
    const stop = () => {
      try {
        process.kill(-child.pid, "SIGKILL");
      } catch {
        child.kill("SIGKILL");
      }
      child.stdout.destroy();
      done({ ok: false, out: "" });
    };
    const clock = timeout ? setTimeout(stop, timeout) : null;
    const end = (answer) => {
      clearTimeout(clock);
      done(answer);
    };
    child.stdout.on("data", (part) => parts.push(part));
    child.on("error", () => end({ ok: false, out: "" }));
    child.on("close", (status) => end({ ok: status === 0, out: Buffer.concat(parts).toString("utf8") }));
  });
}

export function readJson(file) {
  try {
    return JSON.parse(fs.readFileSync(file, "utf8"));
  } catch {
    return null;
  }
}

export function sumOfCode(folder) {
  const sum = createHash("sha1");
  for (const name of fs.readdirSync(folder).sort()) if (name.endsWith(".mjs")) sum.update(fs.readFileSync(`${folder}/${name}`));
  return sum.digest("hex");
}

export async function inParts(list, runSome) {
  let at = 0;
  while (at < list.length) {
    const { ok, done } = await runSome(list.slice(at));
    if (ok) return;
    at += done + 1;
  }
}

export function gitLines(args, input, onLine) {
  return new Promise((done) => {
    const child = spawn("git", args, { stdio: ["pipe", "pipe", "ignore"] });
    let rest = "";
    child.stdout.setEncoding("latin1");
    child.stdout.on("data", (part) => {
      const all = (rest + part).split("\n");
      rest = all.pop();
      for (const line of all) onLine(line);
    });
    child.stdin.on("error", () => {});
    child.on("error", () => done(false));
    child.on("close", (status) => {
      if (rest) onLine(rest);
      done(status === 0);
    });
    child.stdin.end(input);
  });
}
