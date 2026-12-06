import { mkdirSync, realpathSync, writeFileSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';

const STATION_CONFIG = '.himmel/config.json';

export function grantFixtureHome(scratch, home) {
  const child = relative(scratch, home);
  if (dirname(child) !== '.' || !child || child === '..' ||
      realpathSync(home) !== join(realpathSync(scratch), child)) {
    throw new Error('station grant requires a fixture home directly under the suite scratch directory');
  }
  const file = join(home, STATION_CONFIG);
  mkdirSync(dirname(file));
  writeFileSync(file, JSON.stringify({ egress: { google_private_corpora_ok: true } }), { flag: 'wx' });
}
