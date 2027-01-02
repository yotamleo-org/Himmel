// Loaded before the ledger program by check.mjs: holds it just before the rename that writes the ledger, until <STOP_DIR>/go exists.
import fs from 'node:fs';
import path from 'node:path';
import { syncBuiltinESMExports } from 'node:module';

const { STOP_DIR, STOP_BEFORE } = process.env;
const rename = fs.renameSync;
fs.renameSync = (from, to) => {
  if (to === STOP_BEFORE) {
    fs.writeFileSync(path.join(STOP_DIR, 'at'), '');
    const still = new Int32Array(new SharedArrayBuffer(4));
    for (let i = 0; i < 3000 && !fs.existsSync(path.join(STOP_DIR, 'go')); i++) Atomics.wait(still, 0, 0, 20);
  }
  rename(from, to);
};
syncBuiltinESMExports();
