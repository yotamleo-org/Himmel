#!/usr/bin/env node
"use strict";

if (require.main === module) {
  const target = require("node:path").join(__dirname, "..", "handover", "blast-scope.cjs");
  const run = require("node:child_process").spawnSync(process.execPath, [target, ...process.argv.slice(2)], { stdio: "inherit" });
  process.exitCode = run.status ?? 2;
} else {
  module.exports = require("../handover/blast-scope.cjs");
}
