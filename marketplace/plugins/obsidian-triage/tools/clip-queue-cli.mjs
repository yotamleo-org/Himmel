#!/usr/bin/env node
// clip-queue-cli.mjs <note> [--enqueue-only]: lib/clip-queue.mjs for the Python
// writers. --enqueue-only is for a writer that maintains the state fields itself.
import { queueClipNote } from "./lib/clip-queue.mjs";

const [note, flag] = process.argv.slice(2);
if (!note) {
  process.stderr.write("usage: clip-queue-cli.mjs <note> [--enqueue-only]\n");
  process.exit(1);
}
queueClipNote(note, { stamp: flag !== "--enqueue-only" });
