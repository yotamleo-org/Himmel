#!/usr/bin/env node
/**
 * clip-form.mjs: look at the form of the notes the bot saves, or make it your own.
 *
 *   node clip-form.mjs show <kind> [--vault <path>]   a made-up note in the form that counts now
 *   node clip-form.mjs copy <kind> [--vault <path>]   Himmel's form as a file of your own to change
 *
 * <kind> is page, x, reddit or repos. With --vault it is about this vault, without it
 * about all vaults. copy never replaces a file.
 * Exit codes: 0 done, 1 wrong call, 2 the form cannot be read or the file exists.
 */
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { KINDS, fillForm, himmelForm, ownForm, ownPlaces, whyOf } from "./lib/clip-template.mjs";

const LINKS = {
  page: "https://example.com/an-article",
  x: "https://x.com/someone/status/1",
  reddit: "https://www.reddit.com/r/example/comments/1/a_question/",
  repos: "https://github.com/example/project",
};

const [action, kind, flag, vault] = process.argv.slice(2);
if (!["show", "copy"].includes(action) || !KINDS.includes(kind) || (flag !== undefined && (flag !== "--vault" || !vault))) {
  process.stderr.write(`usage: clip-form.mjs show|copy ${KINDS.join("|")} [--vault <path>]\n`);
  process.exit(1);
}
const place = vault && resolve(vault);
try {
  if (action === "copy") {
    const { path } = ownPlaces(place, kind)[0];
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, `${himmelForm(kind)}\n`, { flag: "wx" });
    process.stdout.write(`${path}\n`);
  } else {
    const own = ownForm(place, kind);
    const sent = `Worth a look for the next project ${LINKS[kind]}`;
    const date = new Date().toISOString().slice(0, 10);
    process.stderr.write(`form: ${own ? own.name : "Himmel's"}\n`);
    process.stdout.write(`${fillForm(own ? own.form : himmelForm(kind), { title: "Worth a look for the next project", link: LINKS[kind], date, sent, why: whyOf(sent), text: kind === "x" ? "Here stands the text of the post." : "" })}\n`);
  }
} catch (e) {
  process.stderr.write(`clip-form: ${e.code === "EEXIST" ? `you already have a form of your own: ${e.path}` : e.message}\n`);
  process.exit(2);
}
