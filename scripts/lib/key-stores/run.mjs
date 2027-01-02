// node run.mjs choice | operator | pull | put NAME | remove NAME, for himmel-secrets alone. Standard input: the vault's token on the first line, then the value.
import { existsSync, readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import policyHome from '../policy-home.cjs';

const [verb, name] = process.argv.slice(2);
const config = process.env.HIMMEL_LUNA_CONFIG_PATH || policyHome.policyConfigPath();
const settings = (existsSync(config) && JSON.parse(readFileSync(config, 'utf8')).keys) || {};
const store = settings.store || 'keyring';
const vaultUrl = new URL(`./${store}/store.mjs`, import.meta.url);
let hidden = [];

function stop(message) {
  for (const word of hidden) message = message.replaceAll(word, '***');
  console.error(`himmel-secrets: ${store}: ${message}`);
  process.exit(1);
}

setTimeout(() => stop('no answer within a minute'), 60_000).unref();

async function main() {
  if (store !== 'keyring' && !(/^[a-z0-9]+$/.test(store) && existsSync(vaultUrl))) stop('there is no such key store');
  if (verb === 'choice') return console.log(store);
  if (verb === 'operator') {
    const gate = createRequire(import.meta.url)('../../himmelctl/lib/operator-gate.js').check({ requireTty: false });
    if (!gate.ok) stop(`only you connect a vault, in your own terminal: ${gate.reasons.join('; ')}`);
    return;
  }
  const input = readFileSync(0, 'utf8');
  const cut = input.indexOf('\n');
  const token = input.slice(0, cut), value = input.slice(cut + 1);
  hidden = [token, value].filter(Boolean);
  if (!token) stop('its token is not saved yet; run himmel-secrets connect');
  const { open } = await import(vaultUrl);
  const vault = await open(token, { region: 'com', ...settings, vault: 'Himmel' });
  if (verb === 'put') await vault.put(name, value);
  else if (verb === 'remove') await vault.remove(name);
  else for (const [n, v] of await vault.all()) {
    if (/[\r\n]/.test(v)) console.error(`himmel-secrets: ${store}: ${n} has more than one line; skipped`);
    else console.log(`${n}=${v}`);
  }
}

main().then(() => process.exit(0), (e) => stop(e.code === 'ERR_MODULE_NOT_FOUND' ? 'its package is not installed yet; run himmel-secrets connect' : e.message));
